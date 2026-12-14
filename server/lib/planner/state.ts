/**
 * The planner's state per baby: the debounce window and the lease that keeps two planner
 * calls from running at once, the one-line status, and the open decision card.
 */
import { and, eq, isNull, lte, or, sql } from "drizzle-orm";

import type { Db, Tx } from "../db/client";
import { baby, plannerState } from "../db/schema";

import type { DecisionRecord } from "./types";

/** Two events within this window lead to one call (spec 5.4). */
export const DEBOUNCE_MS = 20_000;
/** A call holds the lease this long at most; aligned with route maxDuration (120 s). */
export const LEASE_MS = 120_000;

export type PlannerStateRow = typeof plannerState.$inferSelect;

export async function readState(db: Db | Tx, babyId: string): Promise<PlannerStateRow | undefined> {
  const [row] = await db
    .select()
    .from(plannerState)
    .where(eq(plannerState.babyId, babyId))
    .limit(1);
  return row;
}

export interface ClaimResult {
  claimed: boolean;
  /** The `pending_event_ids` cleared by this claim (`[]` when not claimed or `keepPending`). */
  clearedPendingIds: string[];
  /** The `pending_since` cleared by this claim (`null` when not claimed or `keepPending`). */
  clearedPendingSince: Date | null;
  /** The `last_call_at` before this claim (`null` when not claimed or no prior call). */
  previousLastCallAt: Date | null;
}

/**
 * Tries to start a planner call for a baby. It succeeds when no call is running and, unless
 * `force`, the last debounced call started more than 20 s ago. Runs in a single transaction
 * locking the baby's `planner_state` row so two requests at the same moment cannot both win
 * and the cleared pending batch is captured atomically.
 *
 * On success the pending mark is cleared and the cleared `pending_event_ids` / `pending_since`
 * are returned so a cancelled turn can restore any surviving events. With `keepPending` it
 * stays: a chat or answers turn may leave the plan alone, and an event that is waiting for
 * its re-plan must still get it.
 */
export async function claimCall(
  db: Db,
  babyId: string,
  now: Date,
  force: boolean,
  options: { keepPending?: boolean } = {},
): Promise<ClaimResult> {
  const leaseUntil = new Date(now.getTime() + LEASE_MS);
  const windowStart = new Date(now.getTime() - DEBOUNCE_MS);
  const free = or(isNull(plannerState.leaseUntil), lte(plannerState.leaseUntil, now));
  const outsideWindow = or(
    isNull(plannerState.lastCallAt),
    lte(plannerState.lastCallAt, windowStart),
  );
  return db.transaction(async (tx) => {
    const [exists] = await tx
      .select({ id: baby.id })
      .from(baby)
      .where(eq(baby.id, babyId))
      .for("key share");
    if (!exists) {
      return {
        claimed: false,
        clearedPendingIds: [],
        clearedPendingSince: null,
        previousLastCallAt: null,
      };
    }
    const [before] = await tx
      .select({
        pendingEventIds: plannerState.pendingEventIds,
        pendingSince: plannerState.pendingSince,
        lastCallAt: plannerState.lastCallAt,
      })
      .from(plannerState)
      .where(eq(plannerState.babyId, babyId))
      .for("no key update");
    const claimed = await tx
      .insert(plannerState)
      .values({ babyId, lastCallAt: now, leaseUntil })
      .onConflictDoUpdate({
        target: plannerState.babyId,
        set: {
          lastCallAt: now,
          leaseUntil,
          ...(options.keepPending ? {} : { pendingSince: null, pendingEventIds: [] }),
        },
        setWhere: force ? free : and(free, outsideWindow),
      })
      .returning({ babyId: plannerState.babyId });
    if (claimed.length === 0) {
      return {
        claimed: false,
        clearedPendingIds: [],
        clearedPendingSince: null,
        previousLastCallAt: null,
      };
    }
    return {
      claimed: true,
      clearedPendingIds: options.keepPending ? [] : (before?.pendingEventIds ?? []),
      clearedPendingSince: options.keepPending ? null : (before?.pendingSince ?? null),
      previousLastCallAt: before?.lastCallAt ?? null,
    };
  });
}

export async function releaseCall(db: Db | Tx, babyId: string): Promise<void> {
  await db.update(plannerState).set({ leaseUntil: null }).where(eq(plannerState.babyId, babyId));
}

/**
 * Notes that events arrived which no call has seen. Returns when the call that will see them
 * may start: the end of the debounce window, or the end of the running call if that is later.
 * Returns `null` (no-op) when the baby has been deleted.
 */
export async function markPending(
  db: Db,
  babyId: string,
  eventIds: string[],
  now: Date,
): Promise<Date | null> {
  return db.transaction(async (tx) => {
    const [exists] = await tx
      .select({ id: baby.id })
      .from(baby)
      .where(eq(baby.id, babyId))
      .for("key share");
    if (!exists) return null;
    const [row] = await tx
      .insert(plannerState)
      .values({ babyId, pendingSince: now, pendingEventIds: eventIds })
      .onConflictDoUpdate({
        target: plannerState.babyId,
        set: {
          pendingSince: sql`coalesce(${plannerState.pendingSince}, excluded.pending_since)`,
          pendingEventIds: sql`${plannerState.pendingEventIds} || excluded.pending_event_ids`,
        },
      })
      .returning();
    return replanDueAt(row!, now) ?? now;
  });
}

