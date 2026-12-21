/**
 * Plan rows: reading and saving them, the prompt points for nudges, the stir ladder, and the
 * time-shift fallback.
 */
import { and, asc, desc, eq, gte, inArray, isNull, lte, sql } from "drizzle-orm";

import type { Db, Tx } from "../db/client";
import { event, family, plan, type ReasoningLevel } from "../db/schema";
import { feedEndOf } from "../live-activities/project";
import type { EventRow } from "../serialize";
import { addMinutes } from "../time";

import type { StoredNight } from "./night";
import type {
  Gradient,
  GradientPoint,
  LadderStep,
  PlanRow,
  PlanStatus,
  PromptPoint,
  SavedPlan,
} from "./types";

const MINUTE = 60_000;
/** A snooze ("10 more min") brings the same prompt back once, this much later. */
export const SNOOZE_MIN = 10;

const GRADIENT_TIMES = [
  "cueFrom",
  "idealDown",
  "mustDownBy",
  "canWakeFrom",
  "shouldWakeBy",
  "mustWakeBy",
] as const satisfies readonly (keyof Gradient)[];

export const isSleepRow = (row: PlanRow) => row.kind === "nap" || row.kind === "bedtime";

const shiftIso = (iso: string, deltaMs: number) =>
  new Date(Date.parse(iso) + deltaMs).toISOString();

export function shiftGradient(gradient: Gradient, deltaMs: number): Gradient {
  const shifted: Gradient = { ...gradient };
  for (const key of GRADIENT_TIMES) {
    if (gradient[key] !== undefined) shifted[key] = shiftIso(gradient[key], deltaMs);
  }
  if (gradient.stirPoints)
    shifted.stirPoints = gradient.stirPoints.map((p) => shiftIso(p, deltaMs));
  return shifted;
}

export function shiftRow(row: PlanRow, deltaMs: number): PlanRow {
  return {
    ...row,
    earliest: shiftIso(row.earliest, deltaMs),
    likely: shiftIso(row.likely, deltaMs),
    latest: shiftIso(row.latest, deltaMs),
    ...(row.hardLimit ? { hardLimit: shiftIso(row.hardLimit, deltaMs) } : {}),
    ...(row.gradient ? { gradient: shiftGradient(row.gradient, deltaMs) } : {}),
  };
}

/** The sleep row closest to a time: the row a sleep that starts then most likely is. */
export function nearestSleepRow(rows: PlanRow[], at: Date): PlanRow | undefined {
  const anchor = (row: PlanRow) => Date.parse(row.gradient?.idealDown ?? row.likely);
  return rows
    .filter(isSleepRow)
    .sort((a, b) => Math.abs(anchor(a) - at.getTime()) - Math.abs(anchor(b) - at.getTime()))[0];
}

/** Returns a snapshot copy of a plan row without its transient `sleepEventId` link. */
function stripSleepLink(row: PlanRow): PlanRow {
  const { sleepEventId: _sleepEventId, ...rest } = row;
  return rest;
}

/**
 * Finds the unlinked sleep row in `rows` that was planned for a sleep starting at `startAt`
 * (within `START_SLACK_MS`, ignoring dream feeds and rows already claimed by another sleep).
 */
export function matchPlannedRow(
  rows: PlanRow[],
  startAt: Date,
  claimedRowIds?: Set<string>,
): PlanRow | undefined {
  const free = rows.filter(
    (row) => isSleepRow(row) && !row.sleepEventId && !claimedRowIds?.has(row.id),
  );
  const nearest = nearestSleepRow(free, startAt);
  if (!nearest) return undefined;
  const anchor = Date.parse(nearest.gradient?.idealDown ?? nearest.likely);
  if (Math.abs(anchor - startAt.getTime()) > START_SLACK_MS) return undefined;
  return stripSleepLink(nearest);
}

/**
 * Merges a linked plan row (which may carry the sleep's wake zone) into an existing pre-sleep
 * snapshot (which carries the planned start window, put-down zone, and "why"), so past sleeps
 * preserve both the put-down window and the wake zone after later plans drop the row.
 */
