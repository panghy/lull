/**
 * LUL-110: a nap that was not logged no longer flags every later plan.
 *
 * The bounds check measured the wake window before the next sleep from the last logged wake.
 * After one nap nobody logged, that wake is hours old, the model cannot plan a nap in the past,
 * and every plan was flagged (with one more model call for the correction round) until a sleep
 * was logged. Now a wake that is already past the limit is not checked: the plan says
 * `likelyUnloggedSleep` instead.
 */
import { desc, eq } from "drizzle-orm";
import { describe, expect, it, vi } from "vitest";

import { llmCall, plan as planTable } from "@/lib/db/schema";
import { messageText } from "@/lib/llm/cache";
import { FLAGGED_PLAN_NOTE, GUARD_MESSAGE_MARKERS } from "@/lib/planner/guards";

import { request, setupApi } from "../harness";
import { calls } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

/** The scenario day is 8 December 2026. */
const TWO_WEEKS_OLD = "2026-11-24";
const SIX_MONTHS_OLD = "2026-06-08";

const breast = (time: string) => event("feed_breast", at(time), { sides: ["left"] });
const feedRow = (id: string, time: string) =>
  row(id, "feed", at(time), at(time), at(time), "Next feed.", { method: "breast" });
const napRow = (id: string, time: string) => row(id, "nap", at(time), at(time), at(time), "Next nap.");
/** The first feed and the one logged nap, 8:00 to 8:40. */
const morning = () => [breast("07:45"), event("sleep", at("08:00"), { location: "crib" }, at("08:40"))];

