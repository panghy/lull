import type { DreamFeedPreference, LiveActivityJobKind, VolumeUnit } from "../db/schema";
import { isFeedPrepDecisionPayload } from "../nudges/feed-prep-decision";
import {
  coveredFeedRowIds,
  hasFeedFromWindowLead,
  MIN_REAL_SLEEP_MS,
  planRows as toPlanRowTimes,
  rowForSleep,
  sleepSatisfiesPutDown,
  type LoggedSleepSpan,
  type PlanRowTimes,
} from "../nudges/points";
import { decideNight, storedNightState, type StoredNight } from "../planner/night";
import { snapMlToHalfOz } from "../planner/volume";
import type { Gradient, PlanRow } from "../planner/types";
import type { EventRow } from "../serialize";

import type { LiveActivityContentState, LiveActivityPhase } from "./types";

const MINUTE_MS = 60_000;
const HOUR_MS = 60 * MINUTE_MS;
export const PUT_DOWN_LEAD_MS = 60 * MINUTE_MS;
export const FEED_LEAD_MS = 30 * MINUTE_MS;
/** LUL-54: 60 min, matching iOS Home, the Watch and the widgets ("Wake in" from idealWake - 60). */
export const WAKE_LEAD_MS = 60 * MINUTE_MS;
export const OVERDUE_AFTER_MS = 15 * MINUTE_MS;
/** How long a put-down card stays after its anchor (mustDownBy, else idealDown). */
export const OVERDUE_WINDOW_MS = 2 * HOUR_MS;
/**
 * LUL-64: a feeding reminder (regular or dream feed) is due at its row's `likely`, overdue 15 min
 * later, and gone at `likely + FEED_REMINDER_WINDOW_MS`. The single source for `feedEndOf`, the
 * dream_feed decision deadline and the Live Activity `feed_end` job. Mirrors iOS `feedReminderWindow`.
 */
export const FEED_REMINDER_WINDOW_MS = 60 * MINUTE_MS;
export const SNOOZE_MS = 10 * MINUTE_MS;
export const STIR_LASTS_MS = 60 * MINUTE_MS;
export const ACTIVE_STALE_MS = 7 * HOUR_MS + 45 * MINUTE_MS;
export const MORNING_WAKE_OVERRUN_MS = 2 * HOUR_MS;
const SAME_NIGHT_MS = 18 * HOUR_MS;
const JOB_HORIZON_MS = 24 * HOUR_MS;

export interface LiveActivityBabyInfo {
  id: string;
  name: string | null;
  colorIndex: number;
  dreamFeed: DreamFeedPreference | null;
}

export interface LiveActivityPlanInput {
  rows: PlanRow[];
  logRev: number;
  night?: StoredNight | null;
  nightRuledOut?: string[] | null;
}

export interface LiveActivityProjectionInput {
  baby: LiveActivityBabyInfo;
  familyBabyCount: number;
  timeZone: string;
  /** The family's volume unit (LUL-34); absent reads as ml. */
  volumeUnit?: VolumeUnit;
  plan: LiveActivityPlanInput | null;
  events: EventRow[];
  now: Date;
}

export interface LiveActivityJobSpec {
  kind: LiveActivityJobKind;
  planRowId: string | null;
  fireAt: Date;
}

export function unixSec(date: Date): number {
  return Math.floor(date.getTime() / 1000);
}

function parseIso(value: string | undefined): Date | undefined {
  if (!value) return undefined;
  const ms = Date.parse(value);
  return Number.isNaN(ms) ? undefined : new Date(ms);
}

export function idealDownOf(row: PlanRow): Date | undefined {
  return parseIso(row.gradient?.idealDown) ?? parseIso(row.likely);
}

/** Start of the "look for cues" zone: `gradient.cueFrom ?? earliest`, clamped to `<= ideal`. */
export function putDownCueFromOf(row: PlanRow): Date | undefined {
  const ideal = idealDownOf(row);
  if (!ideal) return undefined;
  const cue = parseIso(row.gradient?.cueFrom) ?? parseIso(row.earliest);
  if (!cue) return undefined;
  return cue.getTime() > ideal.getTime() ? ideal : cue;
}

export function putDownOverdueAtOf(row: PlanRow): Date | undefined {
  const ideal = idealDownOf(row);
  if (!ideal) return undefined;
  return parseIso(row.gradient?.mustDownBy) ?? new Date(ideal.getTime() + OVERDUE_AFTER_MS);
}

export function putDownEndOf(row: PlanRow): Date | undefined {
  const ideal = idealDownOf(row);
  if (!ideal) return undefined;
  const g = row.gradient;
  const overdueAnchor = parseIso(g?.mustDownBy) ?? ideal;
  const overdueFloor = overdueAnchor.getTime() + OVERDUE_WINDOW_MS;
  if (row.kind === "nap") {
    const plannedEnd =
      parseIso(g?.shouldWakeBy)?.getTime() ??
      parseIso(g?.mustWakeBy)?.getTime() ??
      ideal.getTime() + 65 * MINUTE_MS;
    return new Date(Math.max(plannedEnd, overdueFloor));
  }
  return new Date(overdueFloor);
}

/** When a predicted feed was first due: `dueAt` once the server promoted it to "Feed now", else `likely` (LUL-64). */
export function feedDueOf(row: Pick<PlanRow, "likely" | "dueAt">): Date | undefined {
  return parseIso(row.dueAt) ?? parseIso(row.likely);
}

/**
 * When a predicted feed turns "overdue": 15 min after it was first due (`dueAt ?? likely`), but never
 * before its `likely`: a feed promoted to "Feed now" early stays "due" until its likely time. The single
 * source for the projection and the `feed_overdue` job. Mirrors iOS `feedOverdueAt` (LUL-72).
 */
export function feedOverdueAtOf(row: Pick<PlanRow, "likely" | "dueAt">): Date | undefined {
  const likely = parseIso(row.likely);
  const due = feedDueOf(row);
  if (!likely || !due) return undefined;
  return new Date(Math.max(likely.getTime(), due.getTime() + OVERDUE_AFTER_MS));
}

