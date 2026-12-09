/**
 * The planner's side of the contract with the nudges (lib/nudges).
 *
 * STUB. The planner (spec 5.4) is not in this branch: nothing here calls a model, and nothing
 * saves a plan, so no nudge is scheduled yet. The planner's own `lib/planner/index.ts`
 * replaces this file. It keeps the names and the shapes below, which the two tasks agreed on.
 */
import { desc, eq } from "drizzle-orm";

import { findBaby } from "../account";
import { plan } from "../db/schema";
import { getDeps } from "../deps";

export type GradientPoint = "must_down_by" | "should_wake_by" | "must_wake_by" | "dream_feed";

export type ReplanReason =
  | { kind: "event"; eventIds: string[] }
  | { kind: "chat" }
  | { kind: "answers"; questionId: string }
  /** A hard-limit time passed (the nudges job). `at` is the scheduled ISO time. */
  | { kind: "hard_limit"; rowId: string; point: GradientPoint; at: string }
  | { kind: "morning" }
  | { kind: "onboarding" }
  | { kind: "manual" };

/** A stored plan. The nudges read `rows` loosely (lib/nudges/points.ts). */
export interface SavedPlan {
  id: string;
  familyId: string;
  babyId: string;
  /** The rows as the app gets them (ios/API.md, `Plan`), times as ISO 8601 text. */
  rows: unknown[];
  status: "fresh" | "shifted" | "flagged";
  createdAt: Date;
}

export interface ReplanResult {
  /** The plan in force after the call. Null when the baby has none. */
  plan: SavedPlan | null;
  /** `unchanged`: no new plan was saved. */
  outcome: SavedPlan["status"] | "unchanged";
}

export interface PlanSavedEvent {
  plan: SavedPlan;
  previousPlanId: string | null;
  reason: ReplanReason;
}

type Listener = (saved: PlanSavedEvent) => void | Promise<void>;

// On `globalThis`, so every bundle of the server shares one list.
const globalForPlanner = globalThis as typeof globalThis & {
  __lullPlanSavedListeners?: Set<Listener>;
};
const listeners = (globalForPlanner.__lullPlanSavedListeners ??= new Set());

/**
 * Calls `callback` after every saved plan (fresh, shifted or flagged), once the save is
 * committed. The callback is awaited. A throw is logged and does not fail the save. Returns a
 * function that removes the listener.
 */
export function onPlanSaved(callback: Listener): () => void {
  listeners.add(callback);
  return () => {
    listeners.delete(callback);
  };
}

/**
 * Runs the planner now, without the debounce. A model failure does not throw. When a plan is
 * saved, the listeners of `onPlanSaved` have run before this resolves.
 *
 * The stub saves nothing: it answers with the last stored plan, `unchanged`. A hard-limit job
 * then sends its alert with the stored times.
 */
export async function replan(familyId: string, _reason: ReplanReason): Promise<ReplanResult> {
  const { db } = getDeps();
  const babyRow = await findBaby(db, familyId);
  const [last] = await db
    .select()
    .from(plan)
    .where(eq(plan.babyId, babyRow.id))
    .orderBy(desc(plan.createdAt))
    .limit(1);
  if (!last) return { plan: null, outcome: "unchanged" };
  return {
    plan: {
      id: last.id,
      familyId,
      babyId: babyRow.id,
      rows: Array.isArray(last.rows) ? last.rows : [],
      status: last.status,
      createdAt: last.createdAt,
    },
    outcome: "unchanged",
  };
}
