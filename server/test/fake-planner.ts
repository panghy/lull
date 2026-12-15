/**
 * A scripted planner for the nudge tests. A test file swaps it in for `@/lib/planner`:
 *
 *   vi.mock("@/lib/planner", async (importOriginal) => ({
 *     ...(await importOriginal<typeof import("@/lib/planner")>()),
 *     ...(await import("../fake-planner")),
 *   }));
 *
 * It keeps the planner's side of the contract (lib/planner/index.ts): a saved plan is told to
 * the `onPlanSaved` listeners, and `replan` resolves after they have run. What the "model"
 * answers is a script.
 */
import { desc, eq } from "drizzle-orm";

import { findBaby } from "@/lib/account";
import { event as eventTable, plan } from "@/lib/db/schema";
import { getDeps } from "@/lib/deps";
import type {
  GradientPoint,
  PlanRow,
  PlanSavedEvent,
  ReplanReason,
  ReplanResult,
  SavedPlan,
} from "@/lib/planner";

export type { GradientPoint, PlanSavedEvent, ReplanReason, ReplanResult, SavedPlan };

/**
 * What the next `replan` does: save new rows, leave the plan as it is (`"unchanged"`), find no
 * plan at all (`null`), or throw.
 */
export type ScriptedReplan = unknown[] | "unchanged" | null | Error;

type Listener = (saved: PlanSavedEvent) => void | Promise<void>;
const listeners = new Set<Listener>();
let lastCreatedAt = 0;

export const fakePlanner = {
  /** Every `replan` call, in order. */
  replans: [] as { familyId: string; reason: ReplanReason; at: string }[],
  /** Answers for the next `replan` calls. With none left, `replan` saves the same rows again. */
  script: [] as ScriptedReplan[],
  /** Called for every saved plan, for the transcript. */
  onSave: undefined as ((saved: PlanSavedEvent) => void) | undefined,
  /** Runs inside `replan` before the plan is saved: a slow model call moves the clock here. */
  onReplan: undefined as (() => void) | undefined,
  reset() {
    this.replans = [];
    this.script = [];
    this.onSave = undefined;
    this.onReplan = undefined;
    lastCreatedAt = 0;
  },
};

export function onPlanSaved(callback: Listener): () => void {
  listeners.add(callback);
  return () => {
    listeners.delete(callback);
  };
}

async function currentPlan(familyId: string): Promise<SavedPlan | null> {
  const { db } = getDeps();
  const babyRow = await findBaby(db, familyId);
  const [last] = await db
    .select()
    .from(plan)
    .where(eq(plan.babyId, babyRow.id))
    .orderBy(desc(plan.seq))
    .limit(1);
  if (!last) return null;
  return {
    id: last.id,
    seq: last.seq,
    familyId,
    babyId: babyRow.id,
    rows: last.rows as PlanRow[],
    status: last.status,
    note: last.note,
    trigger: last.trigger,
    dayStart: last.dayStart,
    logRev: last.logRev,
    createdAt: last.createdAt,
    // The nudges read `rows`; the planner's own prompt list is not scripted here.
    prompts: [],
  };
}

/** Saves a plan the way the planner does after a model call, and tells the listeners. */
export async function savePlan(
  familyId: string,
  rows: unknown[],
  reason: ReplanReason = { kind: "event", eventIds: [] },
): Promise<SavedPlan> {
  const { db, now } = getDeps();
  const previous = await currentPlan(familyId);
  const babyRow = await findBaby(db, familyId);
  const [latestRev] = await db
    .select({ rev: eventTable.rev })
    .from(eventTable)
    .where(eq(eventTable.babyId, babyRow.id))
    .orderBy(desc(eventTable.rev))
    .limit(1);
  // The test clock stands still; two plans saved in one instant must still have an order.
  lastCreatedAt = Math.max(now().getTime(), lastCreatedAt + 1);
  const [row] = await db
    .insert(plan)
    .values({
      babyId: babyRow.id,
      rows,
      trigger: reason.kind,
      model: "test/scripted",
      status: "fresh",
      logRev: latestRev?.rev ?? 0,
      createdAt: new Date(lastCreatedAt),
    })
    .returning();
  const saved: SavedPlan = {
    id: row!.id,
    seq: row!.seq,
    familyId,
    babyId: babyRow.id,
    rows: rows as PlanRow[],
    status: "fresh",
    note: null,
    trigger: reason.kind,
    dayStart: null,
    logRev: row!.logRev,
    createdAt: row!.createdAt,
    prompts: [],
  };
  const event: PlanSavedEvent = { plan: saved, previousPlanId: previous?.id ?? null, reason };
  fakePlanner.onSave?.(event);
  for (const listener of [...listeners]) {
    try {
      await listener(event);
    } catch (error) {
      console.error("a plan-saved listener failed", error);
    }
  }
  return saved;
}

export async function replan(
  familyId: string,
  reason: ReplanReason,
  _babyId?: string,
): Promise<ReplanResult> {
  fakePlanner.replans.push({ familyId, reason, at: getDeps().now().toISOString() });
  fakePlanner.onReplan?.();
  const next = fakePlanner.script.shift();
  if (next instanceof Error) throw next;
  const current = await currentPlan(familyId);
  if (next === null || !current) return { plan: null, outcome: "unchanged" };
  if (next === "unchanged") return { plan: current, outcome: "unchanged" };
  return { plan: await savePlan(familyId, next ?? current.rows, reason), outcome: "fresh" };
}
