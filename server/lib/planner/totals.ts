/**
 * Deterministic actual + projected sleep and feed totals for `update_plan` and
 * `set_sleep_gradient` tool responses (LUL-28).
 *
 * Returns two complementary views:
 * - `calendarDay`: local midnight-to-midnight `[todayStart, tomorrowStart)` with exact
 *   1-minute clipping across overnight boundaries and 23h/25h DST days.
 * - `dayAndNight`: today's awake day from `dayStart` through tonight's bedtime and expected
 *   wake tomorrow morning.
 */
import type { VolumeUnit } from "../db/schema";
import { coveredFeedRowIds, hasFeedFromWindowLead, type PlanRowTimes } from "../nudges/points";
import type { EventRow } from "../serialize";
import { addDays, clock, instantOfLocal, localDate, localParts, minutesBetween, toLocalIso } from "../time";

import type { AgeReferenceRow } from "./age";
import { dropPostBedtimeFeeds, likelyUnloggedSleep } from "./guards";
import type { Night } from "./night";
import { dayState, isNightSleep, MIN_SLEEP_MS } from "./summaries";
import type { PlanRow } from "./types";
import { formatOz, formatOzRange, sumMlAsOz } from "./volume";

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const OPEN_SLEEP_MATCH_SLACK_MS = 90 * MINUTE;
const OPEN_NIGHT_BEDTIME_SLACK_MS = 6 * HOUR;
const UNLOGGED_SLEEP_MAX_AGE_MS = 24 * HOUR;
const WAKE_LOOKBACK_MIN_MINUTES = 5 * 60;
const WAKE_LOOKBACK_EXTRA_MINUTES = 60;
const FEED_LOOKBACK_MS = 5 * HOUR;
const FULL_FEED_MIN_ML = 60;
const FEED_GAP_MIN_NEWBORN = 90;
const FEED_GAP_MIN_DEFAULT = 120;
const NEWBORN_FEED_GAP_UNTIL_DAYS = 28;

export interface PlanTotalsInput {
  events: EventRow[];
  rows: PlanRow[];
  now: Date;
  timeZone: string;
  volumeUnit?: VolumeUnit;
  night?: Night | null;
  nightRuledOut?: ReadonlySet<string> | readonly string[];
  modelTies?: ReadonlyMap<string, PlanRow["kind"]>;
  /** Baby's age reference row, for wake-window range and unlogged-sleep checks. */
  reference?: AgeReferenceRow | null;
  /** Baby's reference age in days (corrected age when preemie), for feed-gap threshold and LUL-117. */
  referenceAgeDays?: number | null;
  /** When an open night ends (`nightCloseTime`), so night wakings do not measure to morning naps. */
  nightMorningAt?: Date | null;
}

export interface LoggedPlannedProjected {
  logged: number;
  planned: number;
  projected: number;
}

export interface NapTotals {
  loggedCount: number;
  plannedCount: number;
  projectedCount: number;
  loggedMin: number;
  plannedMin: number;
  projectedMin: number;
}

export interface MlRange {
  min: number;
  max: number;
}

export interface FeedTotals {
  loggedCount: number;
  plannedCount: number;
  projectedCount: number;
  bottle: {
    loggedCount: number;
    plannedCount: number;
    loggedMl: number;
    plannedMlRange: MlRange;
    projectedMlRange: MlRange;
    /** Present when the family uses fluid ounces (`volumeUnit === "oz"`). */
    loggedOz?: number;
    plannedOzRange?: MlRange;
    projectedOzRange?: MlRange;
    loggedVolume?: string;
    plannedVolume?: string;
    projectedVolume?: string;
  };
  breast: {
    loggedCount: number;
    plannedCount: number;
    loggedMin: number;
  };
}

export interface CalendarDayTotals {
  date: string;
  sleep: {
    totalMin: LoggedPlannedProjected;
    naps: NapTotals;
    nightMin: LoggedPlannedProjected;
  };
  feeds: FeedTotals;
}

export interface DayAndNightTotals {
  naps: NapTotals;
  nightSleep: {
    bedtimeAt: string | null;
    expectedWakeAt: string | null;
    loggedMin: number;
    plannedMin: number;
    projectedMin: number;
  };
  totalSleepMin: LoggedPlannedProjected;
  feeds: FeedTotals;
}

export interface WakeWindowStretch {
  beforeRowId: string;
  from: string;
  to: string;
  minutes: number;
  estimated?: boolean;
  /** Present on a logged-wake stretch when already awake at or past `ageRangeMin[1]` at `now`. */
  alreadyAwakeMin?: number;
  /** Present alongside `alreadyAwakeMin`: minutes from `now` until this planned sleep's `likely`. */
  minutesFromNow?: number;
}

