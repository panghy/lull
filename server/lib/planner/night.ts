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
 * `opensNightByClock`, `runsIntoTheNight` and `nightCloseTime`). The app has the same rule as
 * its own fallback while it has no plan, so the two never disagree; it is written out in
 * server/README.md.
 *
 * The night does not wait for a turn of the model: `decideNight` is also asked when the app
 * reads the plan (see settle.ts), with no word of the model, and it judges a sleep that has
 * ended since anyone looked as that sleep stood when it ended.
 */
import type { EventRow } from "../serialize";
import { addDays, instantOfLocal, localParts } from "../time";

import type { PlanRow } from "./types";

export type NightClosedBy = "day_start" | "clock" | "wake";

export interface Night {
  /** The sleep that opened the night. It stays the same through wake-ups in the night. */
  sleepEventId: string;
  /** The start of that sleep. */
  startedAt: string;
  /** The end of the night's last sleep. Absent while the night is open. */
  endedAt?: string;
}

/** What is persisted in `plan.night` JSONB: the public `Night` plus internal `closedBy`. */
export interface StoredNight extends Night {
  closedBy?: NightClosedBy;
}

export interface NightState {
  night: Night | null;
  /** The sleeps the model called a nap: the clock rule does not make them the night. */
  ruledOut: string[];
  /** How a closed night was closed. Absent while open or on rows saved before this was recorded. */
  closedBy?: NightClosedBy;
}

/** Reconstruct a `NightState` from the `plan.night` and `plan.night_ruled_out` columns. */
export function storedNightState(
  stored: StoredNight | null | undefined,
  ruledOut: string[] | null | undefined,
): NightState {
  if (!stored) return { night: null, ruledOut: ruledOut ?? [] };
  const night: Night = {
    sleepEventId: stored.sleepEventId,
    startedAt: stored.startedAt,
    ...(stored.endedAt !== undefined ? { endedAt: stored.endedAt } : {}),
  };
  return {
    night,
    ruledOut: ruledOut ?? [],
    ...(stored.endedAt !== undefined && stored.closedBy ? { closedBy: stored.closedBy } : {}),
  };
}

/** Encode a `NightState` for the `plan.night` JSONB column (persists `closedBy` without a migration). */
export function toStoredNight(state: NightState): StoredNight | null {
  if (!state.night) return null;
  return {
    sleepEventId: state.night.sleepEventId,
    startedAt: state.night.startedAt,
    ...(state.night.endedAt !== undefined ? { endedAt: state.night.endedAt } : {}),
    ...(state.night.endedAt !== undefined && state.closedBy ? { closedBy: state.closedBy } : {}),
  };
}

/** Strip internal fields (`closedBy`) before sending `plan.night` over the API. */
export function publicNight(stored: StoredNight | null | undefined): Night | null {
  if (!stored) return null;
  return {
    sleepEventId: stored.sleepEventId,
    startedAt: stored.startedAt,
    ...(stored.endedAt !== undefined ? { endedAt: stored.endedAt } : {}),
  };
}

