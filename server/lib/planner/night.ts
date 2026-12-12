/**
 * The night: which sleep is the night's, and when the night ends. The app shows its night
 * view while `plan.night` is open (it has no `endedAt`).
 *
 * The model decides, with what it already does to a plan:
 *
 * 1. It ties a sleep to the bedtime row: that sleep opens the night.
 * 2. It ties a sleep to a nap row: that sleep is a nap or a false start, not the night.
 * 3. It sets `canWakeFrom` on the bedtime row: a wake-up before that time is a wake-up in the
 *    night, one at or after it is the morning.
 *
 * Where the model says nothing, or cannot be reached, the clock rule decides (see
 * `opensNightByClock`, `runsIntoTheNight` and `nightCloseTime`). The app has the same rule as its own fallback
 * while it has no plan, so the two never disagree; it is written out in server/README.md.
 */
import type { EventRow } from "../serialize";
import { addDays, instantOfLocal, localParts } from "../time";

import type { PlanRow } from "./types";

export interface Night {
  /** The sleep that opened the night. It stays the same through wake-ups in the night. */
  sleepEventId: string;
  /** The start of that sleep. */
  startedAt: string;
  /** The end of the night's last sleep. Absent while the night is open. */
  endedAt?: string;
}

export interface NightState {
  night: Night | null;
  /** The sleeps the model called a nap: the clock rule does not make them the night. */
  ruledOut: string[];
}

export interface NightInput {
  /** What the plan in force says. */
  before: NightState;
  /** The baby's sleeps as the turn has left them. Deleted sleeps are left out. */
  sleeps: EventRow[];
  /** The rows of the plan that was in force before the turn. */
  rowsBefore: PlanRow[] | null;
  /** The rows of the plan this turn saves, or of the plan in force when it saves none. */
  rows: PlanRow[] | null;
  /** The sleeps the model tied to a row in this turn, with the kind of that row. */
  modelTies: Map<string, PlanRow["kind"]>;
  /** The can-wake times the model set on a bedtime row in this turn. */
  modelCanWake?: string[];
  now: Date;
  timeZone: string;
}

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;

/** An evening sleep this long before the planned bedtime, or later, is the night. */
export const NIGHT_OPENS_BEFORE_BEDTIME_MIN = 75;
/** Without a planned bedtime: an evening sleep from this local time on is the night. */
export const NIGHT_OPENS_AT = { hour: 18, minute: 30 };
/** Without a can-wake time in the plan: the night ends with a wake-up from this hour on. */
export const NIGHT_CLOSES_AT_HOUR = 5;
/** The model's "this is the night" is taken for a sleep that starts from this local hour on. */
const EVENING_FROM_HOUR = 16;
/** A first sleep shorter than this was a failed attempt, not the start of the night. */
const MIN_SLEEP_MS = 20 * MINUTE;
/** A sleep the model called a nap is remembered this long. */
const REMEMBER_MS = 24 * HOUR;
/** A bedtime row and a can-wake time belong to a night only this close to its start. */
const SAME_NIGHT_MS = 18 * HOUR;

const bedtimes = (rows: PlanRow[] | null) => (rows ?? []).filter((row) => row.kind === "bedtime");

/** The first 5:00 in the morning, local time, after a moment. */
function nextMorning(after: Date, timeZone: string): number {
  const local = localParts(after, timeZone);
  const date = local.hour < NIGHT_CLOSES_AT_HOUR ? local.date : addDays(local.date, 1);
  return instantOfLocal(date, NIGHT_CLOSES_AT_HOUR, 0, timeZone).getTime();
}

/**
 * The clock rule for the start of the night:
 *
 * 1. a sleep that starts before 5:00 in the morning is the night;
 * 2. with a bedtime row for this evening in the plan, a sleep that starts 75 minutes before
 *    that bedtime or later (there is no upper limit: a late bedtime is still the night);
 * 3. without one, a sleep that starts at 6:30 in the evening or later.
 *
 * A bedtime row is for this evening when its `likely` lies between noon of the day the sleep
 * starts and 5:00 the next morning. A plan of the day before, or one that holds tomorrow's
 * bedtime only, says nothing about tonight: rule 3 decides then.
 */
