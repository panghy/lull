/**
 * Reads the plan's rows for the points that get a nudge. The planner owns the shape of
 * `plan.rows`; this file reads it loosely, so a field it does not know, a missing point or a
 * malformed row never stops the other nudges.
 *
 * The shape is the app's (ios/API.md): `{ id, kind, earliest, likely, latest, hardLimit?,
 * gradient?: { cueFrom, idealDown, mustDownBy, canWakeFrom, shouldWakeBy, mustWakeBy } }`, with
 * times as ISO 8601 text. The snake_case names of spec 5.5 are read too.
 */
import type { NudgeKind } from "../db/schema";

export interface PlanRowTimes {
  id: string;
  /** `nap`, `bedtime`, `dream_feed` or `feed`. */
  kind: string;
  /** The logged sleep this row is, once it has started. */
  sleepEventId?: string;
  earliest?: Date;
  likely?: Date;
  latest?: Date;
  hardLimit?: Date;
  cueFrom?: Date;
  mustDownBy?: Date;
  shouldWakeBy?: Date;
  mustWakeBy?: Date;
}

export interface PlanPoint {
  kind: NudgeKind;
  at: Date;
  rowId: string;
}

const HOUR_MS = 3_600_000;

function record(value: unknown): Record<string, unknown> | undefined {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

function time(source: Record<string, unknown> | undefined, ...names: string[]): Date | undefined {
  for (const name of names) {
    const value = source?.[name];
    if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}T/.test(value)) continue;
    const parsed = new Date(value);
    if (!Number.isNaN(parsed.getTime())) return parsed;
  }
  return undefined;
}

/** The rows of a stored plan, in plan order. `rows` is the JSON of `plan.rows`. */
export function planRows(rows: unknown): PlanRowTimes[] {
  if (!Array.isArray(rows)) return [];
  const out: PlanRowTimes[] = [];
  rows.forEach((raw, index) => {
    const row = record(raw);
    if (!row) return;
    const gradient = record(row.gradient);
    out.push({
      id: typeof row.id === "string" && row.id !== "" ? row.id : `row-${index}`,
      kind: typeof row.kind === "string" ? row.kind : "",
      sleepEventId: typeof row.sleepEventId === "string" ? row.sleepEventId : undefined,
      earliest: time(row, "earliest"),
      likely: time(row, "likely"),
      latest: time(row, "latest"),
      hardLimit: time(row, "hardLimit", "hard_limit"),
      cueFrom: time(gradient, "cueFrom", "cue_from"),
      mustDownBy: time(gradient, "mustDownBy", "must_down_by"),
      shouldWakeBy: time(gradient, "shouldWakeBy", "should_wake_by"),
      mustWakeBy: time(gradient, "mustWakeBy", "must_wake_by"),
    });
  });
  return out;
}

const isDreamFeed = (row: PlanRowTimes) => row.kind === "dream_feed";
const isFeedRow = (row: PlanRowTimes) => row.kind === "feed";
const isSleepRow = (row: PlanRowTimes) => row.kind === "nap" || row.kind === "bedtime";

export interface PlanPointsOptions {
  /** Only babies with `baby.dreamFeed === "open"` get a `dream_feed` nudge. */
  dreamFeedOpen?: boolean;
  /**
   * Non-deleted milk feeds (`feed_bottle` / `feed_breast`) logged at or before `now`.
   * Each feed covers the nearest eligible feed or dream-feed row whose window starts at most
   * 1 hour after the feed (`startAt >= (earliest ?? likely) - 1 h`), matching the app's
   * `FeedPredictions.list` rule; a covered `dream_feed` row gets no nudge.
   */
  feeds?: { startAt: Date }[];
}

/**
 * Ids of `feed` and `dream_feed` rows already accounted for by a logged milk feed.
 * Matches `FeedPredictions.list` on iOS: each feed goes to one row — of the rows it can be
 * (`startAt >= (earliest ?? likely) - 1 h`), the one whose `likely` time is nearest.
 */
export function coveredFeedRowIds(
  rows: PlanRowTimes[],
  feeds: { startAt: Date }[],
  dreamFeedOpen: boolean,
): Set<string> {
  const taken = new Set<string>();
  if (feeds.length === 0) return taken;
  const candidates = rows
    .filter(
      (row) =>
        row.likely !== undefined && (isFeedRow(row) || (isDreamFeed(row) && dreamFeedOpen)),
    )
    .sort((a, b) => a.likely!.getTime() - b.likely!.getTime());
  if (candidates.length === 0) return taken;
  for (const feed of feeds) {
    const t = feed.startAt.getTime();
    let best: PlanRowTimes | undefined;
    let bestDistance = Infinity;
    for (const row of candidates) {
      const windowStart = (row.earliest ?? row.likely!).getTime();
      if (t < windowStart - HOUR_MS) continue;
      const distance = Math.abs(row.likely!.getTime() - t);
      if (distance < bestDistance) {
        best = row;
        bestDistance = distance;
      }
    }
    if (best) taken.add(best.id);
  }
  return taken;
}

/**
 * True when any unseen milk feed started from 1 hour before `row`'s window onward
 * (`startAt >= (earliest ?? likely) - 1 h`). Matches iOS `FeedPredictions.list`'s overdue
 * suppression rule once `likely <= now`.
 */
export function hasFeedFromWindowLead(
  row: PlanRowTimes,
  feeds: { startAt: Date }[],
): boolean {
  const anchor = row.earliest ?? row.likely;
  if (!anchor || feeds.length === 0) return false;
  const cutoff = anchor.getTime() - HOUR_MS;
  return feeds.some((feed) => feed.startAt.getTime() >= cutoff);
}