/** When a predicted feed's reminder hides: one hour after it was first due, whatever `latest` is (LUL-64). */
export function feedEndOf(row: Pick<PlanRow, "likely" | "dueAt">): Date | undefined {
  const due = feedDueOf(row);
  if (!due) return undefined;
  return new Date(due.getTime() + FEED_REMINDER_WINDOW_MS);
}

export function idealWakeOf(gradient: Gradient | undefined): Date | undefined {
  if (!gradient) return undefined;
  return (
    parseIso(gradient.shouldWakeBy) ??
    parseIso(gradient.canWakeFrom) ??
    parseIso(gradient.mustWakeBy)
  );
}

export function hasWakeGradient(gradient: Gradient | undefined): boolean {
  return idealWakeOf(gradient) !== undefined;
}

export function feedAmountMlOf(
  row: Pick<PlanRow, "volumeMl">,
  volumeUnit: VolumeUnit = "ml",
): number | undefined {
  if (!row.volumeMl) return undefined;
  const mid = (row.volumeMl.min + row.volumeMl.max) / 2;
  if (!Number.isFinite(mid) || mid <= 0) return undefined;
  // an ounce family: the nearest 0.5 oz in whole ml (118 ml reads "4 oz", never 120 ml = "4.1 oz")
  if (volumeUnit === "oz") {
    const snapped = snapMlToHalfOz(mid);
    return snapped > 0 ? snapped : undefined; // a plan under ~7 ml would read "~0 oz"
  }
  return Math.round(mid / 5) * 5;
}

function feedMethodOf(row: PlanRow): "bottle" | "breast" | undefined {
  if (row.method === "bottle" || row.method === "breast") return row.method;
  return undefined;
}

function breastFeedSideOf(ev: EventRow): "left" | "right" | undefined {
  const payload = ev.payload ?? {};
  const sides = payload.sides;
  if (Array.isArray(sides) && sides.length > 0) {
    const last = sides[sides.length - 1];
    if (last === "left" || last === "right") return last;
  }
  if (payload.side === "left" || payload.side === "right") return payload.side;
  return undefined;
}

function babyLabelOf(name: string | null): string {
  const trimmed = name?.trim() ?? "";
  return trimmed.length > 0 ? trimmed : "Baby";
}

function clampedColorIndex(index: number): number {
  if (!Number.isFinite(index)) return 0;
  return Math.max(0, Math.min(7, Math.trunc(index)));
}

function isLiveAt(ev: EventRow, nowMs: number): boolean {
  return ev.deletedAt === null && ev.startAt.getTime() <= nowMs;
}

function activeEndAt(ev: EventRow, nowMs: number): Date | null {
  return ev.endAt && ev.endAt.getTime() <= nowMs ? ev.endAt : null;
}

function isPutDownSatisfied(
  rowTimes: PlanRowTimes[],
  row: PlanRow,
  timesRow: PlanRowTimes | undefined,
  sleeps: LoggedSleepSpan[],
): boolean {
  if (row.sleepEventId) return true;
  if (!timesRow) return false;
  if (timesRow.mustDownBy && sleepSatisfiesPutDown(rowTimes, timesRow, sleeps)) return true;
  const cueMs = (timesRow.cueFrom ?? timesRow.earliest ?? timesRow.likely)?.getTime();
  const likelyMs = timesRow.likely?.getTime() ?? 0;
  for (const sleep of sleeps) {
    if (rowForSleep(rowTimes, sleep)?.id !== row.id) continue;
    if (sleep.endAt === null) return true;
    if (sleep.endAt.getTime() - sleep.startAt.getTime() < MIN_REAL_SLEEP_MS) continue;
    if (row.kind === "nap" && cueMs !== undefined && sleep.startAt.getTime() >= cueMs) return true;
    if (!timesRow.mustDownBy && sleep.endAt.getTime() >= likelyMs) return true;
  }
  return false;
}

function isDreamFeedSkipped(row: PlanRow, liveEvents: EventRow[]): boolean {
  if (row.kind !== "dream_feed") return false;
  const anchor = parseIso(row.earliest) ?? parseIso(row.likely);
  if (!anchor) return false;
  const cutoff = anchor.getTime() - HOUR_MS;
  return liveEvents.some((ev) => {
    if (ev.type !== "decision" || ev.startAt.getTime() < cutoff) return false;
    const choice = ev.payload?.choice;
    if (choice !== "skip") return false;
    const promptId = typeof ev.payload?.promptId === "string" ? ev.payload.promptId : "";
    const category = typeof ev.payload?.category === "string" ? ev.payload.category : "";
    return promptId.startsWith(`${row.id}:`) || category.toUpperCase() === "DREAM_FEED";
  });
}

function activeRowSnoozeUntil(rowId: string, liveEvents: EventRow[], nowMs: number): Date | undefined {
  let latestMs: number | undefined;
  for (const ev of liveEvents) {
    if (ev.type !== "decision") continue;
    if (isFeedPrepDecisionPayload(ev.payload)) continue;
    if (ev.payload?.choice !== "ten_more") continue;
    const untilMs = ev.startAt.getTime() + SNOOZE_MS;
    if (untilMs <= nowMs) continue;
    const promptId = typeof ev.payload?.promptId === "string" ? ev.payload.promptId : "";
    const payloadRowId = typeof ev.payload?.rowId === "string" ? ev.payload.rowId : "";
    if (promptId.startsWith(`${rowId}:`) || promptId === rowId || payloadRowId === rowId) {
      if (latestMs === undefined || untilMs > latestMs) latestMs = untilMs;
    }
  }
  return latestMs !== undefined ? new Date(latestMs) : undefined;
}

function activeWakeSnoozeUntil(
  sleep: { id: string; startAt: Date },
  planRowId: string | undefined,
  liveEvents: EventRow[],
  nowMs: number,
): Date | undefined {
  let latestMs: number | undefined;
  for (const ev of liveEvents) {
    if (ev.type !== "decision") continue;
    if (isFeedPrepDecisionPayload(ev.payload)) continue;
    if (ev.payload?.choice !== "ten_more") continue;
    const untilMs = ev.startAt.getTime() + SNOOZE_MS;
    if (untilMs <= nowMs) continue;
    const sleepId = typeof ev.payload?.sleepId === "string" ? ev.payload.sleepId : "";
    const promptId = typeof ev.payload?.promptId === "string" ? ev.payload.promptId : "";
    const matchesSleep = sleepId === sleep.id;
    const matchesRow =
      planRowId !== undefined &&
      ev.startAt.getTime() >= sleep.startAt.getTime() &&
      (promptId.startsWith(`${planRowId}:`) || promptId === planRowId);
    if (matchesSleep || matchesRow) {
      if (latestMs === undefined || untilMs > latestMs) latestMs = untilMs;
    }
  }
  return latestMs !== undefined ? new Date(latestMs) : undefined;
}