export function mergePlannedRow(
  existing: PlanRow | null,
  incoming: PlanRow,
  preTurn?: PlanRow,
): PlanRow {
  const cleanIncoming = stripSleepLink(incoming);
  const cleanPreTurn = preTurn ? stripSleepLink(preTurn) : undefined;
  const base =
    existing && existing.id === cleanIncoming.id && existing.kind === cleanIncoming.kind
      ? stripSleepLink(existing)
      : cleanPreTurn &&
          cleanPreTurn.id === cleanIncoming.id &&
          cleanPreTurn.kind === cleanIncoming.kind
        ? cleanPreTurn
        : cleanIncoming;

  const baseG = base.gradient;
  const inG = cleanIncoming.gradient;
  let gradient: Gradient | undefined;
  if (baseG || inG) {
    const cueFrom = baseG?.cueFrom ?? inG?.cueFrom;
    const idealDown = baseG?.idealDown ?? inG?.idealDown;
    const mustDownBy = baseG?.mustDownBy ?? inG?.mustDownBy;
    const canWakeFrom = inG?.canWakeFrom ?? baseG?.canWakeFrom;
    const shouldWakeBy = inG?.shouldWakeBy ?? baseG?.shouldWakeBy;
    const mustWakeBy = inG?.mustWakeBy ?? baseG?.mustWakeBy;
    const stirPoints = inG?.stirPoints ?? baseG?.stirPoints;
    const ladder = inG && inG.ladder.length > 0 ? inG.ladder : (baseG?.ladder ?? []);
    gradient = {
      ...(cueFrom !== undefined ? { cueFrom } : {}),
      ...(idealDown !== undefined ? { idealDown } : {}),
      ...(mustDownBy !== undefined ? { mustDownBy } : {}),
      ...(canWakeFrom !== undefined ? { canWakeFrom } : {}),
      ...(shouldWakeBy !== undefined ? { shouldWakeBy } : {}),
      ...(mustWakeBy !== undefined ? { mustWakeBy } : {}),
      ...(stirPoints !== undefined ? { stirPoints } : {}),
      ladder,
    };
  }

  const hardLimit = base.hardLimit ?? cleanIncoming.hardLimit;
  const durationMin = cleanIncoming.durationMin ?? base.durationMin;
  const why = base.why ?? cleanIncoming.why;
  const confidence = base.confidence ?? cleanIncoming.confidence;
  return {
    id: cleanIncoming.id,
    kind: cleanIncoming.kind,
    earliest: base.earliest,
    likely: base.likely,
    latest: base.latest,
    ...(hardLimit !== undefined ? { hardLimit } : {}),
    ...(durationMin !== undefined ? { durationMin } : {}),
    ...(why !== undefined ? { why } : {}),
    ...(confidence !== undefined ? { confidence } : {}),
    ...(gradient !== undefined ? { gradient } : {}),
  };
}

function stableJson(value: unknown): string {
  return JSON.stringify(value, (_key, inner: unknown) =>
    inner && typeof inner === "object" && !Array.isArray(inner)
      ? Object.fromEntries(Object.entries(inner).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)))
      : inner,
  );
}

/**
 * Updates `event.planned_row` for any live sleep linked in `rows`, merging its wake zone into
 * the pre-sleep snapshot without overwriting finished sleeps that already hold a snapshot.
 * Bumps `family.rev` and `event.rev` only when a snapshot actually changes, so incremental
 * sync delivers the enriched snapshot. Caller must hold the `family` row lock if needed.
 */
export async function snapshotLinkedSleepRows(
  tx: Tx,
  familyId: string,
  babyId: string,
  rows: PlanRow[],
  preTurnRows: PlanRow[] | null,
): Promise<Set<string>> {
  const linked = rows.filter(
    (row): row is PlanRow & { sleepEventId: string } =>
      isSleepRow(row) && typeof row.sleepEventId === "string",
  );
  if (linked.length === 0) return new Set();

  const sleepIds = [...new Set(linked.map((row) => row.sleepEventId))];
  const existingEvents = await tx
    .select()
    .from(event)
    .where(and(eq(event.babyId, babyId), inArray(event.id, sleepIds)));

  const changes: { id: string; plannedRow: PlanRow }[] = [];
  for (const ev of existingEvents) {
    if (ev.type !== "sleep" || ev.deletedAt !== null) continue;
    // Once a sleep has ended and already has a snapshot, freeze it.
    if (ev.endAt !== null && ev.plannedRow !== null) continue;
    const row = linked.find((candidate) => candidate.sleepEventId === ev.id);
    if (!row) continue;
    const preTurn = preTurnRows?.find(
      (candidate) => candidate.id === row.id && candidate.kind === row.kind,
    );
    const merged = mergePlannedRow(ev.plannedRow, row, preTurn);
    if (ev.plannedRow && stableJson(ev.plannedRow) === stableJson(merged)) continue;
    changes.push({ id: ev.id, plannedRow: merged });
  }
  if (changes.length === 0) return new Set();

  const [fam] = await tx
    .select({ rev: family.rev })
    .from(family)
    .where(eq(family.id, familyId))
    .for("no key update");
  if (!fam) return new Set();

  let rev = fam.rev;
  const modified = new Set<string>();
  for (const change of changes) {
    rev += 1;
    await tx
      .update(event)
      .set({ plannedRow: change.plannedRow, rev })
      .where(and(eq(event.id, change.id), eq(event.babyId, babyId)));
    modified.add(change.id);
  }
  await tx.update(family).set({ rev }).where(eq(family.id, familyId));
  return modified;
}

/** A sleep that started further than this from a row's time is not that row's sleep. */
const START_SLACK_MS = 90 * MINUTE;
/** A finished sleep shorter than this is a failed attempt, not the row's nap. */
const MIN_NAP_MS = 20 * MINUTE;
/** The fallback never moves the plan by more than this. */
const MAX_SHIFT_MS = 60 * MINUTE;

/**
 * Links the sleep in progress to its plan row, when the model did not: the nearest sleep row
 * within an hour and a half of the sleep's start. The put-down zone of that row is over, so
 * it goes: a "put him down" prompt must never come from a sleep that has started.
 *
 * Returns `rows` itself when there is nothing to change.
 */
