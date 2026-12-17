/**
 * Zero-Token Tip-Snap Undo and cross-instance in-flight Undo cancel.
 *
 * Runs inside a single Postgres transaction serialized on the canonical lock order
 * (`family` when restoring `event.planned_row` -> `baby` `FOR NO KEY UPDATE` ->
 * `planner_state` `FOR NO KEY UPDATE`), matching `turn.ts`'s `save(tx)` so there is zero gap
 * window between an in-flight turn committing and an Undo arriving.
 */
import { and, desc, eq, gt, lte, ne } from "drizzle-orm";

import type { Db } from "../db/client";
import { baby, chatMessage, event, family, plan, plannerState } from "../db/schema";
import { canonicalEventFingerprint } from "../events/store";
import { scheduleLiveActivitySync } from "../live-activities/sync";
import { scheduleSyncPush } from "../push/sync";
import type { EventRow } from "../serialize";

import { emitPlanSaved } from "./hooks";
import { advancePlanLogRev, insertPlan, latestPlanRow, toSavedPlan } from "./plans";
import type { UndoCheckpoint } from "./types";

/** Maximum age of a committed checkpoint eligible for zero-token tip-snap (15 min). */
export const TIP_SNAP_MAX_AGE_MS = 15 * 60_000;

export interface UndoAttemptInput {
  db: Db;
  familyId: string;
  babyId: string;
  change: {
    event: EventRow;
    change: "created" | "updated" | "deleted";
    beforeEvent?: EventRow;
  };
  beforeRev: number | null;
  now: Date;
  deviceId?: string;
  sourceDevice?: string;
}

export type UndoAttemptResult =
  | { kind: "tip_snapped" }
  | { kind: "in_flight_cancelled"; hasSurvivingPending: boolean }
  | { kind: "none" };

function matchesActiveTrigger(
  state: typeof plannerState.$inferSelect,
  change: UndoAttemptInput["change"],
): boolean {
  if (!state.activeTriggerEventId || state.activeTriggerEventId !== change.event.id) return false;
  if (state.activeTriggerMode === "created" && change.change === "deleted") return true;
  if (
    state.activeTriggerMode === "updated" &&
    change.change === "updated" &&
    state.activePreEventFingerprint != null &&
    canonicalEventFingerprint(change.event) === state.activePreEventFingerprint
  ) {
    return true;
  }
  return false;
}

function matchesCheckpoint(
  cp: UndoCheckpoint,
  change: UndoAttemptInput["change"],
): boolean {
  if (cp.triggerEventId !== change.event.id) return false;
  if (cp.triggerMode === "created" && change.change === "deleted") return true;
  if (
    cp.triggerMode === "updated" &&
    change.change === "updated" &&
    cp.preEventFingerprint != null &&
    canonicalEventFingerprint(change.event) === cp.preEventFingerprint
  ) {
    return true;
  }
  return false;
}

/**
 * Evaluates cross-instance in-flight Undo cancel and committed Zero-Token Tip-Snap atomically.
 *
 * - If a single-event turn for this exact event is currently leased (`leaseUntil > now` and
 *   `activeTriggerEventId` matches), bumps `turn_generation` (so `save(tx)` rejects as stale
 *   even on another serverless instance), clears `active_trigger_*` + `undo_checkpoint`, and
 *   when no other pending work exists, advances `latestPlan.logRev` to `GREATEST(log_rev, undoRev)`.
 * - Else if a valid `undo_checkpoint` exists and all 7 tip-snap predicates hold, rewinds the
 *   conversation tip, deletes the undone plan / restores `prePlan` with `trigger = "undo_snap"`
 *   and `logRev = undoRev` (or advances `prePlan.logRev` for unchanged-plan turns), restores
 *   `statusLine` / non-expired `decision` / `preLastCallAt` / `event.plannedRow`, and dispatches
 *   `emitPlanSaved` (nudges + Live Activities + partner silent sync).
 * - Otherwise clears any stale `undo_checkpoint` and returns `{ kind: "none" }` so the caller
 *   falls back cleanly to normal replan.
 */