/** Matches iOS `StirLine.make`: active within 60m unless cleared by settled, feed, diaper, etc. */
function isNapStirringActive(
  sleep: { id: string; startAt: Date },
  liveEvents: EventRow[],
  nowMs: number,
): boolean {
  const after = liveEvents
    .filter((ev) => ev.id !== sleep.id && ev.startAt.getTime() >= sleep.startAt.getTime())
    .sort((a, b) => a.startAt.getTime() - b.startAt.getTime() || a.rev - b.rev);
  let lastSettle: { ms: number; rev: number } | undefined;
  for (const ev of after) {
    if (ev.type === "settled") lastSettle = { ms: ev.startAt.getTime(), rev: ev.rev };
  }
  const afterSettle = (ev: EventRow): boolean => {
    if (!lastSettle) return true;
    const ms = ev.startAt.getTime();
    return ms > lastSettle.ms || (ms === lastSettle.ms && ev.rev > lastSettle.rev);
  };
  let lastStir: { ms: number; rev: number } | undefined;
  for (const ev of after) {
    if (ev.type === "stir" && afterSettle(ev)) {
      lastStir = { ms: ev.startAt.getTime(), rev: ev.rev };
    }
  }
  if (!lastStir || nowMs - lastStir.ms > STIR_LASTS_MS) return false;
  const cleared = after.some(
    (ev) =>
      (ev.startAt.getTime() > lastStir!.ms ||
        (ev.startAt.getTime() === lastStir!.ms && ev.rev > lastStir!.rev)) &&
      ev.type !== "stir" &&
      ev.type !== "status" &&
      ev.type !== "decision",
  );
  return !cleared;
}

function resolveOvernightWakeRow(
  rows: PlanRow[],
  matchedRow: PlanRow | undefined,
  nightStartedMs: number | undefined,
): PlanRow | undefined {
  if (matchedRow && matchedRow.kind === "bedtime" && hasWakeGradient(matchedRow.gradient)) {
    return matchedRow;
  }
  const bedtimes = rows.filter((row) => row.kind === "bedtime" && hasWakeGradient(row.gradient));
  for (let i = bedtimes.length - 1; i >= 0; i -= 1) {
    const candidate = bedtimes[i]!;
    const wake = idealWakeOf(candidate.gradient);
    if (!wake) continue;
    if (
      nightStartedMs === undefined ||
      (wake.getTime() > nightStartedMs && wake.getTime() - nightStartedMs <= SAME_NIGHT_MS)
    ) {
      return candidate;
    }
  }
  return undefined;
}

interface FeedCandidate {
  row: PlanRow;
  likely: Date;
  end: Date;
  isDue: boolean;
  isOverdue: boolean;
}

function eligibleFeeds(
  rows: PlanRow[],
  rowTimes: PlanRowTimes[],
  liveEvents: EventRow[],
  planLogRev: number,
  dreamFeedOpen: boolean,
  nowMs: number,
): FeedCandidate[] {
  const rowTimesById = new Map(rowTimes.map((r) => [r.id, r]));
  const unseenFeeds = liveEvents
    .filter(
      (ev) =>
        (ev.type === "feed_bottle" || ev.type === "feed_breast") &&
        ev.rev > planLogRev &&
        ev.startAt.getTime() >= nowMs - 24 * HOUR_MS,
    )
    .map((ev) => ({ startAt: ev.startAt }));

  const covered = coveredFeedRowIds(rowTimes, unseenFeeds, dreamFeedOpen);
  const out: FeedCandidate[] = [];

  for (const row of rows) {
    if (row.kind !== "feed" && !(row.kind === "dream_feed" && dreamFeedOpen)) continue;
    if (covered.has(row.id)) continue;
    if (isDreamFeedSkipped(row, liveEvents)) continue;
    const likely = parseIso(row.likely);
    const end = feedEndOf(row);
    if (!likely || !end) continue;
    if (nowMs < likely.getTime() - FEED_LEAD_MS || nowMs >= end.getTime()) continue;
    const isDue = row.kind === "dream_feed" ? likely.getTime() <= nowMs : Boolean(row.dueNow) || likely.getTime() <= nowMs;
    // Overdue only once due, at max(likely, (dueAt ?? likely) + 15 min): a feed promoted to "Feed now"
    // early, or a missed feed moved a little later, is not overdue before its likely.
    const isOverdue = isDue && nowMs >= (feedOverdueAtOf(row) ?? likely).getTime();
    const times = rowTimesById.get(row.id);
    if (isDue && times && hasFeedFromWindowLead(times, unseenFeeds)) continue;
    if (activeRowSnoozeUntil(row.id, liveEvents, nowMs)) continue;
    out.push({ row, likely, end, isDue, isOverdue });
  }

  // At most one due feed at a time: keep only the latest due row (matches iOS FeedPrediction.list).
  const dueRows = out.filter((c) => c.isDue).sort((a, b) => a.likely.getTime() - b.likely.getTime());
  if (dueRows.length > 1) {
    const keepId = dueRows[dueRows.length - 1]!.row.id;
    return out.filter((c) => !c.isDue || c.row.id === keepId);
  }
  return out;
}

function pickBestFeed(candidates: FeedCandidate[]): FeedCandidate | undefined {
  if (candidates.length === 0) return undefined;
  const due = candidates.filter((c) => c.isDue);
  if (due.length > 0) {
    return due.sort((a, b) => b.likely.getTime() - a.likely.getTime())[0];
  }
  return [...candidates].sort((a, b) => a.likely.getTime() - b.likely.getTime())[0];
}