export function opensNightByClock(start: Date, rows: PlanRow[] | null, timeZone: string): boolean {
  const local = localParts(start, timeZone);
  if (local.hour < NIGHT_CLOSES_AT_HOUR) return true;
  const noon = instantOfLocal(local.date, 12, 0, timeZone).getTime();
  const morning = nextMorning(new Date(noon), timeZone);
  const tonight = bedtimes(rows)
    .map((row) => Date.parse(row.likely))
    .filter((bedtime) => bedtime >= noon && bedtime < morning);
  if (tonight.length === 0) {
    return local.hour * 60 + local.minute >= NIGHT_OPENS_AT.hour * 60 + NIGHT_OPENS_AT.minute;
  }
  return tonight.some(
    (bedtime) => start.getTime() >= bedtime - NIGHT_OPENS_BEFORE_BEDTIME_MIN * MINUTE,
  );
}

/** A sleep that began from this local hour on can run into the night. */
const RUNS_INTO_FROM_HOUR = 12;
/** A sleep counts for the night for this long after it began. */
const RUNS_INTO_FOR_MS = 14 * HOUR;
/** Without a bedtime that has come: the night is from this local time until 6:30 in the morning. */
const EVENING_CLOCK = { from: 20 * 60, until: 6 * 60 + 30 };

/**
 * A sleep that began in the afternoon or evening and is still going when bedtime has come has
 * become the night: an open sleep at 10:20 PM is not a nap, though it began at 5:40 PM, long
 * before the clock rule's 75 minutes. The app has the same rule (`runsIntoTheNight`).
 *
 * "Bedtime has come": `now` is at or after the first bedtime row that lies after the start of
 * the sleep (and within 14 hours of it). The bedtime itself, not 75 minutes before it, so a
 * late nap is not turned into the night while bedtime is still ahead. Without such a row, or
 * before it, the clock decides: from 8 PM until 6:30 in the morning.
 */
export function runsIntoTheNight(
  start: Date,
  rows: PlanRow[] | null,
  now: Date,
  timeZone: string,
): boolean {
  const since = now.getTime() - start.getTime();
  if (since < 0 || since >= RUNS_INTO_FOR_MS) return false;
  if (localParts(start, timeZone).hour < RUNS_INTO_FROM_HOUR) return false;
  const bedtime = bedtimes(rows)
    .map((row) => Date.parse(row.likely))
    .filter((time) => time >= start.getTime() && time - start.getTime() < RUNS_INTO_FOR_MS)
    .sort((a, b) => a - b)[0];
  if (bedtime !== undefined && now.getTime() >= bedtime) return true;
  const local = localParts(now, timeZone);
  const minutes = local.hour * 60 + local.minute;
  return minutes >= EVENING_CLOCK.from || minutes < EVENING_CLOCK.until;
}

/**
 * The time from which a wake-up ends the night: `canWakeFrom` of the bedtime row, or 5:00 in
 * the morning when no plan has one. The model's word comes first: a time it set in this turn
 * (it may replace the rows in the same turn), then the plan this turn saves, then the plan
 * before it.
 */
export function nightCloseTime(
  night: Night,
  rows: PlanRow[] | null,
  rowsBefore: PlanRow[] | null,
  timeZone: string,
  modelCanWake: string[] = [],
): Date {
  const started = Date.parse(night.startedAt);
  const ofRows = (candidates: PlanRow[] | null) =>
    bedtimes(candidates).map((row) => row.gradient?.canWakeFrom ?? "");
  for (const candidates of [modelCanWake, ofRows(rows), ofRows(rowsBefore)]) {
    const times = candidates
      .map((time) => Date.parse(time))
      .filter((time) => time > started && time - started <= SAME_NIGHT_MS)
      .sort((a, b) => a - b);
    if (times.length > 0) return new Date(times[0]!);
  }
  return new Date(nextMorning(new Date(started), timeZone));
}

const same = (a: Night | null, b: Night | null) =>
  a === b ||
  (a !== null &&
    b !== null &&
    a.sleepEventId === b.sleepEventId &&
    a.startedAt === b.startedAt &&
    a.endedAt === b.endedAt);

const sameSet = (a: string[], b: string[]) =>
  a.length === b.length && a.every((id) => b.includes(id));

/**
 * The night after a turn. Returns `before` itself when nothing changed, so the caller can
 * tell whether there is something to save.
 */
