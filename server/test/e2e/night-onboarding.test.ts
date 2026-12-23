/**
 * LUL-121: onboarding in the night (18:00 to 05:59 on the phone). The app's back-fill step
 * writes ordinary events through the event push and then asks for the first plan
 * (`POST /api/plan`, reason "onboarding"). There is no new API:
 *
 * - "Asleep for the night": one open sleep from the bedtime the parent gave.
 * - "Awake in the night": one ended sleep from bedtime to the wake-up. Nothing is open.
 * - "Not in bed yet": nothing for the night; today's naps as today.
 * - "Up for the day": last night as an ended sleep, as in the day flow.
 * - "Last feed" (optional): a feed event with no details, possibly at now.
 *
 * The first plan made from those events must be a plan of the night: the night is open, the
 * night in progress has its own row with the morning wake, and nothing is planned before that
 * morning (no bedtime, no nap). The model is the scripted stub; where it plans the night as a
 * day, the server asks it once and then repairs the plan itself.
 */
import { and, eq, isNull } from "drizzle-orm";
import { describe, expect, it, vi } from "vitest";

import { event as eventTable, llmCall } from "@/lib/db/schema";
import { messageText } from "@/lib/llm/cache";
import { loadContext } from "@/lib/planner/context";
import { opensNightByClock } from "@/lib/planner/night";
import { dailySummary, dayState, isNightSleep } from "@/lib/planner/summaries";

import { request, setupApi, type ApiTestContext } from "../harness";
import { calls, type ChatCall, type Step } from "../openrouter-mock";
import {
  at,
  DAY,
  event,
  gradient,
  plan,
  push,
  reply,
  row,
  TIME_ZONE,
  utc,
  type TestEvent,
} from "../planner-helpers";

const MIN = 60_000;
const HOUR = 60 * MIN;
const CAP = { "X-Lull-Caps": "open-sleep-ask" };

interface Row {
  id: string;
  kind: string;
  earliest: string;
  likely: string;
  latest: string;
  why?: string;
  dueNow?: boolean;
  sleepEventId?: string;
  gradient?: Record<string, string | undefined>;
}

const ms = (iso: string) => Date.parse(iso);
const bornDaysAgo = (days: number): string =>
  new Date(Date.parse(`${DAY}T00:00:00Z`) - days * 86_400_000).toISOString().slice(0, 10);
const sleepRows = (rows: Row[]): Row[] =>
  rows.filter((r) => r.kind === "nap" || r.kind === "bedtime").sort((a, b) => ms(a.likely) - ms(b.likely));
const feedRows = (rows: Row[]): Row[] =>
  rows.filter((r) => r.kind === "feed").sort((a, b) => ms(a.likely) - ms(b.likely));
/** A sleep row that has not started: no sleep event is tied to it. */
const unstarted = (rows: Row[]): Row[] => sleepRows(rows).filter((r) => !r.sleepEventId);
/** Words the first plan's line must not hold in the night: a bedtime or a nap to come. */
const DAY_WORDS = /\b(?:bedtime|nap)\b/i;

/** What the plan request tells the model when it makes the first plan itself. */
const DAY_TRIGGER =
  "Trigger: This is the first plan for this baby. The parent has logged what happened today. Plan the " +
  "rest of the day and the night, and give the next sleep its put-down zone.";
const NIGHT_TRIGGER =
  "Trigger: This is the first plan for this baby, and it is made in the night: the night is in progress. " +
  "Keep the bedtime row tied to the night's sleep and give it its morning wake zone. Plan nothing " +
  "before the morning wake: no bedtime and no nap. Then plan the day from the morning wake.";

/** The morning of the scenario day, as a compliant model plans it for the night in progress. */
const MORNING = { canWakeFrom: at("06:00"), shouldWakeBy: at("06:45"), mustWakeBy: at("07:30") };
/** The day after that morning: three naps and the next evening's bedtime. */
const NEXT_DAY = [
  row("nap-1", "nap", at("08:20"), at("08:30"), at("08:50"), "About 1 h 45 min after the morning wake.", { durationMin: 80 }),
  row("nap-2", "nap", at("11:30"), at("11:45"), at("12:05"), "Midday nap.", { durationMin: 90 }),
  row("nap-3", "nap", at("15:00"), at("15:15"), at("15:35"), "Afternoon nap.", { durationMin: 60 }),
];
/** The night in progress as its own row: it started when the sleep did. */
const nightRow = (sleep: TestEvent, id = "bedtime") =>
  row(id, "bedtime", sleep.startAt, sleep.startAt, sleep.startAt, "Asleep for the night.", {
    sleepEventId: sleep.id,
  });

/** The model plans the night as a night: the night's row with its morning wake, then the day. */
const nightPlan = (sleep: TestEvent, line = "Asleep since 8:00 PM. Morning wake around 6:45 AM."): Step[] => [
  calls(plan([nightRow(sleep), ...NEXT_DAY], line), gradient("bedtime", MORNING), reply(line)),
];

/** Everything a model call was sent after its opening message: the tool results with the server's check. */
const toolResults = (call: ChatCall): string =>
  call.body.messages
    .filter((message) => message.role === "tool")
    .map((message) => messageText(message.content))
    .join("\n");

async function validations(ctx: ApiTestContext, familyId: string): Promise<string[]> {
  const logged = await ctx.db
    .select({ validation: llmCall.validation })
    .from(llmCall)
    .where(eq(llmCall.familyId, familyId));
  return logged.map((entry) => entry.validation ?? "").filter((text) => text !== "");
}

async function storedEvents(ctx: ApiTestContext, babyId: string) {
  return ctx.db
    .select()
    .from(eventTable)
    .where(and(eq(eventTable.babyId, babyId), isNull(eventTable.deletedAt)));
}

/**
 * The back-fill step: the events are pushed, then the first plan is asked for. The push has
 * just made the plan, so the second request answers with it, without another model call.
 */
async function backfill(
  ctx: ApiTestContext,
  token: string,
  now: string,
  events: TestEvent[],
  steps: Step[],
) {
  ctx.setNow(now);
  ctx.openrouter.script(...steps);
  const pushed = events.length > 0 ? await push(token, events) : null;
  if (pushed) expect(pushed.status).toBe(200);
  const first = await request("POST", "/api/plan", { token, body: { reason: "onboarding" } });
  expect(first.status).toBe(200);
  expect(ctx.openrouter.pending()).toBe(0);
  return {
    pushed,
    first,
    plan: first.body.plan as { status: string; note?: string | null; night: unknown; dayStart?: string | null; rows: Row[] },
    statusLine: (first.body.statusLine ?? null) as string | null,
  };
}

/** The rules of the first plan in the night, for an open night whose sleep is `sleepId`. */
function expectNightPlan(rows: Row[], sleepId: string) {
  const sleeps = sleepRows(rows);
  // The first sleep item is the night in progress, with the expected morning wake.
  const first = sleeps[0]!;
  expect(first).toMatchObject({ kind: "bedtime", sleepEventId: sleepId });
  const morning = first.gradient?.shouldWakeBy ?? first.gradient?.canWakeFrom;
  expect(morning, "the night's row has a morning wake").toBeDefined();
  expect(ms(morning!)).toBeGreaterThanOrEqual(ms(utc("05:00")));
  expect(ms(morning!)).toBeLessThanOrEqual(ms(utc("09:00")));
  // No bedtime for tonight and no nap before that morning wake.
  expect(unstarted(rows).filter((r) => ms(r.likely) < ms(morning!)).map((r) => r.id)).toEqual([]);
  expect(sleeps.filter((r) => r.kind === "bedtime" && r.sleepEventId)).toHaveLength(1);
  return morning!;
}