function buildFeedState(
  base: Pick<LiveActivityContentState, "schemaVersion" | "babyName" | "babyColorIndex" | "showBabyName" | "isMultiBaby" | "volumeUnit">,
  candidate: FeedCandidate,
  options: { isNight: boolean; asleepSinceAt?: number },
): LiveActivityContentState {
  const { row, likely, end, isDue, isOverdue } = candidate;
  const method = feedMethodOf(row);
  const amountMl = feedAmountMlOf(row, base.volumeUnit === "oz" ? "oz" : "ml");
  const likelySec = unixSec(likely);
  const state: LiveActivityContentState = {
    ...base,
    phase: isOverdue ? "feed_overdue" : isDue ? "feed_due" : "feed_upcoming",
    planRowId: row.id,
    ...(options.isNight ? { isNight: true } : {}),
    ...(row.kind === "dream_feed" ? { isDreamFeed: true } : {}),
    ...(method ? { feedMethod: method } : {}),
    ...(amountMl !== undefined ? { feedAmountMl: amountMl } : {}),
    ...(options.asleepSinceAt !== undefined ? { asleepSinceAt: options.asleepSinceAt } : {}),
    targetKind: isDue ? "feed_now" : "feed_at",
    targetTimeAt: likelySec,
    staleAt: unixSec(end),
  };
  if (!isDue) {
    state.windowStartAt = unixSec(new Date(likely.getTime() - FEED_LEAD_MS));
    state.windowEndAt = likelySec;
  }
  return state;
}

interface EvaluatedContext {
  base: Pick<LiveActivityContentState, "schemaVersion" | "babyName" | "babyColorIndex" | "showBabyName" | "isMultiBaby" | "volumeUnit">;
  nowMs: number;
  rows: PlanRow[];
  rowTimes: PlanRowTimes[];
  rowsById: Map<string, PlanRow>;
  rowTimesById: Map<string, PlanRowTimes>;
  liveEvents: EventRow[];
  sleeps: LoggedSleepSpan[];
  openSleep: EventRow | undefined;
  openFeed: EventRow | undefined;
  isNight: boolean;
  nightStartedMs: number | undefined;
  dreamFeedOpen: boolean;
  planLogRev: number;
}

function evaluateContext(input: LiveActivityProjectionInput): EvaluatedContext {
  const nowMs = input.now.getTime();
  const base = {
    schemaVersion: 1 as const,
    babyName: babyLabelOf(input.baby.name),
    babyColorIndex: clampedColorIndex(input.baby.colorIndex),
    showBabyName: true,
    ...(input.familyBabyCount >= 2 ? { isMultiBaby: true as const } : {}),
    ...(input.volumeUnit === "oz" ? { volumeUnit: "oz" as const } : {}),
  };
  const rows = input.plan?.rows ?? [];
  const rowTimes = toPlanRowTimes(rows);
  const rowsById = new Map(rows.map((r) => [r.id, r]));
  const rowTimesById = new Map(rowTimes.map((r) => [r.id, r]));

  const liveEvents = input.events.filter((ev) => isLiveAt(ev, nowMs));
  const sleepEvents = liveEvents
    .filter((ev) => ev.type === "sleep")
    .sort((a, b) => a.startAt.getTime() - b.startAt.getTime());
  const dayStartEvents = liveEvents
    .filter((ev) => ev.type === "day_start")
    .sort((a, b) => a.startAt.getTime() - b.startAt.getTime());

  const sleeps: LoggedSleepSpan[] = sleepEvents.map((ev) => ({
    id: ev.id,
    startAt: ev.startAt,
    endAt: activeEndAt(ev, nowMs),
  }));

  const openSleep = sleepEvents.filter((ev) => activeEndAt(ev, nowMs) === null).at(-1);
  const openFeed = liveEvents
    .filter((ev) => ev.type === "feed_breast" && activeEndAt(ev, nowMs) === null)
    .sort((a, b) => a.startAt.getTime() - b.startAt.getTime())
    .at(-1);

  const nightState = decideNight({
    before: storedNightState(input.plan?.night, input.plan?.nightRuledOut),
    sleeps: sleepEvents.map((ev) => ({ ...ev, endAt: activeEndAt(ev, nowMs) })),
    dayStarts: dayStartEvents,
    rowsBefore: rows.length > 0 ? rows : null,
    rows: rows.length > 0 ? rows : null,
    modelTies: new Map(),
    now: input.now,
    timeZone: input.timeZone,
  });

  const isNight = nightState.night !== null && nightState.night.endedAt === undefined;
  const nightStartedMs = nightState.night ? Date.parse(nightState.night.startedAt) : undefined;

  return {
    base,
    nowMs,
    rows,
    rowTimes,
    rowsById,
    rowTimesById,
    liveEvents,
    sleeps,
    openSleep,
    openFeed,
    isNight,
    nightStartedMs: Number.isNaN(nightStartedMs ?? NaN) ? undefined : nightStartedMs,
    dreamFeedOpen: input.baby.dreamFeed === "open",
    planLogRev: input.plan?.logRev ?? 0,
  };
}

/** LUL-70: the awake phases whose card shows "Awake <elapsed>" next to its target. */
const AWAKE_SINCE_PHASES: ReadonlySet<LiveActivityPhase> = new Set([
  "put_down_soon",
  "put_down_ideal",
  "put_down_overdue",
  "feed_upcoming",
  "feed_due",
  "feed_overdue",
]);
/** A wake older than this is not shown (the card's count-up runs over a bounded range). */
export const AWAKE_SINCE_MAX_MS = 18 * HOUR_MS;
/** LUL-194: a feed older than 24 h is not carried on `feed_overdue` (matches iOS `LiveActivityProjection.lastFeedMax`). */
export const LAST_FEED_MAX_MS = 24 * HOUR_MS;

/** When the baby last woke: the latest end of a live sleep that has ended by `now`, unless a sleep is still running. */
export function lastWakeAt(events: EventRow[], nowMs: number): Date | undefined {
  let last: Date | undefined;
  for (const ev of events) {
    if (ev.type !== "sleep" || !isLiveAt(ev, nowMs)) continue;
    const end = activeEndAt(ev, nowMs);
    if (end === null) return undefined;
    if (!last || end.getTime() > last.getTime()) last = end;
  }
  return last;
}