export async function attemptUndoTipSnapOrInFlightCancel(
  input: UndoAttemptInput,
): Promise<UndoAttemptResult> {
  const { db, familyId, babyId, change, beforeRev, now, deviceId, sourceDevice } = input;
  if (change.change !== "deleted" && change.change !== "updated") {
    return { kind: "none" };
  }

  // Follow canonical lock order: `family` (only when restoring `event.planned_row` on a sleep
  // update) -> `baby` (`FOR NO KEY UPDATE`) -> `planner_state` (`FOR NO KEY UPDATE`).
  const mayRestorePlannedRow = change.change === "updated" && change.event.type === "sleep";

  type TxOutcome =
    | {
        kind: "tip_snapped";
        restoredPlanRow: typeof plan.$inferSelect | null;
        previousPlanId: string | null;
        statusOrDecisionChanged: boolean;
      }
    | { kind: "in_flight_cancelled"; hasSurvivingPending: boolean }
    | { kind: "none" };

  const outcome: TxOutcome = await db.transaction(async (tx) => {
    if (mayRestorePlannedRow) {
      const [fam] = await tx
        .select({ id: family.id })
        .from(family)
        .where(eq(family.id, familyId))
        .for("no key update");
      if (!fam) return { kind: "none" };
    }
    const [babyRow] = await tx
      .select({ id: baby.id })
      .from(baby)
      .where(eq(baby.id, babyId))
      .for("no key update");
    if (!babyRow) return { kind: "none" };

    const [state] = await tx
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, babyId))
      .for("no key update");
    if (!state) return { kind: "none" };

    // 1. In-flight single-event turn (same-instance OR cross-instance).
    const leaseActive = state.leaseUntil != null && state.leaseUntil.getTime() > now.getTime();
    if (leaseActive && matchesActiveTrigger(state, change)) {
      const survivingPendingIds = state.pendingEventIds.filter((id) => id !== change.event.id);
      const hasEmptyIdsPending = state.pendingSince !== null && state.pendingEventIds.length === 0;
      const hasSurvivingPending =
        state.pendingReason !== null || survivingPendingIds.length > 0 || hasEmptyIdsPending;

      await tx
        .update(plannerState)
        .set({
          turnGeneration: state.turnGeneration + 1,
          activeTriggerEventId: null,
          activeTriggerMode: null,
          activePreEventFingerprint: null,
          undoCheckpoint: null,
          ...(hasSurvivingPending
            ? { pendingEventIds: survivingPendingIds }
            : {
                pendingSince: null,
                pendingEventIds: [],
                pendingReason: null,
                pendingFailures: 0,
                retryAfter: null,
                planRetryCount: 0,
              }),
        })
        .where(eq(plannerState.babyId, babyId));

      if (!hasSurvivingPending) {
        const latest = await latestPlanRow(tx, babyId);
        if (latest) {
          await advancePlanLogRev(tx, latest.id, change.event.rev);
        }
      }
      return { kind: "in_flight_cancelled", hasSurvivingPending };
    }

    // 2. Committed single-event turn -> evaluate all 7 tip-snap predicates.
    const cp = state.undoCheckpoint;
    if (!cp) return { kind: "none" };

    const clearCheckpointAndFallback = async (): Promise<TxOutcome> => {
      await tx
        .update(plannerState)
        .set({ undoCheckpoint: null })
        .where(eq(plannerState.babyId, babyId));
      return { kind: "none" };
    };

    // Predicate 1: Kill-switch not active.
    if (process.env.LULL_DISABLE_UNDO_TIP_SNAP === "1") {
      return clearCheckpointAndFallback();
    }

    // Predicate 2: Matching single-event undo.
    if (!matchesCheckpoint(cp, change)) {
      return clearCheckpointAndFallback();
    }

    // Predicate 3: No other pending work (including empty-IDs pending marks such as a
    // concurrent chat turn that saved a profile fact without updating the plan).
    if (
      state.pendingReason !== null ||
      state.pendingEventIds.some((id) => id !== cp.triggerEventId) ||
      (state.pendingSince !== null && state.pendingEventIds.length === 0)
    ) {
      return clearCheckpointAndFallback();
    }

    // Predicate 4: Tip-only conversation (no newer chat rows and compaction has not folded turn).
    const [lastChat] = await tx
      .select({ seq: chatMessage.seq })
      .from(chatMessage)
      .where(eq(chatMessage.babyId, babyId))
      .orderBy(desc(chatMessage.seq))
      .limit(1);
    const maxChatSeq = lastChat?.seq ?? 0;
    if (maxChatSeq !== cp.postChatSeq || state.summaryThroughSeq > cp.preChatSeq) {
      return clearCheckpointAndFallback();
    }

    // Predicate 5: Tip-only plan.
    const latest = await latestPlanRow(tx, babyId);
    const expectedLatestPlanId = cp.postPlanId ?? cp.prePlan.id;
    if (!latest || latest.id !== expectedLatestPlanId) {
      return clearCheckpointAndFallback();
    }

    // Predicate 6: Tip-only event log (scoped per baby) and no intermediate edits on trigger event.
    const newerOtherEvents = await tx
      .select({ id: event.id })
      .from(event)
      .where(
        and(
          eq(event.babyId, babyId),
          ne(event.id, cp.triggerEventId),
          gt(event.rev, cp.postEventRev),
        ),
      )
      .limit(1);
    if (newerOtherEvents.length > 0) {
      return clearCheckpointAndFallback();
    }
    const effectiveBeforeRev = beforeRev ?? change.beforeEvent?.rev ?? null;
    if (effectiveBeforeRev !== null && effectiveBeforeRev !== cp.postTriggerEventRev) {
      return clearCheckpointAndFallback();
    }

    // Predicate 7: Freshness bound (15 min).
    const committedAtMs = Date.parse(cp.committedAt);
    if (!Number.isFinite(committedAtMs) || now.getTime() - committedAtMs > TIP_SNAP_MAX_AGE_MS) {
      return clearCheckpointAndFallback();
    }

    // ---- All 7 predicates hold: execute atomic tip-snap restore ----

    // 1. Rewind conversation tip (never delete `llm_call` rows).
    await tx
      .delete(chatMessage)
      .where(
        and(
          eq(chatMessage.babyId, babyId),
          gt(chatMessage.seq, cp.preChatSeq),
          lte(chatMessage.seq, cp.postChatSeq),
        ),
      );

    // 2. Restore plan.
    let restoredPlanRow: typeof plan.$inferSelect | null = null;
    if (cp.postPlanId !== null) {
      await tx.delete(plan).where(eq(plan.id, cp.postPlanId));
      restoredPlanRow = await insertPlan(tx, {
        babyId,
        rows: cp.prePlan.rows,
        status: cp.prePlan.status,
        note: cp.prePlan.note,
        trigger: "undo_snap",
        model: cp.prePlan.model,
        reasoning: cp.prePlan.reasoning,
        dayStart: cp.prePlan.dayStart ? new Date(cp.prePlan.dayStart) : null,
        night: cp.prePlan.night,
        nightRuledOut: cp.prePlan.nightRuledOut,
        logRev: change.event.rev,
        createdAt: now,
      });
    } else {
      await advancePlanLogRev(tx, cp.prePlan.id, change.event.rev);
    }

    // 3. Restore planner_state (never resurrect an expired decision card).
    const restoredDecision =
      cp.preDecision &&
      (!cp.preDecision.deadline || Date.parse(cp.preDecision.deadline) > now.getTime())
        ? cp.preDecision
        : null;
    const statusOrDecisionChanged =
      state.statusLine !== cp.preStatusLine ||
      JSON.stringify(state.decision ?? null) !== JSON.stringify(restoredDecision);

    await tx
      .update(plannerState)
      .set({
        statusLine: cp.preStatusLine,
        decision: restoredDecision,
        lastCallAt: cp.preLastCallAt ? new Date(cp.preLastCallAt) : null,
        undoCheckpoint: null,
        turnGeneration: state.turnGeneration + 1,
        pendingSince: null,
        pendingEventIds: [],
        pendingReason: null,
        pendingFailures: 0,
        retryAfter: null,
        planRetryCount: 0,
      })
      .where(eq(plannerState.babyId, babyId));

    // 4. Restore event.plannedRow in place (without bumping family.rev) when applicable.
    if (cp.triggerMode === "updated" && cp.prePlannedRow !== undefined) {
      await tx
        .update(event)
        .set({ plannedRow: cp.prePlannedRow })
        .where(and(eq(event.id, cp.triggerEventId), eq(event.babyId, babyId)));
    }

    return {
      kind: "tip_snapped",
      restoredPlanRow,
      previousPlanId: cp.postPlanId,
      statusOrDecisionChanged,
    };
  });

  if (outcome.kind === "tip_snapped") {
    if (outcome.restoredPlanRow) {
      const savedPlan = await toSavedPlan(db, outcome.restoredPlanRow, familyId, now);
      await emitPlanSaved({
        plan: savedPlan,
        previousPlanId: outcome.previousPlanId,
        reason: { kind: "undo_snap", eventId: change.event.id },
        ...(sourceDevice ? { sourceDevice } : {}),
        ...(deviceId ? { sourceDeviceId: deviceId } : {}),
      });
    } else if (outcome.statusOrDecisionChanged) {
      scheduleLiveActivitySync(babyId, { priority: 10, syncJobs: true });
      scheduleSyncPush(familyId, {
        excludeDevice: sourceDevice,
        excludeDeviceId: deviceId,
        babyIds: [babyId],
      });
    }
    return { kind: "tip_snapped" };
  }

  return outcome;
}