export interface NightInput {
  /** What the plan in force says. */
  before: NightState;
  /** The baby's sleeps as the turn has left them. Deleted sleeps are left out. */
  sleeps: EventRow[];
  /** Explicit `day_start` ("Up for the day") events. Deleted and future events are ignored. */
  dayStarts?: EventRow[];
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
/**
 * From this local hour on it is night whatever the plan holds: a sleep that starts then is
 * the night, and a sleep still going then has reached bedtime when the plan has no bedtime
 * row for it.
 */
const NIGHT_BY_THE_HOUR_FROM = 20;
/** Without a can-wake time in the plan: the night ends with a wake-up from this hour on. */
export const NIGHT_CLOSES_AT_HOUR = 5;
/**
 * Maximum gap after a pre-05:00 night waking for a subsequent sleep to still count as night
 * sleep (LUL-124, inclusive: `0 <= sleep.start - prevEnd <= 30 min`).
 */
export const POST_WAKING_NIGHT_WINDOW_MS = 30 * MINUTE;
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
 * Finds the preceding live finished night sleep that ended strictly before 05:00 local time
 * within `POST_WAKING_NIGHT_WINDOW_MS` (30 min, inclusive) before `start`, with no explicit
 * `day_start` closing the night in between (LUL-124).
 *
 * Returns that preceding night sleep when the rule applies, or `null` otherwise.
 */
export function postWakingNightPredecessor(
  start: Date,
  events: readonly EventRow[],
  timeZone: string,
  excludeSleepId?: string,
): EventRow | null {
  const startMs = start.getTime();
  const live = events.filter(
    (ev) => ev.deletedAt === null && ev.startAt.getTime() <= startMs,
  );
  let prev: EventRow | null = null;
  for (const ev of live) {
    if (ev.type !== "sleep" || ev.endAt === null) continue;
    if (excludeSleepId && ev.id === excludeSleepId) continue;
    const endMs = ev.endAt.getTime();
    if (endMs <= ev.startAt.getTime() || endMs > startMs) continue;
    if (!prev || endMs > prev.endAt!.getTime()) {
      prev = ev;
    }
  }
  if (!prev || !prev.endAt) return null;

  const gapMs = startMs - prev.endAt.getTime();
  if (gapMs < 0 || gapMs > POST_WAKING_NIGHT_WINDOW_MS) return null;

  const endLocal = localParts(prev.endAt, timeZone);
  if (endLocal.hour >= NIGHT_CLOSES_AT_HOUR) return null;

  const prevStartMs = prev.startAt.getTime();
  const closedByDayStart = live.some(
    (ev) =>
      ev.type === "day_start" &&
      ev.startAt.getTime() > prevStartMs &&
      ev.startAt.getTime() <= startMs,
  );
  if (closedByDayStart) return null;

  if (localParts(prev.startAt, timeZone).hour < NIGHT_CLOSES_AT_HOUR) {
    const morningStartMs = instantOfLocal(endLocal.date, 0, 0, timeZone).getTime();
    const prevAfterDayStart = live.some(
      (ev) =>
        ev.type === "day_start" &&
        ev.startAt.getTime() >= morningStartMs &&
        ev.startAt.getTime() <= prevStartMs,
    );
    if (prevAfterDayStart) return null;
  }

  return prev;
}

/** True when a sleep starting at `start` falls within 30 min of a pre-05:00 night waking (LUL-124). */
export function isPostWakingNightSleep(
  start: Date,
  events: readonly EventRow[],
  timeZone: string,
  excludeSleepId?: string,
): boolean {
  return postWakingNightPredecessor(start, events, timeZone, excludeSleepId) !== null;
}

/**
 * The clock rule for the start of the night:
 *
 * 1. a sleep that starts before 5:00 in the morning, or at 8 PM or later, is the night,
 *    whatever the plan holds (a plan made late may put bedtime at 11:30 PM);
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
  if (local.hour < NIGHT_CLOSES_AT_HOUR || local.hour >= NIGHT_BY_THE_HOUR_FROM) return true;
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
/** A bedtime row is the bedtime of a sleep when it lies less than this long after its start. */
const BEDTIME_WITHIN_MS = 14 * HOUR;
/** A sleep that is still going counts this long: after that the wake-up was not logged. */
const RUNS_INTO_FOR_MS = 24 * HOUR;
/**
 * An open night lasts this long at most. The app stops showing a night 18 hours after it
 * began, so a wake-up that is never logged ends the night on the server then too.
 */
const NIGHT_LASTS_MS = 18 * HOUR;

/**
 * A sleep that began in the afternoon or evening and is still going when bedtime has come has
 * become the night: an open sleep at 10:20 PM is not a nap, though it began at 5:40 PM, long
 * before the clock rule's 75 minutes. The app has the same rule (`runsIntoTheNight`).
 *
 * "Bedtime has come": `now` is at or after the first bedtime row that lies at or after the
 * start of the sleep, and less than 14 hours after it. The bedtime itself, not 75 minutes
 * before it, so a late nap is not turned into the night while bedtime is still ahead, however
 * late that bedtime is (a sleep that starts at 8 PM or later is the night by its start). A
 * plan without such a row takes 8 PM of that day for it.
 *
 * From then on the sleep is the night for as long as it goes on. The hour is not asked again,
 * so there is no flip to the day at 5:30 while the baby sleeps: only a wake-up ends a night.
 */
export function runsIntoTheNight(
  start: Date,
  rows: PlanRow[] | null,
  now: Date,
  timeZone: string,
): boolean {
  const since = now.getTime() - start.getTime();
  if (since < 0 || since >= RUNS_INTO_FOR_MS) return false;
  const local = localParts(start, timeZone);
  if (local.hour < RUNS_INTO_FROM_HOUR) return false;
  const bedtime =
    bedtimeAfter(start, rows) ??
    instantOfLocal(local.date, NIGHT_BY_THE_HOUR_FROM, 0, timeZone).getTime() - start.getTime();
  return since >= bedtime;
}

/** A nap row without a wake zone holds its sleep this long after its `likely`. */
const NAP_WITHOUT_WAKE_ZONE_MS = 65 * MINUTE;

/**
 * While the plan ties a sleep to a nap row, the sleep is that nap until the row's wake time:
 * `shouldWakeBy`, else `mustWakeBy`, else 65 minutes after its `likely`. The app has the
 * same. Undefined when no nap row names the sleep.
 */
function napUntil(sleep: EventRow, rows: PlanRow[] | null): number | undefined {
  const row = (rows ?? []).find(
    (candidate) => candidate.kind === "nap" && candidate.sleepEventId === sleep.id,
  );
  if (!row) return undefined;
  const wake = row.gradient?.shouldWakeBy ?? row.gradient?.mustWakeBy;
  return wake ? Date.parse(wake) : Date.parse(row.likely) + NAP_WITHOUT_WAKE_ZONE_MS;
}

/** How long after the start of a sleep its bedtime is planned, when the plan has a row for it. */
function bedtimeAfter(start: Date, rows: PlanRow[] | null): number | undefined {
  return bedtimes(rows)
    .map((row) => Date.parse(row.likely) - start.getTime())
    .filter((after) => after >= 0 && after < BEDTIME_WITHIN_MS)
    .sort((a, b) => a - b)[0];
}

/**
 * The rows that say when bedtime was planned for a sleep. A bedtime row that has been moved
 * onto the sleep itself says nothing: it is tied to the sleep and does not lie after its
 * start. (A row the model ties to a sleep in progress takes the start of that sleep as its
 * time when it was planned for another hour.)
 */
function plannedFor(sleep: EventRow, rows: PlanRow[] | null): PlanRow[] {
  return (rows ?? []).filter(
    (row) => !(row.sleepEventId === sleep.id && Date.parse(row.likely) <= sleep.startAt.getTime()),
  );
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

/** True when two nights are the same night in the same state. */
export const sameNight = (a: Night | null, b: Night | null) =>
  a === b ||
  (a !== null &&
    b !== null &&
    a.sleepEventId === b.sleepEventId &&
    a.startedAt === b.startedAt &&
    a.endedAt === b.endedAt);

const sameSet = (a: string[], b: string[]) =>
  a.length === b.length && a.every((id) => b.includes(id));

/**
 * The night after a turn, or at a read of the plan (then with no word of the model). Returns
 * `before` itself when nothing changed, so the caller can tell whether there is something to
 * save.
 *
 * A sleep is judged by its start once: against the plan as it was when the sleep began. A
 * "no" is remembered in `ruledOut` with the model's own "this is a nap", because the plan
 * changes for the sleep itself afterwards (the fallback moves the bedtime row onto a sleep it
 * ties to it), and a second look would judge the sleep against its own row.
 */
export function decideNight(input: NightInput): NightState {
  const { before, modelTies, now, timeZone } = input;
  const sleeps = input.sleeps
    .filter((sleep) => sleep.deletedAt === null && sleep.startAt.getTime() <= now.getTime())
    .sort((a, b) => a.startAt.getTime() - b.startAt.getTime());
  const dayStarts = (input.dayStarts ?? [])
    .filter(
      (ev) =>
        ev.type === "day_start" && ev.deletedAt === null && ev.startAt.getTime() <= now.getTime(),
    )
    .sort((a, b) => a.startAt.getTime() - b.startAt.getTime());
  /** Latest explicit `day_start` belonging to a night that started at `startedMs` (within 18 h). */
  const dayStartFor = (startedMs: number): EventRow | undefined =>
    dayStarts
      .filter(
        (ev) =>
          ev.startAt.getTime() >= startedMs && ev.startAt.getTime() - startedMs <= NIGHT_LASTS_MS,
      )
      .at(-1);
  /**
   * True when a sleep starting before 5:00 AM follows a `day_start` earlier that morning, so the
   * clock rule treats it as an early nap rather than opening a new night.
   */
  const startedAfterDayStart = (start: Date): boolean =>
    localParts(start, timeZone).hour < NIGHT_CLOSES_AT_HOUR &&
    dayStarts.some(
      (ev) =>
        ev.startAt.getTime() <= start.getTime() && start.getTime() - ev.startAt.getTime() < 12 * HOUR,
    );
  const nightEvents: EventRow[] = [...sleeps, ...dayStarts];
  const open = sleeps.filter((sleep) => sleep.endAt === null).at(-1);
  // The plan a sleep began under: this turn may have moved the bedtime.
  const startPlan = (sleep: EventRow) => plannedFor(sleep, input.rowsBefore ?? input.rows);
  // The night by time: the sleep was going when the bedtime of the plan came (`until` is now
  // for a sleep in progress, and its end for one that is over). Whatever the model called it
  // and whatever row it is tied to, with two limits. A sleep of a few minutes may be a false
  // start. And a sleep the plan ties to a nap row is that nap until the nap's wake time.
  // The bedtime is the one of the plan this turn saves (the model keeps a nap a nap by
  // moving it later), or of the plan before when this one has none for the sleep.
  const wentPastBedtime = (sleep: EventRow, until: Date): boolean => {
    if (until.getTime() - sleep.startAt.getTime() < MIN_SLEEP_MS) return false;
    const nap = napUntil(sleep, input.rows);
    if (nap !== undefined && (sleep.endAt ? until.getTime() <= nap : until.getTime() < nap)) {
      return false;
    }
    const rows =
      [input.rows, input.rowsBefore]
        .map((plan) => plannedFor(sleep, plan))
        .find((plan) => bedtimeAfter(sleep.startAt, plan) !== undefined) ?? null;
    return runsIntoTheNight(sleep.startAt, rows, until, timeZone);
  };
  const ranInto = open !== undefined && wentPastBedtime(open, now);

  let night = before.night;
  let closedBy: NightClosedBy | undefined = before.night?.endedAt ? before.closedBy : undefined;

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
    if (night && !night.endedAt && night.sleepEventId === sleepId) {
      night = null;
      closedBy = undefined;
    }
  }

  // Anchor sleep for a pre-05:00 night waking (LUL-124): earliest valid non-ruled-out sleep of that night.
  const anchorForPredecessor = (prevNight: EventRow): EventRow | null => {
    const closeMs = nextMorning(prevNight.startAt, timeZone);
    const prevEndMs = prevNight.endAt!.getTime();
    const candidates = sleeps.filter((s) => {
      if (!s.endAt) return false;
      const startMs = s.startAt.getTime();
      if (startMs > prevNight.startAt.getTime()) return false;
      if (closeMs - startMs > NIGHT_LASTS_MS) return false;
      if (s.endAt.getTime() - startMs < MIN_SLEEP_MS) return false;
      if (
        dayStarts.some(
          (ev) => ev.startAt.getTime() > startMs && ev.startAt.getTime() <= prevEndMs,
        )
      ) {
        return false;
      }
      return (
        (!ruledOut.has(s.id) && opensNightByClock(s.startAt, startPlan(s), timeZone)) ||
        wentPastBedtime(s, s.endAt)
      );
    });
    return candidates[0] ?? null;
  };

  if (night && !night.endedAt) {
    const first = sleeps.find((sleep) => sleep.id === night!.sleepEventId);
    const failedStart =
      first?.endAt != null && first.endAt.getTime() - first.startAt.getTime() < MIN_SLEEP_MS;
    if (!first || failedStart) {
      // Deleted, or over in a few minutes: there was no night yet.
      night = null;
      closedBy = undefined;
    } else if (night.startedAt !== first.startAt.toISOString()) {
      // The parent corrected the start of the sleep.
      night = { ...night, startedAt: first.startAt.toISOString() };
    }
  }

  if (night?.endedAt) {
    // A closed night follows its explicit day_start (if present), else its last sleep that began
    // before the night ended.
    const started = Date.parse(night.startedAt);
    const ds = dayStartFor(started);
    if (ds) {
      closedBy = "day_start";
      if (ds.startAt.toISOString() !== night.endedAt) {
        night = { ...night, endedAt: ds.startAt.toISOString() };
      }
    } else {
      const ended = Date.parse(night.endedAt);
      const last = sleeps
        .filter((sleep) => sleep.startAt.getTime() >= started && sleep.startAt.getTime() < ended)
        .at(-1);
      const closeAt = nightCloseTime(
        night,
        input.rows,
        input.rowsBefore,
        timeZone,
        input.modelCanWake,
      ).getTime();
      if (last && last.endAt === null) {
        // The wake-up was undone: the sleep goes on, and the night with it. Not once the
        // night is 18 hours old: then it was closed because nobody logged the wake-up.
        if (now.getTime() - started < NIGHT_LASTS_MS) {
          night = { sleepEventId: night.sleepEventId, startedAt: night.startedAt };
          closedBy = undefined;
        }
      } else if (closedBy === "day_start") {
        if (
          now.getTime() < closeAt &&
          now.getTime() - started < NIGHT_LASTS_MS &&
          (!last?.endAt || last.endAt.getTime() < closeAt)
        ) {
          // A day_start that closed this night early was deleted before the morning window:
          // the night is open again.
          night = { sleepEventId: night.sleepEventId, startedAt: night.startedAt };
          closedBy = undefined;
        } else if (last?.endAt) {
          // day_start was deleted after closeAt (or after 18 h): keep closed, and transfer
          // closure ownership to wake/clock so a later closeAt shift cannot reopen it.
          if (last.endAt.toISOString() !== night.endedAt) {
            night = { ...night, endedAt: last.endAt.toISOString() };
          }
          closedBy = last.endAt.getTime() >= closeAt ? "wake" : "clock";
        } else {
          closedBy = "clock";
        }
      } else if (last && last.endAt!.toISOString() !== night.endedAt) {
        // The parent corrected the wake-up, or logged it at last.
        night = { ...night, endedAt: last.endAt!.toISOString() };
        if (closedBy === "clock") {
          closedBy = last.endAt!.getTime() >= closeAt ? "wake" : "clock";
        }
      }
    }
  }

  // Open the night with the sleep in progress. Not with a sleep of the night that is closed:
  // that one was left open in the log, and its night is over.
  const ofClosedNight =
    open !== undefined &&
    night?.endedAt !== undefined &&
    open.startAt.getTime() < Date.parse(night.endedAt);
  if ((!night || night.endedAt) && open && !ofClosedNight) {
    const local = localParts(open.startAt, timeZone);
    const evening = local.hour >= EVENING_FROM_HOUR || local.hour < NIGHT_CLOSES_AT_HOUR;
    const afterDayStart = startedAfterDayStart(open.startAt);
    const prevNight =
      !ruledOut.has(open.id) && !afterDayStart
        ? postWakingNightPredecessor(open.startAt, nightEvents, timeZone, open.id)
        : null;
    // The model's tie to the bedtime row, the clock rule, a sleep within 30 min of a pre-5:00
    // night waking (LUL-124), or a sleep that has run into the night: any opens/continues it.
    // The last one also brings back a night that the model's nap row has just dropped above:
    // past bedtime the row of a sleep in progress says nothing (the model keeps that row), and
    // to keep such a sleep a nap the model moves the bedtime row later.
    let continued = false;
    if (prevNight && modelTies.get(open.id) !== "nap") {
      if (
        night?.endedAt &&
        closedBy !== "day_start" &&
        Date.parse(night.endedAt) === prevNight.endAt!.getTime()
      ) {
        night = { sleepEventId: night.sleepEventId, startedAt: night.startedAt };
        closedBy = undefined;
        ruledOut.delete(open.id);
        continued = true;
      } else {
        const anchor = anchorForPredecessor(prevNight);
        if (anchor) {
          night = { sleepEventId: anchor.id, startedAt: anchor.startAt.toISOString() };
          closedBy = undefined;
          ruledOut.delete(open.id);
          continued = true;
        }
      }
    }
    if (!continued) {
      const isNight =
        (modelTies.get(open.id) === "bedtime" && evening && !afterDayStart) ||
        (!ruledOut.has(open.id) &&
          !afterDayStart &&
          opensNightByClock(open.startAt, startPlan(open), timeZone)) ||
        ranInto;
      if (isNight) {
        night = { sleepEventId: open.id, startedAt: open.startAt.toISOString() };
        closedBy = undefined;
        ruledOut.delete(open.id);
      } else if (recent.has(open.id)) {
        // Judged by its start, once.
        ruledOut.add(open.id);
      }
    }
  }

  // Nobody looked while the last sleep was going (no pull and no event, or it was logged
  // after the fact): it is judged now. By its start, unless that was done or the model
  // called it a nap. And by time, as a sleep in progress is: it was going when bedtime came.
  const last = open ? undefined : sleeps.at(-1);
  if (
    last?.endAt &&
    recent.has(last.id) &&
    (!night || (night.endedAt && last.startAt.getTime() >= Date.parse(night.endedAt)))
  ) {
    const lasted = last.endAt.getTime() - last.startAt.getTime() >= MIN_SLEEP_MS;
    const afterDayStart = startedAfterDayStart(last.startAt);
    const prevNight =
      !ruledOut.has(last.id) && !afterDayStart
        ? postWakingNightPredecessor(last.startAt, nightEvents, timeZone, last.id)
        : null;
    let continued = false;
    if (prevNight && modelTies.get(last.id) !== "nap") {
      if (
        night?.endedAt &&
        closedBy !== "day_start" &&
        Date.parse(night.endedAt) === prevNight.endAt!.getTime()
      ) {
        night = { sleepEventId: night.sleepEventId, startedAt: night.startedAt };
        closedBy = undefined;
        ruledOut.delete(last.id);
        continued = true;
      } else if (lasted) {
        const anchor = anchorForPredecessor(prevNight);
        if (anchor) {
          night = { sleepEventId: anchor.id, startedAt: anchor.startAt.toISOString() };
          closedBy = undefined;
          ruledOut.delete(last.id);
          continued = true;
        }
      }
    }
    if (!continued) {
      const isNight =
        lasted &&
        ((!ruledOut.has(last.id) &&
          !afterDayStart &&
          opensNightByClock(last.startAt, startPlan(last), timeZone)) ||
          wentPastBedtime(last, last.endAt));
      if (isNight) {
        night = { sleepEventId: last.id, startedAt: last.startAt.toISOString() };
        closedBy = undefined;
        ruledOut.delete(last.id);
      }
    }
  }

  // Close the night: either an explicit `day_start` event after the night began, or awake at
  // or after the time from which a wake-up is the morning.
  if (night && !night.endedAt) {
    const started = Date.parse(night.startedAt);
    const ds = dayStartFor(started);
    if (ds) {
      night = { ...night, endedAt: ds.startAt.toISOString() };
      closedBy = "day_start";
    } else {
      const closeAt = nightCloseTime(
        night,
        input.rows,
        input.rowsBefore,
        timeZone,
        input.modelCanWake,
      ).getTime();
      const nightFinishedSleeps = (beforeMs?: number) => {
        const result: EventRow[] = [];
        for (const sleep of sleeps) {
          if (sleep.endAt === null) continue;
          const startMs = sleep.startAt.getTime();
          if (startMs < started) continue;
          if (beforeMs !== undefined && startMs >= beforeMs) continue;
          const belongs =
            sleep.id === night!.sleepEventId ||
            startMs < closeAt ||
            postWakingNightPredecessor(sleep.startAt, nightEvents, timeZone, sleep.id) !== null;
          if (!belongs) break;
          result.push(sleep);
        }
        return result.sort((a, b) => a.endAt!.getTime() - b.endAt!.getTime());
      };
      if (open) {
        // If the baby fell asleep at or after `closeAt`, they were awake when `closeAt` passed:
        // only keep the night open if this sleep continues a pre-5:00 night waking within 30 min.
        if (
          open.id !== night.sleepEventId &&
          open.startAt.getTime() >= closeAt &&
          postWakingNightPredecessor(open.startAt, nightEvents, timeZone, open.id) === null
        ) {
          const lastBeforeOpen = nightFinishedSleeps(open.startAt.getTime()).at(-1);
          if (lastBeforeOpen) {
            night = { ...night, endedAt: lastBeforeOpen.endAt!.toISOString() };
            closedBy = lastBeforeOpen.endAt!.getTime() >= closeAt ? "wake" : "clock";
          }
        }
      } else {
        const lastOfNight = nightFinishedSleeps().at(-1);
        // Awake at or after that time: the wake-up came then, or came before it and the baby is
        // still up. Either way the night ended with that wake-up.
        if (lastOfNight && now.getTime() >= closeAt) {
          night = { ...night, endedAt: lastOfNight.endAt!.toISOString() };
          closedBy = lastOfNight.endAt!.getTime() >= closeAt ? "wake" : "clock";
        }
      }
    }
  }

  // A wake-up that was never logged: 18 hours after it began the night is over, as in the
  // app. Its end is the time from which a wake-up would have been the morning, until the
  // parent logs the real one.
  if (night && !night.endedAt && now.getTime() - Date.parse(night.startedAt) >= NIGHT_LASTS_MS) {
    const closeAt = nightCloseTime(
      night,
      input.rows,
      input.rowsBefore,
      timeZone,
      input.modelCanWake,
    );
    night = { ...night, endedAt: closeAt.toISOString() };
    closedBy = "clock";
  }

  const ruled = [...ruledOut];
  return sameNight(night, before.night) &&
    sameSet(ruled, before.ruledOut) &&
    closedBy === before.closedBy
    ? before
    : { night, ruledOut: ruled, ...(closedBy ? { closedBy } : {}) };
}