/** LUL-194: start of the latest live bottle or breast feed at or before `now` (including a running feed). */
export function lastFeedAt(events: EventRow[], nowMs: number): Date | undefined {
  let last: Date | undefined;
  for (const ev of events) {
    if ((ev.type !== "feed_bottle" && ev.type !== "feed_breast") || !isLiveAt(ev, nowMs)) continue;
    if (!last || ev.startAt.getTime() > last.getTime()) last = ev.startAt;
  }
  return last;
}

/**
 * Pure Live Activity state projection matching §3 and §4 of the iOS Live Activities spec.
 * Returns `null` when no Live Activity should be active for this baby at `now`.
 */
export function projectLiveActivityState(
  input: LiveActivityProjectionInput,
): LiveActivityContentState | null {
  const state = projectLiveActivityStateBase(input);
  if (!state) return null;
  const nowMs = input.now.getTime();
  let result = state;
  if (AWAKE_SINCE_PHASES.has(state.phase) && state.asleepSinceAt === undefined) {
    const since = lastWakeAt(input.events, nowMs);
    if (since && nowMs - since.getTime() <= AWAKE_SINCE_MAX_MS) {
      result = { ...result, awakeSinceAt: unixSec(since) };
    }
  }
  if (state.phase === "feed_overdue") {
    const fed = lastFeedAt(input.events, nowMs);
    if (fed && nowMs - fed.getTime() <= LAST_FEED_MAX_MS) {
      result = { ...result, lastFeedAt: unixSec(fed) };
    }
  }
  return result;
}

