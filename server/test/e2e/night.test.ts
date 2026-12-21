/**
 * plan.night: the model decides whether a sleep is the night's, and with that when Home shows
 * its night view (Home v2 follow-ups, item 5). `night` is `{ sleepEventId, startedAt,
 * endedAt? }` or null; it is open while it has no `endedAt`.
 *
 * 1. The model says "this is the night" by tying the sleep to the bedtime row, and "this is a
 *    nap" by tying it to a nap row.
 * 2. When it says nothing, or cannot be reached, the clock rule decides.
 * 3. Wake-ups in the night do not end it. It ends with a wake-up at or after the morning's
 *    can-wake time of the bedtime row (5:00 when the plan has none).
 */
import { asc } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { messageText } from "@/lib/llm/cache";
import { FLAGGED_PLAN_NOTE } from "@/lib/planner/guards";

import { baby as babyTable, family as familyTable, plannerState, plan as planTable } from "@/lib/db/schema";
import { onPlanSaved } from "@/lib/planner";
import { loadContext } from "@/lib/planner/context";
import { settleNight } from "@/lib/planner/settle";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import {
  at,
  event,
  gradient,
  plan,
  push,
  reply,
  row,
  utc,
  type TestEvent,
} from "../planner-helpers";

const chat = (token: string, text: string) =>
  request("POST", "/api/chat", { token, body: { text } });