export function linkOpenSleep(rows: PlanRow[], openSleep: EventRow | null): PlanRow[] {
  if (!openSleep) return rows;
  const linked = rows.find((row) => row.sleepEventId === openSleep.id);
  if (linked) {
    if (!hasPutDownZone(linked.gradient)) return rows;
    return rows.map((row) =>
      row === linked ? { ...row, gradient: withoutPutDownZone(row.gradient!) } : row,
    );
  }
  const free = rows.filter((row) => !row.sleepEventId);
  const nearest = nearestSleepRow(free, openSleep.startAt);
  if (!nearest) return rows;
  const anchor = Date.parse(nearest.gradient?.idealDown ?? nearest.likely);
  if (Math.abs(anchor - openSleep.startAt.getTime()) > START_SLACK_MS) return rows;
  return rows.map((row) =>
    row === nearest
      ? {
          ...row,
          sleepEventId: openSleep.id,
          ...(row.gradient ? { gradient: withoutPutDownZone(row.gradient) } : {}),
        }
      : row,
  );
}

/** A row that moved further than this between two plans is not the same sleep any more. */
const SAME_SLEEP_MS = 3 * 60 * MINUTE;
/** A bedtime row is the bedtime of a sleep that began less than this long before it. */
const BEDTIME_AHEAD_MS = 14 * 60 * MINUTE;

/**
 * Carries the gradient of the previous plan over to new rows with the same id that got none.
 * Call it after `linkOpenSleep`, so the row of the sleep in progress is known.
 *
 * - The same sleep in progress (same sleep event): the zones stay as they are.
 * - A sleep that had not started: the zones move with the row.
 * - The old row belonged to another sleep event (last night's bedtime, a failed attempt), or
 *   the row moved by hours (the same id on another day): nothing is carried.
 */
export function carryGradients(rows: PlanRow[], previous: PlanRow[] | null): PlanRow[] {
  if (!previous) return rows;
  return rows.map((row) => {
    if (row.gradient) return row;
    const old = previous.find(
      (candidate) => candidate.id === row.id && candidate.kind === row.kind,
    );
    if (!old?.gradient) return row;
    if (old.sleepEventId !== undefined) {
      return old.sleepEventId === row.sleepEventId ? { ...row, gradient: old.gradient } : row;
    }
    const delta = Date.parse(row.likely) - Date.parse(old.likely);
    if (Math.abs(delta) > SAME_SLEEP_MS) return row;
    const moved = shiftGradient(old.gradient, delta);
    // The sleep has started: its put-down zone is over, and must not prompt any more.
    return { ...row, gradient: row.sleepEventId ? withoutPutDownZone(moved) : moved };
  });
}

/** The points of the put-down zone, in order. */
export const PUT_DOWN_ZONE = ["cueFrom", "idealDown", "mustDownBy"] as const;

const hasPutDownZone = (gradient: Gradient | undefined): boolean =>
  gradient !== undefined && PUT_DOWN_ZONE.some((key) => gradient[key] !== undefined);

/** The zones of a sleep that has started: the wake zone and the ladder. */
export function withoutPutDownZone(gradient: Gradient): Gradient {
  const { cueFrom: _cueFrom, idealDown: _idealDown, mustDownBy: _mustDownBy, ...rest } = gradient;
  return rest;
}

/**
 * Takes the put-down zone off every row that is tied to a sleep. Every plan goes through this
 * just before it is saved, whichever way its rows were made: the time-shift starts again from
 * the model's last plan, and that plan may still have the zone.
 *
 * Returns `rows` itself when there is nothing to take off.
 */
export function endPutDownOfStarted(rows: PlanRow[]): PlanRow[] {
  if (!rows.some((row) => row.sleepEventId && hasPutDownZone(row.gradient))) return rows;
  return rows.map((row) =>
    row.sleepEventId && hasPutDownZone(row.gradient)
      ? { ...row, gradient: withoutPutDownZone(row.gradient!) }
      : row,
  );
}

/** A feed logged within an hour before a predicted feed's earliest time counts as that feed. */
const FEED_SATISFIED_SLACK_MS = 60 * MINUTE;
/** Do not revive predicted feeds whose original window started more than 6 hours ago. */
const OVERDUE_FEED_MAX_AGE_MS = 6 * 60 * MINUTE;

const isFeedEvent = (row: EventRow) =>
  row.deletedAt === null && (row.type === "feed_bottle" || row.type === "feed_breast");

/**
 * Keeps overdue predicted feeds marked `dueNow: true` until a feed is logged, and clears
 * overdue feeds once a feed has been logged. Applies the same rules to both model-produced
 * plans and unchanged/fallback plans:
 *
 * - Drops any overdue/`dueNow` feed satisfied by a live feed event at or after
 *   `earliest - 60 min`.
 * - Caps overdue feeds to at most one (the latest unsatisfied overdue feed within 6 h of
 *   `earliest`), dropping superseded earlier overdue rows and clearing `dueNow` on rows
 *   older than 6 h.
 * - Pauses `dueNow` while a sleep is in progress (`openSleep !== null`) while keeping the
 *   row so waking up re-promotes it.
 * - Never promotes, re-pins or keeps `dueNow` on a feed whose reminder hour is over
 *   (`now >= feedEndOf(row)`, likely + 60 min; LUL-64), including after a sleep ends.
 * - While awake, promotes a newly overdue feed once (`likely = now`, `latest = max(latest, now)`,
 *   `dueNow = true`, `dueAt` = its first due time, kept across later promotions) and leaves an already-`dueNow` row untouched so unchanged turns do not
 *   save a new plan or trigger sync pushes.
 *
 * Returns `rows` itself when nothing changes.
 */