function projectLiveActivityStateBase(
  input: LiveActivityProjectionInput,
): LiveActivityContentState | null {
  const ctx = evaluateContext(input);
  const { base, nowMs, rows, rowTimes, rowsById, rowTimesById, liveEvents, sleeps, openSleep, openFeed, isNight } = ctx;

  // Priority 2: Active Breast Feed (day OR night, including dream feeds).
  if (openFeed) {
    const side = breastFeedSideOf(openFeed);
    return {
      ...base,
      phase: "feed_breast",
      openEventId: openFeed.id,
      ...(isNight ? { isNight: true } : {}),
      ...(side ? { feedSide: side } : {}),
      startedAt: unixSec(openFeed.startAt),
      ...(openSleep ? { asleepSinceAt: unixSec(openSleep.startAt) } : {}),
      staleAt: unixSec(new Date(openFeed.startAt.getTime() + ACTIVE_STALE_MS)),
    };
  }

  // Priority 3: Active Daytime Nap (!isNight).
  if (openSleep && !isNight) {
    const matchedTimes = rowForSleep(rowTimes, { id: openSleep.id, startAt: openSleep.startAt });
    const sleepRow = matchedTimes ? rowsById.get(matchedTimes.id) : undefined;
    const g = sleepRow?.gradient;
    const canWakeFrom = parseIso(g?.canWakeFrom);
    const shouldWakeBy = parseIso(g?.shouldWakeBy);
    const mustWakeBy = parseIso(g?.mustWakeBy);
    const idealWake = idealWakeOf(g);
    const wakeSnooze = activeWakeSnoozeUntil(openSleep, sleepRow?.id, liveEvents, nowMs);
    const stirring = isNapStirringActive(openSleep, liveEvents, nowMs);

    const common = {
      ...base,
      openEventId: openSleep.id,
      ...(sleepRow ? { planRowId: sleepRow.id } : {}),
      startedAt: unixSec(openSleep.startAt),
      staleAt: unixSec(new Date(openSleep.startAt.getTime() + ACTIVE_STALE_MS)),
    };

    // Explicit nap precedence: nap_must_wake > nap_should_wake > nap_stirring > nap_wake_soon > nap_wake_open > nap.
    if (mustWakeBy && nowMs >= mustWakeBy.getTime()) {
      if (wakeSnooze) {
        return {
          ...common,
          phase: "nap",
          targetKind: "snoozed",
          targetTimeAt: unixSec(wakeSnooze),
        };
      }
      return {
        ...common,
        phase: "nap_must_wake",
        targetKind: "wake_now",
        targetTimeAt: unixSec(mustWakeBy),
      };
    }

    if (shouldWakeBy && nowMs >= shouldWakeBy.getTime()) {
      if (wakeSnooze) {
        return {
          ...common,
          phase: "nap",
          targetKind: "snoozed",
          targetTimeAt: unixSec(wakeSnooze),
        };
      }
      const state: LiveActivityContentState = {
        ...common,
        phase: "nap_should_wake",
        targetKind: "wake_by",
        targetTimeAt: unixSec(mustWakeBy ?? shouldWakeBy),
      };
      if (mustWakeBy && mustWakeBy.getTime() > shouldWakeBy.getTime()) {
        state.windowStartAt = unixSec(shouldWakeBy);
        state.windowEndAt = unixSec(mustWakeBy);
      }
      return state;
    }

    if (stirring) {
      const state: LiveActivityContentState = {
        ...common,
        phase: "nap_stirring",
      };
      if (idealWake && nowMs < idealWake.getTime()) {
        const inWakeSoon = nowMs >= idealWake.getTime() - WAKE_LEAD_MS;
        state.targetKind = inWakeSoon ? "wake_in" : "wake_by";
        state.targetTimeAt = unixSec(idealWake);
        const startMs = inWakeSoon
          ? Math.max(openSleep.startAt.getTime(), idealWake.getTime() - WAKE_LEAD_MS)
          : openSleep.startAt.getTime();
        if (idealWake.getTime() > startMs) {
          state.windowStartAt = unixSec(new Date(startMs));
          state.windowEndAt = unixSec(idealWake);
        }
      } else if (canWakeFrom && !shouldWakeBy && nowMs >= canWakeFrom.getTime()) {
        if (mustWakeBy && mustWakeBy.getTime() > canWakeFrom.getTime()) {
          state.windowStartAt = unixSec(canWakeFrom);
          state.windowEndAt = unixSec(mustWakeBy);
          state.targetKind = "wake_by";
          state.targetTimeAt = unixSec(mustWakeBy);
        } else {
          state.targetKind = "wake_open";
          state.targetTimeAt = unixSec(canWakeFrom);
        }
      }
      return state;
    }

    if (idealWake && nowMs >= idealWake.getTime() - WAKE_LEAD_MS && nowMs < idealWake.getTime()) {
      const clampedStartMs = Math.max(openSleep.startAt.getTime(), idealWake.getTime() - WAKE_LEAD_MS);
      return {
        ...common,
        phase: "nap_wake_soon",
        windowStartAt: unixSec(new Date(clampedStartMs)),
        windowEndAt: unixSec(idealWake),
        targetKind: "wake_in",
        targetTimeAt: unixSec(idealWake),
      };
    }

    if (canWakeFrom && !shouldWakeBy && nowMs >= canWakeFrom.getTime()) {
      const state: LiveActivityContentState = {
        ...common,
        phase: "nap_wake_open",
      };
      if (mustWakeBy && mustWakeBy.getTime() > canWakeFrom.getTime()) {
        state.windowStartAt = unixSec(canWakeFrom);
        state.windowEndAt = unixSec(mustWakeBy);
        state.targetKind = "wake_by";
        state.targetTimeAt = unixSec(mustWakeBy);
      } else {
        state.targetKind = "wake_open";
        state.targetTimeAt = unixSec(canWakeFrom);
      }
      return state;
    }

    const state: LiveActivityContentState = {
      ...common,
      phase: "nap",
    };
    if (idealWake && idealWake.getTime() > openSleep.startAt.getTime()) {
      state.windowStartAt = unixSec(openSleep.startAt);
      state.windowEndAt = unixSec(idealWake);
      state.targetKind = shouldWakeBy || mustWakeBy ? "wake_by" : "wake_open";
      state.targetTimeAt = unixSec(idealWake);
    }
    return state;
  }

  // Priority 4: Overnight Active Sleep (isNight) — Calm Overnight with 2 Exceptions.
  if (openSleep && isNight) {
    const matchedTimes = rowForSleep(rowTimes, { id: openSleep.id, startAt: openSleep.startAt });
    const matchedRow = matchedTimes ? rowsById.get(matchedTimes.id) : undefined;
    const wakeRow = resolveOvernightWakeRow(rows, matchedRow, ctx.nightStartedMs);

    let morningCandidate: { state: LiveActivityContentState; isDue: boolean; targetMs: number } | undefined;
    if (wakeRow?.gradient) {
      const g = wakeRow.gradient;
      const canWakeFrom = parseIso(g.canWakeFrom);
      const shouldWakeBy = parseIso(g.shouldWakeBy);
      const mustWakeBy = parseIso(g.mustWakeBy);
      const idealWake = idealWakeOf(g);
      const upperAnchor = mustWakeBy ?? shouldWakeBy ?? canWakeFrom;
      if (idealWake && upperAnchor) {
        const morningEndMs = upperAnchor.getTime() + MORNING_WAKE_OVERRUN_MS;
        if (nowMs >= idealWake.getTime() - WAKE_LEAD_MS && nowMs < morningEndMs) {
          const wakeSnooze = activeWakeSnoozeUntil(openSleep, wakeRow.id, liveEvents, nowMs);
          const staleMs = Math.min(nowMs + ACTIVE_STALE_MS, morningEndMs);
          const common = {
            ...base,
            openEventId: openSleep.id,
            planRowId: wakeRow.id,
            isNight: true as const,
            startedAt: unixSec(openSleep.startAt),
            staleAt: unixSec(new Date(staleMs)),
          };

          if (mustWakeBy && nowMs >= mustWakeBy.getTime()) {
            morningCandidate = wakeSnooze
              ? {
                  state: {
                    ...common,
                    phase: "night_wake_soon",
                    targetKind: "snoozed",
                    targetTimeAt: unixSec(wakeSnooze),
                  },
                  isDue: false,
                  targetMs: wakeSnooze.getTime(),
                }
              : {
                  state: {
                    ...common,
                    phase: "nap_must_wake",
                    targetKind: "wake_now",
                    targetTimeAt: unixSec(mustWakeBy),
                  },
                  isDue: true,
                  targetMs: mustWakeBy.getTime(),
                };
          } else if (shouldWakeBy && nowMs >= shouldWakeBy.getTime()) {
            if (wakeSnooze) {
              morningCandidate = {
                state: {
                  ...common,
                  phase: "night_wake_soon",
                  targetKind: "snoozed",
                  targetTimeAt: unixSec(wakeSnooze),
                },
                isDue: false,
                targetMs: wakeSnooze.getTime(),
              };
            } else {
              const state: LiveActivityContentState = {
                ...common,
                phase: "nap_should_wake",
                targetKind: "wake_by",
                targetTimeAt: unixSec(mustWakeBy ?? shouldWakeBy),
              };
              if (mustWakeBy && mustWakeBy.getTime() > shouldWakeBy.getTime()) {
                state.windowStartAt = unixSec(shouldWakeBy);
                state.windowEndAt = unixSec(mustWakeBy);
              }
              morningCandidate = { state, isDue: true, targetMs: shouldWakeBy.getTime() };
            }
          } else if (isNapStirringActive(openSleep, liveEvents, nowMs)) {
            const state: LiveActivityContentState = {
              ...common,
              phase: "nap_stirring",
            };
            if (nowMs < idealWake.getTime()) {
              const clampedStartMs = Math.max(openSleep.startAt.getTime(), idealWake.getTime() - WAKE_LEAD_MS);
              state.windowStartAt = unixSec(new Date(clampedStartMs));
              state.windowEndAt = unixSec(idealWake);
              state.targetKind = "wake_in";
              state.targetTimeAt = unixSec(idealWake);
            } else if (canWakeFrom && !shouldWakeBy) {
              if (mustWakeBy && mustWakeBy.getTime() > canWakeFrom.getTime()) {
                state.windowStartAt = unixSec(canWakeFrom);
                state.windowEndAt = unixSec(mustWakeBy);
                state.targetKind = "wake_by";
                state.targetTimeAt = unixSec(mustWakeBy);
              } else {
                state.targetKind = "wake_open";
                state.targetTimeAt = unixSec(canWakeFrom);
              }
            }
            morningCandidate = { state, isDue: nowMs >= idealWake.getTime(), targetMs: idealWake.getTime() };
          } else if (nowMs < idealWake.getTime()) {
            const clampedStartMs = Math.max(openSleep.startAt.getTime(), idealWake.getTime() - WAKE_LEAD_MS);
            morningCandidate = {
              state: {
                ...common,
                phase: "night_wake_soon",
                windowStartAt: unixSec(new Date(clampedStartMs)),
                windowEndAt: unixSec(idealWake),
                targetKind: "wake_in",
                targetTimeAt: unixSec(idealWake),
              },
              isDue: false,
              targetMs: idealWake.getTime(),
            };
          } else if (canWakeFrom && !shouldWakeBy && nowMs >= canWakeFrom.getTime()) {
            const state: LiveActivityContentState = {
              ...common,
              phase: "nap_wake_open",
            };
            if (mustWakeBy && mustWakeBy.getTime() > canWakeFrom.getTime()) {
              state.windowStartAt = unixSec(canWakeFrom);
              state.windowEndAt = unixSec(mustWakeBy);
              state.targetKind = "wake_by";
              state.targetTimeAt = unixSec(mustWakeBy);
            } else {
              state.targetKind = "wake_open";
              state.targetTimeAt = unixSec(canWakeFrom);
            }
            morningCandidate = {
              state,
              isDue: true,
              targetMs: canWakeFrom.getTime(),
            };
          }
        }
      }
    }

    const feedCandidate = pickBestFeed(
      eligibleFeeds(rows, rowTimes, liveEvents, ctx.planLogRev, ctx.dreamFeedOpen, nowMs),
    );

    if (!morningCandidate && !feedCandidate) return null;
    if (morningCandidate && !feedCandidate) return morningCandidate.state;
    if (!morningCandidate && feedCandidate) {
      return buildFeedState(base, feedCandidate, {
        isNight: true,
        asleepSinceAt: unixSec(openSleep.startAt),
      });
    }

    // Both present: due/escalated beats upcoming; on due-vs-due morning wake wins; on upcoming-vs-upcoming earlier target wins.
    const m = morningCandidate!;
    const f = feedCandidate!;
    if (m.isDue !== f.isDue) {
      return m.isDue
        ? m.state
        : buildFeedState(base, f, { isNight: true, asleepSinceAt: unixSec(openSleep.startAt) });
    }
    if (m.isDue && f.isDue) return m.state;
    return m.targetMs <= f.likely.getTime()
      ? m.state
      : buildFeedState(base, f, { isNight: true, asleepSinceAt: unixSec(openSleep.startAt) });
  }

  // Priority 5: Awake Approaching Window (!openSleep && !openFeed).
  // Put-Down Window (!isNight ONLY).
  let putDownCandidate: { state: LiveActivityContentState; isDue: boolean; targetMs: number } | undefined;
  if (!isNight) {
    const eligiblePutDowns: {
      row: PlanRow;
      ideal: Date;
      mustDownBy?: Date;
      end: Date;
      isDue: boolean;
    }[] = [];

    for (const row of rows) {
      if (row.kind !== "nap" && row.kind !== "bedtime") continue;
      if (isPutDownSatisfied(rowTimes, row, rowTimesById.get(row.id), sleeps)) continue;
      const ideal = idealDownOf(row);
      const end = putDownEndOf(row);
      if (!ideal || !end) continue;
      if (nowMs < ideal.getTime() - PUT_DOWN_LEAD_MS || nowMs >= end.getTime()) continue;
      if (activeRowSnoozeUntil(row.id, liveEvents, nowMs)) continue;
      eligiblePutDowns.push({
        row,
        ideal,
        mustDownBy: parseIso(row.gradient?.mustDownBy),
        end,
        isDue: nowMs >= ideal.getTime(),
      });
    }

    if (eligiblePutDowns.length > 0) {
      const due = eligiblePutDowns.filter((c) => c.isDue);
      const chosen =
        due.length > 0
          ? due.sort((a, b) => b.ideal.getTime() - a.ideal.getTime())[0]!
          : eligiblePutDowns.sort((a, b) => a.ideal.getTime() - b.ideal.getTime())[0]!;

      const { row, ideal, mustDownBy, end } = chosen;
      const common = {
        ...base,
        planRowId: row.id,
        ...(row.kind === "bedtime" ? { isBedtime: true as const } : {}),
        staleAt: unixSec(end),
      };

      const overdueAt = putDownOverdueAtOf(row);
      if (overdueAt && nowMs >= overdueAt.getTime()) {
        putDownCandidate = {
          state: {
            ...common,
            phase: "put_down_overdue",
            targetKind: "nap_overdue",
            targetTimeAt: unixSec(ideal),
          },
          isDue: true,
          targetMs: ideal.getTime(),
        };
      } else if (nowMs >= ideal.getTime()) {
        const state: LiveActivityContentState = {
          ...common,
          phase: "put_down_ideal",
          targetKind: mustDownBy ? "down_by" : "ideal_down",
          targetTimeAt: unixSec(mustDownBy ?? ideal),
        };
        if (mustDownBy && mustDownBy.getTime() > ideal.getTime()) {
          state.windowStartAt = unixSec(ideal);
          state.windowEndAt = unixSec(mustDownBy);
        }
        putDownCandidate = { state, isDue: true, targetMs: ideal.getTime() };
      } else {
        putDownCandidate = {
          state: {
            ...common,
            phase: "put_down_soon",
            inCueZone: (() => {
              const cueFrom = putDownCueFromOf(row);
              return cueFrom !== undefined && nowMs >= cueFrom.getTime();
            })(),
            windowStartAt: unixSec(new Date(ideal.getTime() - PUT_DOWN_LEAD_MS)),
            windowEndAt: unixSec(ideal),
            targetKind: "ideal_down",
            targetTimeAt: unixSec(ideal),
          },
          isDue: false,
          targetMs: ideal.getTime(),
        };
      }
    }
  }

  // Predicted Feed (day AND night).
  const feedCandidate = pickBestFeed(
    eligibleFeeds(rows, rowTimes, liveEvents, ctx.planLogRev, ctx.dreamFeedOpen, nowMs),
  );

  if (!putDownCandidate && !feedCandidate) return null;
  if (putDownCandidate && !feedCandidate) return putDownCandidate.state;
  if (!putDownCandidate && feedCandidate) {
    return buildFeedState(base, feedCandidate, { isNight });
  }

  const p = putDownCandidate!;
  const f = feedCandidate!;
  if (p.isDue !== f.isDue) {
    return p.isDue ? p.state : buildFeedState(base, f, { isNight });
  }
  if (p.isDue && f.isDue) return p.state;
  return p.targetMs <= f.likely.getTime() ? p.state : buildFeedState(base, f, { isNight });
}

