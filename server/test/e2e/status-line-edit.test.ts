/**
 * LUL-82: the Home status line never goes stale when a chat edit changes the plan.
 *
 * edit_plan_rows takes an optional statusLine (the same rules as update_plan's). When the rows
 * change in a turn and no new statusLine is sent, the line comes from the reply; when none can
 * be made from it, the stored line is cleared, so the old one is never shown again.
 */
import { randomUUID } from "node:crypto";

import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { event as eventTable, plannerState } from "@/lib/db/schema";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, gradient, plan, push, reply, row, utc } from "../planner-helpers";

const feedRow = (id: string, earliest: string, likely: string, latest: string, why: string) =>
  row(id, "feed", earliest, likely, latest, why, { method: "bottle" });

/** 9:00: Milo is napping since 8:57; the plan is good. */
function scenario() {
  const night = event("sleep", at("19:30", -1), { location: "crib" }, at("07:00"));
  const bottle = event("feed_bottle", at("07:15"), { milk: "formula", takenMl: 120 });
  const nap = event("sleep", at("08:57"), { location: "crib" });
  const rows = [
    row("nap-1", "nap", at("08:45"), at("08:57"), at("09:15"), "Morning nap.", {
      sleepEventId: nap.id,
    }),
    feedRow("feed-2", at("09:40"), at("09:45"), at("10:00"), "Feed when he wakes."),
    feedRow("feed-3", at("11:15"), at("11:30"), at("11:45"), "Before the midday nap."),
    row("nap-2", "nap", at("11:50"), at("12:15"), at("12:30"), "Midday nap."),
    feedRow("feed-4", at("14:15"), at("14:30"), at("14:45"), "After the midday nap."),
    row("nap-3", "nap", at("15:15"), at("15:30"), at("15:45"), "Afternoon nap."),
    row("bedtime", "bedtime", at("18:45"), at("19:00"), at("19:15"), "Bedtime."),
    feedRow("feed-n1", at("23:15"), at("23:30"), at("23:59"), "Night feed."),
  ];
  const zones = gradient("nap-1", {
    sleepEventId: nap.id,
    canWakeFrom: at("09:40"),
    mustWakeBy: at("10:30"),
  });
  return { events: [night, bottle, nap], rows, zones };
}

const OLD_LINE = "Milo is napping. Feed at 9:45.";
/** Pushes the feed of 11:30 to 12:00 (before the midday nap moves). */
const pushFeed3 = {
  rowId: "feed-3",
  earliest: at("11:45"),
  likely: at("12:00"),
  latest: at("12:10"),
};