export function syncOverdueFeeds(
  rows: PlanRow[],
  events: EventRow[],
  openSleep: EventRow | null,
  now: Date,
): PlanRow[] {
  if (!rows.some((row) => row.kind === "feed" || (row.kind === "dream_feed" && row.dueNow))) {
    return rows;
  }
  const nowMs = now.getTime();
  const nowIso = now.toISOString();
  let lastFeedMs: number | null = null;
  for (const ev of events) {
    if (!isFeedEvent(ev)) continue;
    const at = ev.startAt.getTime();
    if (lastFeedMs === null || at > lastFeedMs) lastFeedMs = at;
  }

  const satisfied = (row: PlanRow) =>
    lastFeedMs !== null && lastFeedMs >= Date.parse(row.earliest) - FEED_SATISFIED_SLACK_MS;

  let latestActiveOverdueId: string | null = null;
  let latestActiveEarliest = -Infinity;
  for (const row of rows) {
    if (row.kind !== "feed") continue;
    const likelyMs = Date.parse(row.likely);
    const earliestMs = Date.parse(row.earliest);
    const isOverdue = row.dueNow === true || likelyMs <= nowMs;
    if (!isOverdue || satisfied(row)) continue;
    if (nowMs - earliestMs > OVERDUE_FEED_MAX_AGE_MS) continue;
    if (earliestMs >= latestActiveEarliest) {
      latestActiveEarliest = earliestMs;
      latestActiveOverdueId = row.id;
    }
  }

  let changed = false;
  const out: PlanRow[] = [];
  for (const row of rows) {
    if (row.kind === "dream_feed") {
      // Dream feeds are never promoted to dueNow (neither before their time nor during/after night
      // sleep); strip any stale dueNow while leaving clean rows untouched.
      if (row.dueNow) {
        changed = true;
        const { dueNow: _dueNow, ...rest } = row;
        out.push(rest);
      } else {
        out.push(row);
      }
      continue;
    }
    if (row.kind !== "feed") {
      out.push(row);
      continue;
    }
    const likelyMs = Date.parse(row.likely);
    const earliestMs = Date.parse(row.earliest);
    const isOverdue = row.dueNow === true || likelyMs <= nowMs;
    if (!isOverdue) {
      out.push(row);
      continue;
    }
    if (satisfied(row)) {
      changed = true;
      continue;
    }
    if (nowMs - earliestMs > OVERDUE_FEED_MAX_AGE_MS) {
      if (row.dueNow) {
        changed = true;
        const { dueNow: _dueNow, ...rest } = row;
        out.push(rest);
      } else {
        out.push(row);
      }
      continue;
    }
    if (row.id !== latestActiveOverdueId) {
      changed = true;
      continue;
    }
    // LUL-64: once the reminder hour is over (now >= likely + 60 min), never promote or re-pin the
    // feed, here or after a nap ends; a stale dueNow is dropped. A missed feed stays hidden. A model
    // re-plan that gives the row a new likely starts a new hour.
    const reminderEnd = feedEndOf(row);
    if (openSleep !== null || (reminderEnd && nowMs >= reminderEnd.getTime())) {
      if (row.dueNow) {
        changed = true;
        const { dueNow: _dueNow, ...rest } = row;
        out.push(rest);
      } else {
        out.push(row);
      }
      continue;
    }
    // Already marked dueNow: leave unchanged so unchanged turns do not churn plan saves.
    if (row.dueNow === true) {
      out.push(row);
      continue;
    }
    const latestIso = Date.parse(row.latest) < nowMs ? nowIso : row.latest;
    changed = true;
    // dueAt: the first due time, set once and never moved by a later promotion (LUL-64).
    out.push({ ...row, likely: nowIso, latest: latestIso, dueNow: true, dueAt: row.dueAt ?? row.likely });
  }
  return changed ? out : rows;
}

/** A missed feed re-sent at most this far ahead of now is the same feed (the dueNow limit). */
const SAME_MISSED_FEED_AHEAD_MS = 30 * MINUTE;

/**
 * LUL-64: carries a feed row's `dueAt` (its first due time) through a model re-plan or edit. The
 * model never sends `dueAt`; it is kept when the row is the same missed feed, and dropped when the
 * model gives it a genuinely new time (a new hour starts from the new `likely`):
 * - the previous row was already due (its `dueAt`, or its `likely` once passed) and the new row is
 *   still marked dueNow or sits at most 30 min ahead of now: the same missed feed, so it keeps
 *   that first due time (with or without dueNow; no revival through the model);
 * - not dueNow and the same `likely`: unchanged, keeps `dueAt`;
 * - otherwise (moved more than 30 min ahead): no `dueAt`, a new hour from the new `likely`.
 * A `dueAt` the model copied from the plan is always replaced by the server's.
 */
