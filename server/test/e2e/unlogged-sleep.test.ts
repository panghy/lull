/**
 * LUL-110: a nap that was not logged no longer flags every later plan.
 *
 * The bounds check measured the wake window before the next sleep from the last logged wake.
 * After one nap nobody logged, that wake is hours old, the model cannot plan a nap in the past,
 * and every plan was flagged (with one more model call for the correction round) until a sleep
 * was logged. Now a wake that is already past the limit is not checked: the plan says
 * `likelyUnloggedSleep` instead.
 */
import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { llmCall } from "@/lib/db/schema";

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
        rows: [{ id: "nap-3", likely: utc(napAt) }, { id: "feed-3" }],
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

  it("still flags a newborn's plan whose next nap the model put too late, after one correction round", async () => {
    const session = await ctx.signInReady({ birthDate: TWO_WEEKS_OLD });
    ctx.setNow(utc("08:45"));
    // He woke five minutes ago; 11:30 is 2 h 50 min after the wake, and the limit is 2 h.
    const tooLate = plan([napRow("nap-2", "11:30"), feedRow("feed-2", "10:45")]);
    ctx.openrouter.script(calls(tooLate, reply("Next nap 11:30.")), calls(tooLate, reply("He needs it.")));

    const res = await push(session.token, morning());

    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(await retryReasons(session.family.id)).toEqual([null, "bounds"]);
    expect(res.body.update.plan).toMatchObject({
      status: "flagged",
      note: expect.stringContaining("The wake window before a planned nap is 2 h 50 min."),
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
      note: expect.stringContaining("The wake window before a planned nap is 6 h 20 min."),
    });
    expect(res.body.update.plan.likelyUnloggedSleep).toBeUndefined();
  });
});