/** Every point of the plan that gets a nudge, earliest first. */
export function planPoints(rows: PlanRowTimes[], options: PlanPointsOptions = {}): PlanPoint[] {
  const dreamFeedOpen = options.dreamFeedOpen === true;
  const coveredFeeds = coveredFeedRowIds(rows, options.feeds ?? [], dreamFeedOpen);
  const points: PlanPoint[] = [];
  const add = (kind: NudgeKind, at: Date | undefined, rowId: string) => {
    if (at) points.push({ kind, at, rowId });
  };
  for (const row of rows) {
    if (isDreamFeed(row)) {
      if (dreamFeedOpen && !coveredFeeds.has(row.id)) {
        add("dream_feed", row.likely, row.id);
      }
      continue;
    }
    if (!isSleepRow(row)) continue;
    // A row tied to a sleep has started: "put him down" has nothing to say for it, whatever
    // the stored plan still holds.
    if (!row.sleepEventId) add("must_put_down", row.mustDownBy, row.id);
    add("should_wake", row.shouldWakeBy, row.id);
    add("must_wake", row.mustWakeBy, row.id);
  }
  return points.sort((a, b) => a.at.getTime() - b.at.getTime());
}

/** Ended sleeps shorter than this are false starts and do not satisfy a planned put-down row. */
export const MIN_REAL_SLEEP_MS = 20 * 60_000;

export interface LoggedSleepSpan {
  id: string;
  startAt: Date;
  /** Null while the sleep is still in progress at `now`. */
  endAt: Date | null;
}

/**
 * True when a logged sleep already satisfies `row`'s `must_put_down` alert: the sleep belongs
 * to this row (`rowForSleep(rows, sleep)?.id === row.id`), and is either:
 * - still open,
 * - a real sleep (>= 20 min) that ran at least until `row.mustDownBy`, or
 * - for a `nap` row, a real sleep (>= 20 min) that started at or after the row's cue
 *   (`cueFrom ?? earliest ?? likely`), so a failed re-plan cannot fire "Put him down now"
 *   right after the nap ends.
 *
 * A pre-bedtime catnap ending before `mustDownBy`, a short false start (< 20 min), or a late
 * earlier nap tied to another row returns false so `must_put_down` still fires when needed.
 */
export function sleepSatisfiesPutDown(
  rows: PlanRowTimes[],
  row: PlanRowTimes,
  sleeps: readonly LoggedSleepSpan[],
): boolean {
  if (!row.mustDownBy || sleeps.length === 0) return false;
  const mustDownMs = row.mustDownBy.getTime();
  const cueMs = (row.cueFrom ?? row.earliest ?? row.likely)?.getTime();
  for (const sleep of sleeps) {
    if (rowForSleep(rows, sleep)?.id !== row.id) continue;
    if (sleep.endAt === null) return true;
    const durationMs = sleep.endAt.getTime() - sleep.startAt.getTime();
    if (durationMs < MIN_REAL_SLEEP_MS) continue;
    if (sleep.endAt.getTime() >= mustDownMs) return true;
    if (row.kind === "nap" && cueMs !== undefined && sleep.startAt.getTime() >= cueMs) {
      return true;
    }
  }
  return false;
}

/**
 * The row a sleep belongs to: the row the planner tied to that sleep event, or else, by the
 * app's own rule (HomeModel `nearestSleepRow`), a sleep row whose put-down window, widened by
 * 2 h before and 1 h after, holds the sleep's start. The nearest `likely` wins.
 */
export function rowForSleep(
  rows: PlanRowTimes[],
  sleep: { id: string; startAt: Date },
): PlanRowTimes | undefined {
  const tied = rows.find((row) => row.sleepEventId === sleep.id && isSleepRow(row));
  if (tied) return tied;
  const t = sleep.startAt.getTime();
  let best: PlanRowTimes | undefined;
  let bestDistance = Infinity;
  for (const row of rows) {
    // A row tied to another sleep is not this sleep's row.
    if (!isSleepRow(row) || !row.likely || row.sleepEventId) continue;
    const low = (row.cueFrom ?? row.earliest ?? row.likely).getTime() - 2 * HOUR_MS;
    const high = (row.mustDownBy ?? row.hardLimit ?? row.latest ?? row.likely).getTime() + HOUR_MS;
    if (t < low || t > high) continue;
    const distance = Math.abs(row.likely.getTime() - t);
    if (distance < bestDistance) {
      best = row;
      bestDistance = distance;
    }
  }
  return best;
}

/**
 * The point of a new plan that stands for `old` after a re-plan: the same kind on the same
 * row, or else the nearest point of that kind within 3 hours.
 */
export function matchingPoint(
  points: PlanPoint[],
  old: { kind: NudgeKind; rowId: string | null; fireAt: Date },
): PlanPoint | undefined {
  const sameKind = points.filter((point) => point.kind === old.kind);
  const sameRow = sameKind.filter((point) => point.rowId === old.rowId);
  const candidates = sameRow.length > 0 ? sameRow : sameKind;
  let best: PlanPoint | undefined;
  let bestDistance = 3 * HOUR_MS;
  for (const point of candidates) {
    const distance = Math.abs(point.at.getTime() - old.fireAt.getTime());
    if (distance <= bestDistance) {
      best = point;
      bestDistance = distance;
    }
  }
  return best;
}