export function carryFeedDueAt(next: PlanRow, previous: PlanRow | undefined, nowMs: number): PlanRow {
  const { dueAt: _dueAt, ...bare } = next;
  if (next.kind !== "feed" || !previous || previous.kind !== "feed") return bare;
  const firstDue =
    previous.dueAt ?? (Date.parse(previous.likely) <= nowMs ? previous.likely : undefined);
  const stillDue = next.dueNow === true || Date.parse(next.likely) <= nowMs + SAME_MISSED_FEED_AHEAD_MS;
  if (firstDue && stillDue) {
    // A row never promoted and still at its first due time needs no dueAt (the hour runs from likely).
    const adds = previous.dueAt !== undefined || Date.parse(firstDue) !== Date.parse(next.likely);
    return adds ? { ...bare, dueAt: firstDue } : bare;
  }
  if (previous.dueAt && Date.parse(next.likely) === Date.parse(previous.likely)) {
    return { ...bare, dueAt: previous.dueAt };
  }
  return bare;
}

/** How many plans back the row of a false start is looked for. */
const FALSE_START_HISTORY = 20;

/**
 * A sleep of under 20 minutes, or one that was deleted, is a failed attempt and not the
 * row's sleep. The row was tied to it and lost its put-down zone; it goes back to what it was
 * in the newest plan before it was tied, so the next try has its zone and its prompt.
 *
 * `failed`: the failed attempts, id to start. `history`: the rows of the latest plans, newest
 * first. A row that was never free, or whose free version is hours from the attempt (the row
 * of the same name of another day), stays as it is. Returns `rows` itself when nothing changes.
 */
export function untieFailedStarts(
  rows: PlanRow[],
  failed: Map<string, Date>,
  history: PlanRow[][],
): PlanRow[] {
  let changed = false;
  const untied = rows.map((row) => {
    const start = row.sleepEventId ? failed.get(row.sleepEventId) : undefined;
    if (!start) return row;
    for (const old of history) {
      const before = old.find(
        (candidate) => candidate.id === row.id && candidate.kind === row.kind,
      );
      if (!before || before.sleepEventId === row.sleepEventId) continue;
      if (before.sleepEventId) return row;
      const anchor = Date.parse(before.gradient?.idealDown ?? before.likely);
      if (Math.abs(anchor - start.getTime()) > SAME_SLEEP_MS) return row;
      changed = true;
      return before;
    }
    return row;
  });
  return changed ? untied : rows;
}

/** `untieFailedStarts` with the log and the plans of this baby. Reads nothing for a plan without tied rows. */
export async function freeFailedStarts(
  db: Db | Tx,
  babyId: string,
  rows: PlanRow[],
): Promise<PlanRow[]> {
  const ids = rows.flatMap((row) => (row.sleepEventId ? [row.sleepEventId] : []));
  if (ids.length === 0) return rows;
  const sleeps = await db
    .select({
      id: event.id,
      startAt: event.startAt,
      endAt: event.endAt,
      deletedAt: event.deletedAt,
    })
    .from(event)
    .where(and(eq(event.babyId, babyId), inArray(event.id, ids)));
  const failed = new Map<string, Date>();
  for (const sleep of sleeps) {
    const short =
      sleep.endAt !== null && sleep.endAt.getTime() - sleep.startAt.getTime() < MIN_NAP_MS;
    if (sleep.deletedAt !== null || short) failed.set(sleep.id, sleep.startAt);
  }
  if (failed.size === 0) return rows;
  const history = await db
    .select({ rows: plan.rows })
    .from(plan)
    .where(eq(plan.babyId, babyId))
    .orderBy(desc(plan.seq))
    .limit(FALSE_START_HISTORY);
  return untieFailedStarts(
    rows,
    failed,
    history.map((old) => old.rows as PlanRow[]),
  );
}

/**
 * `earliest`, `likely` and `latest` say when a sleep starts. Once it has started that is no
 * longer a plan, so for the sleep in progress the model's values are not taken: the row keeps
 * the times it was planned with, and a sleep that had no row gets the time he fell asleep.
 * (A real model sent the start three times for one sleep, and the span of the nap for another.)
 *
 * Call it after `linkOpenSleep`. `changed` says what was done, for the model.
 */
export function keepPlannedStart(
  rows: PlanRow[],
  previous: PlanRow[] | null,
  openSleep: EventRow | null,
): { rows: PlanRow[]; changed?: { rowId: string; from: "plan" | "start" } } {
  const row = openSleep
    ? rows.find((candidate) => candidate.sleepEventId === openSleep.id)
    : undefined;
  if (!row || !openSleep) return { rows };
  const start = openSleep.startAt.getTime();
  const old = previous?.find((candidate) => candidate.id === row.id && candidate.kind === row.kind);
  // A bedtime row keeps its planned time also for a sleep that began long before it (the
  // model ties an afternoon sleep to it): the night's rules ask when bedtime was planned.
  const bedtimeAhead = (planned: PlanRow) =>
    planned.kind === "bedtime" &&
    Date.parse(planned.likely) >= start &&
    Date.parse(planned.likely) - start < BEDTIME_AHEAD_MS;
  const planned =
    old &&
    (old.sleepEventId === openSleep.id ||
      (old.sleepEventId === undefined &&
        (Math.abs(Date.parse(old.gradient?.idealDown ?? old.likely) - start) <= SAME_SLEEP_MS ||
          bedtimeAhead(old))))
      ? old
      : undefined;
  const at = openSleep.startAt.toISOString();
  const times = planned
    ? { earliest: planned.earliest, likely: planned.likely, latest: planned.latest }
    : { earliest: at, likely: at, latest: at };
  if (
    row.earliest === times.earliest &&
    row.likely === times.likely &&
    row.latest === times.latest
  ) {
    return { rows };
  }
  // A limit before the earliest start says nothing about the start (the model may have meant
  // the wake time, which belongs in the gradient): it goes.
  const { hardLimit, ...rest } = row;
  const limitHolds = hardLimit !== undefined && Date.parse(hardLimit) >= Date.parse(times.earliest);
  const kept: PlanRow = { ...rest, ...times, ...(limitHolds ? { hardLimit } : {}) };
  return {
    rows: rows.map((candidate) => (candidate === row ? kept : candidate)),
    changed: { rowId: row.id, from: planned ? "plan" : "start" },
  };
}