describe("LUL-110: a sleep that was likely not logged", () => {
  const ctx = setupApi();

  const retryReasons = async (familyId: string) =>
    (
      await ctx.db
        .select()
        .from(llmCall)
        .where(eq(llmCall.familyId, familyId))
        .orderBy(llmCall.createdAt, llmCall.step)
    ).map((call) => call.retryReason);

  it("a newborn's plans are not flagged after an unlogged nap, and say so until a sleep is logged", async () => {
    const session = await ctx.signInReady({ birthDate: TWO_WEEKS_OLD });
    ctx.setNow(utc("08:45"));
    ctx.openrouter.script(
      calls(plan([napRow("nap-2", "09:30"), feedRow("feed-2", "10:45")]), reply("Next nap 9:30.")),
    );
    const first = await push(session.token, morning());
    expect(first.body.update.plan).toMatchObject({ status: "fresh" });
    expect(first.body.update.plan.likelyUnloggedSleep).toBeUndefined();
    expect(ctx.openrouter.chats).toHaveLength(1);

    // The 9:30 nap happened and nobody logged it. A feed is logged every three hours.
    const steps: [string, string, string][] = [
      ["11:00", "11:30", "13:45"],
      ["14:00", "14:30", "16:45"],
      ["17:00", "17:30", "19:45"],
    ];
    for (const [index, [now, napAt, feedAt]] of steps.entries()) {
      ctx.setNow(utc(now));
      // One step only: a correction round would find the queue empty and fail the turn.
      ctx.openrouter.script(
        calls(plan([napRow("nap-3", napAt), feedRow("feed-3", feedAt)]), reply(`Next nap ${napAt}.`)),
      );
      const res = await push(session.token, [breast(now)]);

      expect(res.status).toBe(200);
      expect(ctx.openrouter.chats).toHaveLength(2 + index);
      expect(ctx.openrouter.pending()).toBe(0);
      expect(res.body.update.plan).toMatchObject({
        status: "fresh",
        // LUL-114: a newborn's plan also has the feeds the server plans after the model's.
        rows: expect.arrayContaining([
          expect.objectContaining({ id: "nap-3", likely: utc(napAt) }),
          expect.objectContaining({ id: "feed-3" }),
        ]),
        likelyUnloggedSleep: { lastWakeAt: utc("08:40") },
      });
      expect(res.body.update.plan.note).toBeUndefined();
    }
    // Four turns, four model calls, none of them a correction.
    expect(await retryReasons(session.family.id)).toEqual([null, null, null, null]);

    // A sleep logged after 8:40 clears it.
    ctx.setNow(utc("18:15"));
    ctx.openrouter.script(
      calls(plan([napRow("nap-4", "19:00"), feedRow("feed-4", "19:45")]), reply("Next nap 7:00.")),
    );
    const logged = await push(session.token, [
      event("sleep", at("17:30"), { location: "crib" }, at("18:10")),
    ]);
    expect(logged.body.update.plan).toMatchObject({ status: "fresh" });
    expect(logged.body.update.plan.likelyUnloggedSleep).toBeUndefined();
    expect(logged.body.update.plan.note).toBeUndefined();
  });

  it("appears on a pull once the wake passes the limit, with no new plan and no model call", async () => {
    const session = await ctx.signInReady({ birthDate: TWO_WEEKS_OLD });
    ctx.setNow(utc("08:45"));
    ctx.openrouter.script(
      calls(plan([napRow("nap-2", "09:30"), feedRow("feed-2", "10:45")]), reply("Next nap 9:30.")),
    );
    const made = await push(session.token, morning());

    // 10:40 is exactly 2 h after the wake: the limit itself is not past it.
    ctx.setNow(utc("10:40"));
    const before = await request("GET", "/api/plan", { token: session.token });
    expect(before.body.plan.id).toBe(made.body.update.plan.id);
    expect(before.body.plan.likelyUnloggedSleep).toBeUndefined();

    ctx.setNow(utc("10:41"));
    const after = await request("GET", "/api/plan", { token: session.token });
    expect(after.body.plan).toMatchObject({
      id: made.body.update.plan.id,
      status: "fresh",
      likelyUnloggedSleep: { lastWakeAt: utc("08:40") },
    });
    expect(ctx.openrouter.chats).toHaveLength(1);
  });

  it("past the limit, a nap the model plans too far from now gets one correction round", async () => {
    const session = await ctx.signInReady({ birthDate: TWO_WEEKS_OLD });
    ctx.setNow(utc("11:00"));
    // 14:00 is 3 h from now; the limit is 2 h. The model can fix this one: the nap is ahead.
    ctx.openrouter.script(
      calls(plan([napRow("nap-2", "14:00"), feedRow("feed-2", "13:45")]), reply("Next nap 2:00.")),
      calls(plan([napRow("nap-2", "11:30"), feedRow("feed-2", "13:45")]), reply("Next nap 11:30.")),
    );

    const res = await push(session.token, [...morning(), breast("11:00")]);

    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(await retryReasons(session.family.id)).toEqual([null, "bounds"]);
    const check = ctx.openrouter.chats[1]!.body.messages
      .filter((m) => m.role === "tool")
      .map((m) => messageText(m.content))
      .find((text) => text.includes("Server check"))!;
    expect(check).toContain(
      "The wake window before nap-2 (likely 14:00) is 3 h, from now (11:00), as no sleep is " +
        "logged since the wake at 8:40.",
    );
    expect(check).toContain("Move nap-2 so its likely time is 13:00 or earlier");
    expect(res.body.update.plan).toMatchObject({
      status: "fresh",
      // LUL-114: a newborn's plan also has the feeds the server plans after the model's.
      rows: expect.arrayContaining([
        expect.objectContaining({ id: "nap-2", likely: utc("11:30") }),
        expect.objectContaining({ id: "feed-2" }),
      ]),
      likelyUnloggedSleep: { lastWakeAt: utc("08:40") },
    });
    expect(res.body.update.plan.note).toBeUndefined();
  });

  it("past the limit, a nap the model keeps too far from now flags the plan", async () => {
    const session = await ctx.signInReady({ birthDate: TWO_WEEKS_OLD });
    ctx.setNow(utc("11:00"));
    const tooFar = plan([napRow("nap-2", "14:00"), feedRow("feed-2", "13:45")]);
    ctx.openrouter.script(calls(tooFar, reply("Next nap 2:00.")), calls(tooFar, reply("It stays.")));

    const res = await push(session.token, [...morning(), breast("11:00")]);

    expect(res.body.update.plan).toMatchObject({
      status: "flagged",
      note: FLAGGED_PLAN_NOTE,
      likelyUnloggedSleep: { lastWakeAt: utc("08:40") },
    });
  });

  it("counts a logged morning (day_start) as the last wake when the night was not logged", async () => {
    const session = await ctx.signInReady({ birthDate: TWO_WEEKS_OLD });
    // Yesterday's last logged sleep ended at 18:00. The night was not logged; "Up for the
    // day" was, at 7:00.
    ctx.setNow(utc("07:30"));
    ctx.openrouter.script(
      calls(plan([napRow("nap-1", "08:00"), feedRow("feed-2", "10:00")]), reply("Next nap 8:00.")),
    );
    const res = await push(session.token, [
      event("sleep", at("17:00", -1), { location: "crib" }, at("18:00", -1)),
      event("day_start", at("07:00"), {}),
      breast("07:30"),
    ]);
    // Half an hour after the morning: inside the limit, so no hint (not "since 6:00 PM").
    expect(res.body.update.plan).toMatchObject({ status: "fresh" });
    expect(res.body.update.plan.likelyUnloggedSleep).toBeUndefined();

    // Two hours and a minute after the morning, with no sleep logged: the hint, from 7:00.
    ctx.setNow(utc("09:01"));
    const pulled = await request("GET", "/api/plan", { token: session.token });
    expect(pulled.body.plan.likelyUnloggedSleep).toEqual({ lastWakeAt: utc("07:00") });
    expect(ctx.openrouter.chats).toHaveLength(1);
  });

  it("still flags a newborn's plan whose next nap the model put too late, after one correction round", async () => {
    const session = await ctx.signInReady({ birthDate: TWO_WEEKS_OLD });
    ctx.setNow(utc("08:45"));
    // He woke five minutes ago; 11:30 is 2 h 50 min after the wake, and the limit is 2 h.
    const tooLate = plan([napRow("nap-2", "11:30"), feedRow("feed-2", "10:45")]);
    ctx.openrouter.script(calls(tooLate, reply("Next nap 11:30.")), calls(tooLate, reply("He needs it.")));
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});

    const res = await push(session.token, morning());

    // The server log has the reasons, in the parent-safe words only: no row ids, no details.
    const flaggedLogs = warn.mock.calls.filter(([message]) => message === "planner saved a flagged plan");
    warn.mockRestore();
    expect(flaggedLogs).toEqual([
      [
        "planner saved a flagged plan",
        {
          event: "plan_flagged",
          turnId: expect.any(String),
          problems: [
            "The wake window before a planned nap is 2 h 50 min. That is more than twice the top of the usual range at this age (1 h).",
          ],
        },
      ],
    ]);
    expect(JSON.stringify(flaggedLogs)).not.toContain("nap-2");

    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(await retryReasons(session.family.id)).toEqual([null, "bounds"]);
    expect(res.body.update.plan).toMatchObject({
      status: "flagged",
      note: FLAGGED_PLAN_NOTE,
    });
    expect(res.body.update.plan.likelyUnloggedSleep).toBeUndefined();
  });

  it("a six-month-old with the same log is inside the limit of that age, so nothing changes", async () => {
    const session = await ctx.signInReady({ birthDate: SIX_MONTHS_OLD });
    ctx.setNow(utc("08:45"));
    ctx.openrouter.script(
      calls(plan([napRow("nap-2", "11:15"), feedRow("feed-2", "10:45")]), reply("Next nap 11:15.")),
    );
    await push(session.token, morning());

    // 5 h 20 min awake at 14:00: under the 6 h limit, so a nap soon is fine and there is no hint.
    ctx.setNow(utc("14:00"));
    ctx.openrouter.script(
      calls(plan([napRow("nap-3", "14:30"), feedRow("feed-3", "16:45")]), reply("Next nap 2:30.")),
    );
    const inside = await push(session.token, [breast("14:00")]);
    expect(inside.body.update.plan).toMatchObject({ status: "fresh" });
    expect(inside.body.update.plan.likelyUnloggedSleep).toBeUndefined();
    expect(await retryReasons(session.family.id)).toEqual([null, null]);
  });

  it("still flags a six-month-old's plan whose next nap is more than 6 h after the wake", async () => {
    const session = await ctx.signInReady({ birthDate: SIX_MONTHS_OLD });
    ctx.setNow(utc("11:00"));
    // 15:00 is 6 h 20 min after the 8:40 wake.
    const tooLate = plan([napRow("nap-2", "15:00"), feedRow("feed-2", "13:45")]);
    ctx.openrouter.script(calls(tooLate, reply("Next nap 3:00.")), calls(tooLate, reply("He needs it.")));

    const res = await push(session.token, [...morning(), breast("11:00")]);

    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(await retryReasons(session.family.id)).toEqual([null, "bounds"]);
    expect(res.body.update.plan).toMatchObject({
      status: "flagged",
      note: FLAGGED_PLAN_NOTE,
    });
    expect(res.body.update.plan.likelyUnloggedSleep).toBeUndefined();
  });
});