export interface PlanWakeWindows {
  stretches: WakeWindowStretch[];
  longest: { beforeRowId: string; from: string; to: string; minutes: number } | null;
  ageRangeMin: [number, number] | null;
  exceedsAgeMaxByMin: number;
}

export interface FeedGapItem {
  beforeRowId: string;
  from: string;
  to: string;
  minutes: number;
  afterVolumeMl?: number;
  estimated?: boolean;
}

export interface PlanFeedGaps {
  gaps: FeedGapItem[];
  shortest: FeedGapItem | null;
  longest: FeedGapItem | null;
  minGapMin: number;
  underMinByMin: number;
}

export interface PlanTotals {
  calendarDay: CalendarDayTotals;
  dayAndNight: DayAndNightTotals;
  wakeWindows: PlanWakeWindows;
  feedGaps: PlanFeedGaps;
  estimated: boolean;
  unknownDurationCount: number;
  rowsMissingDuration: string[];
}

function clippedMinutes(start: Date, end: Date, windowStart: Date, windowEnd: Date): number {
  const fromMs = Math.max(start.getTime(), windowStart.getTime());
  const toMs = Math.min(end.getTime(), windowEnd.getTime());
  if (toMs <= fromMs) return 0;
  return minutesBetween(new Date(fromMs), new Date(toMs));
}

function cleanMl(value: number): number {
  return Math.round(value * 100) / 100;
}

/**
 * Resolves the expected end instant of a planned sleep row using strict priority:
 * 1. `row.gradient?.shouldWakeBy` (> start)
 * 2. `row.gradient?.canWakeFrom` (> start)
 * 3. `start + row.durationMin` (if set)
 * 4. `row.hardLimit` (> start)
 * 5. `null` (never fabricates a duration)
 */
function resolvePlannedSleepEnd(row: PlanRow, start: Date): Date | null {
  const startMs = start.getTime();
  const afterStart = (iso: string | undefined): Date | null => {
    if (!iso) return null;
    const ms = Date.parse(iso);
    return Number.isFinite(ms) && ms > startMs ? new Date(ms) : null;
  };

  return (
    afterStart(row.gradient?.shouldWakeBy) ??
    afterStart(row.gradient?.canWakeFrom) ??
    (row.durationMin !== undefined ? new Date(startMs + row.durationMin * MINUTE) : null) ??
    afterStart(row.hardLimit)
  );
}

function summarizeFeeds(
  loggedFeeds: EventRow[],
  plannedFeedRows: PlanRow[],
  now: Date,
  volumeUnit: VolumeUnit,
  clipWindow?: { start: Date; end: Date },
): FeedTotals {
  let bottleLoggedCount = 0;
  let bottleLoggedMl = 0;
  const loggedBottleMls: number[] = [];
  let breastLoggedCount = 0;
  let breastLoggedMin = 0;

  for (const ev of loggedFeeds) {
    if (ev.type === "feed_bottle") {
      bottleLoggedCount += 1;
      const taken = ev.payload.takenMl;
      if (typeof taken === "number" && Number.isFinite(taken) && taken > 0) {
        bottleLoggedMl += taken;
        loggedBottleMls.push(taken);
      }
    } else if (ev.type === "feed_breast") {
      breastLoggedCount += 1;
      const end = ev.endAt ?? now;
      breastLoggedMin += clipWindow
        ? clippedMinutes(ev.startAt, end, clipWindow.start, clipWindow.end)
        : Math.max(0, minutesBetween(ev.startAt, end));
    }
  }

  let bottlePlannedCount = 0;
  let plannedMlMin = 0;
  let plannedMlMax = 0;
  const plannedMins: number[] = [];
  const plannedMaxs: number[] = [];
  let breastPlannedCount = 0;

  for (const row of plannedFeedRows) {
    const isBottle =
      row.method === "bottle" || (row.method === undefined && row.volumeMl !== undefined);
    const isBreast = row.method === "breast";
    if (isBottle) {
      bottlePlannedCount += 1;
      if (row.volumeMl) {
        plannedMlMin += row.volumeMl.min;
        plannedMlMax += row.volumeMl.max;
        plannedMins.push(row.volumeMl.min);
        plannedMaxs.push(row.volumeMl.max);
      }
    } else if (isBreast) {
      breastPlannedCount += 1;
    }
  }

  const loggedCount = loggedFeeds.length;
  const plannedCount = plannedFeedRows.length;
  const roundedLoggedMl = cleanMl(bottleLoggedMl);
  const roundedPlannedMin = cleanMl(plannedMlMin);
  const roundedPlannedMax = cleanMl(plannedMlMax);
  const projectedMin = cleanMl(roundedLoggedMl + roundedPlannedMin);
  const projectedMax = cleanMl(roundedLoggedMl + roundedPlannedMax);

  return {
    loggedCount,
    plannedCount,
    projectedCount: loggedCount + plannedCount,
    bottle: {
      loggedCount: bottleLoggedCount,
      plannedCount: bottlePlannedCount,
      loggedMl: roundedLoggedMl,
      plannedMlRange: { min: roundedPlannedMin, max: roundedPlannedMax },
      projectedMlRange: {
        min: projectedMin,
        max: projectedMax,
      },
      ...(volumeUnit === "oz"
        ? (() => {
            // per-bottle 0.1 oz, then summed (LUL-34 R1), so the total matches the bottles shown one by one
            const loggedOz = sumMlAsOz(loggedBottleMls);
            const plannedMinOz = sumMlAsOz(plannedMins);
            const plannedMaxOz = sumMlAsOz(plannedMaxs);
            const round1 = (n: number) => Math.round(n * 10) / 10;
            const projectedMinOz = round1(loggedOz + plannedMinOz);
            const projectedMaxOz = round1(loggedOz + plannedMaxOz);
            return {
              loggedOz,
              plannedOzRange: { min: plannedMinOz, max: plannedMaxOz },
              projectedOzRange: { min: projectedMinOz, max: projectedMaxOz },
              loggedVolume: formatOz(loggedOz),
              plannedVolume: formatOzRange(plannedMinOz, plannedMaxOz),
              projectedVolume: formatOzRange(projectedMinOz, projectedMaxOz),
            };
          })()
        : {}),
    },
    breast: {
      loggedCount: breastLoggedCount,
      plannedCount: breastPlannedCount,
      loggedMin: breastLoggedMin,
    },
  };
}