/**
 * The fallback when the model cannot be reached (spec 5.4): the last plan, moved by the
 * difference the new event made.
 *
 * - A sleep started: its row and every later row move by (start - planned put-down).
 * - A sleep ended outside its wake zone: the later rows move by the distance to the zone.
 * - Anything else moves nothing.
 */
export function shiftPlan(rows: PlanRow[], trigger: EventRow | null): PlanRow[] {
  if (!trigger || trigger.type !== "sleep" || trigger.deletedAt) return rows;
  const sorted = [...rows].sort((a, b) => Date.parse(a.likely) - Date.parse(b.likely));
  const row = nearestSleepRow(sorted, trigger.startAt);
  if (!row) return rows;
  const anchor = Date.parse(row.gradient?.idealDown ?? row.likely);
  if (Math.abs(anchor - trigger.startAt.getTime()) > START_SLACK_MS) return rows;
  const clamp = (delta: number) => Math.max(-MAX_SHIFT_MS, Math.min(MAX_SHIFT_MS, delta));

  if (trigger.endAt === null) {
    const delta = clamp(trigger.startAt.getTime() - anchor);
    return rows.map((candidate) => {
      if (Date.parse(candidate.likely) < Date.parse(row.likely)) return candidate;
      const moved = Math.abs(delta) >= 30_000 ? shiftRow(candidate, delta) : candidate;
      return candidate.id === row.id ? { ...moved, sleepEventId: trigger.id } : moved;
    });
  }

  if (trigger.endAt.getTime() - trigger.startAt.getTime() < MIN_NAP_MS) return rows;
  const from = row.gradient?.canWakeFrom ?? row.gradient?.shouldWakeBy;
  const to = row.gradient?.shouldWakeBy ?? row.gradient?.canWakeFrom;
  if (!from || !to) return rows;
  const end = trigger.endAt.getTime();
  // A bedtime sleep that ends before its morning window is a night waking, not the morning: the
  // night goes on, so nothing moves (the iOS PlanShift does the same).
  if (row.kind === "bedtime" && end < Date.parse(from)) return rows;
  const raw =
    end < Date.parse(from)
      ? end - Date.parse(from)
      : end > Date.parse(to)
        ? end - Date.parse(to)
        : 0;
  const delta = clamp(raw);
  if (Math.abs(delta) < 30_000) return rows;
  return rows.map((candidate) =>
    Date.parse(candidate.likely) > Date.parse(row.likely)
      ? shiftRow(candidate, delta)
      : candidate.id === row.id
        ? { ...candidate, sleepEventId: trigger.id }
        : candidate,
  );
}

/** The ladder step for a number of minutes asleep. With overlapping ranges the last match wins. */
export function ladderStep(ladder: LadderStep[], elapsedMin: number): LadderStep | undefined {
  return [...ladder]
    .sort((a, b) => a.fromMin - b.fromMin)
    .filter(
      (step) => elapsedMin >= step.fromMin && (step.toMin === undefined || elapsedMin < step.toMin),
    )
    .at(-1);
}

/* ------------------------------------------------------------------------------------------ */

interface DecisionFact {
  at: Date;
  choice: string;
  sleepId: string | null;
  /** `${rowId}:${point}` when the decision answered a prompt of the plan. */
  rowId: string | null;
  point: GradientPoint | null;
}

function decisionFacts(decisions: EventRow[]): DecisionFact[] {
  return decisions
    .filter((row) => row.type === "decision" && row.deletedAt === null)
    .map((row) => {
      const promptId = typeof row.payload.promptId === "string" ? row.payload.promptId : "";
      const match =
        /^([a-z][a-z0-9-]{0,31}):(must_down_by|should_wake_by|must_wake_by|dream_feed)$/.exec(
          promptId,
        );
      return {
        at: row.startAt,
        choice: String(row.payload.choice ?? ""),
        sleepId: typeof row.payload.sleepId === "string" ? row.payload.sleepId.toLowerCase() : null,
        rowId: match?.[1] ?? null,
        point: (match?.[2] as GradientPoint | undefined) ?? null,
      };
    })
    .sort((a, b) => a.at.getTime() - b.at.getTime());
}

const POINT_OF: { point: GradientPoint; key: keyof Gradient }[] = [
  { point: "must_down_by", key: "mustDownBy" },
  { point: "should_wake_by", key: "shouldWakeBy" },
  { point: "must_wake_by", key: "mustWakeBy" },
];