describe("LUL-110: the parent never gets the bounds check's own words", () => {
  const ctx = setupApi();
  const PLAIN = "Some of today's times may be off. Check that recent sleeps and feeds are logged.";

  /** No message of the check, and none of its fixed sentences, in what the app receives. */
  const expectNoGuardText = (body: unknown) => {
    const text = JSON.stringify(body);
    for (const marker of GUARD_MESSAGE_MARKERS) expect(text).not.toContain(marker);
    expect(text).not.toContain("twice the top of the usual range");
  };

  const lastPlan = async () =>
    (await ctx.db.select().from(planTable).orderBy(desc(planTable.seq)).limit(1))[0]!;

  // "Too many rows" cannot get this far: update_plan refuses more than 24 rows before the check.
  it.each([
    [
      "a wake window that is too long",
      () => [napRow("nap-2", "11:30"), feedRow("feed-2", "10:45")],
      "twice the top of the usual range",
    ],
    [
      "no day sleep",
      () => [
        row("bedtime", "bedtime", at("09:00"), at("09:10"), at("09:20"), "Straight to bed."),
        feedRow("feed-2", "10:45"),
      ],
      "The plan has no nap, and none is logged today.",
    ],
  ] as const)("a plan flagged for %s shows the plain line", async (_label, rows, correction) => {
    const session = await ctx.signInReady({ birthDate: TWO_WEEKS_OLD });
    ctx.setNow(utc("08:45"));
    const bad = plan(rows());
    ctx.openrouter.script(calls(bad, reply("Here is today.")), calls(bad, reply("It stays.")));
    // The night before, so that "no day sleep" has no nap logged today to lean on.
    const events =
      correction === "The plan has no nap, and none is logged today."
        ? [event("sleep", at("23:00", -1), { location: "crib" }, at("08:40"))]
        : morning();

    const res = await push(session.token, events);

    expect(res.body.update.plan).toMatchObject({ status: "flagged", note: PLAIN });
    expect(FLAGGED_PLAN_NOTE).toBe(PLAIN);
    expectNoGuardText(res.body);
    // The same on a pull and on a sync.
    const pulled = await request("GET", "/api/plan", { token: session.token });
    expect(pulled.body.plan).toMatchObject({ status: "flagged", note: PLAIN });
    expectNoGuardText(pulled.body);
    const synced = await request("GET", "/api/sync", { token: session.token });
    expectNoGuardText(synced.body);

    // The model's correction round still gets the check's own words...
    expect(ctx.openrouter.chats).toHaveLength(2);
    const results = ctx.openrouter.chats[1]!.body.messages
      .filter((m) => m.role === "tool")
      .map((m) => messageText(m.content));
    const check = results.find((text) => text.includes("Server check"))!;
    expect(check).toContain(correction);
    // ...and the server keeps them with the plan, for logs and debugging.
    const saved = await lastPlan();
    expect(saved.status).toBe("flagged");
    expect(GUARD_MESSAGE_MARKERS.some((marker) => saved.note!.includes(marker))).toBe(true);
  });

  it("a plan that was flagged before this change shows the plain line too", async () => {
    const session = await ctx.signInReady({ birthDate: TWO_WEEKS_OLD });
    ctx.setNow(utc("08:45"));
    ctx.openrouter.script(
      calls(plan([napRow("nap-2", "09:30"), feedRow("feed-2", "10:45")]), reply("Next nap 9:30.")),
    );
    await push(session.token, morning());
    const old =
      "The wake window before a planned nap is 8 h 50 min. That is more than twice the top of " +
      "the usual range at this age (1 h).";
    await ctx.db.update(planTable).set({ status: "flagged", note: old });

    const pulled = await request("GET", "/api/plan", { token: session.token });

    expect(pulled.body.plan).toMatchObject({ status: "flagged", note: PLAIN });
    expectNoGuardText(pulled.body);
  });

  it("a plan that is not flagged has no note", async () => {
    const session = await ctx.signInReady({ birthDate: TWO_WEEKS_OLD });
    ctx.setNow(utc("08:45"));
    ctx.openrouter.script(
      calls(plan([napRow("nap-2", "09:30"), feedRow("feed-2", "10:45")]), reply("Next nap 9:30.")),
    );
    const res = await push(session.token, morning());
    expect(res.body.update.plan.status).toBe("fresh");
    expect(res.body.update.plan.note).toBeUndefined();
  });
});