interface ActiveSleepRow {
  row: PlanRow;
  status: "in_progress" | "planned";
  start: Date;
  expectedEnd: Date | null;
}

function bottleVolumeMl(ev: EventRow): number | undefined {
  if (typeof ev.payload.takenMl === "number" && Number.isFinite(ev.payload.takenMl)) {
    return ev.payload.takenMl;
  }
  if (typeof ev.payload.offeredMl === "number" && Number.isFinite(ev.payload.offeredMl)) {
    return ev.payload.offeredMl;
  }
  return undefined;
}

function isFullLoggedFeed(ev: EventRow): boolean {
  if (ev.type === "feed_breast") return true;
  if (ev.type !== "feed_bottle") return false;
  const vol = bottleVolumeMl(ev);
  return vol === undefined || vol >= FULL_FEED_MIN_ML;
}

export function computePlanTotals(input: PlanTotalsInput): PlanTotals {
  const {
    events,
    rows,
    now,
    timeZone,
    volumeUnit = "ml",
    night = null,
    nightRuledOut,
    modelTies,
    reference = null,
    referenceAgeDays = null,
    nightMorningAt = null,
  } = input;
  const ruledOutSet =
    nightRuledOut === undefined
      ? null
      : nightRuledOut instanceof Set
        ? nightRuledOut
        : new Set(nightRuledOut);
  const nowMs = now.getTime();
  const todayDate = localDate(now, timeZone);
  const tomorrowDate = addDays(todayDate, 1);
  const todayStart = instantOfLocal(todayDate, 0, 0, timeZone);
  const tomorrowStart = instantOfLocal(tomorrowDate, 0, 0, timeZone);
  const todayStartMs = todayStart.getTime();
  const tomorrowStartMs = tomorrowStart.getTime();

  const liveEvents = events.filter(
    (ev) => ev.deletedAt === null && ev.startAt.getTime() <= nowMs,
  );

  // Exclude finished failed attempts (< MIN_SLEEP_MS); keep open sleeps regardless of elapsed time.
  const validSleeps = liveEvents
    .filter(
      (ev) =>
        ev.type === "sleep" &&
        (ev.endAt === null || ev.endAt.getTime() - ev.startAt.getTime() >= MIN_SLEEP_MS),
    )
    .sort((a, b) => a.startAt.getTime() - b.startAt.getTime());

  const sleepById = new Map(validSleeps.map((sleep) => [sleep.id, sleep]));
  const openSleep = validSleeps.filter((sleep) => sleep.endAt === null).at(-1) ?? null;

  const day = dayState(events, now, timeZone, night);
  const explicitDayStart = liveEvents
    .filter((ev) => ev.type === "day_start" && nowMs - ev.startAt.getTime() <= 18 * HOUR)
    .sort((a, b) => a.startAt.getTime() - b.startAt.getTime())
    .at(-1);

  const sleepRows = rows.filter((row) => row.kind === "nap" || row.kind === "bedtime");

  // Match openSleep to its plan row: explicit sleepEventId first, else nearest unlinked row
  // within 90 minutes of startAt (matching plans.ts `linkOpenSleep`).
  let openSleepRowId: string | null = null;
  if (openSleep) {
    const explicit = sleepRows.find((row) => row.sleepEventId === openSleep.id);
    if (explicit) {
      openSleepRowId = explicit.id;
    } else {
      const candidate = sleepRows
        .filter((row) => {
          if (row.sleepEventId) return false;
          const anchor = Date.parse(row.gradient?.idealDown ?? row.likely);
          return Math.abs(anchor - openSleep.startAt.getTime()) <= OPEN_SLEEP_MATCH_SLACK_MS;
        })
        .sort((a, b) => {
          const anchorA = Date.parse(a.gradient?.idealDown ?? a.likely);
          const anchorB = Date.parse(b.gradient?.idealDown ?? b.likely);
          return (
            Math.abs(anchorA - openSleep.startAt.getTime()) -
            Math.abs(anchorB - openSleep.startAt.getTime())
          );
        })[0];
      if (candidate) openSleepRowId = candidate.id;
    }
  }

  const rowKindBySleepId = new Map<string, PlanRow["kind"]>();
  for (const row of sleepRows) {
    if (row.sleepEventId) rowKindBySleepId.set(row.sleepEventId, row.kind);
  }
  if (openSleep && openSleepRowId) {
    const matched = sleepRows.find((row) => row.id === openSleepRowId);
    if (matched) rowKindBySleepId.set(openSleep.id, matched.kind);
  }

  const nightStartedMs = night ? Date.parse(night.startedAt) : null;
  const nightEndedMs = night?.endedAt !== undefined ? Date.parse(night.endedAt) : null;

  const isSleepNight = (sleep: EventRow): boolean => {
    const tie = modelTies?.get(sleep.id);
    if (tie === "bedtime") return true;
    if (tie === "nap") return false;

    const linkedKind = rowKindBySleepId.get(sleep.id);
    if (linkedKind === "bedtime") return true;
    if (linkedKind === "nap") return false;

    if (night && nightStartedMs !== null) {
      if (sleep.id === night.sleepEventId) return true;
      const startMs = sleep.startAt.getTime();
      if (startMs >= nightStartedMs && (nightEndedMs === null || startMs < nightEndedMs)) {
        return true;
      }
    }

    if (ruledOutSet?.has(sleep.id)) return false;
    if (sleep.plannedRow?.kind === "nap") return false;
    if (sleep.plannedRow?.kind === "bedtime") return true;

    if (
      explicitDayStart &&
      sleep.startAt.getTime() >= explicitDayStart.startAt.getTime() &&
      localParts(sleep.startAt, timeZone).hour < 18
    ) {
      return false;
    }

    return isNightSleep(sleep.startAt, timeZone, liveEvents, sleep.id);
  };

  // Resolve active (in-progress or upcoming) sleep rows, strictly deduplicating finished sleeps
  // and excluding stale past unstarted rows (`latest < now`). During an open night (including
  // mid-night wakings or resumed segments), keep tonight's bedtime row in-progress anchored at
  // `night.startedAt` so remaining `[now, expectedEnd]` is always projected accurately.
  const isOpenNight = night !== null && night.endedAt === undefined && nightStartedMs !== null;
  const activeSleepRows: ActiveSleepRow[] = [];
  for (const row of sleepRows) {
    const linked = row.sleepEventId ? sleepById.get(row.sleepEventId) : undefined;
    const belongsToOpenNight =
      isOpenNight &&
      row.kind === "bedtime" &&
      (row.sleepEventId === night.sleepEventId ||
        (linked !== undefined && linked.startAt.getTime() >= nightStartedMs) ||
        (row.sleepEventId === undefined &&
          Math.abs(Date.parse(row.likely) - nightStartedMs) <= OPEN_NIGHT_BEDTIME_SLACK_MS));

    if (belongsToOpenNight) {
      const start = new Date(nightStartedMs);
      activeSleepRows.push({
        row,
        status: "in_progress",
        start,
        expectedEnd: resolvePlannedSleepEnd(row, start),
      });
      continue;
    }

    if (linked) {
      if (linked.endAt !== null) {
        // Finished sleep already accounted for in logged totals — never double-count.
        continue;
      }
      const start = linked.startAt;
      activeSleepRows.push({
        row,
        status: "in_progress",
        start,
        expectedEnd: resolvePlannedSleepEnd(row, start),
      });
      continue;
    }

    if (openSleep && row.id === openSleepRowId) {
      const start = openSleep.startAt;
      activeSleepRows.push({
        row,
        status: "in_progress",
        start,
        expectedEnd: resolvePlannedSleepEnd(row, start),
      });
      continue;
    }

    // Unstarted planned sleep row: exclude if latest < now.
    if (Date.parse(row.latest) < nowMs) continue;

    const start = new Date(row.likely);
    activeSleepRows.push({
      row,
      status: "planned",
      start,
      expectedEnd: resolvePlannedSleepEnd(row, start),
    });
  }

  const missingDurationIds = new Set<string>();
  const noteMissingIfNull = (entry: ActiveSleepRow) => {
    if (entry.expectedEnd === null) missingDurationIds.add(entry.row.id);
  };

  /* -------------------- View A: calendarDay [todayStart, tomorrowStart) -------------------- */
  let calNapLoggedCount = 0;
  let calNapLoggedMin = 0;
  let calNapPlannedCount = 0;
  let calNapPlannedMin = 0;
  let calNightLogged = 0;
  let calNightPlanned = 0;

  for (const sleep of validSleeps) {
    const end = sleep.endAt ?? now;
    const clipped = clippedMinutes(sleep.startAt, end, todayStart, tomorrowStart);
    const startsToday =
      sleep.startAt.getTime() >= todayStartMs && sleep.startAt.getTime() < tomorrowStartMs;
    const overlapsToday = clipped > 0 || (sleep.endAt === null && startsToday);
    if (!overlapsToday) continue;

    if (isSleepNight(sleep)) {
      calNightLogged += clipped;
    } else {
      calNapLoggedCount += 1;
      calNapLoggedMin += clipped;
    }
  }

  for (const entry of activeSleepRows) {
    const { row, status, start, expectedEnd } = entry;
    if (row.kind === "nap") {
      if (status === "in_progress") {
        // Counted once via openSleep in calNapLoggedCount; only remaining [now, expectedEnd] is planned.
        noteMissingIfNull(entry);
        if (expectedEnd && expectedEnd.getTime() > nowMs) {
          calNapPlannedMin += clippedMinutes(now, expectedEnd, todayStart, tomorrowStart);
        }
      } else {
        const startsToday =
          start.getTime() >= todayStartMs && start.getTime() < tomorrowStartMs;
        const clipped = expectedEnd
          ? clippedMinutes(start, expectedEnd, todayStart, tomorrowStart)
          : 0;
        if (startsToday || clipped > 0) {
          noteMissingIfNull(entry);
          calNapPlannedCount += 1;
          calNapPlannedMin += clipped;
        }
      }
    } else {
      // bedtime row
      if (status === "in_progress") {
        noteMissingIfNull(entry);
        if (expectedEnd && expectedEnd.getTime() > nowMs) {
          calNightPlanned += clippedMinutes(now, expectedEnd, todayStart, tomorrowStart);
        }
      } else {
        const startsToday =
          start.getTime() >= todayStartMs && start.getTime() < tomorrowStartMs;
        const clipped = expectedEnd
          ? clippedMinutes(start, expectedEnd, todayStart, tomorrowStart)
          : 0;
        if (startsToday || clipped > 0) {
          noteMissingIfNull(entry);
          calNightPlanned += clipped;
        }
      }
    }
  }

  const calTotalLogged = calNapLoggedMin + calNightLogged;
  const calTotalPlanned = calNapPlannedMin + calNightPlanned;

  const liveFeeds = liveEvents.filter(
    (ev) => ev.type === "feed_bottle" || ev.type === "feed_breast",
  );
  const allFeedRows = rows.filter((row) => row.kind === "feed" || row.kind === "dream_feed");
  const feedRowTimesById = new Map<string, PlanRowTimes>();
  const feedRowTimes: PlanRowTimes[] = allFeedRows.map((row) => {
    const times: PlanRowTimes = {
      id: row.id,
      kind: row.kind,
      earliest: new Date(row.earliest),
      likely: new Date(row.likely),
      latest: new Date(row.latest),
    };
    feedRowTimesById.set(row.id, times);
    return times;
  });
  const coveredFeeds = coveredFeedRowIds(feedRowTimes, liveFeeds, true);
  const activePlannedFeeds = allFeedRows.filter((row) => {
    if (coveredFeeds.has(row.id)) return false;
    const isOverdue = row.dueNow === true || Date.parse(row.likely) <= nowMs;
    if (isOverdue && hasFeedFromWindowLead(feedRowTimesById.get(row.id)!, liveFeeds)) {
      return false;
    }
    return Date.parse(row.latest) >= nowMs || row.dueNow === true;
  });

  const calLoggedFeeds = liveFeeds.filter(
    (ev) => ev.startAt.getTime() >= todayStartMs && ev.startAt.getTime() < tomorrowStartMs,
  );
  const calPlannedFeeds = activePlannedFeeds.filter((row) => {
    const atMs = Date.parse(row.likely);
    return atMs >= todayStartMs && atMs < tomorrowStartMs;
  });

  const calendarDay: CalendarDayTotals = {
    date: todayDate,
    sleep: {
      totalMin: {
        logged: calTotalLogged,
        planned: calTotalPlanned,
        projected: calTotalLogged + calTotalPlanned,
      },
      naps: {
        loggedCount: calNapLoggedCount,
        plannedCount: calNapPlannedCount,
        projectedCount: calNapLoggedCount + calNapPlannedCount,
        loggedMin: calNapLoggedMin,
        plannedMin: calNapPlannedMin,
        projectedMin: calNapLoggedMin + calNapPlannedMin,
      },
      nightMin: {
        logged: calNightLogged,
        planned: calNightPlanned,
        projected: calNightLogged + calNightPlanned,
      },
    },
    feeds: summarizeFeeds(calLoggedFeeds, calPlannedFeeds, now, volumeUnit, {
      start: todayStart,
      end: tomorrowStart,
    }),
  };

  /* -------------------- View B: dayAndNight (dayStart -> tomorrow morning) -------------------- */
  const isOvernightCycle = isOpenNight || localParts(now, timeZone).hour < 5;
  const tonightFloorMs = isOpenNight
    ? nightStartedMs
    : day.dayStart !== null
      ? day.dayStart.getTime()
      : localParts(now, timeZone).hour < 5
        ? instantOfLocal(addDays(todayDate, -1), 16, 0, timeZone).getTime()
        : instantOfLocal(todayDate, 12, 0, timeZone).getTime();

  let horizonStart: Date;
  if (day.dayStart !== null && day.dayStart.getTime() <= tonightFloorMs) {
    horizonStart = day.dayStart;
  } else if (isOvernightCycle) {
    const atNightStart = new Date(tonightFloorMs);
    const priorDay = dayState(events, atNightStart, timeZone);
    if (priorDay.dayStart !== null && priorDay.dayStart.getTime() <= tonightFloorMs) {
      horizonStart = priorDay.dayStart;
    } else {
      horizonStart = instantOfLocal(localDate(atNightStart, timeZone), 0, 0, timeZone);
    }
  } else {
    horizonStart = todayStart;
  }
  const horizonStartMs = horizonStart.getTime();

  let dnNapLoggedCount = 0;
  let dnNapLoggedMin = 0;
  let dnNightLoggedMin = 0;
  let tonightFirstSleepStart: Date | null = null;

  for (const sleep of validSleeps) {
    const startMs = sleep.startAt.getTime();
    const end = sleep.endAt ?? now;
    const dur = Math.max(0, minutesBetween(sleep.startAt, end));
    if (isSleepNight(sleep)) {
      if (startMs >= tonightFloorMs) {
        dnNightLoggedMin += dur;
        if (!tonightFirstSleepStart || startMs < tonightFirstSleepStart.getTime()) {
          tonightFirstSleepStart = sleep.startAt;
        }
      }
    } else if (startMs >= horizonStartMs) {
      dnNapLoggedCount += 1;
      dnNapLoggedMin += dur;
    }
  }

  const tonightBedtime =
    activeSleepRows
      .filter((entry) => entry.row.kind === "bedtime")
      .sort((a, b) => a.start.getTime() - b.start.getTime())[0] ?? null;

  const bedtimeStartMs = tonightBedtime ? tonightBedtime.start.getTime() : null;

  let dnNapPlannedCount = 0;
  let dnNapPlannedMin = 0;

  for (const entry of activeSleepRows) {
    if (entry.row.kind !== "nap") continue;
    if (entry.status === "in_progress") {
      noteMissingIfNull(entry);
      if (entry.expectedEnd && entry.expectedEnd.getTime() > nowMs) {
        dnNapPlannedMin += Math.max(0, minutesBetween(now, entry.expectedEnd));
      }
    } else {
      if (bedtimeStartMs !== null && entry.start.getTime() > bedtimeStartMs) continue;
      noteMissingIfNull(entry);
      dnNapPlannedCount += 1;
      if (entry.expectedEnd) {
        dnNapPlannedMin += Math.max(0, minutesBetween(entry.start, entry.expectedEnd));
      }
    }
  }

  let dnNightPlannedMin = 0;
  let expectedWakeAt: string | null = null;
  if (tonightBedtime) {
    noteMissingIfNull(tonightBedtime);
    if (tonightBedtime.expectedEnd) {
      expectedWakeAt = toLocalIso(tonightBedtime.expectedEnd, timeZone);
      const from = tonightBedtime.status === "in_progress" ? now : tonightBedtime.start;
      dnNightPlannedMin = Math.max(0, minutesBetween(from, tonightBedtime.expectedEnd));
    }
  }

  const bedtimeAt = tonightFirstSleepStart
    ? toLocalIso(tonightFirstSleepStart, timeZone)
    : tonightBedtime
      ? toLocalIso(tonightBedtime.start, timeZone)
      : null;

  const dnLoggedFeeds = liveFeeds.filter((ev) => ev.startAt.getTime() >= horizonStartMs);
  const dnTotalLogged = dnNapLoggedMin + dnNightLoggedMin;
  const dnTotalPlanned = dnNapPlannedMin + dnNightPlannedMin;

  const dayAndNight: DayAndNightTotals = {
    naps: {
      loggedCount: dnNapLoggedCount,
      plannedCount: dnNapPlannedCount,
      projectedCount: dnNapLoggedCount + dnNapPlannedCount,
      loggedMin: dnNapLoggedMin,
      plannedMin: dnNapPlannedMin,
      projectedMin: dnNapLoggedMin + dnNapPlannedMin,
    },
    nightSleep: {
      bedtimeAt,
      expectedWakeAt,
      loggedMin: dnNightLoggedMin,
      plannedMin: dnNightPlannedMin,
      projectedMin: dnNightLoggedMin + dnNightPlannedMin,
    },
    totalSleepMin: {
      logged: dnTotalLogged,
      planned: dnTotalPlanned,
      projected: dnTotalLogged + dnTotalPlanned,
    },
    feeds: summarizeFeeds(dnLoggedFeeds, activePlannedFeeds, now, volumeUnit),
  };

  /* -------------------- View C: wakeWindows (upcoming awake stretches) -------------------- */
  const ageRangeMin: [number, number] | null = reference
    ? [reference.wakeWindowMin[0], reference.wakeWindowMin[1]]
    : null;
  const sortedActiveSleeps = [...activeSleepRows].sort(
    (a, b) => a.start.getTime() - b.start.getTime(),
  );
  const upcomingSleeps = sortedActiveSleeps.filter(
    (entry) => entry.status === "planned" && !entry.row.sleepEventId,
  );

  const stretches: WakeWindowStretch[] = [];
  if (!openSleep && upcomingSleeps.length > 0) {
    const first = upcomingSleeps[0]!;
    const lastFinishedEnd =
      day.lastWakeAt && day.lastWakeAt.getTime() <= nowMs ? day.lastWakeAt : null;
    const latestDayStart =
      liveEvents
        .filter((ev) => ev.type === "day_start")
        .sort((a, b) => a.startAt.getTime() - b.startAt.getTime())
        .at(-1)?.startAt ?? null;
    const lastWakeAt =
      lastFinishedEnd && latestDayStart
        ? lastFinishedEnd.getTime() >= latestDayStart.getTime()
          ? lastFinishedEnd
          : latestDayStart
        : (lastFinishedEnd ?? latestDayStart);

    if (lastWakeAt) {
      const afterNight =
        nightMorningAt !== null && first.start.getTime() >= nightMorningAt.getTime();
      const awakeMs = nowMs - lastWakeAt.getTime();
      const wakeLookbackMs =
        Math.max(
          WAKE_LOOKBACK_MIN_MINUTES,
          (ageRangeMin?.[1] ?? 0) + WAKE_LOOKBACK_EXTRA_MINUTES,
        ) * MINUTE;
      const unlogged =
        awakeMs >= UNLOGGED_SLEEP_MAX_AGE_MS ||
        (reference !== null && likelyUnloggedSleep({ now, lastWakeAt, reference }) !== null);

      if (!afterNight && !unlogged && awakeMs >= 0 && awakeMs <= wakeLookbackMs) {
        const minutes = minutesBetween(lastWakeAt, first.start);
        if (minutes >= 0) {
          const alreadyAwakeMin = minutesBetween(lastWakeAt, now);
          const alreadyPastMax = ageRangeMin !== null && alreadyAwakeMin >= ageRangeMin[1];
          stretches.push({
            beforeRowId: first.row.id,
            from: clock(lastWakeAt, timeZone),
            to: clock(first.start, timeZone),
            minutes,
            ...(alreadyPastMax
              ? {
                  alreadyAwakeMin,
                  minutesFromNow: minutesBetween(now, first.start),
                }
              : {}),
          });
        }
      }
    }
  }

  for (let i = 0; i + 1 < sortedActiveSleeps.length; i += 1) {
    const prev = sortedActiveSleeps[i]!;
    const next = sortedActiveSleeps[i + 1]!;
    if (prev.row.kind !== "nap") continue;
    if (prev.status === "in_progress" && openSleep && isSleepNight(openSleep)) continue;
    if (prev.expectedEnd === null) continue;
    if (next.status !== "planned" || next.row.sleepEventId) continue;
    const minutes = minutesBetween(prev.expectedEnd, next.start);
    if (minutes < 0) continue;
    stretches.push({
      beforeRowId: next.row.id,
      from: clock(prev.expectedEnd, timeZone),
      to: clock(next.start, timeZone),
      minutes,
      estimated: true,
    });
  }

  let longestStretch: WakeWindowStretch | null = null;
  for (const stretch of stretches) {
    if (!longestStretch || stretch.minutes > longestStretch.minutes) {
      longestStretch = stretch;
    }
  }
  const longestWake = longestStretch
    ? {
        beforeRowId: longestStretch.beforeRowId,
        from: longestStretch.from,
        to: longestStretch.to,
        minutes: longestStretch.minutes,
      }
    : null;
  const wakeWindows: PlanWakeWindows = {
    stretches,
    longest: longestWake,
    ageRangeMin,
    exceedsAgeMaxByMin:
      ageRangeMin && longestWake ? Math.max(0, longestWake.minutes - ageRangeMin[1]) : 0,
  };

  /* -------------------- View D: feedGaps (start-to-start full milk feeds) -------------------- */
  const minGapMin =
    referenceAgeDays !== null && referenceAgeDays < NEWBORN_FEED_GAP_UNTIL_DAYS
      ? FEED_GAP_MIN_NEWBORN
      : FEED_GAP_MIN_DEFAULT;
  const lastFullLoggedFeed =
    liveEvents
      .filter(isFullLoggedFeed)
      .sort((a, b) => a.startAt.getTime() - b.startAt.getTime())
      .at(-1) ?? null;
  const recentFullLoggedFeed =
    lastFullLoggedFeed && nowMs - lastFullLoggedFeed.startAt.getTime() <= FEED_LOOKBACK_MS
      ? lastFullLoggedFeed
      : null;

  const sleepStarts = new Map<string, Date>();
  const sleepEnds = new Map<string, Date>();
  for (const ev of liveEvents) {
    if (ev.type !== "sleep") continue;
    sleepStarts.set(ev.id, ev.startAt);
    if (ev.endAt) sleepEnds.set(ev.id, ev.endAt);
  }
  const lul117DroppedIds = new Set(
    dropPostBedtimeFeeds(rows, referenceAgeDays, {
      now,
      timeZone,
      sleepStarts,
      sleepEnds,
      events: liveEvents,
    }).dropped.map((entry) => entry.rowId),
  );

  const upcomingRegularFeeds = rows
    .filter(
      (row) =>
        row.kind === "feed" &&
        row.dueNow !== true &&
        !lul117DroppedIds.has(row.id) &&
        Number.isFinite(Date.parse(row.likely)) &&
        Date.parse(row.latest) >= nowMs,
    )
    .sort((a, b) => Date.parse(a.likely) - Date.parse(b.likely));

  type FeedAnchor = { at: Date; isPlanned: boolean; volumeMl?: number };
  let prevFeed: FeedAnchor | null = recentFullLoggedFeed
    ? {
        at: recentFullLoggedFeed.startAt,
        isPlanned: false,
        ...(recentFullLoggedFeed.type === "feed_bottle"
          ? (() => {
              const vol = bottleVolumeMl(recentFullLoggedFeed);
              return vol !== undefined ? { volumeMl: vol } : {};
            })()
          : {}),
      }
    : null;

  const gaps: FeedGapItem[] = [];
  for (const row of upcomingRegularFeeds) {
    const to = new Date(row.likely);
    if (prevFeed) {
      const minutes = minutesBetween(prevFeed.at, to);
      if (minutes < 0) continue;
      gaps.push({
        beforeRowId: row.id,
        from: clock(prevFeed.at, timeZone),
        to: clock(to, timeZone),
        minutes,
        ...(prevFeed.volumeMl !== undefined ? { afterVolumeMl: prevFeed.volumeMl } : {}),
        ...(prevFeed.isPlanned ? { estimated: true } : {}),
      });
    }
    prevFeed = { at: to, isPlanned: true };
  }

  let shortestGap: FeedGapItem | null = null;
  let longestGap: FeedGapItem | null = null;
  for (const gap of gaps) {
    if (!shortestGap || gap.minutes < shortestGap.minutes) shortestGap = gap;
    if (!longestGap || gap.minutes > longestGap.minutes) longestGap = gap;
  }
  const feedGaps: PlanFeedGaps = {
    gaps,
    shortest: shortestGap,
    longest: longestGap,
    minGapMin,
    underMinByMin: shortestGap ? Math.max(0, minGapMin - shortestGap.minutes) : 0,
  };

  const rowsMissingDuration = [...missingDurationIds];
  return {
    calendarDay,
    dayAndNight,
    wakeWindows,
    feedGaps,
    estimated: rowsMissingDuration.length > 0,
    unknownDurationCount: rowsMissingDuration.length,
    rowsMissingDuration,
  };
}