export interface PromptInput {
  rows: PlanRow[];
  now: Date;
  /** The id of the sleep event in progress, or null when he is awake. */
  openSleepId: string | null;
  /** Decision events of about the last day. */
  decisions: EventRow[];
  /** Rows of the plans saved before this one, with when each was saved. */
  history: { rows: PlanRow[]; createdAt: Date }[];
}

/**
 * The gradient points to prompt at (spec 5.6, 8.1), with the no-nag rules applied:
 *
 * - "Let him sleep": no more wake prompts for that sleep, except one "must wake" reminder.
 *   Once that reminder's time has passed, or after a second "let him sleep", there are none.
 * - "Not tired": one more "must put down" prompt for that sleep, then none.
 * - "Skip": no more "must put down" prompts for that sleep (or dream feed prompts for a dream feed).
 * - "10 more min": the answered prompt comes back once, ten minutes after the answer.
 *
 * A sleep that has not started has only its put-down prompt; the sleep in progress has only
 * its wake prompts. Points in the past are left out: they have fired or no longer apply.
 */
export function promptPoints(input: PromptInput): PromptPoint[] {
  const facts = decisionFacts(input.decisions);
  const now = input.now.getTime();
  const points: PromptPoint[] = [];

  for (const row of input.rows) {
    const sleepEventId = row.sleepEventId ?? null;
    // Decisions about this row: by its sleep event, or by a prompt id of this row.
    const about = facts.filter(
      (fact) => (sleepEventId !== null && fact.sleepId === sleepEventId) || fact.rowId === row.id,
    );
    const add = (point: GradientPoint, at: Date) => {
      if (at.getTime() <= now) return;
      points.push({
        decisionId: `${row.id}:${point}`,
        rowId: row.id,
        rowKind: row.kind,
        point,
        at,
        sleepEventId,
      });
    };
    /** "10 more min" on this prompt: it comes back once. Undefined: it is not coming back. */
    const afterSnooze = (point: GradientPoint, at: Date): Date | undefined => {
      const snoozes = about.filter(
        (fact) =>
          fact.choice === "ten_more" &&
          (fact.point === point || (fact.point === null && at.getTime() <= fact.at.getTime())),
      );
      if (snoozes.length > 1) return undefined;
      return snoozes.length === 1 ? addMinutes(snoozes[0]!.at, SNOOZE_MIN) : at;
    };

    if (row.kind === "dream_feed") {
      if (about.some((fact) => fact.choice === "skip" || fact.choice === "feeding")) continue;
      const at = afterSnooze("dream_feed", new Date(row.likely));
      if (at) add("dream_feed", at);
      continue;
    }
    if (!isSleepRow(row)) continue;

    const gradient = row.gradient;
    if (!gradient) continue;
    const inProgress = sleepEventId !== null && sleepEventId === input.openSleepId;
    const notStarted = sleepEventId === null;
    const letSleep = about.filter((fact) => fact.choice === "let_sleep");
    const notTired = about.filter((fact) => fact.choice === "not_tired");
    const skipped = about.some((fact) => fact.choice === "skip");

    for (const { point, key } of POINT_OF) {
      const iso = gradient[key] as string | undefined;
      if (!iso) continue;
      const isWake = point !== "must_down_by";
      if (isWake ? !inProgress : !notStarted) continue;

      if (isWake && letSleep.length > 0) {
        if (point !== "must_wake_by" || letSleep.length > 1) continue;
        if (oneMoreHasFired(row, key, letSleep[0]!.at, input)) continue;
      }
      if (!isWake && skipped) continue;
      if (!isWake && notTired.length > 0) {
        if (notTired.length > 1 || oneMoreHasFired(row, key, notTired[0]!.at, input)) continue;
      }
      const at = afterSnooze(point, new Date(iso));
      if (at) add(point, at);
    }
  }
  return points.sort((a, b) => a.at.getTime() - b.at.getTime());
}

/**
 * After "let him sleep" or "not tired" one more prompt is allowed. It has fired when a plan
 * saved after that decision put the point at a time that has now passed.
 */
function oneMoreHasFired(
  row: PlanRow,
  key: keyof Gradient,
  decidedAt: Date,
  input: PromptInput,
): boolean {
  const now = input.now.getTime();
  return input.history.some((old) => {
    if (old.createdAt.getTime() < decidedAt.getTime()) return false;
    const same = old.rows.find(
      (candidate) =>
        (row.sleepEventId !== undefined && candidate.sleepEventId === row.sleepEventId) ||
        candidate.id === row.id,
    );
    const at = same?.gradient?.[key] as string | undefined;
    return at !== undefined && Date.parse(at) > decidedAt.getTime() && Date.parse(at) <= now;
  });
}

/* ------------------------------------------------------------------------------------------ */

type PlanDbRow = typeof plan.$inferSelect;

/**
 * The rows of the last plan the model made (fresh or flagged), with the sleep links of the
 * plan in force. The time-shift fallback starts from here, so that several shifts during one
 * outage never add up: each is the distance of the newest event from the model's plan.
 */