/**
 * Computes all future Live Activity lead-time & boundary QStash jobs for a baby.
 */
export function computeLiveActivityJobs(input: LiveActivityProjectionInput): LiveActivityJobSpec[] {
  const ctx = evaluateContext(input);
  const { nowMs, rows, rowTimes, rowsById, rowTimesById, liveEvents, sleeps, openSleep, isNight } = ctx;
  const maxMs = nowMs + JOB_HORIZON_MS;

  const jobs: LiveActivityJobSpec[] = [];
  const seen = new Set<string>();
  const add = (kind: LiveActivityJobKind, planRowId: string | null, at: Date | undefined) => {
    if (!at) return;
    const ms = at.getTime();
    if (ms <= nowMs || ms > maxMs) return;
    const key = `${kind}:${planRowId ?? ""}:${Math.floor(ms / 1000)}`;
    if (seen.has(key)) return;
    seen.add(key);
    jobs.push({ kind, planRowId, fireAt: at });
  };

  // 1. Open sleep wake transitions (daytime nap or overnight bedtime with wake gradient).
  if (openSleep) {
    const matchedTimes = rowForSleep(rowTimes, { id: openSleep.id, startAt: openSleep.startAt });
    const matchedRow = matchedTimes ? rowsById.get(matchedTimes.id) : undefined;
    const wakeRow = isNight
      ? resolveOvernightWakeRow(rows, matchedRow, ctx.nightStartedMs)
      : matchedRow;
    if (wakeRow?.gradient) {
      const g = wakeRow.gradient;
      const canWakeFrom = parseIso(g.canWakeFrom);
      const shouldWakeBy = parseIso(g.shouldWakeBy);
      const mustWakeBy = parseIso(g.mustWakeBy);
      const idealWake = idealWakeOf(g);
      if (idealWake) {
        add("wake_soon", wakeRow.id, new Date(idealWake.getTime() - WAKE_LEAD_MS));
      }
      if (canWakeFrom && !shouldWakeBy) {
        add("wake_window_open", wakeRow.id, canWakeFrom);
        if (isNight && !mustWakeBy) {
          add("wake_open_end", wakeRow.id, new Date(canWakeFrom.getTime() + MORNING_WAKE_OVERRUN_MS));
        }
      }
      if (shouldWakeBy) add("wake_should", wakeRow.id, shouldWakeBy);
      if (mustWakeBy) add("wake_must", wakeRow.id, mustWakeBy);
      if (isNight && (mustWakeBy ?? shouldWakeBy)) {
        const anchor = (mustWakeBy ?? shouldWakeBy)!;
        add("wake_open_end", wakeRow.id, new Date(anchor.getTime() + MORNING_WAKE_OVERRUN_MS));
      }
    }
  }

  // 2. Future put-down windows for planned nap & bedtime rows.
  for (const row of rows) {
    if (row.kind !== "nap" && row.kind !== "bedtime") continue;
    if (isPutDownSatisfied(rowTimes, row, rowTimesById.get(row.id), sleeps)) continue;
    const ideal = idealDownOf(row);
    const end = putDownEndOf(row);
    if (!ideal || !end) continue;
    add("put_down_soon", row.id, new Date(ideal.getTime() - PUT_DOWN_LEAD_MS));
    const cueFrom = putDownCueFromOf(row);
    if (
      cueFrom &&
      cueFrom.getTime() > ideal.getTime() - PUT_DOWN_LEAD_MS &&
      cueFrom.getTime() < ideal.getTime()
    ) {
      add("put_down_cue", row.id, cueFrom);
    }
    add("put_down_ideal", row.id, ideal);
    const overdueAt = putDownOverdueAtOf(row);
    if (overdueAt) add("put_down_overdue", row.id, overdueAt);
    add("put_down_end", row.id, end);
  }

  // 3. Predicted feeds (day & night) + enabled dream feeds.
  const unseenFeeds = liveEvents
    .filter(
      (ev) =>
        (ev.type === "feed_bottle" || ev.type === "feed_breast") &&
        ev.rev > ctx.planLogRev &&
        ev.startAt.getTime() >= nowMs - 24 * HOUR_MS,
    )
    .map((ev) => ({ startAt: ev.startAt }));
  const covered = coveredFeedRowIds(rowTimes, unseenFeeds, ctx.dreamFeedOpen);
  for (const row of rows) {
    if (row.kind !== "feed" && !(row.kind === "dream_feed" && ctx.dreamFeedOpen)) continue;
    if (covered.has(row.id)) continue;
    if (isDreamFeedSkipped(row, liveEvents)) continue;
    const likely = parseIso(row.likely);
    const end = feedEndOf(row);
    if (!likely || !end) continue;
    add("feed_upcoming", row.id, new Date(likely.getTime() - FEED_LEAD_MS));
    add("feed_due", row.id, likely);
    // Never before feed_due: same rule as the projection (feedOverdueAtOf).
    add("feed_overdue", row.id, feedOverdueAtOf(row) ?? likely);
    add("feed_end", row.id, end);
  }

  // 4. Active 10-minute snoozes (`ten_more` decisions).
  for (const ev of liveEvents) {
    if (ev.type !== "decision" || ev.payload?.choice !== "ten_more") continue;
    if (isFeedPrepDecisionPayload(ev.payload)) continue;
    const resumeAt = new Date(ev.startAt.getTime() + SNOOZE_MS);
    if (resumeAt.getTime() <= nowMs) continue;
    const promptId = typeof ev.payload?.promptId === "string" ? ev.payload.promptId : undefined;
    const rowId = promptId ? promptId.split(":")[0] || null : (typeof ev.payload?.rowId === "string" ? ev.payload.rowId : null);
    add("snooze_resume", rowId ?? ev.id, resumeAt);
  }

  return jobs.sort((a, b) => a.fireAt.getTime() - b.fireAt.getTime());
}
