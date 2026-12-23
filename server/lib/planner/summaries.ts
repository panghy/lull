/**
 * What the log says about a day: the baby's state now, and one summary row per day
 * (the `get_daily_summaries` tool and "yesterday" in the planner's context).
 */
import type { VolumeUnit } from "../db/schema";
import type { EventRow } from "../serialize";
import { addDays, instantOfLocal, localParts, minutesBetween } from "../time";

import {
  isPostWakingNightSleep,
  POST_WAKING_NIGHT_WINDOW_MS,
  type Night,
} from "./night";
import { formatOz, sumMlAsOz } from "./volume";

/** A sleep that starts from this local hour, or before `NIGHT_ENDS_HOUR`, is night sleep. */
const NIGHT_STARTS_HOUR = 18;
const NIGHT_ENDS_HOUR = 5;

/** A finished sleep shorter than this is a failed attempt, not a sleep. */
export const MIN_SLEEP_MS = 20 * 60_000;

export function isNightSleep(
  start: Date,
  timeZone: string,
  events?: readonly EventRow[],
  excludeSleepId?: string,
): boolean {
  const { hour } = localParts(start, timeZone);
  if (hour >= NIGHT_STARTS_HOUR || hour < NIGHT_ENDS_HOUR) return true;
  if (events && events.length > 0) {
    return isPostWakingNightSleep(start, events, timeZone, excludeSleepId);
  }
  return false;
}

const live = (events: EventRow[]) => events.filter((event) => event.deletedAt === null);
const byStart = (a: EventRow, b: EventRow) => a.startAt.getTime() - b.startAt.getTime();

export interface DayState {
  /** The sleep in progress, if any. */
  openSleep: EventRow | null;
  /** The end of the last finished sleep, when he is awake now. */
  lastWakeAt: Date | null;
  /** This morning's wake-up: explicit `day_start`, closed night end, or end of the last night sleep within 18 h. */
  dayStart: Date | null;
  /** Day sleeps since the morning wake-up (or in the last 14 hours), finished or not. */
  napsToday: EventRow[];
}

/** Where the day stands at `now`, from the events of about the last day and a half. */
export function dayState(
  events: EventRow[],
  now: Date,
  timeZone: string,
  night?: Night | null,
): DayState {
  const allLive = live(events);
  const sleeps = allLive
    .filter((event) => event.type === "sleep" && event.startAt.getTime() <= now.getTime())
    .sort(byStart);
  const open = sleeps.filter((sleep) => sleep.endAt === null).at(-1) ?? null;
  const finished = sleeps.filter((sleep) => sleep.endAt !== null);
  // A sleep of a few minutes (a false start) does not restart the time awake.
  const byEnd = [...finished].sort((a, b) => a.endAt!.getTime() - b.endAt!.getTime());
  const lastFinished =
    byEnd
      .filter((sleep) => sleep.endAt!.getTime() - sleep.startAt.getTime() >= MIN_SLEEP_MS)
      .at(-1) ?? byEnd.at(-1);

  const explicitDayStart = allLive
    .filter(
      (ev) =>
        ev.type === "day_start" &&
        ev.startAt.getTime() <= now.getTime() &&
        now.getTime() - ev.startAt.getTime() <= 18 * 3_600_000,
    )
    .sort(byStart)
    .at(-1);
  const openNightStartMs =
    night && night.endedAt === undefined ? Date.parse(night.startedAt) : null;
  const dayStartSleep = [...finished]
    .reverse()
    .find(
      (sleep) =>
        isNightSleep(sleep.startAt, timeZone, allLive, sleep.id) &&
        !isNightSleep(sleep.endAt!, timeZone) &&
        now.getTime() - sleep.endAt!.getTime() <= 18 * 3_600_000 &&
        (openNightStartMs === null || sleep.startAt.getTime() < openNightStartMs) &&
        (!explicitDayStart ||
          sleep.startAt.getTime() < explicitDayStart.startAt.getTime() ||
          localParts(sleep.startAt, timeZone).hour >= NIGHT_STARTS_HOUR),
    );
  const closedNightEnd =
    night?.endedAt !== undefined
      ? (() => {
          const end = new Date(night.endedAt);
          return end.getTime() <= now.getTime() && now.getTime() - end.getTime() <= 18 * 3_600_000
            ? end
            : null;
        })()
      : null;

  const candidates = [dayStartSleep?.endAt, explicitDayStart?.startAt, closedNightEnd].filter(
    (d): d is Date => d != null,
  );
  const dayStart =
    candidates.length > 0
      ? candidates.reduce((latest, next) => (next.getTime() > latest.getTime() ? next : latest))
      : null;
  const since = dayStart ?? new Date(now.getTime() - 14 * 3_600_000);

  return {
    openSleep: open,
    lastWakeAt: open ? null : (lastFinished?.endAt ?? null),
    dayStart,
    napsToday: sleeps.filter((sleep) => {
      if (sleep.startAt.getTime() < since.getTime()) return false;
      if (explicitDayStart && sleep.startAt.getTime() >= explicitDayStart.startAt.getTime()) {
        // After an explicit day_start, any sleep before evening (18:00) counts as a nap of today,
        // even when the day started before 05:00.
        return localParts(sleep.startAt, timeZone).hour < NIGHT_STARTS_HOUR;
      }
      return !isNightSleep(sleep.startAt, timeZone, allLive, sleep.id);
    }),
  };
}

