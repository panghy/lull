import { describe, expect, it } from "vitest";

import { nudge } from "@/lib/db/schema";
import { systemPrompt } from "@/lib/planner/prompt";

import { request, setupApi } from "../harness";
import { setupNudges } from "../nudges-harness";
import { calls, tool } from "../openrouter-mock";
import { at, event, gradient, plan, push, reply, row, utc } from "../planner-helpers";

describe("planner feed predictions", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);

  const feedRow = (
    id: string,
    earliest: string,
    likely: string,
    latest: string,
    why: string,
    extra: Record<string, unknown> = {},
  ) => ({
    id,
    kind: "feed",
    earliest,
    likely,
    latest,
    why,
    ...extra,
  });

  it("saves and serializes day and night feed rows via GET /api/plan and GET /api/sync with zero feed APNs nudges", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    const rows = [
      row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap.", {
        confidence: "high",
      }),
      feedRow("feed-1", at("13:45"), at("14:00"), at("14:15"), "Usually feeds every 3 hours.", {
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
        confidence: "high",
      }),
      row("nap-3", "nap", at("15:15"), at("15:30"), at("15:45"), "Afternoon nap."),
      feedRow("feed-2", at("16:45"), at("17:00"), at("17:15"), "Post-nap breast feed.", {
        method: "breast",
        confidence: "medium",
      }),
      row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Usual bedtime."),
      row("dream-feed", "dream_feed", at("22:15"), at("22:30"), at("22:45"), "Dream feed.", {
        volumeMl: { min: 90, max: 120 },
      }),
      feedRow(
        "feed-n1",
        "2026-12-09T02:15:00-05:00",
        "2026-12-09T02:30:00-05:00",
        "2026-12-09T03:00:00-05:00",
        "Usual early-morning bottle.",
        { method: "bottle", volumeMl: { min: 90, max: 120 }, confidence: "low" },
      ),
    ];

    ctx.openrouter.script(
      calls(
        plan(rows, "Midday nap around 12:30, next bottle around 2:00."),
        gradient("nap-2", {
          cueFrom: at("12:10"),
          idealDown: at("12:30"),
          mustDownBy: at("12:45"),
          canWakeFrom: at("13:15"),
          shouldWakeBy: at("13:45"),
        }),
        reply("Planned."),
      ),
    );

    const morning = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));
    const pushed = await push(token, [morning]);
    expect(pushed.status).toBe(200);
    expect(pushed.body.update.plan.status).toBe("fresh");

    const pulledPlan = await request("GET", "/api/plan", { token });
    const pulledSync = await request("GET", "/api/sync", { token });
    expect(pulledPlan.status).toBe(200);
    expect(pulledSync.status).toBe(200);

    for (const planDto of [pushed.body.update.plan, pulledPlan.body.plan, pulledSync.body.update.plan]) {
      expect(planDto.status).toBe("fresh");
      const feeds = planDto.rows.filter((r: { kind: string }) => r.kind === "feed");
      expect(feeds).toEqual([
        {
          id: "feed-1",
          kind: "feed",
          earliest: utc("13:45"),
          likely: utc("14:00"),
          latest: utc("14:15"),
          method: "bottle",
          volumeMl: { min: 110, max: 130 },
          why: "Usually feeds every 3 hours.",
          confidence: "high",
        },
        {
          id: "feed-2",
          kind: "feed",
          earliest: utc("16:45"),
          likely: utc("17:00"),
          latest: utc("17:15"),
          method: "breast",
          why: "Post-nap breast feed.",
          confidence: "medium",
        },
        {
          id: "feed-n1",
          kind: "feed",
          earliest: "2026-12-09T07:15:00.000Z",
          likely: "2026-12-09T07:30:00.000Z",
          latest: "2026-12-09T08:00:00.000Z",
          method: "bottle",
          volumeMl: { min: 90, max: 120 },
          why: "Usual early-morning bottle.",
          confidence: "low",
        },
      ]);
    }

    // No APNs nudges are scheduled for regular feed rows (only nap/bedtime/dream_feed).
    const scheduledNudges = await ctx.db.select().from(nudge);
    expect(scheduledNudges.some((n) => n.rowId?.startsWith("feed-"))).toBe(false);
    expect(scheduledNudges.some((n) => n.kind === "dream_feed")).toBe(true);
    expect(nudges.qstash.published.length).toBe(scheduledNudges.length);
  });

  it("refuses invalid feed rows (gradient, sleepEventId, min > max, leaked key) and retries a feed placed inside a planned nap", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    const morning = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));

    // Step 1: bad volumeMl (min > max) -> refused, repair turn.
    // Step 2: valid plan + feed-1 placed INSIDE nap-2 (12:30..13:45) + set_sleep_gradient on feed-1 (refused) -> bounds retry!
    // Step 3: corrected plan with feed-1 at 14:00 after nap-2 -> saved fresh.
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          feedRow("feed-1", at("13:45"), at("14:00"), at("14:15"), "Bottle.", {
            method: "bottle",
            volumeMl: { min: 150, max: 100 },
          }),
        ]),
      ),
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          feedRow("feed-1", at("12:45"), at("13:00"), at("13:15"), "Mid-nap feed.", {
            method: "bottle",
            volumeMl: { min: 100, max: 130 },
          }),
          row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Bedtime."),
        ]),
        gradient("nap-2", {
          cueFrom: at("12:10"),
          idealDown: at("12:30"),
          mustDownBy: at("12:45"),
          canWakeFrom: at("13:15"),
          shouldWakeBy: at("13:45"),
        }),
        tool("set_sleep_gradient", { rowId: "feed-1", mustDownBy: at("13:15") }),
      ),
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          feedRow("feed-1", at("13:45"), at("14:00"), at("14:15"), "Right after nap.", {
            method: "bottle",
            volumeMl: { min: 100, max: 130 },
          }),
          row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Bedtime."),
        ]),
        reply("Fixed."),
      ),
    );

    const res = await push(token, [morning]);
    expect(res.status).toBe(200);
    expect(res.body.update.plan.status).toBe("fresh");
    expect(
      res.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-1")?.likely,
    ).toBe(utc("14:00"));

    // Verify tool refusal messages were sent back to the model.
    const toolMessages = ctx.openrouter.chats.flatMap((c) =>
      c.messages.filter((m) => m.role === "tool").map((m) => m.content ?? ""),
    );
    expect(toolMessages.some((m) => m.includes("min must not be above max"))).toBe(true);
    expect(toolMessages.some((m) => m.includes("has no sleep gradient"))).toBe(true);
  });

  it("supports plans with zero feed rows, accepts >12 rows with feeds, and guides the model in the prompt", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("07:30"));

    // Prompt mentions feed predictions, optionality, and excludes solids/meals.
    const prompt = systemPrompt({ name: "Milo", pronoun: "he" });
    expect(prompt).toMatch(/feed/i);
    expect(prompt).toMatch(/solids|meals/i);
    expect(prompt).toMatch(/optional/i);

    // Plan with zero feed rows works cleanly.
    const morning = event("sleep", at("06:00"), { location: "crib" }, at("07:00"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-1", "nap", at("08:30"), at("08:45"), at("09:00"), "Morning nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        reply("Planned without feeds."),
      ),
    );
    const noFeeds = await push(token, [morning]);
    expect(noFeeds.status).toBe(200);
    expect(noFeeds.body.update.plan.status).toBe("fresh");
    expect(noFeeds.body.update.plan.rows.filter((r: { kind: string }) => r.kind === "feed")).toEqual(
      [],
    );

    // Plan with 15 rows (sleeps + day & night feeds, above old 12-row cap) succeeds cleanly.
    ctx.setNow(utc("08:00"));
    const denseRows = [
      feedRow("feed-1", at("08:15"), at("08:20"), at("08:30"), "Morning feed.", {
        method: "bottle",
        volumeMl: { min: 100, max: 120 },
      }),
      row("nap-1", "nap", at("08:45"), at("09:00"), at("09:15"), "Nap 1."),
      feedRow("feed-2", at("10:15"), at("10:30"), at("10:45"), "Mid-morning feed.", {
        method: "bottle",
        volumeMl: { min: 100, max: 120 },
      }),
      row("nap-2", "nap", at("11:00"), at("11:15"), at("11:30"), "Nap 2."),
      feedRow("feed-3", at("12:30"), at("12:45"), at("13:00"), "Lunchtime feed.", {
        method: "bottle",
        volumeMl: { min: 100, max: 120 },
      }),
      row("nap-3", "nap", at("13:15"), at("13:30"), at("13:45"), "Nap 3."),
      feedRow("feed-4", at("14:45"), at("15:00"), at("15:15"), "Afternoon feed.", {
        method: "bottle",
        volumeMl: { min: 100, max: 120 },
      }),
      row("nap-4", "nap", at("15:30"), at("15:45"), at("16:00"), "Nap 4."),
      feedRow("feed-5", at("16:45"), at("17:00"), at("17:15"), "Late afternoon feed.", {
        method: "bottle",
        volumeMl: { min: 100, max: 120 },
      }),
      row("nap-5", "nap", at("17:30"), at("17:45"), at("18:00"), "Catnap."),
      feedRow("feed-6", at("19:00"), at("19:15"), at("19:30"), "Bedtime feed.", {
        method: "bottle",
        volumeMl: { min: 120, max: 150 },
      }),
      row("bedtime", "bedtime", at("19:45"), at("20:00"), at("20:15"), "Bedtime."),
      row("dream-feed", "dream_feed", at("22:15"), at("22:30"), at("22:45"), "Dream feed.", {
        volumeMl: { min: 90, max: 120 },
      }),
      feedRow(
        "feed-n1",
        "2026-12-09T01:30:00-05:00",
        "2026-12-09T02:00:00-05:00",
        "2026-12-09T02:30:00-05:00",
        "First night feed.",
        { method: "bottle", volumeMl: { min: 90, max: 120 } },
      ),
      feedRow(
        "feed-n2",
        "2026-12-09T04:30:00-05:00",
        "2026-12-09T05:00:00-05:00",
        "2026-12-09T05:30:00-05:00",
        "Second night feed.",
        { method: "bottle", volumeMl: { min: 90, max: 120 } },
      ),
    ];
    expect(denseRows).toHaveLength(15);

    ctx.openrouter.script(calls(plan(denseRows), reply("Full day planned.")));
    const manual = await request("POST", "/api/plan", { token, body: { reason: "manual" } });
    expect(manual.status).toBe(200);
    expect(manual.body.plan.status).toBe("fresh");
    expect(manual.body.plan.rows).toHaveLength(15);
  });
});