describe("LUL-82: the status line follows a chat edit of the plan", () => {
  const ctx = setupApi();

  async function planned() {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(calls(plan(s.rows), s.zones, reply(OLD_LINE)));
    const first = await push(session.token, s.events);
    expect(first.body.update.statusLine).toBe(OLD_LINE);
    ctx.setNow(utc("09:05"));
    return Object.assign(session, { s });
  }

  const chat = (token: string, text: string) =>
    request("POST", "/api/chat", { token, body: { text } });

  async function storedLine(babyId: string) {
    const [state] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, babyId));
    return state?.statusLine ?? null;
  }

  it("1. a chat edit with a statusLine stores and returns the new line", async () => {
    const session = await planned();
    ctx.openrouter.script(
      calls(
        tool("edit_plan_rows", {
          edits: [pushFeed3],
          statusLine: "Milo is napping. Next bottle around 12:00.",
        }),
      ),
      say("Done, the bottle is now around 12:00.\nSuggest: When is the next nap?"),
    );

    const res = await chat(session.token, "Push out the next feed a bit.");

    expect(res.status).toBe(200);
    const feed3 = res.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-3");
    expect(feed3.likely).toBe(utc("12:00"));
    expect(res.body.update.statusLine).toBe("Milo is napping. Next bottle around 12:00.");
    expect(await storedLine(session.baby.id)).toBe("Milo is napping. Next bottle around 12:00.");
  });

  it("2a. a chat edit without a statusLine takes the line from the reply, without Suggest:", async () => {
    const session = await planned();
    ctx.openrouter.script(
      calls(tool("edit_plan_rows", { edits: [pushFeed3] })),
      say("Done, the next bottle is now around 12:00.\nSuggest: When is the next nap?"),
    );

    const res = await chat(session.token, "Push out the next feed a bit.");

    expect(res.body.update.statusLine).toBe("Done, the next bottle is now around 12:00.");
    expect(await storedLine(session.baby.id)).toBe("Done, the next bottle is now around 12:00.");
  });

  it("2b. a long reply gives its first sentence as the line", async () => {
    const session = await planned();
    ctx.openrouter.script(
      calls(tool("edit_plan_rows", { edits: [pushFeed3] })),
      say(
        "The next bottle is now around 12:00. " +
          "That keeps him fed before the midday nap and still leaves a calm gap after it, so " +
          "the afternoon and bedtime can stay where they were planned this morning.",
      ),
    );

    const res = await chat(session.token, "Push out the next feed a bit.");

    expect(res.body.update.statusLine).toBe("The next bottle is now around 12:00.");
  });

  it("2c. a chat edit with no line to take from the reply clears the old line", async () => {
    const session = await planned();
    ctx.openrouter.script(
      calls(tool("edit_plan_rows", { edits: [pushFeed3] })),
      say(
        "I moved the next bottle to around 12:00 so that he is fed before the midday nap and " +
          "there is still a calm gap after it and the afternoon and bedtime can stay just " +
          "where they were planned this morning",
      ),
    );

    const res = await chat(session.token, "Push out the next feed a bit.");

    expect(res.status).toBe(200);
    expect(res.body.update.statusLine ?? null).toBeNull();
    expect(await storedLine(session.baby.id)).toBeNull();
    // An explicit null, so an app can tell "cleared" from "not sent" (LUL-82).
    expect(res.body.update).toHaveProperty("statusLine", null);
    const read = await request("GET", "/api/plan", { token: session.token });
    expect(read.body).toHaveProperty("statusLine", null);
  });

  it("3. a chat turn that does not change the plan keeps the line", async () => {
    const session = await planned();
    ctx.openrouter.script(say("He is doing well.\nSuggest: When is the next nap?"));

    const res = await chat(session.token, "How is he doing?");

    expect(res.body.update.statusLine).toBe(OLD_LINE);
    expect(await storedLine(session.baby.id)).toBe(OLD_LINE);
    const read = await request("GET", "/api/plan", { token: session.token });
    expect(read.body.statusLine).toBe(OLD_LINE);
  });

  it("9. a silent re-plan that sends the same plan keeps the line", async () => {
    const session = await planned();
    const s = session.s;
    ctx.openrouter.script(calls(plan(s.rows), s.zones));

    const res = await request("POST", "/api/plan", { token: session.token, body: { reason: "manual" } });

    expect(res.status).toBe(200);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(res.body.statusLine).toBe(OLD_LINE);
    expect(await storedLine(session.baby.id)).toBe(OLD_LINE);
  });

  it("10. a silent re-plan that changes the plan clears the line", async () => {
    const session = await planned();
    const s = session.s;
    const moved = s.rows.map((r: any) =>
      r.id === "feed-3" ? { ...r, earliest: at("11:45"), likely: at("12:00"), latest: at("12:10") } : r,
    );
    ctx.openrouter.script(calls(plan(moved), s.zones));

    const res = await request("POST", "/api/plan", { token: session.token, body: { reason: "manual" } });

    expect(res.status).toBe(200);
    expect(res.body.plan.rows.find((r: { id: string }) => r.id === "feed-3").likely).toBe(utc("12:00"));
    expect(res.body).toHaveProperty("statusLine", null);
    expect(await storedLine(session.baby.id)).toBeNull();
  });

  it("10b. a re-plan that changes the plan with a reply takes the reply as the line", async () => {
    const session = await planned();
    const s = session.s;
    const moved = s.rows.map((r: any) =>
      r.id === "feed-3" ? { ...r, earliest: at("11:45"), likely: at("12:00"), latest: at("12:10") } : r,
    );
    ctx.openrouter.script(calls(plan(moved), s.zones, reply("Next bottle around 12:00.")));

    const res = await request("POST", "/api/plan", { token: session.token, body: { reason: "manual" } });

    expect(res.body.statusLine).toBe("Next bottle around 12:00.");
  });

  it("11. a reply with a row id never becomes the line", async () => {
    const session = await planned();
    ctx.openrouter.script(
      calls(tool("edit_plan_rows", { edits: [pushFeed3] })),
      say("Moved feed-3 to around 12:00."),
    );

    const res = await chat(session.token, "Push out the next feed a bit.");

    expect(res.body.update).toHaveProperty("statusLine", null);
  });

  it("12. a chat edit of a bottle's volume alone is a plan change (review of b4ccb60)", async () => {
    const session = await planned();
    await ctx.db.insert(eventTable).values(
      [3, 4].map((daysAgo) => {
        const ts = new Date(utc("10:00", -daysAgo));
        return {
          id: randomUUID(),
          babyId: session.baby.id,
          type: "feed_bottle" as const,
          startAt: ts,
          payload: { milk: "formula", takenMl: 120 },
          updatedAt: ts,
          rev: 0,
        };
      }),
    );
    ctx.openrouter.script(
      calls(tool("edit_plan_rows", { edits: [{ rowId: "feed-3", volumeMl: { min: 150, max: 150 } }] })),
      say("The next bottle is now 150 ml.\nSuggest: When is the next nap?"),
    );

    const res = await chat(session.token, "Make the next bottle 150 ml.");

    expect(res.body.update.statusLine).toBe("The next bottle is now 150 ml.");
  });

  it("13. a model-sent statusLine in markdown is shown as plain text (review of 6395915)", async () => {
    const session = await planned();
    ctx.openrouter.script(
      calls(tool("edit_plan_rows", { edits: [pushFeed3], statusLine: "**Next bottle:** 12:00." })),
      say("Done."),
    );

    const res = await chat(session.token, "Push out the next feed a bit.");

    expect(res.body.update.statusLine).toBe("Next bottle: 12:00.");
  });

  it("13b. the same for update_plan", async () => {
    const session = await planned();
    ctx.openrouter.script(calls(plan(session.s.rows, "## Milo is napping. Feed at `9:45`."), session.s.zones));

    const res = await request("POST", "/api/plan", { token: session.token, body: { reason: "manual" } });

    expect(res.body.statusLine).toBe("Milo is napping. Feed at 9:45.");
  });

  it("14. markdown around an id in a model-sent statusLine is refused (review of c5b1179)", async () => {
    const session = await planned();
    ctx.openrouter.script(
      calls(tool("edit_plan_rows", { edits: [pushFeed3], statusLine: "Moved **feed**-3 to 12:30." })),
      calls(tool("edit_plan_rows", { edits: [pushFeed3], statusLine: "**Next bottle:** around 12:00." })),
      say("Done."),
    );

    const res = await chat(session.token, "Push out the next feed a bit.");

    expect(res.body.update.statusLine).toBe("Next bottle: around 12:00.");
    const messages = ctx.openrouter.chats.at(-1)!.body.messages as { role: string; content: unknown }[];
    const answer = messages.filter((m) => m.role === "tool").map((m) => JSON.stringify(m.content)).join(" ");
    expect(answer).toContain("internal identifier");
  });

  it("15. a derived line that shows an id once the markdown is gone is cleared", async () => {
    const session = await planned();
    ctx.openrouter.script(
      calls(tool("edit_plan_rows", { edits: [pushFeed3] })),
      say("Sure!\nKept `let`_sleep for nap two today."),
    );

    const res = await chat(session.token, "Push out the next feed a bit.");

    expect(res.body.update).toHaveProperty("statusLine", null);
  });

  it("8. an update with no planner state yet has no statusLine at all", async () => {
    const session = await ctx.signInReady({ toolManifest: [] });
    ctx.setNow(utc("09:00"));

    const res = await push(session.token, scenario().events);

    expect(res.status).toBe(200);
    expect(res.body.update).not.toHaveProperty("statusLine");
  });

  it("4. a chat edit the bounds check sends back drops the line written with it", async () => {
    const session = await planned();
    ctx.openrouter.script(
      calls(
        tool("edit_plan_rows", {
          // Into the nap that started at 8:57: the check sends it back.
          edits: [{ rowId: "feed-3", earliest: at("09:10"), likely: at("09:15"), latest: at("09:20") }],
          statusLine: "Next bottle at 9:15.",
        }),
      ),
      calls(tool("edit_plan_rows", { edits: [pushFeed3] })),
      say(
        "I moved the next bottle to around 12:00 so that he is fed before the midday nap and " +
          "there is still a calm gap after it and the afternoon and bedtime can stay just " +
          "where they were planned this morning",
      ),
    );

    const res = await chat(session.token, "Give the next bottle earlier.");

    expect(res.body.update.statusLine ?? null).toBeNull();
    expect(await storedLine(session.baby.id)).toBeNull();
  });

  it("5. unsafe advice in the reply never becomes the line", async () => {
    const session = await planned();
    ctx.openrouter.script(
      calls(tool("edit_plan_rows", { edits: [pushFeed3] })),
      say("Try putting Milo on his tummy to sleep."),
    );

    const res = await chat(session.token, "Push out the next feed a bit.");

    const line: string | null = res.body.update.statusLine ?? null;
    expect(line ?? "").not.toContain("tummy");
    expect(line).not.toBe(OLD_LINE);
    expect(await storedLine(session.baby.id)).toBeNull();
  });

  it("6. edit_plan_rows refuses a statusLine that is too long", async () => {
    const session = await planned();
    ctx.openrouter.script(
      calls(tool("edit_plan_rows", { edits: [pushFeed3], statusLine: "x".repeat(161) })),
      calls(tool("edit_plan_rows", { edits: [pushFeed3], statusLine: "Next bottle around 12:00." })),
      say("Done."),
    );

    const res = await chat(session.token, "Push out the next feed a bit.");

    expect(ctx.openrouter.chats.length).toBeGreaterThanOrEqual(3);
    expect(res.body.update.statusLine).toBe("Next bottle around 12:00.");
  });

  it("7. an internal id in the statusLine is not shown to the parent", async () => {
    const session = await planned();
    ctx.openrouter.script(
      calls(tool("edit_plan_rows", { edits: [pushFeed3], statusLine: "Moved feed-3 to 12:00." })),
      calls(tool("edit_plan_rows", { edits: [pushFeed3], statusLine: "Next bottle around 12:00." })),
      say("Done."),
    );

    const res = await chat(session.token, "Push out the next feed a bit.");

    expect(res.body.update.statusLine).not.toContain("feed-3");
    expect(res.body.update.statusLine).toBe("Next bottle around 12:00.");
    // The first call was sent back for its row id (review).
    const messages = ctx.openrouter.chats.at(-1)!.body.messages as { role: string; content: unknown }[];
    const answer = messages.filter((m) => m.role === "tool").map((m) => JSON.stringify(m.content)).join(" ");
    expect(answer).toContain("feed-3");
    expect(answer).toContain("internal identifier");
  });
});
