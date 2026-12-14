import { readFileSync } from "node:fs";
import { resolve } from "node:path";

import { eq, sql } from "drizzle-orm";
import { afterEach, describe, expect, it, vi } from "vitest";

import { baby, llmCall, nudge, plan as planTable, profileFact } from "@/lib/db/schema";
import { replan } from "@/lib/planner";
import { systemPrompt } from "@/lib/planner/prompt";

import { request, setupApi } from "../harness";
import { setupNudges } from "../nudges-harness";
import { calls, tool } from "../openrouter-mock";
import { at, event, gradient, LADDER, plan, push, reply, row, utc } from "../planner-helpers";

describe("planner feed predictions", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);

  afterEach(() => {
    vi.restoreAllMocks();
  });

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
    await request("PATCH", "/api/baby", { token, body: { dreamFeed: "open" } });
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
    expect(nudges.qstash.messages.length).toBe(scheduledNudges.length);
  });

  it("refuses min > max volumeMl and triggers a checkBounds retry when a feed falls inside a planned nap", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    const morning = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));

    // Step 1: bad volumeMl (min > max) -> tool refusal.
    // Step 2: valid tool calls with feed-1 placed INSIDE nap-2 (12:30..13:45) -> checkBounds retry!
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
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        gradient("nap-2", {
          cueFrom: at("12:10"),
          idealDown: at("12:30"),
          mustDownBy: at("12:45"),
          canWakeFrom: at("13:15"),
          shouldWakeBy: at("13:45"),
        }),
      ),
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          feedRow("feed-1", at("13:45"), at("14:00"), at("14:15"), "Right after nap.", {
            method: "bottle",
            volumeMl: { min: 100, max: 130 },
          }),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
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

    // Verify tool refusal message and checkBounds retry prompt were sent back to the model.
    const toolMessages = ctx.openrouter.chats.flatMap((c) =>
      c.body.messages.filter((m) => m.role === "tool").map((m) => m.content ?? ""),
    );
    expect(toolMessages.some((m) => m.includes("min must not be above max"))).toBe(true);
    const userMessages = ctx.openrouter.chats.flatMap((c) =>
      c.body.messages.filter((m) => m.role === "user").map((m) => m.content ?? ""),
    );
    expect(userMessages.some((m) => m.includes("falls inside planned nap nap-2"))).toBe(true);
  });

  it("refuses set_sleep_gradient or sleepEventId on a feed row and method on a sleep row, and repairs leaked ids in feed why", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    const morning = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));

    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          feedRow("feed-1", at("13:45"), at("14:00"), at("14:15"), "After nap.", {
            method: "bottle",
            sleepEventId: morning.id,
          }),
        ]),
      ),
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          feedRow(
            "feed-1",
            at("13:45"),
            at("14:00"),
            at("14:15"),
            `Bottle after sleepId ${morning.id}.`,
            { method: "bottle", volumeMl: { min: 110, max: 130 } },
          ),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        tool("set_sleep_gradient", { rowId: "feed-1", mustDownBy: at("14:15") }),
      ),
      // After set_sleep_gradient refusal, model replies; leak in feed-1.why was stripped on the repair turn.
      calls(reply("Planned.")),
    );

    const res = await push(token, [morning]);
    expect(res.status).toBe(200);
    const savedFeed = res.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-1");
    expect(savedFeed?.why).toBe("Bottle after.");
    expect(savedFeed?.why).not.toContain("sleepId");
    expect(savedFeed?.why).not.toContain(morning.id);

    // Second turn: method on a sleep row is also refused.
    ctx.setNow(utc("11:05"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap.", {
            method: "bottle",
          }),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
      ),
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        reply("Updated."),
      ),
    );
    const second = await push(token, [event("cue", at("11:04"), { kind: "yawning" })]);
    expect(second.status).toBe(200);

    const toolMessages = ctx.openrouter.chats.flatMap((c) =>
      c.body.messages.filter((m) => m.role === "tool").map((m) => m.content ?? ""),
    );
    expect(toolMessages.some((m) => m.includes("only a sleep row may link a sleep event"))).toBe(
      true,
    );
    expect(toolMessages.some((m) => m.includes("method and volumeMl are only for feed rows"))).toBe(
      true,
    );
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
          row("nap-2", "nap", at("11:30"), at("11:45"), at("12:00"), "Midday nap."),
          row("nap-3", "nap", at("14:15"), at("14:30"), at("14:45"), "Afternoon nap."),
          row("nap-4", "nap", at("16:45"), at("17:00"), at("17:15"), "Late catnap."),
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
    await request("PATCH", "/api/baby", { token, body: { dreamFeed: "open" } });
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

  it("keeps an overdue feed at now across log, nudge, and morning re-plans, and clears it when a feed is logged or dropped by the planner", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    const familyId = session.family.id as string;
    const babyId = session.baby.id as string;

    // 10:00: morning feed at 09:00, plan predicts feed-1 around 12:00 (11:45..12:15).
    ctx.setNow(utc("10:00"));
    const morningFeed = event("feed_bottle", at("09:00"), { milk: "formula", takenMl: 120 });
    const nap1 = event("sleep", at("08:30"), { location: "crib" }, at("09:45"));

    ctx.openrouter.script(
      calls(
        plan([
          feedRow("feed-1", at("11:45"), at("12:00"), at("12:15"), "Usually feeds every 3 hours.", {
            method: "bottle",
            volumeMl: { min: 110, max: 130 },
          }),
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          feedRow("feed-2", at("14:45"), at("15:00"), at("15:15"), "Afternoon bottle.", {
            method: "bottle",
            volumeMl: { min: 110, max: 130 },
          }),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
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
    const initial = await push(token, [nap1, morningFeed]);
    expect(initial.status).toBe(200);
    expect(
      initial.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-1")?.dueNow,
    ).toBeUndefined();

    // 12:35: feed-1's window passed with nothing logged. A diaper log runs a re-plan where
    // the model leaves the plan untouched -> server keeps feed-1 at now with dueNow: true.
    ctx.setNow(utc("12:35"));
    ctx.openrouter.script(calls(reply("Logged the wet diaper.")));
    const afterDiaper = await push(token, [event("diaper", at("12:34"), { kind: "wet" })]);
    expect(afterDiaper.status).toBe(200);
    expect(
      afterDiaper.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-1"),
    ).toMatchObject({
      kind: "feed",
      earliest: utc("11:45"),
      likely: utc("12:35"),
      latest: utc("12:35"),
      dueNow: true,
    });

    // 12:45: a hard_limit nudge re-plan runs while still no feed is logged -> keeps feed-1 at now.
    ctx.setNow(utc("12:45"));
    ctx.openrouter.script(
      calls(
        plan([
          feedRow("feed-1", at("11:45"), at("12:45"), at("13:00"), "Due for a bottle now.", {
            method: "bottle",
            volumeMl: { min: 110, max: 130 },
            dueNow: true,
          }),
          row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap."),
          feedRow("feed-2", at("15:15"), at("15:30"), at("15:45"), "Afternoon bottle.", {
            method: "bottle",
            volumeMl: { min: 110, max: 130 },
          }),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        reply("Still due for a bottle and nap."),
      ),
    );
    const afterNudge = await replan(
      familyId,
      { kind: "hard_limit", rowId: "nap-2", point: "must_down_by", at: utc("12:45") },
      babyId,
    );
    expect(afterNudge.outcome).toBe("fresh");
    expect(afterNudge.plan?.rows.find((r) => r.id === "feed-1")).toMatchObject({
      likely: utc("12:45"),
      dueNow: true,
    });

    // 12:50: a bottle feed is logged; even if the model replies without calling update_plan,
    // the overdue feed-1 is cleared automatically.
    ctx.setNow(utc("12:50"));
    ctx.openrouter.script(calls(reply("Logged the bottle.")));
    const afterFeed = await push(token, [
      event("feed_bottle", at("12:49"), { milk: "formula", takenMl: 125 }),
    ]);
    expect(afterFeed.status).toBe(200);
    expect(
      afterFeed.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-1"),
    ).toBeUndefined();
    expect(
      afterFeed.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-2")?.dueNow,
    ).toBeUndefined();

    // Log midday nap (13:30..15:10) so wake windows stay realistic; feed-2 was predicted at 15:30.
    ctx.setNow(utc("15:15"));
    ctx.openrouter.script(calls(reply("Woke from midday nap.")));
    const afterNap = await push(token, [
      event("sleep", at("13:30"), { location: "crib" }, at("15:10")),
    ]);
    expect(afterNap.status).toBe(200);

    // Morning re-plan: if an overdue feed exists and the model leaves the plan unchanged,
    // it stays dueNow; if the model calls update_plan omitting it, it stays omitted.
    ctx.setNow(utc("16:00"));
    ctx.openrouter.script(calls(reply("Good morning.")));
    const morningKeep = await replan(familyId, { kind: "morning" }, babyId);
    expect(morningKeep.plan?.rows.find((r) => r.id === "feed-2")).toMatchObject({
      likely: utc("16:00"),
      dueNow: true,
    });

    ctx.setNow(utc("16:10"));
    const noFeedsPlan = [
      row("nap-4", "nap", at("16:30"), at("16:45"), at("17:00"), "Short catnap."),
      row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
    ];
    ctx.openrouter.script(
      calls(plan(noFeedsPlan), reply("No more feeds needed before bedtime.")),
      calls(reply("Confirmed: no more feeds needed before bedtime.")),
    );
    const morningDrop = await replan(familyId, { kind: "morning" }, babyId);
    expect(morningDrop.outcome).toBe("fresh");
    expect(morningDrop.plan?.rows.find((r) => r.id === "feed-2")).toBeUndefined();
  });

  it("refuses dueNow on non-feed rows or feeds far in the future", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    const morning = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap.", {
            dueNow: true,
          }),
        ]),
      ),
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        reply("Fixed."),
      ),
    );
    const first = await push(token, [morning]);
    expect(first.status).toBe(200);

    ctx.setNow(utc("11:05"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          feedRow("feed-1", at("13:45"), at("14:00"), at("14:15"), "Future feed.", {
            dueNow: true,
          }),
        ]),
      ),
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          feedRow("feed-1", at("13:45"), at("14:00"), at("14:15"), "Future feed."),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        reply("Fixed."),
      ),
    );
    const second = await push(token, [event("cue", at("11:04"), { kind: "yawning" })]);
    expect(second.status).toBe(200);

    const toolMessages = ctx.openrouter.chats.flatMap((c) =>
      c.body.messages.filter((m) => m.role === "tool").map((m) => m.content ?? ""),
    );
    expect(toolMessages.some((m) => m.includes("only a feed row may set dueNow"))).toBe(true);
    expect(toolMessages.some((m) => m.includes("dueNow feed must have likely at or near now"))).toBe(
      true,
    );
  });

  it("drops offending feed rows after a retry instead of flagging the plan or exposing internal ids in note", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    const morning = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));

    // Both initial call and bounds retry put feed-1 inside planned nap-2 (12:30..13:45) and
    // feed-past 4 h in the past (outside the 3 h past horizon), alongside a valid feed-2.
    const badPlan = [
      feedRow("feed-past", at("06:45"), at("07:00"), at("07:15"), "Old morning feed.", {
        method: "bottle",
      }),
      row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
      feedRow("feed-1", at("12:45"), at("13:00"), at("13:15"), "Mid-nap feed.", {
        method: "bottle",
        volumeMl: { min: 100, max: 130 },
      }),
      feedRow("feed-2", at("14:00"), at("14:15"), at("14:30"), "After midday nap.", {
        method: "bottle",
        volumeMl: { min: 100, max: 130 },
      }),
      row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
      row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
    ];

    ctx.openrouter.script(
      calls(
        plan(badPlan),
        gradient("nap-2", {
          cueFrom: at("12:10"),
          idealDown: at("12:30"),
          mustDownBy: at("12:45"),
          canWakeFrom: at("13:15"),
          shouldWakeBy: at("13:45"),
        }),
      ),
      calls(plan(badPlan), reply("Kept the schedule.")),
    );

    const res = await push(token, [morning]);
    expect(res.status).toBe(200);
    // Retry hint was sent once, then surviving feed-only violations were dropped instead of flagging.
    expect(ctx.openrouter.chats).toHaveLength(2);
    const retryPrompt = ctx.openrouter.chats[1]!.body.messages
      .filter((m) => m.role === "user")
      .map((m) => m.content ?? "")
      .join("\n");
    expect(retryPrompt).toContain("feed-1 falls inside planned nap nap-2");
    expect(retryPrompt).toContain("feed-past is outside the plan horizon");

    const saved = res.body.update.plan;
    expect(saved.status).toBe("fresh");
    expect(saved.note).toBeUndefined();
    expect(saved.rows.map((r: { id: string }) => r.id)).toEqual([
      "nap-2",
      "feed-2",
      "nap-3",
      "bedtime",
    ]);
  });

  it("drops satisfied dueNow feeds and caps to one overdue feed in model mode, avoids churn on unchanged turns, and keeps the previous plan if every row is dropped", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;

    // 10:00: initial plan with feed-1 at 12:00 and naps/bedtime.
    ctx.setNow(utc("10:00"));
    const morningFeed = event("feed_bottle", at("09:00"), { milk: "formula", takenMl: 120 });
    const nap1 = event("sleep", at("08:30"), { location: "crib" }, at("09:45"));
    ctx.openrouter.script(
      calls(
        plan([
          feedRow("feed-1", at("11:45"), at("12:00"), at("12:15"), "Morning feed.", {
            method: "bottle",
          }),
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        reply("Planned."),
      ),
    );
    const initial = await push(token, [nap1, morningFeed]);
    expect(initial.status).toBe(200);

    // 12:35: diaper logged, model leaves plan untouched -> feed-1 becomes dueNow once.
    ctx.setNow(utc("12:35"));
    ctx.openrouter.script(calls(reply("Noted wet diaper.")));
    const firstOverdue = await push(token, [event("diaper", at("12:34"), { kind: "wet" })]);
    expect(firstOverdue.status).toBe(200);
    const overduePlanId = firstOverdue.body.update.plan.id as string;
    expect(
      firstOverdue.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-1")?.dueNow,
    ).toBe(true);

    // 12:36 (1 min later): another diaper logged, model leaves plan untouched -> NO new plan saved!
    ctx.setNow(utc("12:36"));
    ctx.openrouter.script(calls(reply("Noted second diaper.")));
    const secondOverdue = await push(token, [event("diaper", at("12:35"), { kind: "wet" })]);
    expect(secondOverdue.status).toBe(200);
    expect(secondOverdue.body.update.plan.id).toBe(overduePlanId);
    expect(secondOverdue.body.update.plan.rows).toEqual(firstOverdue.body.update.plan.rows);

    // 12:40: model calls update_plan with TWO past feed rows -> capped to one dueNow (the latest).
    ctx.setNow(utc("12:40"));
    ctx.openrouter.script(
      calls(
        plan([
          feedRow("feed-a", at("11:00"), at("11:15"), at("11:30"), "Earlier overdue feed."),
          feedRow("feed-b", at("12:00"), at("12:15"), at("12:30"), "Latest overdue feed."),
          row("nap-2", "nap", at("12:45"), at("13:00"), at("13:15"), "Midday nap."),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        reply("Updated."),
      ),
    );
    const twoOverdue = await push(token, [event("cue", at("12:39"), { kind: "hungry" })]);
    expect(twoOverdue.status).toBe(200);
    const dueRows = twoOverdue.body.update.plan.rows.filter(
      (r: { dueNow?: boolean }) => r.dueNow === true,
    );
    expect(dueRows.map((r: { id: string }) => r.id)).toEqual(["feed-b"]);
    expect(
      twoOverdue.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-a"),
    ).toBeUndefined();

    // 12:45: a feed is logged, and the model STILL re-sends feed-b with dueNow: true -> dropped!
    ctx.setNow(utc("12:45"));
    ctx.openrouter.script(
      calls(
        plan([
          feedRow("feed-b", at("12:00"), at("12:45"), at("13:00"), "Still showing due now.", {
            dueNow: true,
          }),
          feedRow("feed-next", at("15:30"), at("15:45"), at("16:00"), "Next bottle."),
          row("nap-2", "nap", at("12:50"), at("13:00"), at("13:15"), "Midday nap."),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        reply("Logged feed."),
      ),
    );
    const afterFeed = await push(token, [
      event("feed_bottle", at("12:44"), { milk: "formula", takenMl: 120 }),
    ]);
    expect(afterFeed.status).toBe(200);
    expect(
      afterFeed.body.update.plan.rows.some((r: { dueNow?: boolean }) => r.dueNow === true),
    ).toBe(false);
    expect(
      afterFeed.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-b"),
    ).toBeUndefined();
    const goodPlanId = afterFeed.body.update.plan.id as string;

    // 12:50: model sends a plan containing ONLY an invalid feed row (4 h in the past), twice ->
    // filtered is empty, so the previous plan stays in force instead of saving the invalid feed.
    ctx.setNow(utc("12:50"));
    const onlyBadFeed = [
      feedRow("feed-stale", at("08:00"), at("08:15"), at("08:30"), "Stale feed."),
    ];
    ctx.openrouter.script(
      calls(plan(onlyBadFeed), reply("Only stale feed.")),
      calls(plan(onlyBadFeed), reply("Still only stale feed.")),
    );
    const allBad = await push(token, [event("note", at("12:49"), { text: "Just checking in." })]);
    expect(allBad.status).toBe(200);
    expect(allBad.body.update.plan.id).toBe(goodPlanId);
    expect(
      allBad.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-stale"),
    ).toBeUndefined();
  });

  it("exempts dueNow feed rows from the 3 h past horizon so re-sending one 4 h after first promotion needs no retry and is not dropped", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    const morning = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));
    ctx.openrouter.script(
      calls(
        plan([
          feedRow("feed-1", at("06:45"), at("07:00"), at("07:00"), "Overdue since early morning.", {
            method: "bottle",
            dueNow: true,
          }),
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        reply("Planned."),
      ),
    );

    const res = await push(token, [morning]);
    expect(res.status).toBe(200);
    // Single model call: no hidden bounds retry!
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(res.body.update.plan.status).toBe("fresh");
    expect(
      res.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-1"),
    ).toMatchObject({ id: "feed-1", dueNow: true, likely: utc("07:00") });
  });

  it("keeps realistic day, post-nap (after canWakeFrom), night, and overdue dueNow feed rows through guards and serves them in GET /api/plan", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    // Baby has milk feeds in the last 24 h.
    const morningFeed = event("feed_bottle", at("08:00"), { milk: "formula", takenMl: 120 });
    const midMorningFeed = event("feed_bottle", at("10:45"), { milk: "formula", takenMl: 130 });
    const nap1 = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));

    // Model schedules nap-2 (12:30, canWakeFrom 13:15, shouldWakeBy 14:00) and places feed-1 at
    // 13:30 (right after typical 60-min nap, between canWakeFrom and shouldWakeBy), plus feed-2
    // and night feed feed-n1.
    ctx.openrouter.script(
      calls(
        plan(
          [
            row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
            feedRow("feed-1", at("13:15"), at("13:30"), at("13:45"), "About 3 h after the 10:45 bottle.", {
              method: "bottle",
              volumeMl: { min: 120, max: 140 },
              confidence: "high",
            }),
            row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
            feedRow("feed-2", at("16:30"), at("16:45"), at("17:00"), "Afternoon breast feed.", {
              method: "breast",
              confidence: "medium",
            }),
            row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Usual bedtime."),
            feedRow(
              "feed-n1",
              "2026-12-09T02:00:00-05:00",
              "2026-12-09T02:30:00-05:00",
              "2026-12-09T03:00:00-05:00",
              "Typical overnight feed.",
              { method: "bottle", volumeMl: { min: 90, max: 120 }, confidence: "low" },
            ),
          ],
          "Next nap around 12:30, next bottle around 1:30.",
        ),
        gradient("nap-2", {
          cueFrom: at("12:15"),
          idealDown: at("12:30"),
          mustDownBy: at("12:45"),
          canWakeFrom: at("13:15"),
          shouldWakeBy: at("14:00"),
        }),
        reply("Planned naps and feeds through tomorrow morning."),
      ),
    );

    const pushed = await push(token, [morningFeed, nap1, midMorningFeed]);
    expect(pushed.status).toBe(200);
    // Single model step — guards must NOT falsely reject feed-1 between canWakeFrom and shouldWakeBy!
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(pushed.body.update.plan.status).toBe("fresh");

    const pulled = await request("GET", "/api/plan", { token });
    expect(pulled.status).toBe(200);
    const feedRows = pulled.body.plan.rows.filter((r: { kind: string }) => r.kind === "feed");
    expect(feedRows.map((r: { id: string }) => r.id)).toEqual(["feed-1", "feed-2", "feed-n1"]);
    expect(feedRows[0]).toMatchObject({
      id: "feed-1",
      kind: "feed",
      likely: utc("13:30"),
      method: "bottle",
      volumeMl: { min: 120, max: 140 },
    });

    // At 13:40 with no feed logged and baby awake, a diaper turn leaves the plan untouched ->
    // syncOverdueFeeds promotes feed-1 to dueNow: true and GET /api/plan serves it.
    ctx.setNow(utc("13:40"));
    ctx.openrouter.script(calls(reply("Diaper noted.")));
    const afterDiaper = await push(token, [event("diaper", at("13:39"), { kind: "wet" })]);
    expect(afterDiaper.status).toBe(200);

    const pulledOverdue = await request("GET", "/api/plan", { token });
    expect(pulledOverdue.status).toBe(200);
    const overdueFeed = pulledOverdue.body.plan.rows.find((r: { id: string }) => r.id === "feed-1");
    expect(overdueFeed).toMatchObject({
      id: "feed-1",
      kind: "feed",
      dueNow: true,
      likely: utc("13:40"),
    });
  });

  it("warns and records dropped feed rows on llm_call.validation, and retries once when recent feeds exist but update_plan omits feeds", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const session = await ctx.signInReady({ name: "Milo" });
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    const morningFeed = event("feed_bottle", at("08:30"), { milk: "formula", takenMl: 120 });
    const nap1 = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));

    // 1. Model initially omits feed rows despite recent milk feed -> retryForBounds nudges it once,
    //    and on retry the model adds feed-1 (plus a bad feed-bad inside nap-2) -> feed-1 survives!
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Bedtime."),
        ]),
        reply("Planned sleeps."),
      ),
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          feedRow("feed-1", at("11:15"), at("11:30"), at("11:45"), "About 3 h since 8:30 bottle.", {
            method: "bottle",
            volumeMl: { min: 110, max: 130 },
          }),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Bedtime."),
        ]),
        reply("Added predicted feed."),
      ),
    );

    const first = await push(token, [morningFeed, nap1]);
    expect(first.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(2);
    const retryMsg = ctx.openrouter.chats[1]!.body.messages.find(
      (m) => m.role === "user" && String(m.content).includes("Server check:"),
    );
    expect(String(retryMsg?.content)).toMatch(/predicted milk feeds/i);
    const pulled = await request("GET", "/api/plan", { token });
    expect(pulled.body.plan.rows.find((r: { id: string }) => r.id === "feed-1")).toBeDefined();

    // 2. Next turn: model places feed-bad strictly inside nap-2 twice -> dropped with console.warn
    //    (row id + reason, no baby name) and recorded on llm_call.validation.
    ctx.setNow(utc("11:05"));
    const badRows = [
      row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
      feedRow("feed-bad", at("12:35"), at("12:40"), at("12:45"), "Mid-nap feed.", {
        method: "bottle",
      }),
      row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
      row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Bedtime."),
    ];
    ctx.openrouter.script(
      calls(plan(badRows), reply("First attempt.")),
      calls(plan(badRows), reply("Second attempt.")),
    );

    const second = await push(token, [event("cue", at("11:04"), { kind: "yawning" })]);
    expect(second.status).toBe(200);
    expect(second.body.update.plan.status).toBe("fresh");
    expect(
      second.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-bad"),
    ).toBeUndefined();

    expect(warn).toHaveBeenCalled();
    const warnText = JSON.stringify(warn.mock.calls);
    expect(warnText).toContain("feed-bad");
    expect(warnText).toContain("falls inside planned nap");
    expect(warnText).not.toContain("Milo");

    const callsLogged = await ctx.db.select().from(llmCall);
    const lastValidation = callsLogged.at(-1)?.validation ?? "";
    expect(lastValidation).toContain("dropped_feeds");
    expect(lastValidation).toContain("feed-bad");
  });

  it("keeps a scripted dream_feed inside the night sleep when baby.dreamFeed is 'open' and serves it without dueNow", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    await request("PATCH", "/api/baby", { token, body: { dreamFeed: "open" } });
    ctx.setNow(utc("19:35"));

    const lastNight = event("sleep", at("19:30", -1), { location: "crib" }, at("06:30"));
    const lastDreamFeed = event(
      "feed_bottle",
      at("22:30", -1),
      { milk: "formula", offeredMl: 130, takenMl: 120 },
      at("22:45", -1),
    );
    const todayNap = event("sleep", at("13:00"), { location: "crib" }, at("14:00"));
    const tonightSleep = event("sleep", at("19:30"), { location: "crib" }, null);

    ctx.openrouter.script(
      calls(
        tool("set_profile_fact", { key: "dream_feed", value: "22:30" }),
        plan([
          row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Down for the night.", {
            sleepEventId: tonightSleep.id,
          }),
          row(
            "dream-feed",
            "dream_feed",
            at("22:15"),
            at("22:30"),
            at("22:45"),
            "Usual 10:30 dream feed during night sleep.",
            { method: "bottle", volumeMl: { min: 110, max: 130 } },
          ),
          feedRow(
            "feed-n1",
            at("02:15", 1),
            at("02:30", 1),
            at("03:00", 1),
            "Usual overnight feed.",
            { volumeMl: { min: 100, max: 120 } },
          ),
        ]),
        gradient("bedtime", {
          sleepEventId: tonightSleep.id,
          canWakeFrom: at("06:00", 1),
          shouldWakeBy: at("07:00", 1),
          ladder: LADDER,
        }),
        reply("Down for the night. Dream feed planned around 10:30."),
      ),
    );

    const res = await push(token, [lastNight, lastDreamFeed, todayNap, tonightSleep]);
    expect(res.status).toBe(200);
    expect(res.body.update.plan.status).toBe("fresh");
    expect(res.body.update.plan.note).toBeUndefined();

    // Context sent to the model carries dreamFeed = "open" + open dreamFeedNote.
    expect(ctx.openrouter.chats[0]!.context.baby.dreamFeed).toBe("open");
    expect(ctx.openrouter.chats[0]!.context.baby.dreamFeedNote).toMatch(/open to.*dream feed/i);

    const fetched = await request("GET", "/api/plan", { token });
    expect(fetched.status).toBe(200);
    expect(fetched.body.plan.rows.map((r: { id: string }) => r.id)).toEqual([
      "bedtime",
      "dream-feed",
      "feed-n1",
    ]);
    const servedDreamFeed = fetched.body.plan.rows.find(
      (r: { id: string }) => r.id === "dream-feed",
    );
    expect(servedDreamFeed).toMatchObject({
      id: "dream-feed",
      kind: "dream_feed",
      earliest: utc("22:15"),
      likely: utc("22:30"),
      latest: utc("22:45"),
      method: "bottle",
      volumeMl: { min: 110, max: 130 },
      why: "Usual 10:30 dream feed during night sleep.",
    });
    expect(servedDreamFeed.dueNow).toBeUndefined();

    // Past 22:30 while asleep during night sleep, dream_feed stays without dueNow.
    ctx.setNow(utc("22:40"));
    ctx.openrouter.script(calls(reply("Stir noted.")));
    const stir = await push(token, [
      event("stir", at("22:39"), { level: "stirring", sleepId: tonightSleep.id }),
    ]);
    expect(stir.status).toBe(200);
    const afterStir = await request("GET", "/api/plan", { token });
    expect(
      afterStir.body.plan.rows.find((r: { id: string }) => r.id === "dream-feed")?.dueNow,
    ).toBeUndefined();
  });

  it("suppresses dream_feed rows when baby.dreamFeed is null (unset) or 'off' while keeping regular night feeds, and passes open/off context to the model", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const session = await ctx.signInReady();
    const token = session.token as string;

    // 0. Unset (null) behaves identically to "off": even with a late-evening bottle in history,
    //    context forbids dream_feed AND the guard drops dream_feed while keeping regular night feeds.
    ctx.setNow(utc("19:35"));
    const lastNight = event("sleep", at("19:30", -1), { location: "crib" }, at("06:30"));
    const lastEveningBottle = event(
      "feed_bottle",
      at("22:30", -1),
      { milk: "formula", offeredMl: 130, takenMl: 120 },
      at("22:45", -1),
    );
    const todayNap = event("sleep", at("13:00"), { location: "crib" }, at("14:00"));
    const tonightSleep = event("sleep", at("19:30"), { location: "crib" }, null);
    const rowsWithDreamFeed = [
      row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Down for the night.", {
        sleepEventId: tonightSleep.id,
      }),
      row("dream-feed", "dream_feed", at("22:15"), at("22:30"), at("22:45"), "Helps stretch the first night stretch.", {
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
      }),
      feedRow("feed-n1", at("02:15", 1), at("02:30", 1), at("03:00", 1), "Typical night feed.", {
        volumeMl: { min: 100, max: 120 },
      }),
    ];
    ctx.openrouter.script(
      calls(plan(rowsWithDreamFeed), reply("First try with dream feed while unset.")),
      calls(plan(rowsWithDreamFeed), reply("Second try still with dream feed while unset.")),
    );
    const unsetRes = await push(token, [lastNight, lastEveningBottle, todayNap, tonightSleep]);
    expect(unsetRes.status).toBe(200);
    expect(ctx.openrouter.chats[0]!.context.baby.dreamFeed).toBeNull();
    expect(ctx.openrouter.chats[0]!.context.baby.dreamFeedNote).toMatch(/do not include a dream_feed/i);
    expect(unsetRes.body.update.plan.status).toBe("fresh");
    expect(unsetRes.body.update.plan.note).toBeUndefined();
    expect(unsetRes.body.update.plan.rows.map((r: { id: string }) => r.id)).toEqual([
      "bedtime",
      "feed-n1",
    ]);

    // 1. Set dreamFeed = "open" -> context tells model the parent is open to a dream feed and
    //    dream_feed is allowed through the guard.
    await request("PATCH", "/api/baby", { token, body: { dreamFeed: "open" } });
    ctx.setNow(utc("19:38"));
    ctx.openrouter.script(calls(plan(rowsWithDreamFeed), reply("Planned with dream feed.")));
    const opened = await request("POST", "/api/plan", { token, body: { reason: "manual" } });
    expect(opened.status).toBe(200);
    expect(ctx.openrouter.chats[2]!.context.baby.dreamFeed).toBe("open");
    expect(ctx.openrouter.chats[2]!.context.baby.dreamFeedNote).toMatch(/open to.*dream feed/i);
    expect(
      opened.body.plan.rows.find((r: { id: string }) => r.id === "dream-feed"),
    ).toBeDefined();

    // 2. Set dreamFeed = "off" -> context forbids dream_feed AND guard drops dream_feed even if
    //    the model ignores the instruction twice, while keeping feed-n1 and saving as "fresh".
    await request("PATCH", "/api/baby", { token, body: { dreamFeed: "off" } });
    ctx.setNow(utc("19:40"));
    ctx.openrouter.script(
      calls(plan(rowsWithDreamFeed), reply("First try with dream feed.")),
      calls(plan(rowsWithDreamFeed), reply("Second try still with dream feed.")),
    );
    const offRes = await request("POST", "/api/plan", { token, body: { reason: "manual" } });
    expect(offRes.status).toBe(200);
    expect(ctx.openrouter.chats[3]!.context.baby.dreamFeed).toBe("off");
    expect(ctx.openrouter.chats[3]!.context.baby.dreamFeedNote).toMatch(/do not include a dream_feed/i);
    expect(offRes.body.plan.status).toBe("fresh");
    expect(offRes.body.plan.note).toBeUndefined();
    expect(offRes.body.plan.rows.map((r: { id: string }) => r.id)).toEqual(["bedtime", "feed-n1"]);
    expect(warn).toHaveBeenCalled();
  });

  it("maps onboarding dream-feed answers deterministically to baby.dreamFeed for both first and added babies", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    const onboardingQuestions = [
      { text: "When does Milo usually wake up?", options: ["Before 6:30", "6:30 to 7:30", "After 7:30"] },
      { text: "When is bedtime?", options: ["Before 7", "7 to 8", "After 8"] },
      {
        text: "Are you open to a dream feed (a feed while the baby stays asleep, usually before your own bedtime)?",
        options: ["Open to it", "No dream feed"],
      },
    ];

    // First baby: picks "Open to it" -> baby.dreamFeed becomes "open".
    ctx.openrouter.script(calls(tool("ask_question", { questions: onboardingQuestions })));
    const q1 = await request("POST", "/api/onboarding/questions", { token, body: {} });
    expect(q1.status).toBe(200);
    const dreamItem1 = q1.body.question.items.find((i: { id: string }) => i.id === "dream_feed_preference");
    expect(dreamItem1).toBeDefined();

    ctx.openrouter.script(
      calls(
        tool("set_profile_fact", { key: "usual_wake_time", value: "6:30 to 7:30" }),
        reply("Welcome!"),
      ),
    );
    const a1 = await request("POST", `/api/questions/${q1.body.question.id}/answers`, {
      token,
      body: {
        answers: [
          { itemId: q1.body.question.items[0].id, option: "6:30 to 7:30", skipped: false },
          { itemId: q1.body.question.items[1].id, option: "7 to 8", skipped: false },
          { itemId: "dream_feed_preference", option: "Open to it", skipped: false },
        ],
      },
    });
    expect(a1.status).toBe(200);
    // Model turn after answering already sees baby.dreamFeed = "open" in context.
    expect(ctx.openrouter.chats[1]!.context.baby.dreamFeed).toBe("open");
    const baby1After = await request("GET", "/api/baby", {
      token,
      headers: { "x-lull-baby": session.baby.id },
    });
    expect(baby1After.body.baby.dreamFeed).toBe("open");

    // Second baby (Add baby flow): picks "No dream feed" -> baby.dreamFeed becomes "off".
    const created2 = await request("POST", "/api/babies", {
      token,
      body: { name: "Mia", pronoun: "she", birthDate: "2026-10-01", feedingTypes: ["breast"] },
    });
    expect(created2.status).toBe(201);
    const miaId = created2.body.baby.id;

    ctx.openrouter.script(calls(tool("ask_question", { questions: onboardingQuestions })));
    const q2 = await request("POST", "/api/onboarding/questions", {
      token,
      headers: { "x-lull-baby": miaId },
      body: {},
    });
    expect(q2.status).toBe(200);
    ctx.openrouter.script(calls(reply("Welcome, Mia!")));
    const a2 = await request("POST", `/api/questions/${q2.body.question.id}/answers`, {
      token,
      headers: { "x-lull-baby": miaId },
      body: {
        answers: [
          { itemId: q2.body.question.items[0].id, option: "Before 6:30", skipped: false },
          { itemId: q2.body.question.items[1].id, option: "Before 7", skipped: false },
          { itemId: "dream_feed_preference", option: "No dream feed", skipped: false },
        ],
      },
    });
    expect(a2.status).toBe(200);
    const baby2After = await request("GET", "/api/baby", {
      token,
      headers: { "x-lull-baby": miaId },
    });
    expect(baby2After.body.baby.dreamFeed).toBe("off");

    // Third baby: skips the dream-feed question -> baby.dreamFeed stays null (which behaves like off).
    const created3 = await request("POST", "/api/babies", {
      token,
      body: { name: "Sam", pronoun: "they", birthDate: "2026-10-15", feedingTypes: ["formula"] },
    });
    const samId = created3.body.baby.id;
    ctx.openrouter.script(calls(tool("ask_question", { questions: onboardingQuestions })));
    const q3 = await request("POST", "/api/onboarding/questions", {
      token,
      headers: { "x-lull-baby": samId },
      body: {},
    });
    ctx.openrouter.script(calls(reply("Welcome, Sam!")));
    await request("POST", `/api/questions/${q3.body.question.id}/answers`, {
      token,
      headers: { "x-lull-baby": samId },
      body: {
        answers: [
          { itemId: q3.body.question.items[0].id, option: "After 7:30", skipped: false },
          { itemId: q3.body.question.items[1].id, option: "After 8", skipped: false },
          { itemId: "dream_feed_preference", skipped: true },
        ],
      },
    });
    const baby3After = await request("GET", "/api/baby", {
      token,
      headers: { "x-lull-baby": samId },
    });
    expect(baby3After.body.baby.dreamFeed).toBeNull();

    // If baby.dreamFeed was already set before answering (e.g. via Settings), answering does
    // not overwrite the existing setting.
    const created4 = await request("POST", "/api/babies", {
      token,
      body: { name: "Leo", pronoun: "he", birthDate: "2026-10-20", feedingTypes: ["formula"] },
    });
    const leoId = created4.body.baby.id;
    ctx.openrouter.script(calls(tool("ask_question", { questions: onboardingQuestions })));
    const q4 = await request("POST", "/api/onboarding/questions", {
      token,
      headers: { "x-lull-baby": leoId },
      body: {},
    });
    await request("PATCH", `/api/babies/${leoId}`, {
      token,
      body: { dreamFeed: "off" },
    });
    ctx.openrouter.script(calls(reply("Welcome, Leo!")));
    const a4 = await request("POST", `/api/questions/${q4.body.question.id}/answers`, {
      token,
      headers: { "x-lull-baby": leoId },
      body: {
        answers: [
          { itemId: q4.body.question.items[0].id, option: "6:30 to 7:30", skipped: false },
          { itemId: q4.body.question.items[1].id, option: "7 to 8", skipped: false },
          { itemId: "dream_feed_preference", option: "Open to it", skipped: false },
        ],
      },
    });
    expect(a4.status).toBe(200);
    const baby4After = await request("GET", "/api/baby", {
      token,
      headers: { "x-lull-baby": leoId },
    });
    expect(baby4After.body.baby.dreamFeed).toBe("off");
  });

  it("backfills baby.dream_feed = 'open' via migration 0015 for null babies with a dream_feed fact or current dream_feed plan row, leaving unrelated and off babies untouched", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    const factBabyId = session.baby.id;

    // Baby A (dreamFeed = null): has a dream_feed profile fact -> backfilled to "open".
    await ctx.db.insert(profileFact).values({
      babyId: factBabyId,
      key: "dream_feed",
      value: "22:30 bottle",
      source: "onboarding",
    });

    // Baby B (dreamFeed = null): no dream_feed fact, current saved plan has a dream_feed row -> "open".
    const createdB = await request("POST", "/api/babies", {
      token,
      body: { name: "PlanBaby", birthDate: "2026-09-10" },
    });
    const planBabyId = createdB.body.baby.id as string;
    await ctx.db.insert(planTable).values({
      babyId: planBabyId,
      rows: [
        row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Bedtime."),
        row("dream-feed", "dream_feed", at("22:15"), at("22:30"), at("22:45"), "Dream feed."),
      ],
      trigger: "event",
      status: "fresh",
    });

    // Baby C (dreamFeed = null): older plan had dream_feed, but CURRENT (latest seq) plan does not -> stays null.
    const createdC = await request("POST", "/api/babies", {
      token,
      body: { name: "OldPlanBaby", birthDate: "2026-09-12" },
    });
    const oldPlanBabyId = createdC.body.baby.id as string;
    await ctx.db.insert(planTable).values({
      babyId: oldPlanBabyId,
      rows: [row("dream-feed", "dream_feed", at("22:15"), at("22:30"), at("22:45"), "Old dream feed.")],
      trigger: "event",
      status: "fresh",
    });
    await ctx.db.insert(planTable).values({
      babyId: oldPlanBabyId,
      rows: [
        row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Bedtime."),
        feedRow("feed-n1", at("02:15", 1), at("02:30", 1), at("03:00", 1), "Night feed."),
      ],
      trigger: "event",
      status: "fresh",
    });

    // Baby D (dreamFeed = null): unrelated baby (other fact + plan without dream_feed) -> stays null.
    const createdD = await request("POST", "/api/babies", {
      token,
      body: { name: "UnrelatedBaby", birthDate: "2026-09-15" },
    });
    const unrelatedBabyId = createdD.body.baby.id as string;
    await ctx.db.insert(profileFact).values({
      babyId: unrelatedBabyId,
      key: "target_bedtime",
      value: "19:30",
      source: "onboarding",
    });
    await ctx.db.insert(planTable).values({
      babyId: unrelatedBabyId,
      rows: [row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Bedtime.")],
      trigger: "event",
      status: "fresh",
    });

    // Baby E (dreamFeed = "off"): explicitly off with a dream_feed fact -> stays "off".
    const createdE = await request("POST", "/api/babies", {
      token,
      body: { name: "ExplicitOffBaby", birthDate: "2026-09-18", dreamFeed: "off" },
    });
    const offBabyId = createdE.body.baby.id as string;
    await ctx.db.insert(profileFact).values({
      babyId: offBabyId,
      key: "dream_feed",
      value: "used to do 22:30",
      source: "onboarding",
    });

    const migrationSql = readFileSync(
      resolve(process.cwd(), "drizzle/0015_backfill_baby_dream_feed.sql"),
      "utf8",
    );
    for (const stmt of migrationSql.split("--> statement-breakpoint")) {
      const trimmed = stmt.trim();
      if (trimmed) await ctx.db.execute(sql.raw(trimmed));
    }

    const rows = await ctx.db
      .select({ id: baby.id, dreamFeed: baby.dreamFeed })
      .from(baby)
      .where(eq(baby.familyId, session.family.id));
    const byId = new Map(rows.map((r) => [r.id, r.dreamFeed]));
    expect(byId.get(factBabyId)).toBe("open");
    expect(byId.get(planBabyId)).toBe("open");
    expect(byId.get(oldPlanBabyId)).toBeNull();
    expect(byId.get(unrelatedBabyId)).toBeNull();
    expect(byId.get(offBabyId)).toBe("off");
  });

  it("gives a null-dreamFeed baby with a dream_feed profile fact no dream_feed row and no extra bounds retry", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    await ctx.db.insert(profileFact).values({
      babyId: session.baby.id,
      key: "dream_feed",
      value: "22:30 bottle",
      source: "onboarding",
    });

    ctx.setNow(utc("19:35"));
    const todayNap = event("sleep", at("13:00"), { location: "crib" }, at("14:00"));
    const tonightSleep = event("sleep", at("19:30"), { location: "crib" }, null);

    // Scripted model honors the updated prompt/context (omits dream_feed despite the profile fact)
    // and completes in a single call with zero bounds retries.
    ctx.openrouter.script(
      calls(
        plan([
          row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Down for the night.", {
            sleepEventId: tonightSleep.id,
          }),
          feedRow("feed-n1", at("02:15", 1), at("02:30", 1), at("03:00", 1), "Typical night feed.", {
            volumeMl: { min: 100, max: 120 },
          }),
        ]),
        reply("Down for the night. Next feed around 2:30."),
      ),
    );

    const res = await push(token, [todayNap, tonightSleep]);
    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(1);
    const firstCall = ctx.openrouter.chats[0]!;
    expect(firstCall.context.baby.dreamFeed).toBeNull();
    expect(firstCall.context.baby.dreamFeedNote).toMatch(/do not include a dream_feed/i);
    expect(firstCall.context.profile.facts.dream_feed).toBe("22:30 bottle");
    expect(firstCall.body.messages[0]!.content).toMatch(
      /dream_feed profile fact or night history never overrides baby\.dreamFeed/i,
    );
    expect(res.body.update.plan.status).toBe("fresh");
    expect(res.body.update.plan.rows.map((r: { id: string }) => r.id)).toEqual([
      "bedtime",
      "feed-n1",
    ]);
  });
});