export async function lastModelRows(
  db: Db | Tx,
  babyId: string,
  current: PlanRow[],
): Promise<PlanRow[]> {
  const [row] = await db
    .select({ rows: plan.rows })
    .from(plan)
    .where(and(eq(plan.babyId, babyId), inArray(plan.status, ["fresh", "flagged"])))
    .orderBy(desc(plan.seq))
    .limit(1);
  if (!row) return current;
  return (row.rows as PlanRow[]).map((modelRow) => {
    const linked = current.find((candidate) => candidate.id === modelRow.id)?.sleepEventId;
    return linked && !modelRow.sleepEventId ? { ...modelRow, sleepEventId: linked } : modelRow;
  });
}

export async function latestPlanRow(db: Db | Tx, babyId: string): Promise<PlanDbRow | undefined> {
  const [row] = await db
    .select()
    .from(plan)
    .where(eq(plan.babyId, babyId))
    .orderBy(desc(plan.seq))
    .limit(1);
  return row;
}

/** When the baby's first plan was made. Plans are never pruned, so this is the onboarding. */
export async function firstPlanMadeAt(db: Db | Tx, babyId: string): Promise<Date | null> {
  const [row] = await db
    .select({ createdAt: plan.createdAt })
    .from(plan)
    .where(eq(plan.babyId, babyId))
    .orderBy(asc(plan.seq))
    .limit(1);
  return row?.createdAt ?? null;
}

/** A stored plan with its prompt points as of `now`. */
export async function toSavedPlan(
  db: Db | Tx,
  row: PlanDbRow,
  familyId: string,
  now: Date,
): Promise<SavedPlan> {
  const rows = row.rows as PlanRow[];
  const since = new Date(now.getTime() - 36 * 3_600_000);
  const decisions = await db
    .select()
    .from(event)
    .where(
      and(eq(event.babyId, row.babyId), eq(event.type, "decision"), gte(event.startAt, since)),
    );
  const older = await db
    .select({ rows: plan.rows, createdAt: plan.createdAt })
    .from(plan)
    .where(and(eq(plan.babyId, row.babyId), gte(plan.createdAt, since)))
    .orderBy(desc(plan.seq))
    .limit(200);
  const [open] = await db
    .select({ id: event.id })
    .from(event)
    .where(
      and(
        eq(event.babyId, row.babyId),
        eq(event.type, "sleep"),
        isNull(event.endAt),
        isNull(event.deletedAt),
        lte(event.startAt, now),
      ),
    )
    .orderBy(desc(event.startAt))
    .limit(1);
  return {
    id: row.id,
    seq: row.seq,
    familyId,
    babyId: row.babyId,
    rows,
    status: row.status,
    note: row.note,
    trigger: row.trigger,
    dayStart: row.dayStart,
    logRev: row.logRev,
    createdAt: row.createdAt,
    prompts: promptPoints({
      rows,
      now,
      openSleepId: open?.id ?? null,
      decisions,
      history: older.map((old) => ({ rows: old.rows as PlanRow[], createdAt: old.createdAt })),
    }),
  };
}

export interface NewPlan {
  babyId: string;
  rows: PlanRow[];
  status: PlanStatus;
  note: string | null;
  trigger: string;
  model: string | null;
  reasoning: ReasoningLevel | null;
  dayStart: Date | null;
  night: StoredNight | null;
  nightRuledOut: string[];
  logRev: number;
  createdAt: Date;
}

export async function insertPlan(tx: Db | Tx, values: NewPlan): Promise<PlanDbRow> {
  const [row] = await tx.insert(plan).values(values).returning();
  return row!;
}

/**
 * Advances `log_rev` on the in-force plan row in place when a planner turn saw newer log
 * revisions (for example, a diaper or cue) and deliberately kept the plan unchanged.
 */
export async function advancePlanLogRev(
  tx: Db | Tx,
  planId: string,
  logRev: number,
): Promise<void> {
  await tx
    .update(plan)
    .set({ logRev: sql`GREATEST(${plan.logRev}, ${logRev})` })
    .where(eq(plan.id, planId));
}

/**
 * Whether the rows in force differ in what the parent sees (LUL-82): rows added or removed,
 * kinds, start times, hardLimit, durationMin, method, volumeMl and "Feed now". A feed that is
 * due now before and after has likely and latest pinned to now on every turn, so those two
 * times alone are not a change. The why and the zones are not compared.
 */
export function planRowsDiffer(before: PlanRow[] | null, after: PlanRow[]): boolean {
  if (!before || before.length !== after.length) return true;
  const at = (time: string | undefined) => (time === undefined ? undefined : Date.parse(time));
  const old = new Map(before.map((row) => [row.id, row]));
  return after.some((row) => {
    const was = old.get(row.id);
    if (!was) return true;
    const pinned = Boolean(was.dueNow) && Boolean(row.dueNow);
    return (
      was.kind !== row.kind ||
      Boolean(was.dueNow) !== Boolean(row.dueNow) ||
      at(was.earliest) !== at(row.earliest) ||
      (!pinned && at(was.likely) !== at(row.likely)) ||
      (!pinned && at(was.latest) !== at(row.latest)) ||
      at(was.hardLimit) !== at(row.hardLimit) ||
      was.durationMin !== row.durationMin ||
      was.method !== row.method ||
      was.volumeMl?.min !== row.volumeMl?.min ||
      was.volumeMl?.max !== row.volumeMl?.max
    );
  });
}
