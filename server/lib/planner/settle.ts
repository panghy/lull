/**
 * The night between turns. The model's turns decide the night when they save a plan, but in
 * an evening nothing may run for hours: the baby fell asleep at 5:40 PM, bedtime came at
 * 7:15 PM, and the parent only opens the app at 10:20 PM. So the night is also decided when
 * the app reads the plan, by the same rules and without a model call, and saved, so the
 * turn of the morning's wake-up finds it.
 */
import { eq } from "drizzle-orm";

import type { Db } from "../db/client";
import { baby, plannerState } from "../db/schema";

import { loadContext, type PlanningContext } from "./context";
import { emitPlanSaved } from "./hooks";
import {
  decideNight,
  sameNight,
  storedNightState,
  toStoredNight,
  type NightState,
} from "./night";
import { insertPlan, latestPlanRow, toSavedPlan } from "./plans";
import { invalidateUndoCheckpoint } from "./state";
import { dayState } from "./summaries";
import type { PlanRow } from "./types";

/** The night as the stored plan has it. */
function storedNight(plan: NonNullable<PlanningContext["plan"]>): NightState {
  return storedNightState(plan.night, plan.nightRuledOut);
}

/**
 * The night of the plan in force, brought up to the log and the clock, with no word of the
 * model. Returns undefined when there is no plan, or the night has not changed.
 */
export function nightByTheClock(context: PlanningContext): NightState | undefined {
  if (!context.plan) return undefined;
  const before = storedNight(context.plan);
  const rows = context.plan.rows as PlanRow[];
  const after = decideNight({
    before,
    sleeps: context.events.filter((row) => row.type === "sleep"),
    dayStarts: context.events.filter((row) => row.type === "day_start"),
    rowsBefore: rows,
    rows,
    modelTies: new Map(),
    now: context.now,
    timeZone: context.timeZone,
  });
  return sameNight(after.night, before.night) && after.closedBy === before.closedBy
    ? undefined
    : after;
}

/**
 * For a read of the plan: the context with the night as it is now. When the night has
 * changed, the plan in force is saved again with it (the same rows under a new id, as a turn
 * does when only the night changes).
 *
 * Nothing is saved while a planner call is running: that call decides the night itself, and
 * a plan saved under it would make its plan lose and cost one more call. The answer has the
 * night all the same.
 */
export async function settleNight(
  db: Db,
  familyId: string,
  context: PlanningContext,
  sourceDeviceId?: string,
  sourceDevice?: string,
): Promise<PlanningContext> {
  const settled = nightByTheClock(context);
  const inForce = context.plan;
  if (!settled || !inForce) return context;
  const { now } = context;
  const nextDayStart = settled.night?.endedAt
    ? new Date(settled.night.endedAt)
    : inForce.night?.endedAt !== undefined
      ? dayState(context.events, now, context.timeZone, settled.night).dayStart
      : inForce.dayStart;
  const answer = (): PlanningContext => ({
    ...context,
    plan: {
      ...inForce,
      dayStart: nextDayStart,
      night: toStoredNight(settled),
      nightRuledOut: settled.ruledOut,
    },
  });
  const saved = await db.transaction(async (tx) => {
    // One step per baby with the save of a turn (see turn.ts).
    const [stillExists] = await tx
      .select({ id: baby.id })
      .from(baby)
      .where(eq(baby.id, inForce.babyId))
      .for("no key update");
    if (!stillExists) return "busy" as const;
    const latest = await latestPlanRow(tx, inForce.babyId);
    if (latest?.id !== inForce.id) return undefined;
    // A turn may have begun since this read loaded its data. A turn takes the lease before
    // it reads the plan, so a turn that has read this plan shows here.
    const [state] = await tx
      .select({ leaseUntil: plannerState.leaseUntil })
      .from(plannerState)
      .where(eq(plannerState.babyId, inForce.babyId))
      .for("no key update");
    if (state?.leaseUntil && state.leaseUntil.getTime() > now.getTime()) return "busy" as const;
    const inserted = await insertPlan(tx, {
      babyId: inForce.babyId,
      rows: inForce.rows as PlanRow[],
      status: inForce.status,
      note: inForce.note,
      trigger: "night",
      model: inForce.model,
      reasoning: inForce.reasoning,
      dayStart: nextDayStart,
      night: toStoredNight(settled),
      nightRuledOut: settled.ruledOut,
      logRev: inForce.logRev,
      createdAt: now,
    });
    await invalidateUndoCheckpoint(tx, inForce.babyId, { upsert: true });
    return inserted;
  });
  // Another plan was saved in between: it has decided the night for itself.
  if (!saved) return loadContext(db, familyId, now, inForce.babyId);
  if (saved === "busy") return answer();

  await emitPlanSaved({
    plan: await toSavedPlan(db, saved, familyId, now),
    previousPlanId: inForce.id,
    reason: { kind: "night" },
    ...(sourceDevice ? { sourceDevice } : {}),
    ...(sourceDeviceId ? { sourceDeviceId } : {}),
  });
  return { ...context, plan: saved };
}

/**
 * Drops `dream_feed` rows from the baby's current saved plan without a model call (for example
 * when `PATCH /api/babies/:id` or `PATCH /api/baby` turns `dreamFeed` off). Saving a new plan
 * row also supersedes any concurrent in-flight turn that started while `dreamFeed` was `"open"`.
 */
export async function dropDreamFeedFromPlan(
  db: Db,
  familyId: string,
  babyId: string,
  now: Date,
  sourceDeviceId?: string,
  sourceDevice?: string,
): Promise<boolean> {
  const saved = await db.transaction(async (tx) => {
    const [stillExists] = await tx
      .select({ id: baby.id })
      .from(baby)
      .where(eq(baby.id, babyId))
      .for("no key update");
    if (!stillExists) return undefined;
    const latest = await latestPlanRow(tx, babyId);
    if (!latest) return undefined;
    const currentRows = latest.rows as PlanRow[];
    const filtered = currentRows.filter((row) => row.kind !== "dream_feed");
    if (filtered.length === currentRows.length) return undefined;
    const inserted = await insertPlan(tx, {
      babyId,
      rows: filtered,
      status: latest.status,
      note: latest.note,
      trigger: latest.trigger,
      model: latest.model,
      reasoning: latest.reasoning,
      dayStart: latest.dayStart,
      night: latest.night,
      nightRuledOut: latest.nightRuledOut ?? [],
      logRev: latest.logRev,
      // Keep the original plan's `createdAt` so iOS's timestamp-based FeedKnowledge fallback
      // does not treat another phone's recent feeds as already seen. `latestPlanRow` and
      // `latestPlan` order by `desc(plan.seq)`, so the new row still wins cleanly.
      createdAt: latest.createdAt,
    });
    await invalidateUndoCheckpoint(tx, babyId, { upsert: true });
    return { inserted, previousPlanId: latest.id };
  });
  if (!saved) return false;

  await emitPlanSaved({
    plan: await toSavedPlan(db, saved.inserted, familyId, now),
    previousPlanId: saved.previousPlanId,
    reason: { kind: "profile" },
    ...(sourceDevice ? { sourceDevice } : {}),
    ...(sourceDeviceId ? { sourceDeviceId } : {}),
  });
  return true;
}