export function decideNight(input: NightInput): NightState {
  const { before, modelTies, now, timeZone } = input;
  const sleeps = input.sleeps
    .filter((sleep) => sleep.deletedAt === null && sleep.startAt.getTime() <= now.getTime())
    .sort((a, b) => a.startAt.getTime() - b.startAt.getTime());
  const open = sleeps.filter((sleep) => sleep.endAt === null).at(-1);

  let night = before.night;

  // The model's word: every sleep it tied to a nap row, in this turn or an earlier one, is
  // not the night. Sleeps that are gone or a day old are forgotten.
  const recent = new Set(
    sleeps
      .filter((sleep) => now.getTime() - sleep.startAt.getTime() <= REMEMBER_MS)
      .map((sleep) => sleep.id),
  );
  const ruledOut = new Set(before.ruledOut.filter((id) => recent.has(id)));
  for (const [sleepId, kind] of modelTies) {
    if (kind !== "nap") continue;
    if (recent.has(sleepId)) ruledOut.add(sleepId);
    if (night && !night.endedAt && night.sleepEventId === sleepId) night = null;
  }

  if (night && !night.endedAt) {
    const first = sleeps.find((sleep) => sleep.id === night!.sleepEventId);
    const failedStart =
      first?.endAt != null && first.endAt.getTime() - first.startAt.getTime() < MIN_SLEEP_MS;
    if (!first || failedStart) {
      // Deleted, or over in a few minutes: there was no night yet.
      night = null;
    } else if (night.startedAt !== first.startAt.toISOString()) {
      // The parent corrected the start of the sleep.
      night = { ...night, startedAt: first.startAt.toISOString() };
    }
  }

  if (night?.endedAt) {
    // A closed night follows its last sleep: the one that began before the night ended.
    const started = Date.parse(night.startedAt);
    const ended = Date.parse(night.endedAt);
    const last = sleeps
      .filter((sleep) => sleep.startAt.getTime() >= started && sleep.startAt.getTime() < ended)
      .at(-1);
    if (last && last.endAt === null) {
      // The wake-up was undone: the sleep goes on, and the night with it.
      night = { sleepEventId: night.sleepEventId, startedAt: night.startedAt };
    } else if (last && last.endAt!.toISOString() !== night.endedAt) {
      // The parent corrected the wake-up.
      night = { ...night, endedAt: last.endAt!.toISOString() };
    }
  }

  // Open the night with the sleep in progress.
  if ((!night || night.endedAt) && open) {
    const local = localParts(open.startAt, timeZone);
    const evening = local.hour >= EVENING_FROM_HOUR || local.hour < NIGHT_CLOSES_AT_HOUR;
    const tied = modelTies.get(open.id);
    // The bedtime that was planned when the sleep began: this turn may have moved it.
    const planned = input.rowsBefore ?? input.rows;
    const isNight =
      tied === "bedtime"
        ? evening
        : (!ruledOut.has(open.id) && opensNightByClock(open.startAt, planned, timeZone)) ||
          // Still asleep when bedtime has come: the night, also when the model called the
          // sleep a nap as it began. Its word in this very turn stands; and a sleep of a few
          // minutes may still be a false start.
          (tied !== "nap" &&
            now.getTime() - open.startAt.getTime() >= MIN_SLEEP_MS &&
            runsIntoTheNight(open.startAt, planned, now, timeZone));
    if (isNight) {
      night = { sleepEventId: open.id, startedAt: open.startAt.toISOString() };
      ruledOut.delete(open.id);
    }
  }

  // Close the night: awake, at or after the time from which a wake-up is the morning.
  if (night && !night.endedAt && !open) {
    const started = Date.parse(night.startedAt);
    const last = sleeps
      .filter((sleep) => sleep.endAt !== null && sleep.startAt.getTime() >= started)
      .sort((a, b) => a.endAt!.getTime() - b.endAt!.getTime())
      .at(-1);
    const closeAt = nightCloseTime(
      night,
      input.rows,
      input.rowsBefore,
      timeZone,
      input.modelCanWake,
    ).getTime();
    // Awake at or after that time: the wake-up came then, or came before it and the baby is
    // still up. Either way the night ended with that wake-up.
    if (last && now.getTime() >= closeAt) {
      night = { ...night, endedAt: last.endAt!.toISOString() };
    }
  }

  const ruled = [...ruledOut];
  return same(night, before.night) && sameSet(ruled, before.ruledOut)
    ? before
    : { night, ruledOut: ruled };
}