export async function clearPending(db: Db | Tx, babyId: string): Promise<void> {
  await db
    .update(plannerState)
    .set({ pendingSince: null, pendingEventIds: [], pendingFailures: 0 })
    .where(eq(plannerState.babyId, babyId));
}

/**
 * Drops `eventIds` from `planner_state.pending_event_ids`. When nothing remains pending,
 * clears `pending_since` and `pending_failures` as well. Returns the ids that were actually
 * removed.
 */
export async function removePending(
  db: Db,
  babyId: string,
  eventIds: string[],
): Promise<string[]> {
  if (eventIds.length === 0) return [];
  const drop = new Set(eventIds);
  return db.transaction(async (tx) => {
    const [row] = await tx
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, babyId))
      .for("no key update");
    if (!row || row.pendingEventIds.length === 0) return [];
    const removed = row.pendingEventIds.filter((id) => drop.has(id));
    if (removed.length === 0) return [];
    const remaining = row.pendingEventIds.filter((id) => !drop.has(id));
    await tx
      .update(plannerState)
      .set(
        remaining.length === 0
          ? { pendingSince: null, pendingEventIds: [], pendingFailures: 0 }
          : { pendingEventIds: remaining },
      )
      .where(eq(plannerState.babyId, babyId));
    return [...new Set(removed)];
  });
}

export async function resetPendingFailures(db: Db | Tx, babyId: string): Promise<void> {
  await db
    .update(plannerState)
    .set({ pendingFailures: 0 })
    .where(eq(plannerState.babyId, babyId));
}

/**
 * Records a post-claim prepare failure for `babyId`. While fewer than `maxRetries` failures
 * have been recorded for the current batch, re-marks `eventIds` as pending, increments
 * `pendingFailures`, and returns when the retry may start. Once the cap is reached, resets
 * `pendingFailures` to 0 without re-marking and returns undefined.
 */
export async function recordPendingFailure(
  db: Db,
  babyId: string,
  eventIds: string[],
  now: Date,
  maxRetries: number,
): Promise<Date | undefined> {
  return db.transaction(async (tx) => {
    const [exists] = await tx
      .select({ id: baby.id })
      .from(baby)
      .where(eq(baby.id, babyId))
      .for("key share");
    if (!exists) return undefined;
    const failures = (await readState(tx, babyId))?.pendingFailures ?? 0;
    if (failures >= maxRetries) {
      await resetPendingFailures(tx, babyId);
      return undefined;
    }
    const [row] = await tx
      .insert(plannerState)
      .values({
        babyId,
        pendingSince: now,
        pendingEventIds: eventIds,
        pendingFailures: failures + 1,
      })
      .onConflictDoUpdate({
        target: plannerState.babyId,
        set: {
          pendingSince: sql`coalesce(${plannerState.pendingSince}, excluded.pending_since)`,
          pendingEventIds: sql`${plannerState.pendingEventIds} || excluded.pending_event_ids`,
          pendingFailures: sql`${plannerState.pendingFailures} + 1`,
        },
      })
      .returning();
    return replanDueAt(row!, now) ?? now;
  });
}

/** When the pending call may start, or undefined when nothing is pending. */
export function replanDueAt(state: PlannerStateRow | undefined, now: Date): Date | undefined {
  if (!state?.pendingSince) return undefined;
  const afterWindow = state.lastCallAt ? state.lastCallAt.getTime() + DEBOUNCE_MS : now.getTime();
  return new Date(Math.max(afterWindow, state.pendingSince.getTime()));
}

/** While a call is running, the app is asked to pull again this soon. */
export const RUNNING_RECHECK_MS = 5_000;

/**
 * `update.replanAt`: when the app should pull again because a newer plan may be on its way.
 *
 * - A planner call is running (it holds the lease): shortly from now, and not after the end
 *   of the lease. The app pulls, and gets this again until the call is done. Without it, a
 *   pull during the call would return the old plan and nothing to wait for.
 * - Otherwise, a call is waiting for the end of the debounce window: that moment.
 * - Otherwise undefined: the plan in the update is the newest there will be for now.
 */
export function nextPlanAt(state: PlannerStateRow | undefined, now: Date): Date | undefined {
  const leaseEnd = state?.leaseUntil?.getTime();
  if (leaseEnd !== undefined && leaseEnd > now.getTime()) {
    return new Date(Math.min(now.getTime() + RUNNING_RECHECK_MS, leaseEnd));
  }
  return replanDueAt(state, now);
}

export async function saveStatus(
  tx: Db | Tx,
  babyId: string,
  changes: { statusLine?: string | null; decision?: DecisionRecord | null },
): Promise<void> {
  const set = {
    ...(changes.statusLine === undefined ? {} : { statusLine: changes.statusLine }),
    ...(changes.decision === undefined ? {} : { decision: changes.decision }),
  };
  if (Object.keys(set).length === 0) return;
  await tx
    .insert(plannerState)
    .values({ babyId, ...set })
    .onConflictDoUpdate({ target: plannerState.babyId, set });
}

export async function saveSummary(
  db: Db,
  babyId: string,
  summary: string,
  throughSeq: number,
) {
  await db.transaction(async (tx) => {
    const [exists] = await tx
      .select({ id: baby.id })
      .from(baby)
      .where(eq(baby.id, babyId))
      .for("key share");
    if (!exists) return;
    await tx
      .insert(plannerState)
      .values({ babyId, summary, summaryThroughSeq: throughSeq })
      .onConflictDoUpdate({
        target: plannerState.babyId,
        set: { summary, summaryThroughSeq: throughSeq },
      });
  });
}
