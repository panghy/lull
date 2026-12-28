/**
 * Reads the plan's rows for the points that get a nudge. The planner owns the shape of
 * `plan.rows`; this file reads it loosely, so a field it does not know, a missing point or a
 * malformed row never stops the other nudges.
 *
 * The shape is the app's (ios/API.md): `{ id, kind, earliest, likely, latest, hardLimit?,
 * gradient?: { cueFrom, idealDown, mustDownBy, canWakeFrom, shouldWakeBy, mustWakeBy } }`, with
 * times as ISO 8601 text. The snake_case names of spec 5.5 are read too.
 */
import { createHash } from "node:crypto";

import type { NudgeKind, VolumeUnit } from "../db/schema";
import { feedAmountMlOf } from "../live-activities/project";

export interface PlanRowTimes {
  id: string;
  /** `nap`, `bedtime`, `dream_feed` or `feed`. */
  kind: string;
  /** The logged sleep this row is, once it has started. */
  sleepEventId?: string;
  method?: "bottle" | "breast";
  volumeMl?: { min: number; max: number };
  dueNow?: boolean;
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

function volumeRange(
  source: Record<string, unknown> | undefined,
): { min: number; max: number } | undefined {
  const raw = record(source?.volumeMl) ?? record(source?.volume_ml);
  if (!raw) return undefined;
  if (
    typeof raw.min === "number" &&
    Number.isFinite(raw.min) &&
    typeof raw.max === "number" &&
    Number.isFinite(raw.max)
  ) {
    return { min: raw.min, max: raw.max };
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
    const method =
      row.method === "bottle" || row.method === "breast" ? row.method : undefined;
    const volumeMl = volumeRange(row);
    const dueNow = row.dueNow === true || row.due_now === true ? true : undefined;
    out.push({
      id: typeof row.id === "string" && row.id !== "" ? row.id : `row-${index}`,
      kind: typeof row.kind === "string" ? row.kind : "",
      sleepEventId: typeof row.sleepEventId === "string" ? row.sleepEventId : undefined,
      ...(method ? { method } : {}),
      ...(volumeMl ? { volumeMl } : {}),
      ...(dueNow ? { dueNow } : {}),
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

const FEED_PREP_SHIFT_TOLERANCE_MS = 30 * 60_000;
export const FEED_PREP_SHIFT_TOLERANCE_SEC = 30 * 60;

/** Parses a `<rowId>@<earliestSec>` feed prep prediction key. */
export function parseFeedPrepKey(
  prediction: string | undefined,
): { rowId: string; sec: number } | undefined {
  if (!prediction) return undefined;
  const split = prediction.lastIndexOf("@");
  if (split <= 0) return undefined;
  const rowId = prediction.slice(0, split);
  const sec = Number(prediction.slice(split + 1));
  if (!Number.isInteger(sec) || sec < 0) return undefined;
  return { rowId, sec };
}

/**
 * True when two `feed_prep` slots refer to the same predicted feed: exact `collapseId` match,
 * or same `rowId` whose encoded `earliestSec` values are within ±30 min (handling slight
 * re-plan shifts without conflating a later reused row id such as `feed-1`).
 */
export function isSameFeedPrepSlot(
  a: { rowId?: string | null; collapseId?: string | null },
  b: { rowId?: string | null; collapseId?: string | null },
): boolean {
  if (a.collapseId && b.collapseId && a.collapseId === b.collapseId) return true;
  if (!a.rowId || !b.rowId || a.rowId !== b.rowId) return false;
  const secA = parseFeedPrepCollapseSec(a.collapseId);
  const secB = parseFeedPrepCollapseSec(b.collapseId);
  if (secA === undefined || secB === undefined) return false;
  return Math.abs(secA - secB) <= FEED_PREP_SHIFT_TOLERANCE_SEC;
}

/**
 * True when a plan row qualifies for a `feed_prep` reminder (matches iOS `PrepareReminders.swift`):
 * a regular `feed` row (never `dream_feed`), not already `dueNow`, with a `likely` time, and
 * either `method === "bottle"` or `method === undefined` with 7-day bottle volume history and a
 * positive formatted volume. Never `method === "breast"`.
 */
export function isBottlePrepRow(
  row: PlanRowTimes,
  hasBottleHistory: boolean,
  volumeUnit: VolumeUnit = "ml",
): boolean {
  if (row.kind !== "feed") return false;
  if (row.dueNow) return false;
  if (!row.likely) return false;
  if (row.method === "breast") return false;
  if (row.method === "bottle") return true;
  return hasBottleHistory && feedAmountMlOf(row, volumeUnit) !== undefined;
}

/** Stable feed slot key matching iOS `FeedPrediction.loggedKey`: `<rowId>@<earliestSec>`. */
export function feedPrepKey(row: Pick<PlanRowTimes, "id" | "earliest" | "likely">): string {
  const anchor = row.earliest ?? row.likely;
  const sec = anchor ? Math.floor(anchor.getTime() / 1000) : 0;
  return `${row.id}@${sec}`;
}

/** APNs `apns-collapse-id` for a `feed_prep` nudge, guaranteed `<= 64` UTF-8 bytes. */
export function feedPrepCollapseId(
  babyId: string,
  row: Pick<PlanRowTimes, "id" | "earliest" | "likely">,
): string {
  const babyPart = babyId.replaceAll("-", "").slice(0, 8);
  const sec = Math.floor(((row.earliest ?? row.likely)?.getTime() ?? 0) / 1000);
  const rawId = row.id;
  const rowPart =
    Buffer.byteLength(rawId, "utf8") <= 32
      ? rawId
      : `${rawId.slice(0, 20)}_${createHash("sha256").update(rawId).digest("hex").slice(0, 8)}`;
  const id = `prep.${babyPart}.${rowPart}.${sec}`;
  if (Buffer.byteLength(id, "utf8") <= 64) return id;
  const hash = createHash("sha256").update(`${babyId}:${rawId}:${sec}`).digest("hex").slice(0, 16);
  return `prep.${babyPart}.${hash}.${sec}`;
}

/** Computes the `feed_prep` collapse id from a `<rowId>@<earliestSec>` prediction key. */
export function feedPrepCollapseIdFromKey(babyId: string, predictionKey: string): string | undefined {
  const split = predictionKey.lastIndexOf("@");
  if (split <= 0) return undefined;
  const rowId = predictionKey.slice(0, split);
  const sec = Number(predictionKey.slice(split + 1));
  if (!Number.isInteger(sec) || sec < 0) return undefined;
  return feedPrepCollapseId(babyId, { id: rowId, earliest: new Date(sec * 1000) });
}

/** Extracts the trailing `<earliestSec>` from a `prep.<baby>.<row>.<sec>` collapse id. */
export function parseFeedPrepCollapseSec(collapseId: string | null | undefined): number | undefined {
  if (!collapseId || !collapseId.startsWith("prep.")) return undefined;
  const split = collapseId.lastIndexOf(".");
  if (split <= 0) return undefined;
  const sec = Number(collapseId.slice(split + 1));
  return Number.isInteger(sec) && sec >= 0 ? sec : undefined;
}

/**
 * Finds the plan row corresponding to a `feed_prep` nudge: exact `collapseId` match first,
 * otherwise the same `rowId` whose `earliest ?? likely` stayed within ±30 min of the original
 * slot (so a slight re-plan shift keeps matching while a later reused `feed-1` does not).
 */
export function findFeedPrepRowForNudge(
  rows: readonly PlanRowTimes[],
  babyId: string,
  target: { rowId?: string | null; collapseId?: string | null },
): PlanRowTimes | undefined {
  if (target.collapseId) {
    const exact = rows.find(
      (row) => row.kind === "feed" && feedPrepCollapseId(babyId, row) === target.collapseId,
    );
    if (exact) return exact;
  }
  if (!target.rowId) return undefined;
  const origSec = parseFeedPrepCollapseSec(target.collapseId);
  return rows.find((row) => {
    if (row.kind !== "feed" || row.id !== target.rowId) return false;
    if (origSec === undefined) return true;
    const anchor = row.earliest ?? row.likely;
    if (!anchor) return false;
    return Math.abs(anchor.getTime() - origSec * 1000) <= FEED_PREP_SHIFT_TOLERANCE_MS;
  });
}

export interface FeedPrepDecision {
  choice: string;
  at: Date;
  promptId?: string;
  prediction?: string;
  category?: string;
}

/**
 * True when any family-wide `skip` decision matches this feed slot: when `prediction` parses
 * to `<rowId>@<sec>`, matches `rowId === row.id && |sec - rowSec| <= 30 min`; falls back to
 * `promptId === "<rowId>:feed_prep"` since `earliest - 1 h` only when `prediction` is absent.
 */
export function isFeedPrepSkipped(
  row: Pick<PlanRowTimes, "id" | "earliest" | "likely">,
  decisions: readonly FeedPrepDecision[],
): boolean {
  const anchor = row.earliest ?? row.likely;
  const rowSec = anchor ? Math.floor(anchor.getTime() / 1000) : undefined;
  const expectedPromptId = `${row.id}:feed_prep`;
  const cutoffMs = anchor ? anchor.getTime() - HOUR_MS : 0;
  return decisions.some((decision) => {
    if (decision.choice !== "skip") return false;
    const parsed = parseFeedPrepKey(decision.prediction);
    if (parsed !== undefined) {
      return (
        parsed.rowId === row.id &&
        rowSec !== undefined &&
        Math.abs(parsed.sec - rowSec) <= FEED_PREP_SHIFT_TOLERANCE_SEC
      );
    }
    return decision.promptId === expectedPromptId && decision.at.getTime() >= cutoffMs;
  });
}

export interface FeedPrepPoint {
  row: PlanRowTimes;
  rowId: string;
  memberId: string;
  at: Date;
  key: string;
  collapseId: string;
}

export interface FeedPrepPointsOptions {
  babyId: string;
  now: Date;
  /** Grace window for points slightly in the past (0 by default for pure checks; GRACE_MS in sync). */
  graceMs?: number;
  members: readonly { id: string; feedPrepLeadMin: number }[];
  hasBottleHistory: boolean;
  volumeUnit: VolumeUnit;
  dreamFeedOpen?: boolean;
  feeds?: { startAt: Date }[];
  skippedDecisions?: readonly FeedPrepDecision[];
}

/** Per-caregiver `feed_prep` nudge points for a plan, sorted earliest first. */
export function feedPrepPoints(
  rows: PlanRowTimes[],
  options: FeedPrepPointsOptions,
): FeedPrepPoint[] {
  if (options.members.length === 0) return [];
  const graceMs = options.graceMs ?? 0;
  const nowMs = options.now.getTime();
  const covered = coveredFeedRowIds(rows, options.feeds ?? [], options.dreamFeedOpen === true);
  const skips = options.skippedDecisions ?? [];
  const points: FeedPrepPoint[] = [];

  for (const row of rows) {
    if (!isBottlePrepRow(row, options.hasBottleHistory, options.volumeUnit)) continue;
    if (covered.has(row.id)) continue;
    if (row.likely!.getTime() <= nowMs) continue;
    if (isFeedPrepSkipped(row, skips)) continue;
    const key = feedPrepKey(row);
    const collapseId = feedPrepCollapseId(options.babyId, row);
    for (const caregiver of options.members) {
      const at = new Date(row.likely!.getTime() - caregiver.feedPrepLeadMin * 60_000);
      if (at.getTime() <= nowMs - graceMs) continue;
      points.push({
        row,
        rowId: row.id,
        memberId: caregiver.id,
        at,
        key,
        collapseId,
      });
    }
  }

  return points.sort(
    (a, b) => a.at.getTime() - b.at.getTime() || a.memberId.localeCompare(b.memberId),
  );
}