describe("LUL-121 case 1: 03:15, asleep for the night since 8:00 PM", () => {
  const ctx = setupApi();
  const NOW = utc("03:15");
  const open = () => event("sleep", at("20:00", -1), {}, null);

  it("the night is open, and the first sleep item is the expected morning wake", async () => {
    const session = await ctx.signInReady();
    const sleep = open();
    const { pushed, plan: made, statusLine } = await backfill(ctx, session.token, NOW, [sleep], nightPlan(sleep));

    // One model call: the push made the plan, and the plan request answered with it.
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(made.status).toBe("fresh");
    expect(made.night).toEqual({ sleepEventId: sleep.id, startedAt: utc("20:00", -1) });
    expect(pushed!.body.update.plan.night).toEqual(made.night);
    const morning = expectNightPlan(made.rows, sleep.id);
    expect(morning).toBe(utc("06:45"));
    // The line of the first plan names no bedtime and no nap.
    expect(statusLine).toBe("Asleep since 8:00 PM. Morning wake around 6:45 AM.");
    expect(statusLine).not.toMatch(DAY_WORDS);
    // The day after the morning wake is the model's, untouched.
    expect(unstarted(made.rows).map((r) => r.id)).toEqual(["nap-1", "nap-2", "nap-3"]);
    expect((await validations(ctx, session.family.id)).join(";")).not.toMatch(/bounds|night_/);
  });

  it("takes a plan of the night alone, with no nap yet: the day is planned at the morning wake", async () => {
    const session = await ctx.signInReady();
    const sleep = open();
    const line = "Asleep since 8:00 PM. Morning wake around 6:45 AM.";
    const { plan: made } = await backfill(ctx, session.token, NOW, [sleep], [
      calls(plan([nightRow(sleep)], line), gradient("bedtime", MORNING), reply(line)),
    ]);

    // Not sent back and not flagged for "no day sleep": it is the night.
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(made.status).toBe("fresh");
    expect(made.note ?? null).toBeNull();
    expect(made.rows.map((r) => r.id)).toEqual(["bedtime"]);
    expectNightPlan(made.rows, sleep.id);
  });

  it("tells the model that the night is open, though no plan is in force yet", async () => {
    const session = await ctx.signInReady();
    const sleep = open();
    await backfill(ctx, session.token, NOW, [sleep], nightPlan(sleep));

    const context = ctx.openrouter.chats[0]!.context;
    expect(context.currentPlan).toBeNull();
    expect(context.state).toMatchObject({ asleep: true, sleepEventId: sleep.id });
    expect(context.night).toMatchObject({ open: true, sleepEventId: sleep.id });
    expect(context.night.startedAt).toContain("T20:00");
    // It is not the day yet: no morning wake, no nap.
    expect(context.today.morningWake).toBeUndefined();
    expect(context.today.napsSoFar).toBe(0);
  });

  it("sends back a plan with a bedtime tonight and a nap before the morning, once", async () => {
    const session = await ctx.signInReady();
    const sleep = open();
    const asDay = plan(
      [
        row("nap-0", "nap", at("03:40"), at("03:50"), at("04:10"), "A short nap now."),
        row("bedtime", "bedtime", at("04:30"), at("04:45"), at("05:00"), "Bedtime tonight."),
        ...NEXT_DAY,
      ],
      "Next nap around 3:50 AM. Bedtime around 4:45 AM tonight.",
    );
    const { plan: made, statusLine } = await backfill(ctx, session.token, NOW, [sleep], [
      calls(asDay, reply("Planned.")),
      // The model fixes what the check named: the night's row with its morning, and no nap.
      ...nightPlan(sleep),
    ]);

    expect(ctx.openrouter.chats).toHaveLength(2);
    const check = toolResults(ctx.openrouter.chats[1]!);
    expect(check).toContain("The night is in progress");
    expect(check).toContain("nap-0");
    expect(check).toContain("bedtime");
    expect((await validations(ctx, session.family.id)).some((v) => /bounds: .*night/.test(v))).toBe(true);
    expect(made.status).toBe("fresh");
    expect(made.note ?? null).toBeNull();
    expectNightPlan(made.rows, sleep.id);
    expect(made.rows.map((r) => r.id)).not.toContain("nap-0");
    // The line written for the plan that was sent back is gone; the new one stands.
    expect(statusLine).toBe("Asleep since 8:00 PM. Morning wake around 6:45 AM.");
  });

  it("repairs the plan itself when the model sends the same plan again", async () => {
    const session = await ctx.signInReady();
    const sleep = open();
    const asDay = plan(
      [
        row("nap-0", "nap", at("03:40"), at("03:50"), at("04:10"), "A short nap now."),
        row("bedtime", "bedtime", at("04:30"), at("04:45"), at("05:00"), "Bedtime tonight."),
        ...NEXT_DAY,
      ],
      "Next nap around 3:50 AM. Bedtime around 4:45 AM tonight.",
    );
    const { plan: made, statusLine } = await backfill(ctx, session.token, NOW, [sleep], [
      calls(asDay, reply("Next nap around 3:50 AM.")),
      calls(asDay, reply("Next nap around 3:50 AM.")),
    ]);

    expect(ctx.openrouter.chats).toHaveLength(2);
    // Not flagged: the parent reads no warning for something the server put right.
    expect(made.status).toBe("fresh");
    expect(made.note ?? null).toBeNull();
    expect(made.night).toEqual({ sleepEventId: sleep.id, startedAt: utc("20:00", -1) });
    expectNightPlan(made.rows, sleep.id);
    // The nap before the morning is gone; the bedtime "tonight" is the night in progress.
    expect(made.rows.map((r) => r.id)).not.toContain("nap-0");
    expect(unstarted(made.rows).map((r) => r.id)).toEqual(["nap-1", "nap-2", "nap-3"]);
    // The line that named the nap and the bedtime is not shown.
    expect(statusLine === null || !DAY_WORDS.test(statusLine)).toBe(true);
    expect((await validations(ctx, session.family.id)).some((v) => /night_rows_fixed/.test(v))).toBe(true);
    // A pull reads the same plan.
    const pulled = await request("GET", "/api/plan", { token: session.token });
    expect(pulled.body.plan.rows).toEqual(made.rows);
    expect(pulled.body.statusLine ?? null).toBe(statusLine);
  });

  it("gives the night its own row when the model plans only the day after it", async () => {
    const session = await ctx.signInReady();
    const sleep = open();
    const dayOnly = plan(
      [...NEXT_DAY, row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime.")],
      "First nap around 8:30 AM.",
    );
    const { plan: made } = await backfill(ctx, session.token, NOW, [sleep], [
      calls(dayOnly, reply("First nap around 8:30 AM.")),
      calls(dayOnly, reply("First nap around 8:30 AM.")),
    ]);

    expect(made.status).toBe("fresh");
    const morning = expectNightPlan(made.rows, sleep.id);
    // The server's own estimate: the shortest usual night of the age (10 h at 14 weeks), never
    // before 5:00. Only canWakeFrom: a guess of the server sends no "wake him" prompt.
    expect(morning).toBe(utc("06:00"));
    expect(sleepRows(made.rows)[0]!.gradient).toEqual({ canWakeFrom: utc("06:00"), ladder: [] });
    // The model's day stays, with the bedtime of the evening after it.
    expect(unstarted(made.rows).map((r) => [r.id, r.likely])).toEqual([
      ["nap-1", utc("08:30")],
      ["nap-2", utc("11:45")],
      ["nap-3", utc("15:15")],
      ["bedtime", utc("19:15")],
    ]);
    expect(new Set(made.rows.map((r) => r.id)).size).toBe(made.rows.length);
  });

  it("makes the plan of the night also when the push's call failed and the plan request plans", async () => {
    const session = await ctx.signInReady();
    const sleep = open();
    ctx.setNow(NOW);
    // LUL-119: the failure outlasts the one quick retry of the turn.
    ctx.openrouter.script({ fail: 500 }, { fail: 500 });
    await push(session.token, [sleep]);
    ctx.setNow(utc("03:16"));
    ctx.openrouter.script(...nightPlan(sleep));
    const first = await request("POST", "/api/plan", { token: session.token, body: { reason: "onboarding" } });

    expect(first.status).toBe(200);
    expect(first.body.plan.night).toEqual({ sleepEventId: sleep.id, startedAt: utc("20:00", -1) });
    expectNightPlan(first.body.plan.rows, sleep.id);
    expect(ctx.openrouter.chats.at(-1)!.context.night).toMatchObject({ open: true });
    // The plan request plans in the night: its trigger says so, to save a correction round.
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain(NIGHT_TRIGGER);
    expect(ctx.openrouter.chats).toHaveLength(3);
  });

  it("the morning Home (07:30) reads the open night from the server, so the app shows Woke up", async () => {
    const session = await ctx.signInReady();
    const sleep = open();
    await backfill(ctx, session.token, NOW, [sleep], nightPlan(sleep));

    ctx.setNow(utc("07:30"));
    const pulled = await request("GET", "/api/plan", { token: session.token });
    expect(pulled.body.plan.night).toEqual({ sleepEventId: sleep.id, startedAt: utc("20:00", -1) });
    const sync = await request("GET", "/api/sync", { token: session.token });
    expect(sync.body.update.plan.night).toEqual(pulled.body.plan.night);
    const context = await loadContext(ctx.db, session.family.id, ctx.now(), session.baby.id);
    expect(context.day.openSleep?.id).toBe(sleep.id);
    expect(context.day.dayStart).toBeNull();
    expect(ctx.openrouter.chats).toHaveLength(1);

    // Woke up at 07:30 ends the sleep and the night, and the day starts from it.
    ctx.openrouter.script(calls(plan(NEXT_DAY, "Good morning. First nap around 9:15 AM."), reply("Good morning.")));
    const woke = await push(session.token, [{ ...sleep, endAt: at("07:30") }]);
    expect(woke.body.update.plan.night).toEqual({
      sleepEventId: sleep.id,
      startedAt: utc("20:00", -1),
      endedAt: utc("07:30"),
    });
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("This is the morning wake-up");
  });
});

describe("LUL-121 case 2: a second sleep start at 04:27 while the night's sleep is open", () => {
  const ctx = setupApi();

  it("is refused with 409 open_sleep for a new build: no second open sleep, and the plan stays", async () => {
    const session = await ctx.signInReady();
    const sleep = event("sleep", at("20:00", -1), {}, null);
    const { plan: made } = await backfill(ctx, session.token, utc("03:15"), [sleep], nightPlan(sleep));

    ctx.setNow(utc("04:27"));
    const second = await request("POST", "/api/events", {
      token: session.token,
      body: { events: [event("sleep", at("04:27"), {}, null)] },
      headers: CAP,
    });

    expect(second.status).toBe(409);
    expect(second.body.error.code).toBe("open_sleep");
    expect(second.body.openSleep).toMatchObject({
      id: sleep.id,
      start: utc("20:00", -1),
      isNight: true,
      expectedWakeAt: utc("06:45"),
    });
    const sleeps = (await storedEvents(ctx, session.baby.id)).filter((e) => e.type === "sleep");
    expect(sleeps).toHaveLength(1);
    expect(sleeps[0]!.endAt).toBeNull();
    // No model call, no new plan, no auto-close.
    expect(ctx.openrouter.chats).toHaveLength(1);
    const pulled = await request("GET", "/api/plan", { token: session.token });
    expect(pulled.body.plan.rows).toEqual(made.rows);
    expect(pulled.body.plan.night).toEqual(made.night);
  });
});

describe("LUL-121 case 3: 03:15, awake in the night after a sleep from 8:00 PM to 3:05 AM", () => {
  const ctx = setupApi();
  const NOW = utc("03:15");
  const ended = () => event("sleep", at("20:00", -1), {}, at("03:05"));
  /** The night's row tied to the sleep that began it, though that sleep has ended. */
  const wakingPlan = (sleep: TestEvent, line = "A night waking. Back to sleep soon; morning around 6:45 AM."): Step[] => [
    calls(plan([nightRow(sleep), ...NEXT_DAY], line), gradient("bedtime", MORNING), reply(line)),
  ];

  it("the 3:05 wake does not close the night, and the model is told it is a night waking", async () => {
    const session = await ctx.signInReady();
    const sleep = ended();
    const { plan: made, statusLine } = await backfill(ctx, session.token, NOW, [sleep], wakingPlan(sleep));

    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(made.status).toBe("fresh");
    // Open: no endedAt. It closes with a wake from canWakeFrom (06:00 here), or from 5:00.
    expect(made.night).toEqual({ sleepEventId: sleep.id, startedAt: utc("20:00", -1) });
    expect(made.dayStart ?? null).toBeNull();
    expectNightPlan(made.rows, sleep.id);
    expect(statusLine).not.toMatch(DAY_WORDS);
    // A night waking is not the start of a wake window: the plan is not sent back or flagged
    // because the first nap is hours after 3:05.
    expect((await validations(ctx, session.family.id)).join(";")).not.toMatch(/bounds|night_/);

    const call = ctx.openrouter.chats[0]!;
    expect(call.context.night).toMatchObject({ open: true, sleepEventId: sleep.id });
    expect(call.context.state).toMatchObject({ asleep: false });
    expect(call.context.today.morningWake).toBeUndefined();
    // The trigger does not call the 3:05 wake the morning's.
    expect(String(call.last.content)).toContain("Sleep ended at 3:05");
    expect(String(call.last.content)).not.toContain("morning wake-up");
  });

  it("refuses a nap or day items before the morning wake, and repairs a plan that keeps them", async () => {
    const session = await ctx.signInReady();
    const sleep = ended();
    const asDay = plan(
      [
        row("nap-0", "nap", at("04:30"), at("04:40"), at("04:55"), "First nap of the day."),
        ...NEXT_DAY,
        row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime."),
      ],
      "Next nap around 4:40 AM.",
    );
    const { plan: made, statusLine } = await backfill(ctx, session.token, NOW, [sleep], [
      calls(asDay, reply("Next nap around 4:40 AM.")),
      calls(asDay, reply("Next nap around 4:40 AM.")),
    ]);

    expect(toolResults(ctx.openrouter.chats[1]!)).toContain("The night is in progress");
    expect(made.status).toBe("fresh");
    expect(made.note ?? null).toBeNull();
    expect(made.night).toEqual({ sleepEventId: sleep.id, startedAt: utc("20:00", -1) });
    expectNightPlan(made.rows, sleep.id);
    expect(made.rows.map((r) => r.id)).not.toContain("nap-0");
    expect(statusLine === null || !DAY_WORDS.test(statusLine)).toBe(true);
  });

  it("the plan request's trigger says it is the night for a night waking too", async () => {
    const session = await ctx.signInReady();
    const sleep = ended();
    ctx.setNow(NOW);
    // LUL-119: the failure outlasts the one quick retry of the turn.
    ctx.openrouter.script({ fail: 500 }, { fail: 500 });
    await push(session.token, [sleep]);
    ctx.setNow(utc("03:16"));
    ctx.openrouter.script(...wakingPlan(sleep));
    const first = await request("POST", "/api/plan", { token: session.token, body: { reason: "onboarding" } });

    expect(first.status).toBe(200);
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain(NIGHT_TRIGGER);
    expect(first.body.plan.night).toEqual({ sleepEventId: sleep.id, startedAt: utc("20:00", -1) });
    expectNightPlan(first.body.plan.rows, sleep.id);
    expect(ctx.openrouter.chats).toHaveLength(3);
  });

  it("a sleep started at 04:27 is part of the night, not a nap", async () => {
    const session = await ctx.signInReady();
    const sleep = ended();
    const { plan: made } = await backfill(ctx, session.token, NOW, [sleep], wakingPlan(sleep));

    ctx.setNow(utc("04:27"));
    const back = event("sleep", at("04:27"), {}, null);
    ctx.openrouter.script(calls(reply("Back asleep.")));
    const pushed = await request("POST", "/api/events", {
      token: session.token,
      body: { events: [back] },
      headers: CAP,
    });

    // Nothing is open, so the new build's cap does not refuse it.
    expect(pushed.status).toBe(200);
    // The same night, with the sleep that began it: the 04:27 sleep opens no night of its own.
    expect(pushed.body.update.plan.night).toEqual(made.night);
    const call = ctx.openrouter.chats.at(-1)!;
    expect(String(call.last.content)).toContain("Sleep started at 4:27");
    expect(String(call.last.content)).not.toContain("Is this the night");
    expect(call.context.night).toMatchObject({ open: true, sleepEventId: sleep.id });
    expect(call.context.today.napsSoFar).toBe(0);
    // Both clock rules call a 04:27 start night sleep.
    expect(isNightSleep(new Date(utc("04:27")), TIME_ZONE)).toBe(true);
    expect(opensNightByClock(new Date(utc("04:27")), null, TIME_ZONE)).toBe(true);
    // No nap row took the sleep.
    expect(sleepRows(pushed.body.update.plan.rows).filter((r) => r.kind === "nap" && r.sleepEventId)).toEqual([]);

    // The morning: woke at 06:50. The night ends there, and History's summary has it as one
    // night with one waking and no nap.
    ctx.setNow(utc("06:50"));
    ctx.openrouter.script(calls(plan(NEXT_DAY, "Good morning."), reply("Good morning.")));
    const woke = await push(session.token, [{ ...back, endAt: at("06:50") }]);
    expect(woke.body.update.plan.night).toEqual({
      sleepEventId: sleep.id,
      startedAt: utc("20:00", -1),
      endedAt: utc("06:50"),
    });
    const context = await loadContext(ctx.db, session.family.id, ctx.now(), session.baby.id);
    expect(context.yesterday).toMatchObject({
      nightSleepMin: 7 * 60 + 5 + 2 * 60 + 23,
      nightWakings: 1,
      longestStretchMin: 7 * 60 + 5,
    });
    expect(context.today).toMatchObject({ napCount: 0, daySleepMin: 0 });
    expect(context.day.dayStart?.toISOString()).toBe(utc("06:50"));
    expect(context.day.napsToday).toEqual([]);
  });

  it("the summaries count the 04:27 sleep as night sleep while it is still going", async () => {
    const session = await ctx.signInReady();
    const sleep = ended();
    await backfill(ctx, session.token, NOW, [sleep], wakingPlan(sleep));
    ctx.setNow(utc("04:27"));
    ctx.openrouter.script(calls(reply("Back asleep.")));
    await push(session.token, [event("sleep", at("04:27"), {}, null)]);

    ctx.setNow(utc("04:40"));
    const context = await loadContext(ctx.db, session.family.id, ctx.now(), session.baby.id);
    expect(dayState(context.events, ctx.now(), TIME_ZONE, null).napsToday).toEqual([]);
    expect(context.day.napsToday).toEqual([]);
    expect(context.day.dayStart).toBeNull();
    expect(dailySummary(context.events, DAY, TIME_ZONE).napCount).toBe(0);
  });
});

describe("LUL-121 case 4: 21:00, not in bed yet", () => {
  const ctx = setupApi();
  const NAPS = () => [
    event("sleep", at("09:30"), {}, at("11:00")),
    event("sleep", at("13:10"), {}, at("14:30")),
    event("sleep", at("16:45"), {}, at("17:50")),
  ];
  const TONIGHT = row("bedtime", "bedtime", at("21:10"), at("21:20"), at("21:40"), "A late bedtime tonight.");

  it("the plan includes tonight's bedtime, as today", async () => {
    const session = await ctx.signInReady();
    const { plan: made, statusLine } = await backfill(ctx, session.token, utc("21:00"), NAPS(), [
      calls(
        plan([TONIGHT], "Bedtime around 9:20 PM."),
        gradient("bedtime", { idealDown: at("21:20"), mustDownBy: at("21:40") }),
        reply("Bedtime around 9:20 PM."),
      ),
    ]);

    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(made.night).toBeNull();
    expect(unstarted(made.rows).map((r) => [r.id, r.likely])).toEqual([["bedtime", utc("21:20")]]);
    expect(statusLine).toBe("Bedtime around 9:20 PM.");
    expect(ctx.openrouter.chats[0]!.context.night).toBeNull();
    expect((await validations(ctx, session.family.id)).join(";")).not.toMatch(/night_/);
  });

  it("with no naps entered, a plan of tonight's bedtime alone is not sent back or flagged", async () => {
    // 20 minutes to bedtime: no nap could fit, so "no day sleep" is not raised.
    const session = await ctx.signInReady();
    const { plan: made, statusLine } = await backfill(ctx, session.token, utc("21:00"), [], [
      calls(plan([TONIGHT], "Bedtime around 9:20 PM."), reply("Bedtime around 9:20 PM.")),
    ]);

    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(made.status).toBe("fresh");
    expect(made.note ?? null).toBeNull();
    expect(made.night).toBeNull();
    expect(unstarted(made.rows).map((r) => r.id)).toEqual(["bedtime"]);
    expect(statusLine).toBe("Bedtime around 9:20 PM.");
    expect((await validations(ctx, session.family.id)).join(";")).not.toMatch(/bounds|night_/);
    // Not in bed yet is not a night in progress: the trigger is the day's.
    const asked = String(ctx.openrouter.chats[0]!.last.content);
    expect(asked).toContain(DAY_TRIGGER);
    expect(asked).not.toContain("made in the night");
  });

  it("at 14:00 with no naps, a plan of bedtime alone is still sent back and flagged", async () => {
    const session = await ctx.signInReady();
    const bedtime = row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime.");
    const { plan: made } = await backfill(ctx, session.token, utc("14:00"), [], [
      calls(plan([bedtime], "Bedtime around 7:15 PM."), reply("Bedtime around 7:15 PM.")),
      calls(reply("Bedtime around 7:15 PM.")),
    ]);

    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(made.status).toBe("flagged");
    expect((await validations(ctx, session.family.id)).some((v) => /bounds: .*no_day_sleep/.test(v))).toBe(true);
  });
});

describe("LUL-121 case 5: 05:30, up for the day after a night from 7:30 PM to 5:20 AM", () => {
  const ctx = setupApi();
  const DAY_PLAN = [
    row("nap-1", "nap", at("06:50"), at("07:00"), at("07:20"), "About 1 h 40 min after the wake."),
    row("nap-2", "nap", at("10:15"), at("10:30"), at("10:50"), "Mid-morning nap."),
    row("nap-3", "nap", at("13:45"), at("14:00"), at("14:20"), "Afternoon nap."),
    row("bedtime", "bedtime", at("18:45"), at("19:00"), at("19:20"), "An early bedtime after an early start."),
  ];

  it("the plan starts the day from 5:20", async () => {
    const session = await ctx.signInReady();
    const night = event("sleep", at("19:30", -1), {}, at("05:20"));
    const { plan: made } = await backfill(ctx, session.token, utc("05:30"), [night], [
      calls(
        plan(DAY_PLAN, "Up at 5:20 AM. First nap around 7:00 AM."),
        gradient("nap-1", { cueFrom: at("06:50"), idealDown: at("07:00"), mustDownBy: at("07:20") }),
        reply("First nap around 7:00 AM."),
      ),
    ]);

    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(made.status).toBe("fresh");
    // Last night is closed by the 5:20 wake, and the day counts from it.
    expect(made.night).toEqual({ sleepEventId: night.id, startedAt: utc("19:30", -1), endedAt: utc("05:20") });
    expect(made.dayStart).toBe(utc("05:20"));
    // The day is the model's, untouched: the night's guard does not run for a night that is over.
    expect(made.rows.map((r) => [r.id, r.likely])).toEqual(
      DAY_PLAN.map((r) => [r.id, new Date(r.likely).toISOString()]),
    );
    const call = ctx.openrouter.chats[0]!;
    expect(call.context.today.morningWake).toContain("T05:20");
    expect(call.context.state).toMatchObject({ asleep: false });
    expect(String(call.last.content)).toContain("This is the morning wake-up");
    expect((await validations(ctx, session.family.id)).join(";")).not.toMatch(/bounds|night_/);
  });

  it("a wake before 5:00 with Up for the day (day_start) starts the day too", async () => {
    const session = await ctx.signInReady();
    const night = event("sleep", at("19:30", -1), {}, at("04:40"));
    const early = DAY_PLAN.map((r) => (r.id === "nap-1" ? { ...r, earliest: at("06:10"), likely: at("06:20"), latest: at("06:40") } : r));
    const { plan: made } = await backfill(
      ctx,
      session.token,
      utc("04:50"),
      [night, event("day_start", at("04:40"), {})],
      [calls(plan(early, "Up at 4:40 AM. First nap around 6:20 AM."), reply("First nap around 6:20 AM."))],
    );

    expect(made.night).toEqual({ sleepEventId: night.id, startedAt: utc("19:30", -1), endedAt: utc("04:40") });
    expect(made.dayStart).toBe(utc("04:40"));
    expect(made.rows.map((r) => r.id)).toEqual(early.map((r) => r.id));
    expect((await validations(ctx, session.family.id)).join(";")).not.toMatch(/bounds|night_/);
  });
});

describe("LUL-121 cases 6 and 7: a 2-week-old asleep at 02:00", () => {
  const ctx = setupApi();
  const NOW = utc("02:00");
  const open = () => event("sleep", at("21:30", -1), {}, null);
  const NEWBORN_MORNING = { canWakeFrom: at("06:00"), shouldWakeBy: at("06:30"), mustWakeBy: at("07:30") };
  const newbornNight = (sleep: TestEvent): unknown[] => [
    nightRow(sleep),
    row("nap-1", "nap", at("07:20"), at("07:30"), at("07:50"), "Short wake windows at this age.", { durationMin: 60 }),
    row("nap-2", "nap", at("09:20"), at("09:30"), at("09:50"), "Another nap.", { durationMin: 60 }),
  ];
  const LINE = "Asleep since 9:30 PM. Morning around 6:30 AM.";
  const sleepsOnly = (sleep: TestEvent): Step[] => [
    calls(plan(newbornNight(sleep), LINE), gradient("bedtime", NEWBORN_MORNING), reply(LINE)),
  ];
  /** With a feed logged the model is asked once for feeds, and still plans none. */
  const sleepsOnlyAfterLoggedFeed = (sleep: TestEvent): Step[] => [...sleepsOnly(sleep), calls(reply(LINE))];
  const isOverdue = (r: Row) => r.why?.startsWith("No feed logged since") === true;

  it("case 6: night feeds follow the night spacing from the 1:10 AM feed, with no overdue line", async () => {
    const session = await ctx.signInReady({ birthDate: bornDaysAgo(14) });
    const sleep = open();
    const feed = event("feed_breast", at("01:10"), {});
    const { plan: made, statusLine } = await backfill(ctx, session.token, NOW, [sleep, feed], sleepsOnlyAfterLoggedFeed(sleep));

    expect(made.status).toBe("fresh");
    expectNightPlan(made.rows, sleep.id);
    const feeds = feedRows(made.rows);
    // 0-14 days: every 3 h at night, counted from the feed the parent entered.
    expect(feeds[0]!.likely).toBe(utc("04:10"));
    expect(feeds.every((r) => ms(r.likely) > ms(NOW))).toBe(true);
    const times = [utc("01:10"), ...feeds.map((r) => r.likely)];
    for (let i = 1; i < times.length; i += 1) {
      expect((ms(times[i]!) - ms(times[i - 1]!)) / MIN, `gap before ${times[i]}`).toBeLessThanOrEqual(180);
    }
    // The overdue row does not fire for the feed just entered.
    expect(made.rows.filter(isOverdue)).toEqual([]);
    expect(made.rows.some((r) => r.dueNow)).toBe(false);
    expect(statusLine ?? "").not.toContain("No feed logged");
    expect(ctx.openrouter.chats[0]!.context.newbornFeeds).toMatchObject({ nightSpacingMin: 180 });
  });

  it("case 6: Feeding now (a feed at 02:00) plans the next feed at 5:00, with no overdue line", async () => {
    const session = await ctx.signInReady({ birthDate: bornDaysAgo(14) });
    const sleep = open();
    const { plan: made } = await backfill(
      ctx,
      session.token,
      NOW,
      [sleep, event("feed_bottle", at("02:00"), {})],
      sleepsOnlyAfterLoggedFeed(sleep),
    );

    expect(feedRows(made.rows)[0]!.likely).toBe(utc("05:00"));
    expect(made.rows.filter(isOverdue)).toEqual([]);
    expect(made.rows.some((r) => r.dueNow)).toBe(false);
  });

  it("case 6: the night spacing holds when the model leaves the night's row out", async () => {
    const session = await ctx.signInReady({ birthDate: bornDaysAgo(14) });
    const sleep = open();
    const dayOnly = plan(
      [
        row("nap-1", "nap", at("07:20"), at("07:30"), at("07:50"), "Short wake windows at this age.", { durationMin: 60 }),
        row("nap-2", "nap", at("09:20"), at("09:30"), at("09:50"), "Another nap.", { durationMin: 60 }),
      ],
      "First nap around 7:30 AM.",
    );
    const { plan: made } = await backfill(ctx, session.token, NOW, [sleep, event("feed_breast", at("01:10"), {})], [
      calls(dayOnly, reply("First nap around 7:30 AM.")),
      calls(dayOnly, reply("First nap around 7:30 AM.")),
    ]);

    expectNightPlan(made.rows, sleep.id);
    expect(feedRows(made.rows)[0]!.likely).toBe(utc("04:10"));
    expect(made.rows.filter(isOverdue)).toEqual([]);
  });

  it("case 6: a last feed 3 h 30 ago is counted from too: the next feed is 1:30 AM, with no overdue line", async () => {
    const session = await ctx.signInReady({ birthDate: bornDaysAgo(14) });
    const sleep = open();
    const { plan: made, statusLine } = await backfill(
      ctx,
      session.token,
      NOW,
      [sleep, event("feed_breast", at("22:30", -1), {})],
      sleepsOnlyAfterLoggedFeed(sleep),
    );

    // 10:30 PM + 3 h: it came due half an hour ago. It is planned at its time, and it is not
    // shown as due while the baby is asleep (LUL-114, LUL-64).
    const first = feedRows(made.rows)[0]!;
    expect(first.likely).toBe(utc("01:30"));
    expect(first.dueNow ?? false).toBe(false);
    expect(made.rows.filter(isOverdue)).toEqual([]);
    expect(statusLine ?? "").not.toContain("No feed logged");
  });

  it("case 6: a last feed 5 h ago still gets LUL-114's line: the baby is past the longest gap (decided, LUL-121)", async () => {
    const session = await ctx.signInReady({ birthDate: bornDaysAgo(14) });
    const sleep = open();
    const { plan: made } = await backfill(
      ctx,
      session.token,
      NOW,
      [sleep, event("feed_breast", at("21:00", -1), {})],
      sleepsOnlyAfterLoggedFeed(sleep),
    );

    const first = feedRows(made.rows)[0]!;
    expect(first.likely).toBe(utc("02:00"));
    expect(first.why).toBe(
      "No feed logged since 9:00 PM. If Milo hasn't fed, offer a feed now; newborns need a feed at least every 3 hours.",
    );
    // One such row, and it is not shown as due while the baby sleeps.
    expect(made.rows.filter(isOverdue)).toHaveLength(1);
    expect(first.dueNow ?? false).toBe(false);
  });

  it("case 7: with no feed entered, the first feed is one night spacing after the plan is made", async () => {
    const session = await ctx.signInReady({ birthDate: bornDaysAgo(14) });
    const sleep = open();
    const { plan: made } = await backfill(ctx, session.token, NOW, [sleep], sleepsOnly(sleep));

    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(made.status).toBe("fresh");
    expectNightPlan(made.rows, sleep.id);
    // The no-log rule: counted from now, at the night's spacing (3 h), never "due now".
    expect(feedRows(made.rows)[0]!.likely).toBe(utc("05:00"));
    expect(made.rows.filter(isOverdue)).toEqual([]);
    expect(made.rows.some((r) => r.dueNow)).toBe(false);
    // No feed is written to the log.
    expect((await storedEvents(ctx, session.baby.id)).map((e) => e.type)).toEqual(["sleep"]);
    const sync = await request("GET", "/api/sync", { token: session.token });
    expect(sync.body.events.map((e: { type: string }) => e.type)).toEqual(["sleep"]);
  });
});

describe("LUL-121 case 8: a 10-week-old asleep at 22:00, no dream feed", () => {
  const ctx = setupApi();

  it("plans no regular feed before bedtime + 2 h: the server adds none at this age", async () => {
    const session = await ctx.signInReady({ birthDate: bornDaysAgo(70) });
    const sleep = event("sleep", at("19:30", -1), {}, null);
    const rows = [
      nightRow(sleep),
      row("nap-1", "nap", at("08:20"), at("08:30"), at("08:50"), "First nap.", { durationMin: 60 }),
      row("nap-2", "nap", at("11:00"), at("11:15"), at("11:35"), "Second nap.", { durationMin: 75 }),
    ];
    const line = "Asleep since 7:30 PM. Morning around 6:30 AM.";
    const { plan: made } = await backfill(ctx, session.token, utc("22:00", -1), [sleep], [
      calls(
        plan(rows, line),
        gradient("bedtime", { canWakeFrom: at("06:00"), shouldWakeBy: at("06:30"), mustWakeBy: at("07:15") }),
        reply(line),
      ),
    ]);

    expect(made.status).toBe("fresh");
    expect(made.night).toEqual({ sleepEventId: sleep.id, startedAt: utc("19:30", -1) });
    // Past 8 weeks the server plans no feeds of its own (LUL-114), and the dream feed is off.
    expect(ctx.openrouter.chats[0]!.context.newbornFeeds).toBeUndefined();
    expect(ctx.openrouter.chats[0]!.context.baby.dreamFeedNote).toContain("Do not include a dream_feed row");
    const feeds = made.rows.filter((r) => r.kind === "feed" || r.kind === "dream_feed");
    expect(feeds.filter((r) => ms(r.likely) < ms(utc("19:30", -1)) + 2 * HOUR)).toEqual([]);
    expect(feeds).toEqual([]);
  });

  it("LUL-117: an older baby gets no awake feed shortly after bedtime (a dream feed is fine)", async () => {
    // 17 weeks old, down at 7:15 PM, dream feed on. At 7:40 PM the model plans the night with
    // a regular feed at 8:15 PM, a dream feed at 10:30 PM and a night feed at 3:30 AM.
    const session = await ctx.signInReady({ birthDate: bornDaysAgo(119) });
    const patched = await request("PATCH", "/api/baby", { token: session.token, body: { dreamFeed: "open" } });
    expect(patched.status).toBe(200);
    const sleep = event("sleep", at("19:15", -1), {}, null);
    const rows = [
      nightRow(sleep),
      row("feed-4", "feed", at("20:00", -1), at("20:15", -1), at("20:30", -1), "About 3 h after the last feed."),
      row("dream-feed", "dream_feed", at("22:15", -1), at("22:30", -1), at("22:45", -1), "Before your own bedtime."),
      row("feed-n1", "feed", at("03:15"), at("03:30"), at("03:45"), "Usual night feed."),
      ...NEXT_DAY,
    ];
    const line = "Asleep since 7:15 PM. Morning around 6:45 AM.";
    const { plan: made } = await backfill(ctx, session.token, utc("19:40", -1), [sleep], [
      calls(plan(rows, line), gradient("bedtime", MORNING), reply(line)),
    ]);

    // One model call: the server takes the feed out itself and does not ask the model again.
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(made.status).toBe("fresh");
    expectNightPlan(made.rows, sleep.id);
    const feeds = made.rows
      .filter((r) => r.kind === "feed" || r.kind === "dream_feed")
      .sort((a, b) => ms(a.likely) - ms(b.likely));
    expect(feeds.map((r) => [r.id, r.likely])).toEqual([
      ["dream-feed", utc("22:30", -1)],
      ["feed-n1", utc("03:30")],
    ]);
    // What is stored is what the app pulls.
    const pulled = await request("GET", "/api/plan", { token: session.token });
    expect(pulled.body.plan.rows.map((r: Row) => r.id)).not.toContain("feed-4");
    expect((await validations(ctx, session.family.id)).join(";")).toMatch(
      /post_bedtime_feed_dropped: feed-4 /,
    );
  });

  it("LUL-117: the span is measured from when he fell asleep, not from the bedtime row's time", async () => {
    // 17 weeks old. At 6:00 PM the plan has bedtime at 7:00 PM. He falls asleep at 7:40 PM,
    // and the bedtime row keeps its planned time. At 8:00 PM the model plans a regular feed at
    // 9:20 PM: 2 h 20 after the row's time (it would be kept), 1 h 40 after he fell asleep (it
    // is dropped).
    const session = await ctx.signInReady({ birthDate: bornDaysAgo(119) });
    const bedtime = (extra: Record<string, unknown> = {}) =>
      row("bedtime", "bedtime", at("18:45", -1), at("19:00", -1), at("19:20", -1), "Bedtime.", extra);
    const evening = "Bedtime around 7:00 PM.";
    const { plan: before } = await backfill(ctx, session.token, utc("18:00", -1), [], [
      calls(plan([bedtime()], evening), reply(evening)),
    ]);
    expect(before.rows.map((r) => [r.id, r.likely])).toEqual([["bedtime", utc("19:00", -1)]]);

    const sleep = event("sleep", at("19:40", -1), {}, null);
    const rows = [
      bedtime({ sleepEventId: sleep.id }),
      row("feed-4", "feed", at("21:05", -1), at("21:20", -1), at("21:35", -1), "About 3 h after the last feed."),
      row("feed-n1", "feed", at("03:15"), at("03:30"), at("03:45"), "Usual night feed."),
      ...NEXT_DAY,
    ];
    const line = "Asleep since 7:40 PM. Morning around 6:45 AM.";
    ctx.setNow(utc("20:00", -1));
    ctx.openrouter.script(calls(plan(rows, line), gradient("bedtime", MORNING), reply(line)));
    expect((await push(session.token, [sleep])).status).toBe(200);
    expect(ctx.openrouter.pending()).toBe(0);
    const pulled = await request("GET", "/api/plan", { token: session.token });
    const made = pulled.body.plan as { status: string; rows: Row[] };

    expect(made.status).toBe("fresh");
    // The row's time is the planned bedtime, 40 min before the sleep's real start.
    expect(made.rows.find((r) => r.id === "bedtime")).toMatchObject({
      likely: utc("19:00", -1),
      sleepEventId: sleep.id,
    });
    expect(made.rows.filter((r) => r.kind === "feed").map((r) => [r.id, r.likely])).toEqual([
      ["feed-n1", utc("03:30")],
    ]);
    // The log names when he fell asleep, not the row's time.
    expect((await validations(ctx, session.family.id)).join(";")).toMatch(
      /post_bedtime_feed_dropped: feed-4 at 21:20 .* after bedtime at 19:40 /,
    );
  });

  it("LUL-117: a failed attempt tied to the bedtime row does not take the feed he is awake for", async () => {
    // 17 weeks old, bedtime planned for 7:30 PM. Down at 6:30 PM, up again at 6:40 PM. At
    // 7:20 PM the model ties that sleep to the bedtime row and plans a feed for 7:40 PM: he is
    // awake, bedtime is still to come, and the feed is kept.
    const session = await ctx.signInReady({ birthDate: bornDaysAgo(119) });
    const bedtime = (extra: Record<string, unknown> = {}) =>
      row("bedtime", "bedtime", at("19:15", -1), at("19:30", -1), at("19:50", -1), "Bedtime.", extra);
    const evening = "Bedtime around 7:30 PM.";
    const naps = [
      event("sleep", at("09:00", -1), {}, at("10:20", -1)),
      event("sleep", at("12:30", -1), {}, at("14:00", -1)),
      event("sleep", at("16:15", -1), {}, at("17:00", -1)),
    ];
    await backfill(ctx, session.token, utc("18:00", -1), naps, [calls(plan([bedtime()], evening), reply(evening))]);

    const attempt = event("sleep", at("18:30", -1), {}, at("18:40", -1));
    const rows = [
      bedtime({ sleepEventId: attempt.id }),
      row("feed-4", "feed", at("19:25", -1), at("19:40", -1), at("19:55", -1), "The feed before bed."),
      row("feed-n1", "feed", at("03:15"), at("03:30"), at("03:45"), "Usual night feed."),
    ];
    ctx.setNow(utc("19:20", -1));
    ctx.openrouter.script(calls(plan(rows, evening), reply(evening)));
    expect((await push(session.token, [attempt])).status).toBe(200);
    expect(ctx.openrouter.pending()).toBe(0);
    const pulled = await request("GET", "/api/plan", { token: session.token });
    const made = pulled.body.plan as { status: string; rows: Row[] };
    expect(made.status).toBe("fresh");
    expect(made.rows.filter((r) => r.kind === "feed").map((r) => [r.id, r.likely])).toEqual([
      ["feed-4", utc("19:40", -1)],
      ["feed-n1", utc("03:30")],
    ]);
    expect((await validations(ctx, session.family.id)).join(";")).not.toMatch(/post_bedtime_feed_dropped/);
  });

  it("LUL-129: keeps post-bedtime planned feed when a feed was logged at bedtime + 1h45 last night, logging kept_by_history only", async () => {
    const info = vi.spyOn(console, "info").mockImplementation(() => {});
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    try {
      const session = await ctx.signInReady({ birthDate: bornDaysAgo(119) });
      // Last night (day -2): bedtime 19:00 -> 06:30, bottle logged at 20:45 (bedtime + 1h45).
      const lastNightSleep = event("sleep", at("19:00", -2), {}, at("06:30", -1));
      const lastNightFeed = event(
        "feed_bottle",
        at("20:45", -2),
        { milk: "formula", offeredMl: 120, takenMl: 120 },
        at("20:55", -2),
      );
      // Tonight (day -1): asleep at 19:15; model plans a regular feed at 20:15 (bedtime + 1h).
      const tonightSleep = event("sleep", at("19:15", -1), {}, null);
      const rows = [
        nightRow(tonightSleep),
        row("feed-4", "feed", at("20:00", -1), at("20:15", -1), at("20:30", -1), "Regular evening top-up."),
        row("feed-n1", "feed", at("03:15"), at("03:30"), at("03:45"), "Usual night feed."),
        ...NEXT_DAY,
      ];
      const line = "Asleep since 7:15 PM. Next feed around 8:15 PM.";
      const { plan: made } = await backfill(
        ctx,
        session.token,
        utc("19:40", -1),
        [lastNightSleep, lastNightFeed, tonightSleep],
        [calls(plan(rows, line), gradient("bedtime", MORNING), reply(line))],
      );

      expect(made.status).toBe("fresh");
      expect(made.rows.map((r) => r.id)).toContain("feed-4");
      const allValidations = (await validations(ctx, session.family.id)).join(";");
      expect(allValidations).toMatch(/kept_by_history: feed-4 /);
      expect(allValidations).not.toMatch(/post_bedtime_feed_dropped/);

      const infoText = JSON.stringify(info.mock.calls);
      expect(infoText).toContain("kept_by_history");
      expect(infoText).toContain("feed-4");
      expect(infoText).not.toContain(session.baby.name);
      expect(infoText).not.toContain(session.family.id);
      expect(JSON.stringify(warn.mock.calls)).not.toContain("post_bedtime_feed_dropped");
    } finally {
      info.mockRestore();
      warn.mockRestore();
    }
  });

  describe("LUL-130: post_bedtime_feed_dropped statusLine handling", () => {
    const runPostBedtimeDrop = async (statusLine: string) => {
      const session = await ctx.signInReady({ birthDate: bornDaysAgo(119) });
      await request("PATCH", "/api/baby", { token: session.token, body: { dreamFeed: "open" } });
      const sleep = event("sleep", at("19:15", -1), {}, null);
      const rows = [
        nightRow(sleep),
        row("feed-4", "feed", at("20:00", -1), at("20:15", -1), at("20:30", -1), "Too-early feed."),
        row("dream-feed", "dream_feed", at("22:15", -1), at("22:30", -1), at("22:45", -1), "Dream feed."),
        row("feed-n1", "feed", at("03:15"), at("03:30"), at("03:45"), "Night feed."),
        ...NEXT_DAY,
      ];
      await backfill(ctx, session.token, utc("19:40", -1), [sleep], [
        calls(plan(rows, statusLine), gradient("bedtime", MORNING), reply(statusLine)),
      ]);
      const pulled = await request("GET", "/api/plan", { token: session.token });
      return pulled.body as { plan: { rows: Row[] }; statusLine?: string | null };
    };

    it.each([
      "Asleep since 7:15 PM. Next feeding around 8:15 PM.",
      "Next feed at 8:15 pm.",
      "Next bottle around 20:15.",
      "Next milk feed around 8:15.",
    ])("clears statusLine when it names the dropped post-bedtime feed: %j", async (line) => {
      const pulled = await runPostBedtimeDrop(line);
      expect(pulled.plan.rows.map((r) => r.id)).not.toContain("feed-4");
      expect(pulled.statusLine).toBeNull();
    });

    it("keeps statusLine when it names a kept feed row instead of the dropped feed", async () => {
      const line = "Asleep since 7:15 PM. Dream feed around 10:30 PM.";
      const pulled = await runPostBedtimeDrop(line);
      expect(pulled.plan.rows.map((r) => r.id)).not.toContain("feed-4");
      expect(pulled.statusLine).toBe(line);
    });

    it("keeps statusLine when it names no feed", async () => {
      const line = "Asleep since 7:15 PM. Morning around 6:45 AM.";
      const pulled = await runPostBedtimeDrop(line);
      expect(pulled.plan.rows.map((r) => r.id)).not.toContain("feed-4");
      expect(pulled.statusLine).toBe(line);
    });
  });
});

describe("LUL-121 case 9: 07:00 is today's flow, unchanged", () => {
  const ctx = setupApi();

  it("plans the day from the morning wake, with tonight's bedtime, in one model call", async () => {
    const session = await ctx.signInReady();
    const night = event("sleep", at("19:30", -1), {}, at("06:30"));
    const day = [
      row("nap-1", "nap", at("08:05"), at("08:15"), at("08:35"), "About 1 h 45 min after the wake."),
      row("nap-2", "nap", at("11:15"), at("11:30"), at("11:50"), "Midday nap."),
      row("nap-3", "nap", at("14:45"), at("15:00"), at("15:20"), "Afternoon nap."),
      row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime."),
    ];
    const { plan: made, statusLine } = await backfill(ctx, session.token, utc("07:00"), [night], [
      calls(
        plan(day, "Next nap around 8:15 AM."),
        gradient("nap-1", { cueFrom: at("08:05"), idealDown: at("08:15"), mustDownBy: at("08:35") }),
        reply("Next nap around 8:15 AM."),
      ),
    ]);

    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(made.status).toBe("fresh");
    expect(made.night).toEqual({ sleepEventId: night.id, startedAt: utc("19:30", -1), endedAt: utc("06:30") });
    expect(made.dayStart).toBe(utc("06:30"));
    expect(made.rows.map((r) => [r.id, r.kind, r.likely])).toEqual(
      day.map((r) => [r.id, r.kind, new Date(r.likely).toISOString()]),
    );
    expect(statusLine).toBe("Next nap around 8:15 AM.");
    const call = ctx.openrouter.chats[0]!;
    expect(call.context.today.morningWake).toContain("T06:30");
    // The event trigger of a back-filled night, as before.
    expect(String(call.last.content)).toContain("Logged: ");
    expect((await validations(ctx, session.family.id)).join(";")).not.toMatch(/bounds|night_/);
  });

  it("the first plan with nothing logged keeps the onboarding trigger as it is", async () => {
    const session = await ctx.signInReady();
    await backfill(ctx, session.token, utc("07:00"), [], [
      calls(plan([row("nap-1", "nap", at("08:05"), at("08:15"), at("08:35"), "First nap.")], "Next nap around 8:15 AM."), reply("Planned.")),
    ]);
    expect(String(ctx.openrouter.chats[0]!.last.content)).toContain(DAY_TRIGGER);
  });
});

describe("LUL-121 case 10: the step restarts and pushes the same events again", () => {
  const ctx = setupApi();
  const LINE = "Asleep since 9:30 PM.";

  async function firstRun() {
    const session = await ctx.signInReady({ birthDate: bornDaysAgo(14) });
    const sleep = event("sleep", at("21:30", -1), {}, null);
    const feed = event("feed_breast", at("01:10"), {});
    const run = await backfill(ctx, session.token, utc("02:00"), [sleep, feed], [
      calls(
        plan([nightRow(sleep)], LINE),
        gradient("bedtime", { canWakeFrom: at("06:00"), shouldWakeBy: at("06:30") }),
        reply(LINE),
      ),
      calls(reply(LINE)),
    ]);
    expect(run.pushed!.body.results.map((r: { status: string }) => r.status)).toEqual(["created", "created"]);
    return { session, sleep, feed, made: run.plan, before: await storedEvents(ctx, session.baby.id) };
  }
  /** The app was closed mid-step: the same events with the same client ids, with the new build's cap. */
  const pushAgain = (token: string, events: TestEvent[]) =>
    request("POST", "/api/events", { token, body: { events }, headers: CAP });

  it("writes nothing twice, and a repeat a few seconds later makes no second plan", async () => {
    const { session, sleep, feed, made, before } = await firstRun();
    const callsBefore = ctx.openrouter.chats.length;

    ctx.setNow(new Date(ms(utc("02:00")) + 5_000).toISOString());
    const again = await pushAgain(session.token, [sleep, feed]);
    expect(again.status).toBe(200);
    expect(again.body.results.map((r: { status: string }) => r.status)).toEqual(["unchanged", "unchanged"]);
    const second = await request("POST", "/api/plan", { token: session.token, body: { reason: "onboarding" } });
    expect(second.status).toBe(200);

    const after = await storedEvents(ctx, session.baby.id);
    expect(after.map((e) => [e.id, e.rev]).sort()).toEqual(before.map((e) => [e.id, e.rev]).sort());
    expect(after).toHaveLength(2);
    expect(after.filter((e) => e.type === "sleep" && e.endAt === null)).toHaveLength(1);
    expect(ctx.openrouter.chats).toHaveLength(callsBefore);
    expect(second.body.plan.rows).toEqual(made.rows);
    expect(second.body.plan.night).toEqual(made.night);
  });

  it("a repeat minutes later plans again, as today, and that plan is a plan of the night too", async () => {
    const { session, sleep, feed, made, before } = await firstRun();

    ctx.setNow(utc("02:03"));
    // The repeat itself plans nothing: nothing changed.
    const callsBefore = ctx.openrouter.chats.length;
    const again = await pushAgain(session.token, [sleep, feed]);
    expect(again.body.results.map((r: { status: string }) => r.status)).toEqual(["unchanged", "unchanged"]);
    expect(ctx.openrouter.chats).toHaveLength(callsBefore);
    // The plan request does (the plan is not brand new), and the model now plans a day.
    const asDay = plan(
      [
        row("nap-0", "nap", at("02:30"), at("02:40"), at("03:00"), "A nap now."),
        row("bedtime", "bedtime", at("03:30"), at("03:45"), at("04:00"), "Bedtime tonight."),
      ],
      "Next nap around 2:40 AM. Bedtime around 3:45 AM.",
    );
    ctx.openrouter.script(calls(asDay, reply("Planned.")), calls(asDay, reply("Planned.")));
    const second = await request("POST", "/api/plan", { token: session.token, body: { reason: "onboarding" } });

    expect(second.status).toBe(200);
    expect(ctx.openrouter.pending()).toBe(0);
    // The same two events. Exactly one thing changed: the new plan's row is noted on the sleep
    // it is tied to, so that sleep's rev went up by one. The feed is untouched.
    const after = await storedEvents(ctx, session.baby.id);
    expect(after).toHaveLength(2);
    const byId = (rows: typeof after, id: string) => rows.find((e) => e.id === id)!;
    expect(byId(after, feed.id)).toEqual(byId(before, feed.id));
    const sleepBefore = byId(before, sleep.id);
    const sleepAfter = byId(after, sleep.id);
    expect(sleepAfter.rev).toBe(sleepBefore.rev + 1);
    expect({ ...sleepAfter, rev: 0, updatedAt: null, plannedRow: null }).toEqual({
      ...sleepBefore,
      rev: 0,
      updatedAt: null,
      plannedRow: null,
    });
    expect(second.body.plan.night).toEqual(made.night);
    expectNightPlan(second.body.plan.rows, sleep.id);
    expect(second.body.plan.rows.map((r: Row) => r.id)).not.toContain("nap-0");
    const line: string | null = second.body.statusLine ?? null;
    expect(line === null || !DAY_WORDS.test(line)).toBe(true);
  });
});

describe("LUL-121: a waking around 5:00 (why Awake in the night is offered only until 4:59)", () => {
  const ctx = setupApi();
  const DAY_ROWS = [
    row("nap-1", "nap", at("06:50"), at("07:00"), at("07:20"), "About 1 h 45 min after the wake."),
    row("nap-2", "nap", at("10:15"), at("10:30"), at("10:50"), "Mid-morning nap."),
    row("nap-3", "nap", at("13:45"), at("14:00"), at("14:20"), "Afternoon nap."),
    row("nap-4", "nap", at("16:35"), at("16:45"), at("17:00"), "A catnap."),
    row("bedtime", "bedtime", at("18:45"), at("19:00"), at("19:20"), "Bedtime."),
  ];

  it("(a) woke 5:10, first plan at 5:15, back down 5:40: the night is closed and the 5:40 sleep is a nap", async () => {
    const session = await ctx.signInReady();
    const night = event("sleep", at("20:00", -1), {}, at("05:10"));
    const { plan: made } = await backfill(ctx, session.token, utc("05:15"), [night], [
      calls(plan(DAY_ROWS, "Up at 5:10 AM. First nap around 7:00 AM."), reply("First nap around 7:00 AM.")),
    ]);
    // With no plan there is no can-wake time: a wake-up at or after 5:00 is the morning's.
    const closed = { sleepEventId: night.id, startedAt: utc("20:00", -1), endedAt: utc("05:10") };
    expect(made.night).toEqual(closed);
    expect(made.dayStart).toBe(utc("05:10"));
    expect(ctx.openrouter.chats[0]!.context.night).toMatchObject({ open: false });
    // The plan is a day's plan, untouched by the night's guard.
    expect(made.rows.map((r) => r.id)).toEqual(["nap-1", "nap-2", "nap-3", "nap-4", "bedtime"]);

    ctx.setNow(utc("05:40"));
    ctx.openrouter.script(calls(reply("An early nap.")));
    const down = await push(session.token, [event("sleep", at("05:40"), {}, null)]);
    expect(down.body.update.plan.night).toEqual(closed);
    const call = ctx.openrouter.chats.at(-1)!;
    expect(call.context.today.napsSoFar).toBe(1);
    expect(String(call.last.content)).not.toContain("Is this the night");
  });

  it("(b) woke 4:50, first plan at 4:55, back down 5:05: the night stays open and takes the 5:05 sleep", async () => {
    const session = await ctx.signInReady();
    const first = event("sleep", at("20:00", -1), {}, at("04:50"));
    const line = "A night waking. Morning around 6:45 AM.";
    const { plan: made } = await backfill(ctx, session.token, utc("04:55"), [first], [
      calls(plan([nightRow(first), ...NEXT_DAY], line), gradient("bedtime", MORNING), reply(line)),
    ]);
    const open = { sleepEventId: first.id, startedAt: utc("20:00", -1) };
    expect(made.night).toEqual(open);

    ctx.setNow(utc("05:05"));
    const back = event("sleep", at("05:05"), {}, null);
    ctx.openrouter.script(calls(reply("Back asleep.")));
    const down = await push(session.token, [back]);
    // The night state has it: the same night, still open.
    expect(down.body.update.plan.night).toEqual(open);
    const call = ctx.openrouter.chats.at(-1)!;
    expect(call.context.night).toMatchObject({ open: true, sleepEventId: first.id });
    // LUL-124: 05:05 is within 30 min of the 04:50 pre-5:00 night waking, so day state does NOT call it a nap...
    expect(call.context.today.napsSoFar).toBe(0);

    // ...and, after the 7:00 wake that ends the night, the daily summary counts 05:05-07:00 as night sleep.
    ctx.setNow(utc("07:00"));
    ctx.openrouter.script(calls(plan(NEXT_DAY, "Good morning."), reply("Good morning.")));
    const woke = await push(session.token, [{ ...back, endAt: at("07:00") }]);
    expect(woke.body.update.plan.night).toEqual({ ...open, endedAt: utc("07:00") });
    const context = await loadContext(ctx.db, session.family.id, ctx.now(), session.baby.id);
    expect(context.day.dayStart?.toISOString()).toBe(utc("07:00"));
    expect(context.yesterday).toMatchObject({ nightSleepMin: 530 + 115, nightWakings: 1 });
    expect(context.today).toMatchObject({ napCount: 0, daySleepMin: 0 });
  });
});

describe("LUL-121 review: the server's own morning for a night that began late", () => {
  const ctx = setupApi();
  const DAY_ONLY = plan(
    [...NEXT_DAY, row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime.")],
    "First nap around 8:30 AM.",
  );
  const dayOnlyTwice = (): Step[] => [
    calls(DAY_ONLY, reply("First nap around 8:30 AM.")),
    calls(DAY_ONLY, reply("First nap around 8:30 AM.")),
  ];

  for (const [start, offset, now] of [
    ["22:20", -1, "01:00"],
    ["23:00", -1, "01:00"],
    ["00:30", 0, "02:00"],
    ["03:00", 0, "03:30"],
  ] as const) {
    it(`14 weeks, down at ${start}: can wake from 6:00, the 8:30 nap stays, and a 7:00 wake ends the night`, async () => {
      const session = await ctx.signInReady();
      const sleep = event("sleep", at(start, offset), {}, null);
      const { plan: made } = await backfill(ctx, session.token, utc(now), [sleep], dayOnlyTwice());

      expect(made.status).toBe("fresh");
      expect(sleepRows(made.rows)[0]).toMatchObject({
        kind: "bedtime",
        sleepEventId: sleep.id,
        gradient: { canWakeFrom: utc("06:00"), ladder: [] },
      });
      expect(unstarted(made.rows).map((r) => [r.id, r.likely])).toEqual([
        ["nap-1", utc("08:30")],
        ["nap-2", utc("11:45")],
        ["nap-3", utc("15:15")],
        ["bedtime", utc("19:15")],
      ]);

      ctx.setNow(utc("07:00"));
      ctx.openrouter.script(calls(plan(NEXT_DAY, "Good morning."), reply("Good morning.")));
      const woke = await push(session.token, [{ ...sleep, endAt: at("07:00") }]);
      expect(woke.status).toBe(200);
      expect(woke.body.update.plan.night).toEqual({
        sleepEventId: sleep.id,
        startedAt: utc(start, offset),
        endedAt: utc("07:00"),
      });
      expect(woke.body.update.plan.dayStart).toBe(utc("07:00"));
    });
  }

  for (const [start, offset, now, feedAt] of [
    ["22:20", -1, "01:30", "01:10"],
    ["23:00", -1, "01:30", "01:10"],
    ["00:30", 0, "02:00", "01:10"],
    ["03:00", 0, "03:30", "02:40"],
  ] as const) {
    it(`2 weeks (16 days), down at ${start}: the nap at 7:30 stays and the night feed spacing ends by 6:00`, async () => {
      // 15 to 28 days: at most 3 h 30 between feeds at night, 3 h by day.
      const session = await ctx.signInReady({ birthDate: bornDaysAgo(16) });
      const sleep = event("sleep", at(start, offset), {}, null);
      const dayOnly = plan(
        [
          row("nap-1", "nap", at("07:20"), at("07:30"), at("07:50"), "Short wake windows at this age.", { durationMin: 60 }),
          row("nap-2", "nap", at("09:20"), at("09:30"), at("09:50"), "Another nap.", { durationMin: 60 }),
        ],
        "First nap around 7:30 AM.",
      );
      const { plan: made } = await backfill(ctx, session.token, utc(now), [sleep, event("feed_breast", at(feedAt), {})], [
        calls(dayOnly, reply("First nap around 7:30 AM.")),
        calls(dayOnly, reply("First nap around 7:30 AM.")),
      ]);

      expect(sleepRows(made.rows)[0]).toMatchObject({
        kind: "bedtime",
        sleepEventId: sleep.id,
        gradient: { canWakeFrom: utc("06:00"), ladder: [] },
      });
      expect(unstarted(made.rows).map((r) => r.id)).toEqual(["nap-1", "nap-2"]);
      const times = [utc(feedAt), ...feedRows(made.rows).map((r) => r.likely)];
      expect(times.length).toBeGreaterThan(3);
      for (let i = 1; i < times.length; i += 1) {
        const gapMin = (ms(times[i]!) - ms(times[i - 1]!)) / MIN;
        const limit = ms(times[i]!) > ms(utc("06:00")) ? 180 : 210;
        expect(gapMin, `gap before ${times[i]}`).toBeLessThanOrEqual(limit);
      }

      ctx.setNow(utc("07:00"));
      ctx.openrouter.script(calls(reply("Good morning.")), calls(reply("Good morning.")));
      const woke = await push(session.token, [{ ...sleep, endAt: at("07:00") }]);
      expect(woke.body.update.plan.night).toMatchObject({ sleepEventId: sleep.id, endedAt: utc("07:00") });
    });
  }
});

describe("LUL-121 review: the step pushes twice (Asleep, then changed to Awake) before it asks for the plan", () => {
  const ctx = setupApi();
  const asDay = plan([
    row("nap-0", "nap", at("03:40"), at("03:50"), at("04:10"), "A nap soon.", { durationMin: 60 }),
    row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime tonight."),
  ]);

  const WAKING_LINE = "Asleep since 8:30 PM. Morning wake around 6:45 AM.";

  /** The first push makes the night's plan; half a minute later the same sleep is pushed as ended. */
  async function pushedTwice(secondPush: (sleep: TestEvent) => Step[], change: Partial<TestEvent> = { endAt: at("03:05") }) {
    const session = await ctx.signInReady();
    const sleep = event("sleep", at("20:00", -1), {}, null);
    ctx.setNow(utc("03:15"));
    ctx.openrouter.script(...nightPlan(sleep));
    const first = await push(session.token, [sleep]);
    expect(first.status).toBe(200);
    expectNightPlan(first.body.update.plan.rows, sleep.id);

    // (Half a minute later: a push sooner than 20 seconds after a plan waits, and plans nothing.)
    ctx.setNow(new Date(ms(utc("03:15")) + 30_000).toISOString());
    ctx.openrouter.script(...secondPush(sleep));
    const second = await push(session.token, [{ ...sleep, ...change }]);
    expect(second.status).toBe(200);
    expect(ctx.openrouter.pending()).toBe(0);
    ctx.setNow(new Date(ms(utc("03:15")) + 35_000).toISOString());
    return { session, sleep, pushedPlan: second.body.update.plan as { rows: Row[]; night: unknown } };
  }

  it("a second push's plan of a day is not what the plan request returns: it plans the night", async () => {
    // The second push plans for reason "events": the model plans a day, and nothing holds it.
    const { session, sleep, pushedPlan } = await pushedTwice(() => [
      calls(asDay, reply("Bedtime tonight around 7:15 PM.")),
      calls(asDay, reply("Bedtime tonight around 7:15 PM.")),
    ]);
    expect(pushedPlan.rows.map((r) => r.id)).toContain("nap-0");

    // Within 20 seconds the plan request would answer with the plan just made. Not this one.
    const callsBefore = ctx.openrouter.chats.length;
    ctx.openrouter.script(
      calls(asDay, reply("Bedtime tonight around 7:15 PM.")),
      calls(asDay, reply("Bedtime tonight around 7:15 PM.")),
    );
    const asked = await request("POST", "/api/plan", { token: session.token, body: { reason: "onboarding" } });

    expect(asked.status).toBe(200);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(ctx.openrouter.chats).toHaveLength(callsBefore + 2);
    expect(String(ctx.openrouter.chats[callsBefore]!.last.content)).toContain(NIGHT_TRIGGER);
    expect(asked.body.plan.status).toBe("fresh");
    expect(asked.body.plan.night).toEqual({ sleepEventId: sleep.id, startedAt: utc("20:00", -1) });
    expectNightPlan(asked.body.plan.rows, sleep.id);
    expect(asked.body.plan.rows.map((r: Row) => r.id)).not.toContain("nap-0");
    // The line never names a bedtime in the night, also when it would come from the reply.
    expect((asked.body.statusLine ?? "") as string).not.toMatch(DAY_WORDS);
    expect((await validations(ctx, session.family.id)).join(";")).toContain("night_rows_fixed");
  });

  it("a second push's plan of the night is returned as it is, with no further model call", async () => {
    // The parent went back and changed the bedtime to 8:30 PM. The model plans the night again.
    const { session, sleep, pushedPlan } = await pushedTwice(
      (changed) => nightPlan({ ...changed, startAt: at("20:30", -1) }, WAKING_LINE),
      { startAt: at("20:30", -1) },
    );
    const callsBefore = ctx.openrouter.chats.length;
    const asked = await request("POST", "/api/plan", { token: session.token, body: { reason: "onboarding" } });

    expect(asked.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(callsBefore);
    expect(asked.body.plan.rows).toEqual(pushedPlan.rows);
    expect(asked.body.plan.night).toEqual({ sleepEventId: sleep.id, startedAt: utc("20:30", -1) });
    expectNightPlan(asked.body.plan.rows, sleep.id);
  });
});

describe("LUL-121 review: a night that is not the first plan's night is checked as before", () => {
  const ctx = setupApi();

  it("a re-plan in an ordinary night with no nap is still sent back for the day's naps", async () => {
    const session = await ctx.signInReady();
    // Set up by day, the day before: the first plan is an ordinary day plan.
    const bedtime = row("bedtime", "bedtime", at("19:45", -1), at("20:00", -1), at("20:20", -1), "Bedtime.");
    await backfill(ctx, session.token, utc("19:00", -1), [], [
      calls(plan([bedtime], "Bedtime around 8:00 PM."), reply("Bedtime around 8:00 PM.")),
    ]);
    // Bedtime at 20:00, as planned.
    ctx.setNow(utc("20:00", -1));
    const sleep = event("sleep", at("20:00", -1), {}, null);
    ctx.openrouter.script(calls(reply("Good night.")));
    const down = await push(session.token, [sleep]);
    expect(down.body.update.plan.night).toEqual({ sleepEventId: sleep.id, startedAt: utc("20:00", -1) });

    // 3:15 the next morning, the parent asks for a new plan. The model plans the night only.
    ctx.setNow(utc("03:15"));
    const nightOnly = plan([nightRow(sleep)], "Asleep since 8:00 PM.");
    ctx.openrouter.script(
      calls(nightOnly, gradient("bedtime", MORNING), reply("Asleep since 8:00 PM.")),
      calls(nightOnly, gradient("bedtime", MORNING), reply("Asleep since 8:00 PM.")),
    );
    const callsBefore = ctx.openrouter.chats.length;
    const asked = await request("POST", "/api/plan", { token: session.token, body: { reason: "manual" } });

    expect(asked.status).toBe(200);
    // As before LUL-121: the plan was sent back once for its missing naps.
    expect(ctx.openrouter.chats).toHaveLength(callsBefore + 2);
    expect(toolResults(ctx.openrouter.chats.at(-1)!)).toContain("The plan has no nap");
    expect((await validations(ctx, session.family.id)).join(";")).not.toMatch(/night_/);
  });
});