describe("plan.night", () => {
  const ctx = setupApi();
  const BEDTIME = row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime.");
  const pulled = async (token: string) => (await request("GET", "/api/plan", { token })).body;
  const plans = () => ctx.db.select().from(planTable).orderBy(asc(planTable.seq));

  /** 16:40, awake since 16:30. Bedtime is planned around 19:15, so the clock rule starts at 18:00. */
  async function afternoon(zones: Record<string, unknown> = {}) {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("16:40"));
    ctx.openrouter.script(
      calls(
        plan([BEDTIME]),
        gradient("bedtime", { idealDown: at("19:10"), mustDownBy: at("19:30"), ...zones }),
        reply("Bedtime around 7:15."),
      ),
    );
    const nap = event("sleep", at("15:10"), {}, at("16:30"));
    const first = await push(token, [event("sleep", at("19:30", -1), {}, at("07:00")), nap]);
    expect(first.body.update.plan.status).toBe("fresh");
    return { token, first, nap };
  }
  /** The parent logs "asleep" at a time of the evening; the model says nothing about the plan. */
  async function asleepAt(token: string, time: string) {
    ctx.setNow(utc(time));
    const sleep = event("sleep", at(time), {});
    ctx.openrouter.script(say("Asleep."));
    const res = await push(token, [sleep]);
    return { sleep, res, night: res.body.update.plan.night };
  }
  const ended = (sleep: TestEvent, end: string): TestEvent => ({ ...sleep, endAt: end });

  it("is in every plan, and null while no night has begun", async () => {
    const { token, first } = await afternoon();

    expect(first.body.update.plan).toHaveProperty("night", null);
    expect((await pulled(token)).plan).toHaveProperty("night", null);
    const sync = await request("GET", "/api/sync", { token });
    expect(sync.body.update.plan).toHaveProperty("night", null);
  });

  describe("the model decides", () => {
    it("opens the night when the model ties the sleep to the bedtime row", async () => {
      const { token } = await afternoon();
      // 17:50 is before the clock rule would call it the night.
      ctx.setNow(utc("17:50"));
      const sleep = event("sleep", at("17:50"), {});
      ctx.openrouter.script(
        calls(plan([{ ...BEDTIME, sleepEventId: sleep.id }]), reply("Down for the night.")),
      );

      const res = await push(token, [sleep]);

      expect(res.body.update.plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("17:50"),
      });
      expect((await pulled(token)).plan.night).toEqual(res.body.update.plan.night);
    });

    it("opens it too when the model ties the sleep with set_sleep_gradient", async () => {
      const { token } = await afternoon();
      ctx.setNow(utc("17:50"));
      const sleep = event("sleep", at("17:50"), {});
      ctx.openrouter.script(
        calls(gradient("bedtime", { sleepEventId: sleep.id, canWakeFrom: at("06:15", 1) })),
        say("Down for the night."),
      );

      const res = await push(token, [sleep]);

      expect(res.body.update.plan.night).toMatchObject({ sleepEventId: sleep.id });
    });

    it("keeps the day when the model ties an evening sleep to a nap row, also in later turns", async () => {
      const { token } = await afternoon();
      // 18:40 is inside the clock rule. The model calls it a late catnap.
      ctx.setNow(utc("18:40"));
      const sleep = event("sleep", at("18:40"), {});
      ctx.openrouter.script(
        calls(
          plan([
            row("nap-5", "nap", at("18:40"), at("18:40"), at("18:40"), "A late catnap.", {
              sleepEventId: sleep.id,
            }),
            // Bedtime stays close enough for the clock rule to call 18:40 the night.
            row("bedtime", "bedtime", at("19:40"), at("19:50"), at("20:10"), "A little later."),
          ]),
          gradient("nap-5", { shouldWakeBy: at("19:20") }),
          reply("A catnap. Wake Milo by 7:20."),
        ),
      );
      const res = await push(token, [sleep]);
      expect(res.body.update.plan.night).toBeNull();

      // 18:55: a stir. The model says nothing about the night; it is still a nap.
      ctx.setNow(utc("18:55"));
      ctx.openrouter.script(say("Give it a few minutes."));
      const stir = await push(token, [event("stir", at("18:55"), { level: "stirring" })]);
      expect(stir.body.update.plan.night).toBeNull();
    });

    it("keeps the day for a false start, whatever the order of the rows the model sends", async () => {
      // Review of #25, S2. The row of the afternoon nap is listed after the row of the
      // 18:50 sleep, and both are tied to a nap row.
      const { token, nap } = await afternoon();
      ctx.setNow(utc("18:50"));
      const sleep = event("sleep", at("18:50"), {});
      ctx.openrouter.script(
        calls(
          plan([
            row("nap-5", "nap", at("18:50"), at("18:50"), at("18:50"), "A false start.", {
              sleepEventId: sleep.id,
            }),
            row("nap-3", "nap", at("15:00"), at("15:10"), at("15:20"), "The afternoon nap.", {
              sleepEventId: nap.id,
            }),
            row("bedtime", "bedtime", at("19:30"), at("19:40"), at("20:00"), "A little later."),
          ]),
          reply("A false start. Bedtime around 7:40."),
        ),
      );

      const res = await push(token, [sleep]);
      expect(res.body.update.plan.night).toBeNull();

      ctx.setNow(utc("19:00"));
      ctx.openrouter.script(say("Still settling."));
      const stir = await push(token, [event("stir", at("19:00"), { level: "stirring" })]);
      expect(stir.body.update.plan.night).toBeNull();
    });

    it("does not let a sleep in the middle of the day be the night", async () => {
      const session = await ctx.signInReady();
      const token = session.token as string;
      ctx.setNow(utc("13:00"));
      const sleep = event("sleep", at("13:00"), {});
      ctx.openrouter.script(
        calls(plan([{ ...BEDTIME, sleepEventId: sleep.id }]), reply("Asleep.")),
      );

      const res = await push(token, [
        event("sleep", at("19:30", -1), {}, at("07:00")),
        event("sleep", at("09:30"), {}, at("11:00")),
        sleep,
      ]);

      expect(res.body.update.plan.night).toBeNull();
    });

    it("is asked in the trigger of an evening sleep, and told the rule in the prompt", async () => {
      const { token } = await afternoon();

      const { sleep } = await asleepAt(token, "18:40");

      const call = ctx.openrouter.chats.at(-1)!;
      expect(String(call.last.content)).toContain(
        `Sleep started at 18:40. Sleep event id ${sleep.id}. Is this the night, or a nap or a ` +
          "false start? Tie this sleep to the bedtime row for the night, or to a nap row if not.",
      );
      const system = messageText(call.body.messages[0]!.content);
      expect(system).toContain("# The night");
      expect(system).toContain("tie the sleep to the bedtime row");
      expect(system).toContain("canWakeFrom of the bedtime row");
    });

    it("is not asked for a nap of the day, or once the night is open", async () => {
      const session = await ctx.signInReady();
      const token = session.token as string;
      ctx.setNow(utc("09:30"));
      ctx.openrouter.script(say("Asleep."));
      await push(token, [
        event("sleep", at("19:30", -1), {}, at("07:00")),
        event("sleep", at("09:30"), {}),
      ]);
      expect(String(ctx.openrouter.chats.at(-1)!.last.content)).not.toContain("Is this the night");
    });

    it("shows the model the night that is in force", async () => {
      const { token } = await afternoon();
      const { sleep } = await asleepAt(token, "19:05");

      ctx.setNow(utc("19:40"));
      ctx.openrouter.script(say("Sleeping."));
      await push(token, [event("stir", at("19:40"), { level: "stirring" })]);

      expect(ctx.openrouter.chats.at(-1)!.context.night).toEqual({
        open: true,
        sleepEventId: sleep.id,
        startedAt: at("19:05"),
      });
      expect(String(ctx.openrouter.chats.at(-1)!.last.content)).not.toContain("Is this the night");
    });
  });

  describe("the clock rule, when the model says nothing", () => {
    it("keeps the day for a sleep more than 75 minutes before the planned bedtime", async () => {
      const { token } = await afternoon();

      expect((await asleepAt(token, "17:59")).night).toBeNull();
    });

    it("opens the night at 18:00 for a bedtime planned at 19:15", async () => {
      const { token } = await afternoon();

      const { sleep, night } = await asleepAt(token, "18:00");

      expect(night).toEqual({ sleepEventId: sleep.id, startedAt: utc("18:00") });
    });

    it("opens the night for a late bedtime, long after the planned one", async () => {
      // Home v2 follow-ups, item 1: asleep at 20:45 with bedtime planned for 19:15.
      const { token } = await afternoon();

      const { sleep, night } = await asleepAt(token, "20:45");

      expect(night).toEqual({ sleepEventId: sleep.id, startedAt: utc("20:45") });
    });

    it("opens the night for a sleep logged after the fact, with its start in the past", async () => {
      const { token } = await afternoon();
      ctx.setNow(utc("22:20"));
      const sleep = event("sleep", at("20:45"), {});
      ctx.openrouter.script(say("Asleep since 8:45."));

      const res = await push(token, [sleep]);

      expect(res.body.update.plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("20:45"),
      });
    });

    it.each([
      ["the model is down", () => (ctx.openrouter.respond = () => ({ fail: 503 }))],
      ["the model answers in text only", () => ctx.openrouter.script(say("Asleep since 8:45."))],
    ])("opens the night under a plan of the day before when %s", async (_what, model) => {
      // Review of #25, S1: the last plan is from yesterday afternoon, and nothing was logged
      // since. Its bedtime row is not for this evening, so the 6:30 PM rule decides.
      const { token } = await afternoon();
      ctx.setNow(utc("22:20", 1));
      const sleep = event("sleep", at("20:45", 1), {});
      model();

      const res = await push(token, [sleep]);

      expect(res.body.update.plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("20:45", 1),
      });
    });

    it("opens the night under a first plan that holds tomorrow's bedtime only", async () => {
      // Review of #25, S1: the first plan of an account, made at 22:20 with the baby asleep.
      const session = await ctx.signInReady();
      const token = session.token as string;
      ctx.setNow(utc("22:20"));
      const sleep = event("sleep", at("20:45"), {});
      ctx.openrouter.script(
        calls(
          plan([
            row("nap-1", "nap", at("08:00", 1), at("08:15", 1), at("08:30", 1), "First nap."),
            row("nap-2", "nap", at("10:45", 1), at("11:00", 1), at("11:15", 1), "Second nap."),
            row("nap-3", "nap", at("13:45", 1), at("14:00", 1), at("14:15", 1), "Third nap."),
            row("nap-4", "nap", at("16:30", 1), at("16:45", 1), at("17:00", 1), "A catnap."),
            row("bedtime", "bedtime", at("19:00", 1), at("19:15", 1), at("19:40", 1), "Bedtime."),
          ]),
          reply("Sleep well. Tomorrow starts around 7:00."),
        ),
        // LUL-121: a first plan made in the night is asked once for the night's own row. The
        // model only repeats its words, so the server adds that row.
        calls(reply("Sleep well. Tomorrow starts around 7:00.")),
      );

      const res = await push(token, [
        event("sleep", at("19:30", -1), {}, at("07:00")),
        event("sleep", at("15:10"), {}, at("16:30")),
        sleep,
      ]);

      expect(res.body.update.plan.status).toBe("fresh");
      expect(res.body.update.plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("20:45"),
      });
      expect(res.body.update.plan.rows.map((r: { id: string }) => r.id)).toEqual([
        "bedtime-night",
        "nap-1",
        "nap-2",
        "nap-3",
        "nap-4",
        "bedtime",
      ]);
      expect(res.body.update.plan.rows[0]).toMatchObject({
        kind: "bedtime",
        sleepEventId: sleep.id,
        likely: utc("20:45"),
        gradient: { canWakeFrom: utc("06:00", 1) },
      });
    });

    it("opens the night for a sleep the model logs from chat", async () => {
      const { token } = await afternoon();
      ctx.setNow(utc("22:20"));
      ctx.openrouter.script(
        calls(tool("log_event", { type: "sleep", startAt: at("20:45") })),
        say("Logged: asleep since 8:45."),
      );

      const said = await chat(token, "he has been asleep since 8:45");

      expect(said.body.update.plan.night).toMatchObject({ startedAt: utc("20:45") });
      expect(said.body.update.plan.night.sleepEventId).toEqual(expect.any(String));
    });
  });

  describe("already asleep when bedtime comes", () => {
    // Asleep since 17:40, with bedtime planned for 19:15: a late nap by the clock rule.
    async function asleepEarly() {
      const { token } = await afternoon();
      const { sleep, night } = await asleepAt(token, "17:40");
      expect(night).toBeNull();
      return { token, sleep };
    }

    it("is the night at 22:20, though the model says nothing", async () => {
      const { token, sleep } = await asleepEarly();

      ctx.setNow(utc("22:20"));
      ctx.openrouter.script(say("Still asleep."));
      const res = await push(token, [event("stir", at("22:20"), { level: "stirring" })]);

      // The night began with that sleep.
      expect(res.body.update.plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("17:40"),
      });
    });

    it("is the night at 22:20 when the model cannot be reached", async () => {
      const { token, sleep } = await asleepEarly();

      ctx.setNow(utc("22:20"));
      ctx.openrouter.respond = () => ({ fail: 503 });
      const res = await push(token, [event("stir", at("22:20"), { level: "stirring" })]);

      expect(res.body.update.plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("17:40"),
      });
    });

    it("is still a nap before bedtime has come", async () => {
      const { token } = await asleepEarly();

      ctx.setNow(utc("18:45"));
      ctx.openrouter.script(say("Still napping."));
      const res = await push(token, [event("stir", at("18:45"), { level: "stirring" })]);

      expect(res.body.update.plan.night).toBeNull();
    });

    it("is the night though the model called the sleep a nap when it began", async () => {
      const { token } = await afternoon();
      ctx.setNow(utc("17:40"));
      const sleep = event("sleep", at("17:40"), {});
      ctx.openrouter.script(
        calls(
          plan([
            row("nap-5", "nap", at("17:40"), at("17:40"), at("17:40"), "A late nap.", {
              sleepEventId: sleep.id,
            }),
            BEDTIME,
          ]),
          gradient("nap-5", { shouldWakeBy: at("18:15") }),
          reply("A late nap. Wake Milo by 6:15."),
        ),
      );
      expect((await push(token, [sleep])).body.update.plan.night).toBeNull();

      ctx.setNow(utc("22:20"));
      ctx.openrouter.script(say("Still asleep."));
      const res = await push(token, [event("stir", at("22:20"), { level: "stirring" })]);

      expect(res.body.update.plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("17:40"),
      });
    });

    it("tells the model in the prompt that such a nap has become the night", async () => {
      const { token } = await asleepEarly();

      expect(messageText(ctx.openrouter.chats.at(-1)!.body.messages[0]!.content)).toContain(
        "A nap that is still going when bedtime has come and its own wake time has passed " +
          "has become the night: tie it to the bedtime row. The app shows the night from then " +
          "on, whatever row the sleep is tied to. If it is still a nap, give its nap row a " +
          "later shouldWakeBy, or move the bedtime row later.",
      );
      expect(token).toBeTruthy();
    });

    /** 17:40: the model calls the sleep a late nap and ties it to a nap row. */
    const NAP_ROW = (sleepId: string) =>
      row("nap-5", "nap", at("17:40"), at("17:40"), at("17:40"), "A late nap.", {
        sleepEventId: sleepId,
      });
    async function calledANap() {
      const { token } = await afternoon();
      ctx.setNow(utc("17:40"));
      const sleep = event("sleep", at("17:40"), {});
      ctx.openrouter.script(
        calls(
          plan([NAP_ROW(sleep.id), BEDTIME]),
          gradient("nap-5", { shouldWakeBy: at("18:15") }),
          reply("A late nap. Wake Milo by 6:15."),
        ),
      );
      expect((await push(token, [sleep])).body.update.plan.night).toBeNull();
      return { token, sleep };
    }

    it("does not flip when the model keeps the nap row in a later turn", async () => {
      // Review of #29, S2.
      const { token, sleep } = await calledANap();
      const night = { sleepEventId: sleep.id, startedAt: utc("17:40") };
      const stir = (time: string) => push(token, [event("stir", at(time), { level: "stirring" })]);

      ctx.setNow(utc("19:30"));
      ctx.openrouter.script(say("Still asleep."));
      expect((await stir("19:30")).body.update.plan.night).toEqual(night);

      // 20:10: the model sends its plan again, with the nap row of the sleep kept.
      ctx.setNow(utc("20:10"));
      ctx.openrouter.script(
        calls(plan([NAP_ROW(sleep.id), BEDTIME]), reply("Still asleep: this is the night now.")),
      );
      const again = await stir("20:10");
      expect(again.body.update.plan.status).toBe("fresh");
      expect(again.body.update.plan.night).toEqual(night);

      ctx.setNow(utc("20:50"));
      ctx.openrouter.script(say("Still asleep."));
      expect((await stir("20:50")).body.update.plan.night).toEqual(night);
    });

    it("is the night when the model ties a sleep from before 16:00 to the bedtime row", async () => {
      // Review of #29, S1: asleep since 15:40, and at 19:30 the model does what the prompt asks.
      const session = await ctx.signInReady();
      const token = session.token as string;
      ctx.setNow(utc("15:45"));
      const sleep = event("sleep", at("15:40"), {});
      ctx.openrouter.script(calls(plan([BEDTIME]), reply("Bedtime around 7:15.")));
      const first = await push(token, [event("sleep", at("19:30", -1), {}, at("07:00")), sleep]);
      expect(first.body.update.plan).toMatchObject({ status: "fresh", night: null });

      ctx.setNow(utc("19:30"));
      ctx.openrouter.script(
        calls(plan([{ ...BEDTIME, sleepEventId: sleep.id }]), reply("This is the night now.")),
      );
      const res = await push(token, [event("stir", at("19:30"), { level: "stirring" })]);

      expect(res.body.update.plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("15:40"),
      });
    });
  });

  describe("decided when the app reads the plan, without the model", () => {
    // Review of #29, B1. Asleep since 17:40, bedtime planned for 19:15, and nothing is logged
    // after that: no turn runs, so the night must not wait for one.
    async function asleepEarly() {
      const { token } = await afternoon();
      const { sleep, night } = await asleepAt(token, "17:40");
      expect(night).toBeNull();
      return { token, sleep, night: { sleepEventId: sleep.id, startedAt: utc("17:40") } };
    }
    const synced = async (token: string) =>
      (await request("GET", "/api/sync", { token })).body.update;

    it("opens the night on a pull after bedtime: no model call, and the plan is saved", async () => {
      const { token, sleep, night } = await asleepEarly();
      const modelCalls = ctx.openrouter.chats.length;
      const before = await plans();
      // 17:40 was a late nap by its start, and the plan remembers that.
      expect(before.at(-1)!.nightRuledOut).toEqual([sleep.id]);

      ctx.setNow(utc("22:20"));
      const first = await pulled(token);

      expect(first.plan.night).toEqual(night);
      expect(ctx.openrouter.chats).toHaveLength(modelCalls);
      // The same rows under a new id, so the morning's turn finds the night open.
      const after = await plans();
      expect(after).toHaveLength(before.length + 1);
      expect(after.at(-1)).toMatchObject({
        id: first.plan.id,
        rows: before.at(-1)!.rows,
        status: before.at(-1)!.status,
        note: before.at(-1)!.note,
        model: before.at(-1)!.model,
        reasoning: before.at(-1)!.reasoning,
        dayStart: before.at(-1)!.dayStart,
        trigger: "night",
        night,
        // The sleep is the night now: nothing is left to remember about it.
        nightRuledOut: [],
      });
      expect(first.plan.id).not.toBe(before.at(-1)!.id);
      expect(first.plan.createdAt).toBe(utc("22:20"));

      // Read again: there is nothing more to decide.
      expect((await pulled(token)).plan.id).toBe(first.plan.id);
      expect((await synced(token)).plan).toMatchObject({ id: first.plan.id, night });
      expect(await plans()).toHaveLength(before.length + 1);
    });

    it("keeps the status and the note of the plan it saves again", async () => {
      const { token } = await asleepEarly();
      await ctx.db.update(planTable).set({ status: "flagged", note: "The bedtime is late." });

      ctx.setNow(utc("22:20"));
      const res = await pulled(token);

      // LUL-110: the app gets the plain line; the stored note stays as it was.
      expect(res.plan).toMatchObject({ status: "flagged", note: FLAGGED_PLAN_NOTE });
      expect((await plans()).at(-1)).toMatchObject({
        id: res.plan.id,
        status: "flagged",
        note: "The bedtime is late.",
      });
    });

    it("does not save over a plan that another request saved in between", async () => {
      const { token, night } = await asleepEarly();
      const [home] = await ctx.db.select().from(familyTable);
      const [babyRow] = await ctx.db.select().from(babyTable);
      // This read has loaded the plan, and then a turn saves a newer one.
      const read = await loadContext(ctx.db, home!.id, new Date(utc("22:20")), babyRow!.id);
      ctx.setNow(utc("22:20"));
      ctx.openrouter.script(say("Still asleep."));
      const turn = await push(token, [event("stir", at("22:20"), { level: "stirring" })]);
      const before = await plans();
      expect(before.at(-1)!.id).toBe(turn.body.update.plan.id);
      expect(read.plan!.id).not.toBe(turn.body.update.plan.id);

      const settled = await settleNight(ctx.db, home!.id, read);

      expect(await plans()).toHaveLength(before.length);
      expect(settled.plan).toMatchObject({ id: turn.body.update.plan.id, night });
    });

    it("saves nothing on a read that only learns that a new sleep is a nap", async () => {
      // The nap begins inside the 20 seconds after the last call: no turn has seen it yet.
      const { token } = await afternoon();
      const before = await plans();
      ctx.setNow(new Date(Date.parse(utc("16:40")) + 10_000).toISOString());

      const res = await push(token, [event("sleep", at("16:40"), {})]);

      expect(res.body.update.replanAt).toBeDefined();
      expect(res.body.update.plan).toMatchObject({ id: before.at(-1)!.id, night: null });
      expect((await pulled(token)).plan.id).toBe(before.at(-1)!.id);
      expect(await plans()).toHaveLength(before.length);
    });

    it("opens it on a sync too", async () => {
      const { token, night } = await asleepEarly();
      const before = await plans();

      ctx.setNow(utc("22:20"));

      expect((await synced(token)).plan.night).toEqual(night);
      expect(await plans()).toHaveLength(before.length + 1);
    });

    it("is still the day on a pull before bedtime has come, and saves nothing then", async () => {
      const { token, sleep, night } = await asleepEarly();
      const before = await plans();
      // The server has tied the sleep to the bedtime row by itself (it began within an hour
      // and a half of the put-down time). That is not the model's word: the rule still holds.
      expect(before.at(-1)!.rows).toMatchObject([{ id: "bedtime", sleepEventId: sleep.id }]);

      ctx.setNow(utc("19:14"));
      expect((await pulled(token)).plan.night).toBeNull();
      expect(await plans()).toHaveLength(before.length);

      ctx.setNow(utc("19:15"));
      expect((await pulled(token)).plan.night).toEqual(night);
    });

    it("tells the listeners for saved plans, so the nudges stay in step", async () => {
      const { token } = await asleepEarly();
      const before = await plans();
      const heard: { id: string; previous: string | null; reason: string }[] = [];
      const stop = onPlanSaved((saved) => {
        heard.push({
          id: saved.plan.id,
          previous: saved.previousPlanId,
          reason: saved.reason.kind,
        });
      });

      ctx.setNow(utc("22:20"));
      const res = await pulled(token);
      stop();

      expect(heard).toEqual([{ id: res.plan.id, previous: before.at(-1)!.id, reason: "night" }]);
    });

    it("closes the night on a pull, when the baby is up at the close time", async () => {
      const { token } = await afternoon();
      const { sleep, night } = await asleepAt(token, "19:05");
      ctx.setNow(utc("04:30", 1));
      ctx.openrouter.script(say("Too early: resettle."));
      const up = await push(token, [ended(sleep, at("04:30", 1))]);
      expect(up.body.update.plan.night).toEqual(night);
      const modelCalls = ctx.openrouter.chats.length;

      ctx.setNow(utc("04:59", 1));
      expect((await pulled(token)).plan.night).toEqual(night);
      ctx.setNow(utc("05:00", 1));
      expect((await pulled(token)).plan.night).toEqual({ ...night, endedAt: utc("04:30", 1) });
      expect(ctx.openrouter.chats).toHaveLength(modelCalls);
    });

    it("answers with the night and saves nothing while a planner call is running", async () => {
      // A plan saved now would make the plan of that call lose, and cost one more call.
      const { token, night } = await asleepEarly();
      const before = await plans();
      await ctx.db.update(plannerState).set({ leaseUntil: new Date(utc("22:21")) });

      ctx.setNow(utc("22:20"));
      const during = await pulled(token);

      expect(during.plan).toMatchObject({ id: before.at(-1)!.id, night });
      expect(await plans()).toHaveLength(before.length);

      // The call is over, and it did not decide: the next pull saves.
      ctx.setNow(utc("22:22"));
      const afterwards = await pulled(token);
      expect(afterwards.plan.night).toEqual(night);
      expect(afterwards.plan.id).not.toBe(before.at(-1)!.id);
    });

    it("needs no key: the night opens on a pull for a family whose key is gone", async () => {
      const { token, night } = await asleepEarly();
      await request("DELETE", "/api/settings/key", { token });

      ctx.setNow(utc("22:20"));

      expect((await pulled(token)).plan.night).toEqual(night);
    });

    it("calls the first wake-up after a night nobody looked at the morning's", async () => {
      // He sleeps through, and the phone stays in the drawer: the wake-up is the first event.
      const { token, sleep, night } = await asleepEarly();

      ctx.setNow(utc("06:10", 1));
      ctx.openrouter.script(say("Good morning."));
      const res = await push(token, [ended(sleep, at("06:10", 1))]);

      expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain(
        "This is the morning wake-up: sum up the night in one line, then plan the whole day.",
      );
      expect(res.body.update.plan.night).toEqual({ ...night, endedAt: utc("06:10", 1) });
    });

    it("does so too when the model called that sleep a nap when it began", async () => {
      const { token } = await afternoon();
      ctx.setNow(utc("17:40"));
      const sleep = event("sleep", at("17:40"), {});
      ctx.openrouter.script(
        calls(
          plan([
            row("nap-5", "nap", at("17:40"), at("17:40"), at("17:40"), "A late nap.", {
              sleepEventId: sleep.id,
            }),
            BEDTIME,
          ]),
          reply("A late nap."),
        ),
      );
      expect((await push(token, [sleep])).body.update.plan.night).toBeNull();

      ctx.setNow(utc("06:10", 1));
      ctx.openrouter.script(say("Good morning."));
      const res = await push(token, [ended(sleep, at("06:10", 1))]);

      expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain(
        "This is the morning wake-up",
      );
      expect(res.body.update.plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("17:40"),
        endedAt: utc("06:10", 1),
      });
    });

    it("is the night too when he wakes at 3:00 and nobody looked before: no day ring at 3 AM", async () => {
      // Re-review of #29, F1. Asleep from 17:40 to 3:00, with no read and no event in between.
      const { token, sleep, night } = await asleepEarly();

      ctx.setNow(utc("03:00", 1));
      ctx.openrouter.script(say("A night feed."));
      const res = await push(token, [ended(sleep, at("03:00", 1))]);

      const trigger = String(ctx.openrouter.chats.at(-1)!.last.content);
      expect(trigger).toContain("The night is still open: it ends with a wake-up from 5:00.");
      expect(trigger).not.toContain("This is the morning wake-up");
      expect(res.body.update.plan.night).toEqual(night);

      // Asleep again at 3:20: the same night.
      ctx.setNow(utc("03:20", 1));
      ctx.openrouter.script(say("Asleep again."));
      const down = await push(token, [event("sleep", at("03:20", 1), {})]);
      expect(down.body.update.plan.night).toEqual(night);
    });

    it("opens at the planned bedtime for a sleep the model tied to the bedtime row hours before", async () => {
      // Re-review of #29, F2. Asleep since 15:40; at 16:10 the model ties it to the bedtime row.
      const session = await ctx.signInReady();
      const token = session.token as string;
      ctx.setNow(utc("15:45"));
      const sleep = event("sleep", at("15:40"), {});
      ctx.openrouter.script(calls(plan([BEDTIME]), reply("Bedtime around 7:15.")));
      await push(token, [event("sleep", at("19:30", -1), {}, at("07:00")), sleep]);

      ctx.setNow(utc("16:10"));
      ctx.openrouter.script(
        calls(plan([{ ...BEDTIME, sleepEventId: sleep.id }]), reply("An early night.")),
      );
      const tied = await push(token, [event("stir", at("16:10"), { level: "stirring" })]);
      // The row keeps the time bedtime was planned for.
      expect(tied.body.update.plan.rows).toMatchObject([
        { id: "bedtime", sleepEventId: sleep.id, likely: utc("19:15") },
      ]);
      expect(tied.body.update.plan.night).toBeNull();

      ctx.setNow(utc("19:14"));
      expect((await pulled(token)).plan.night).toBeNull();
      ctx.setNow(utc("19:15"));
      expect((await pulled(token)).plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("15:40"),
      });
    });

    it("keeps a sleep the model ties to a nap row a nap until that nap's wake time", async () => {
      // Re-review of #29, F3. Bedtime has passed; down at 20:10, and the model calls it a nap.
      const { token } = await afternoon();
      ctx.setNow(utc("20:10"));
      const sleep = event("sleep", at("20:10"), {});
      ctx.openrouter.script(
        calls(
          plan([
            row("nap-5", "nap", at("20:10"), at("20:10"), at("20:10"), "A late nap.", {
              sleepEventId: sleep.id,
            }),
            row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime."),
          ]),
          gradient("nap-5", { shouldWakeBy: at("20:50") }),
          reply("A late nap. Wake Milo by 8:50."),
        ),
      );
      expect((await push(token, [sleep])).body.update.plan.night).toBeNull();

      ctx.setNow(utc("20:31"));
      expect((await pulled(token)).plan.night).toBeNull();
      ctx.setNow(utc("20:49"));
      expect((await pulled(token)).plan.night).toBeNull();
      // Still asleep at the wake time: this is the night after all.
      ctx.setNow(utc("20:50"));
      expect((await pulled(token)).plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("20:10"),
      });
    });

    it("saves nothing on a read that loaded the plan just before a turn began", async () => {
      // Re-review of #29, F4. The read has its data, then a turn takes the lease and plans.
      // A plan saved by the read now would make the turn's plan lose.
      const { token, night } = await asleepEarly();
      const [home] = await ctx.db.select().from(familyTable);
      const [babyRow] = await ctx.db.select().from(babyTable);
      const read = await loadContext(ctx.db, home!.id, new Date(utc("22:20")), babyRow!.id);
      expect(read.state?.leaseUntil ?? null).toBeNull();
      await ctx.db.update(plannerState).set({ leaseUntil: new Date(utc("22:21")) });
      const before = await plans();

      const settled = await settleNight(ctx.db, home!.id, read);

      expect(await plans()).toHaveLength(before.length);
      expect(settled.plan).toMatchObject({ id: before.at(-1)!.id, night });
      expect(token).toBeTruthy();
    });

    it("closes a night whose wake-up was never logged, 18 hours after it began", async () => {
      // Re-review of #29, F5: the app stops showing such a night then, so the server ends it.
      const { token } = await afternoon();
      const { night } = await asleepAt(token, "19:05");
      const before = await plans();

      ctx.setNow(utc("13:04", 1));
      expect((await pulled(token)).plan.night).toEqual(night);
      ctx.setNow(utc("13:05", 1));
      const closed = { ...night, endedAt: utc("05:00", 1) };
      expect((await pulled(token)).plan.night).toEqual(closed);
      // It stays closed, though the sleep is still open in the log.
      ctx.setNow(utc("15:00", 1));
      expect((await pulled(token)).plan.night).toEqual(closed);
      expect(await plans()).toHaveLength(before.length + 1);
    });

    it("tells the model that the night is open for a sleep of the night logged after the fact", async () => {
      // 1:00 to 4:00, logged at 4:05: nobody saw it going, and it opens the night by its start.
      const { token } = await afternoon();
      ctx.setNow(utc("04:05", 1));
      const sleep = event("sleep", at("01:00", 1), {}, at("04:00", 1));
      ctx.openrouter.script(say("An early start, or the night?"));

      const res = await push(token, [sleep]);

      expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain(
        "The night is still open: it ends with a wake-up from 5:00.",
      );
      expect(res.body.update.plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("01:00", 1),
      });
    });

    it("keeps a nap a nap when the model moves the bedtime later, until that bedtime comes", async () => {
      const { token } = await afternoon();
      ctx.setNow(utc("18:40"));
      const sleep = event("sleep", at("18:40"), {});
      ctx.openrouter.script(
        calls(
          plan([
            row("nap-5", "nap", at("18:40"), at("18:40"), at("18:40"), "A late catnap.", {
              sleepEventId: sleep.id,
            }),
            row("bedtime", "bedtime", at("19:40"), at("19:50"), at("20:10"), "A little later."),
          ]),
          reply("A catnap."),
        ),
      );
      expect((await push(token, [sleep])).body.update.plan.night).toBeNull();
      const before = await plans();

      // 19:20: past the bedtime of the plan before, but the model has moved it.
      ctx.setNow(utc("19:20"));
      expect((await pulled(token)).plan.night).toBeNull();
      ctx.setNow(utc("19:49"));
      expect((await pulled(token)).plan.night).toBeNull();
      expect(await plans()).toHaveLength(before.length);

      ctx.setNow(utc("19:50"));
      expect((await pulled(token)).plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("18:40"),
      });
    });
  });

  describe("an outage", () => {
    it("opens the night by the clock rule when the model cannot be reached", async () => {
      const { token } = await afternoon();
      ctx.openrouter.respond = () => ({ fail: 503 });
      ctx.setNow(utc("18:10"));
      const sleep = event("sleep", at("18:10"), {});

      const res = await push(token, [sleep]);

      expect(res.body.update.plan.status).toBe("shifted");
      expect(res.body.update.plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("18:10"),
      });
    });

    it("keeps the day for an earlier sleep when the model cannot be reached", async () => {
      const { token } = await afternoon();
      ctx.openrouter.respond = () => ({ fail: 503 });
      ctx.setNow(utc("17:40"));

      const res = await push(token, [event("sleep", at("17:40"), {})]);

      expect(res.body.update.plan.status).toBe("shifted");
      expect(res.body.update.plan.night).toBeNull();
    });

    it("keeps the plan marked as shifted when only the night changes after an outage", async () => {
      const { token } = await afternoon();
      ctx.openrouter.respond = () => ({ fail: 503 });
      ctx.setNow(utc("18:10"));
      const sleep = event("sleep", at("18:10"), {});
      await push(token, [sleep]);

      // The model is back for the morning wake-up, and only says good morning.
      ctx.openrouter.respond = undefined;
      ctx.setNow(utc("06:40", 1));
      ctx.openrouter.script(say("Good morning."));
      const up = await push(token, [ended(sleep, at("06:40", 1))]);

      expect(up.body.update.plan.night).toMatchObject({ endedAt: utc("06:40", 1) });
      expect(up.body.update.plan.status).toBe("shifted");
    });

    it("closes the night in the morning without the model", async () => {
      const { token } = await afternoon();
      const { sleep } = await asleepAt(token, "19:05");
      ctx.openrouter.respond = () => ({ fail: 503 });

      ctx.setNow(utc("06:40", 1));
      const res = await push(token, [ended(sleep, at("06:40", 1))]);

      expect(res.body.update.plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc("19:05"),
        endedAt: utc("06:40", 1),
      });
    });
  });

  describe("a false start", () => {
    it("is no night when the first sleep ends in under 20 minutes", async () => {
      const { token } = await afternoon();
      const { sleep, night } = await asleepAt(token, "19:05");
      expect(night).toMatchObject({ sleepEventId: sleep.id });

      ctx.setNow(utc("19:15"));
      ctx.openrouter.script(say("Up again. Try once more."));
      const up = await push(token, [ended(sleep, at("19:15"))]);

      expect(up.body.update.plan.night).toBeNull();
    });

    it("lets the model call a longer first sleep a nap, by tying it to a nap row", async () => {
      const { token } = await afternoon();
      const { sleep, night } = await asleepAt(token, "18:20");
      expect(night).toMatchObject({ sleepEventId: sleep.id });

      // 19:05: awake after 45 minutes. The night would stay open; the model says it was a nap.
      ctx.setNow(utc("19:05"));
      ctx.openrouter.script(
        calls(
          plan([
            row("nap-5", "nap", at("18:20"), at("18:20"), at("18:20"), "A late nap.", {
              sleepEventId: sleep.id,
            }),
            row("bedtime", "bedtime", at("20:30"), at("20:45"), at("21:00"), "Later tonight."),
          ]),
          reply("That was a nap. Bedtime moves to about 8:45."),
        ),
      );
      const up = await push(token, [ended(sleep, at("19:05"))]);

      expect(up.body.update.plan.night).toBeNull();
    });

    it("is no night when the model deletes the first sleep from chat", async () => {
      const { token } = await afternoon();
      const { sleep } = await asleepAt(token, "19:05");

      ctx.setNow(utc("19:08"));
      ctx.openrouter.script(
        calls(tool("delete_event", { eventId: sleep.id })),
        say("Removed. No sleep yet."),
      );
      const said = await chat(token, "false alarm, he is awake");

      expect(said.body.update.plan.night).toBeNull();
    });

    it("is no night when the first sleep is deleted", async () => {
      const { token } = await afternoon();
      const { sleep } = await asleepAt(token, "19:05");

      ctx.setNow(utc("19:08"));
      ctx.openrouter.script(say("No sleep yet."));
      const gone = await request("DELETE", `/api/events/${sleep.id}`, { token });

      expect(gone.body.update.plan.night).toBeNull();
    });
  });

  describe("wake-ups in the night", () => {
    it("stays the same night through a night feed and the sleep after it", async () => {
      const { token } = await afternoon();
      const { sleep, night } = await asleepAt(token, "19:05");

      ctx.setNow(utc("01:00", 1));
      ctx.openrouter.script(say("A night feed."));
      const awake = await push(token, [
        ended(sleep, at("01:00", 1)),
        event("feed_bottle", at("01:00", 1), { milk: "formula", offeredMl: 120, takenMl: 110 }),
      ]);
      expect(awake.body.update.plan.night).toEqual(night);

      ctx.setNow(utc("01:30", 1));
      ctx.openrouter.script(say("Back to sleep."));
      const again = await push(token, [event("sleep", at("01:30", 1), {})]);
      // Still the night that began at 19:05, with the sleep that began it.
      expect(again.body.update.plan.night).toEqual(night);
      expect(String(ctx.openrouter.chats.at(-1)!.last.content)).not.toContain("Is this the night");
    });

    it("stays open after a wake-up before 5:00 when the plan gives no can-wake time", async () => {
      const { token } = await afternoon();
      const { sleep, night } = await asleepAt(token, "19:05");

      ctx.setNow(utc("04:40", 1));
      ctx.openrouter.script(say("Early. Try to resettle."));
      const up = await push(token, [ended(sleep, at("04:40", 1))]);

      expect(up.body.update.plan.night).toEqual(night);
    });

    it("closes with a wake-up at or after 5:00 when the plan gives no can-wake time", async () => {
      const { token } = await afternoon();
      const { sleep, night } = await asleepAt(token, "19:05");

      ctx.setNow(utc("05:10", 1));
      ctx.openrouter.script(say("Good morning."));
      const up = await push(token, [ended(sleep, at("05:10", 1))]);

      expect(up.body.update.plan.night).toEqual({ ...night, endedAt: utc("05:10", 1) });
    });

    it("stays open after a wake-up before the model's can-wake time", async () => {
      const { token } = await afternoon({ canWakeFrom: at("06:15", 1) });
      const { sleep, night } = await asleepAt(token, "19:05");

      ctx.setNow(utc("05:40", 1));
      ctx.openrouter.script(say("Too early: resettle."));
      const up = await push(token, [ended(sleep, at("05:40", 1))]);

      expect(up.body.update.plan.night).toEqual(night);
    });

    it("closes when the model moves the can-wake time to the early wake-up", async () => {
      const { token } = await afternoon({ canWakeFrom: at("06:15", 1) });
      const { sleep, night } = await asleepAt(token, "19:05");

      // 5:40: the model takes it for the start of the day, says so, and plans the day.
      ctx.setNow(utc("05:40", 1));
      ctx.openrouter.script(
        calls(
          gradient("bedtime", { canWakeFrom: at("05:30", 1) }),
          plan([
            row("nap-1", "nap", at("07:00", 1), at("07:15", 1), at("07:30", 1), "First nap."),
            row("nap-2", "nap", at("09:45", 1), at("10:00", 1), at("10:15", 1), "Second nap."),
            row("nap-3", "nap", at("12:45", 1), at("13:00", 1), at("13:15", 1), "Third nap."),
            row("nap-4", "nap", at("15:45", 1), at("16:00", 1), at("16:15", 1), "A catnap."),
            row("bedtime", "bedtime", at("18:45", 1), at("19:00", 1), at("19:20", 1), "Bedtime."),
          ]),
          reply("An early start today."),
        ),
      );
      const up = await push(token, [ended(sleep, at("05:40", 1))]);

      expect(up.body.update.plan.night).toEqual({ ...night, endedAt: utc("05:40", 1) });
    });

    it("tells the model that the night is still open at an early wake-up, and how to end it", async () => {
      const { token } = await afternoon({ canWakeFrom: at("06:15", 1) });
      const { sleep } = await asleepAt(token, "19:05");

      ctx.setNow(utc("05:40", 1));
      ctx.openrouter.script(say("Too early: resettle."));
      await push(token, [ended(sleep, at("05:40", 1))]);

      const trigger = String(ctx.openrouter.chats.at(-1)!.last.content);
      expect(trigger).toContain(
        "The night is still open: it ends with a wake-up from 6:15. If this is the start of " +
          "the day, set canWakeFrom of the bedtime row to this wake-up or earlier.",
      );
      expect(trigger).not.toContain("This is the morning wake-up");
    });

    it("calls a wake-up the morning's when it ends the night, and only then", async () => {
      const { token } = await afternoon({ canWakeFrom: at("06:15", 1) });
      const { sleep } = await asleepAt(token, "19:05");

      ctx.setNow(utc("06:20", 1));
      ctx.openrouter.script(say("Good morning."));
      await push(token, [ended(sleep, at("06:20", 1))]);

      expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain(
        "This is the morning wake-up: sum up the night in one line, then plan the whole day.",
      );
    });

    it("says neither for a wake-up in the middle of the night", async () => {
      const { token } = await afternoon({ canWakeFrom: at("06:15", 1) });
      const { sleep } = await asleepAt(token, "19:05");

      ctx.setNow(utc("01:00", 1));
      ctx.openrouter.script(say("A night feed."));
      await push(token, [ended(sleep, at("01:00", 1))]);

      const trigger = String(ctx.openrouter.chats.at(-1)!.last.content);
      expect(trigger).toContain("Sleep ended at 1:00");
      expect(trigger).not.toContain("The night is still open");
      expect(trigger).not.toContain("This is the morning wake-up");
    });

    it("does not take the can-wake time of a nap for the end of the night", async () => {
      const { token } = await afternoon({ canWakeFrom: at("06:15", 1) });
      const { sleep, night } = await asleepAt(token, "19:05");

      // 6:20: the morning. The model plans the day and gives the first nap its wake zone.
      ctx.setNow(utc("06:20", 1));
      ctx.openrouter.script(
        calls(
          plan([
            row("nap-1", "nap", at("07:45", 1), at("08:00", 1), at("08:15", 1), "First nap."),
            row("nap-2", "nap", at("10:45", 1), at("11:00", 1), at("11:15", 1), "Second nap."),
            row("nap-3", "nap", at("13:45", 1), at("14:00", 1), at("14:15", 1), "Third nap."),
            row("nap-4", "nap", at("16:30", 1), at("16:45", 1), at("17:00", 1), "A catnap."),
            row("bedtime", "bedtime", at("19:00", 1), at("19:15", 1), at("19:40", 1), "Bedtime."),
          ]),
          gradient("nap-1", { canWakeFrom: at("08:40", 1), shouldWakeBy: at("09:30", 1) }),
          reply("Good morning."),
        ),
      );
      const up = await push(token, [ended(sleep, at("06:20", 1))]);

      expect(up.body.update.plan.night).toEqual({ ...night, endedAt: utc("06:20", 1) });
    });

    it("closes with a wake-up at or after the model's can-wake time", async () => {
      const { token } = await afternoon({ canWakeFrom: at("06:15", 1) });
      const { sleep, night } = await asleepAt(token, "19:05");

      ctx.setNow(utc("06:20", 1));
      ctx.openrouter.script(say("Good morning."));
      const up = await push(token, [ended(sleep, at("06:20", 1))]);

      expect(up.body.update.plan.night).toEqual({ ...night, endedAt: utc("06:20", 1) });
    });
  });

  describe("a wake-up that is corrected", () => {
    const DAY = [
      row("nap-1", "nap", at("07:00", 1), at("07:15", 1), at("07:30", 1), "First nap."),
      row("nap-2", "nap", at("09:45", 1), at("10:00", 1), at("10:15", 1), "Second nap."),
      row("nap-3", "nap", at("12:45", 1), at("13:00", 1), at("13:15", 1), "Third nap."),
      row("nap-4", "nap", at("15:45", 1), at("16:00", 1), at("16:15", 1), "A catnap."),
      row("bedtime", "bedtime", at("18:45", 1), at("19:00", 1), at("19:20", 1), "Bedtime."),
    ];

    it("brings the night back when the wake-up is undone, though the day is planned", async () => {
      // Review of #25, O1.
      const { token } = await afternoon();
      const { sleep, night } = await asleepAt(token, "19:05");
      ctx.setNow(utc("05:30", 1));
      ctx.openrouter.script(calls(plan(DAY), reply("Good morning.")));
      const up = await push(token, [ended(sleep, at("05:30", 1))]);
      expect(up.body.update.plan.night).toMatchObject({ endedAt: utc("05:30", 1) });

      // 5:33: that was a mistake; the sleep goes on.
      ctx.setNow(utc("05:33", 1));
      ctx.openrouter.script(say("Still asleep."));
      const undone = await push(token, [{ ...sleep, endAt: null }]);

      expect(undone.body.update.plan.night).toEqual(night);
    });

    it("corrects the end of the night when the parent edits the wake-up", async () => {
      // Review of #25, O3.
      const { token } = await afternoon();
      const { sleep, night } = await asleepAt(token, "19:05");
      ctx.setNow(utc("06:40", 1));
      ctx.openrouter.script(calls(plan(DAY), reply("Good morning.")));
      await push(token, [ended(sleep, at("06:40", 1))]);

      ctx.setNow(utc("06:50", 1));
      ctx.openrouter.script(say("Noted: awake at 6:10."));
      const edited = await push(token, [ended(sleep, at("06:10", 1))]);

      expect(edited.body.update.plan.night).toEqual({ ...night, endedAt: utc("06:10", 1) });
    });
  });

  it("saves a plan when only the night changes, so a pull shows it", async () => {
    const { token } = await afternoon();
    const { sleep } = await asleepAt(token, "19:05");
    const before = await plans();

    // The morning wake-up: the model only says good morning.
    ctx.setNow(utc("06:40", 1));
    ctx.openrouter.script(say("Good morning."));
    await push(token, [ended(sleep, at("06:40", 1))]);

    const after = await plans();
    expect(after).toHaveLength(before.length + 1);
    expect(after.at(-1)!.rows).toEqual(before.at(-1)!.rows);
    expect(after.at(-1)!.status).toBe(before.at(-1)!.status);
    expect((await pulled(token)).plan.night).toMatchObject({ endedAt: utc("06:40", 1) });
  });

  it("saves no new plan when nothing about the night changes", async () => {
    const { token } = await afternoon();
    await asleepAt(token, "19:05");
    const before = await plans();

    ctx.setNow(utc("19:40"));
    ctx.openrouter.script(say("Sleeping."));
    await push(token, [event("stir", at("19:40"), { level: "stirring" })]);

    expect(await plans()).toHaveLength(before.length);
  });

  it("saves no plan only to remember that a sleep is a nap", async () => {
    // 16:50 is too far from the bedtime row to be tied to it, and the model only talks.
    const { token } = await afternoon();
    const before = await plans();

    ctx.setNow(utc("16:50"));
    ctx.openrouter.script(say("A catnap."));
    const res = await push(token, [event("sleep", at("16:50"), {})]);

    expect(res.body.update.plan).toMatchObject({ id: before.at(-1)!.id, night: null });
    expect(await plans()).toHaveLength(before.length);
  });

  it("keeps last night, closed, in the plans of the day after", async () => {
    const { token } = await afternoon();
    const { sleep } = await asleepAt(token, "19:05");
    ctx.setNow(utc("06:40", 1));
    ctx.openrouter.script(say("Good morning."));
    await push(token, [ended(sleep, at("06:40", 1))]);

    // A nap of the next day: the day view stays, and last night is still on record.
    ctx.setNow(utc("08:30", 1));
    ctx.openrouter.script(say("First nap."));
    const firstNap = event("sleep", at("08:30", 1), {});
    const nap = await push(token, [firstNap]);

    expect(nap.body.update.plan.night).toEqual({
      sleepEventId: sleep.id,
      startedAt: utc("19:05"),
      endedAt: utc("06:40", 1),
    });
    // The model sees it as over.
    expect(ctx.openrouter.chats.at(-1)!.context.night).toEqual({
      open: false,
      sleepEventId: sleep.id,
      startedAt: at("19:05"),
      endedAt: at("06:40", 1),
    });

    // The end of that nap is not a morning wake-up.
    ctx.setNow(utc("09:20", 1));
    ctx.openrouter.script(say("A good nap."));
    await push(token, [ended(firstNap, at("09:20", 1))]);
    const trigger = String(ctx.openrouter.chats.at(-1)!.last.content);
    expect(trigger).toContain("Sleep ended at 9:20");
    expect(trigger).not.toContain("morning wake-up");
  });
});