export interface DailySummary {
  date: string;
  daySleepMin: number;
  nightSleepMin: number;
  /** The longest single stretch of the night that starts on this date. */
  longestStretchMin: number;
  napCount: number;
  napLengthsMin: number[];
  /** Minutes awake between the sleeps of the day, from the morning wake-up to bedtime. */
  wakeWindowsMin: number[];
  nightWakings: number;
  feedCount: number;
  /** Bottle volume taken, in ml. Breast feeds have no volume. */
  bottleMl: number;
  /** Bottle volume taken in US fl oz (rounded to 0.1 oz); present when family uses "oz". */
  bottleOz?: number;
  /** Formatted bottle volume in the family's display unit; present when family uses "oz". */
  bottleVolume?: string;
  diapers: { wet: number; dirty: number };
}

/**
 * The summary of one local date. Day sleep: sleeps that start on the date between 05:00 and
 * 18:00. Night sleep: the night that starts that evening. Feeds and diapers: the calendar day.
 * Only finished sleeps count.
 */
export function dailySummary(
  events: EventRow[],
  date: string,
  timeZone: string,
  volumeUnit: VolumeUnit = "ml",
): DailySummary {
  const dayOpens = instantOfLocal(date, NIGHT_ENDS_HOUR, 0, timeZone).getTime();
  const nightOpens = instantOfLocal(date, NIGHT_STARTS_HOUR, 0, timeZone).getTime();
  const nightCloses = instantOfLocal(addDays(date, 1), NIGHT_ENDS_HOUR, 0, timeZone).getTime();
  const midnight = instantOfLocal(date, 0, 0, timeZone).getTime();
  const nextMidnight = instantOfLocal(addDays(date, 1), 0, 0, timeZone).getTime();

  const all = live(events).sort(byStart);
  const sleeps = all.filter((event) => event.type === "sleep" && event.endAt !== null);
  const startsIn = (event: EventRow, from: number, to: number) =>
    event.startAt.getTime() >= from && event.startAt.getTime() < to;
  const length = (sleep: EventRow) => minutesBetween(sleep.startAt, sleep.endAt!);

  const isPostWakingForMorning = (sleep: EventRow, morningMs: number) =>
    sleep.startAt.getTime() >= morningMs &&
    sleep.startAt.getTime() <= morningMs + POST_WAKING_NIGHT_WINDOW_MS &&
    isPostWakingNightSleep(sleep.startAt, all, timeZone, sleep.id);

  const naps = sleeps.filter(
    (sleep) => startsIn(sleep, dayOpens, nightOpens) && !isPostWakingForMorning(sleep, dayOpens),
  );
  const night = sleeps.filter(
    (sleep) =>
      startsIn(sleep, nightOpens, nightCloses) || isPostWakingForMorning(sleep, nightCloses),
  );
  // The night before, for the morning wake-up that opens the first wake window.
  const nightBefore = sleeps.filter(
    (sleep) =>
      (sleep.startAt.getTime() < dayOpens && sleep.endAt!.getTime() > dayOpens - 6 * 3_600_000) ||
      isPostWakingForMorning(sleep, dayOpens),
  );

  const wakeWindowsMin: number[] = [];
  let lastWake = nightBefore.at(-1)?.endAt ?? null;
  for (const sleep of [...naps, ...night.slice(0, 1)]) {
    if (lastWake && sleep.startAt.getTime() > lastWake.getTime()) {
      wakeWindowsMin.push(minutesBetween(lastWake, sleep.startAt));
    }
    lastWake = sleep.endAt;
  }

  const ofDay = all.filter((event) => startsIn(event, midnight, nextMidnight));
  const feeds = ofDay.filter(
    (event) => event.type === "feed_breast" || event.type === "feed_bottle",
  );
  const diapers = ofDay.filter((event) => event.type === "diaper");
  const sum = (values: number[]) => values.reduce((total, value) => total + value, 0);

  const bottleMls = feeds.map((feed) =>
    typeof feed.payload.takenMl === "number" ? feed.payload.takenMl : 0,
  );
  const bottleMl = sum(bottleMls);

  return {
    date,
    daySleepMin: sum(naps.map(length)),
    nightSleepMin: sum(night.map(length)),
    longestStretchMin: Math.max(0, ...night.map(length)),
    napCount: naps.length,
    napLengthsMin: naps.map(length),
    wakeWindowsMin,
    nightWakings: Math.max(0, night.length - 1),
    feedCount: feeds.length,
    bottleMl,
    ...(volumeUnit === "oz"
      ? { bottleOz: sumMlAsOz(bottleMls), bottleVolume: formatOz(sumMlAsOz(bottleMls)) }
      : {}),
    diapers: {
      wet: diapers.filter((d) => d.payload.kind === "wet" || d.payload.kind === "both").length,
      dirty: diapers.filter((d) => d.payload.kind === "dirty" || d.payload.kind === "both").length,
    },
  };
}
