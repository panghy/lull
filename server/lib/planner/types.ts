/**
 * The planner's data shapes. The nudges code builds on `SavedPlan`, `PromptPoint`,
 * `ReplanReason` and `ReplanResult`; change them only together with it.
 */
import type { DecisionChoice, FeedMethod, GradientPoint } from "../tools/schemas";

export type { DecisionChoice, FeedMethod, GradientPoint };

export type PlanRowKind = "nap" | "bedtime" | "dream_feed" | "feed";
export type PlanStatus = "fresh" | "shifted" | "flagged";
export type LadderEffort = "real" | "light" | "minimal" | "none";

export interface LadderStep {
  fromMin: number;
  toMin?: number;
  effort: LadderEffort;
  steps: string[];
  limitMin?: number;
  then: string;
}

/** The zones of one sleep (spec 5.6). Times are ISO 8601 in UTC. */
export interface Gradient {
  cueFrom?: string;
  idealDown?: string;
  mustDownBy?: string;
  canWakeFrom?: string;
  shouldWakeBy?: string;
  mustWakeBy?: string;
  stirPoints?: string[];
  ladder: LadderStep[];
}

/** One planned sleep, dream feed, or predicted milk feed, as stored in `plan.rows` and sent to the app. */
export interface PlanRow {
  /** Stable across re-plans: "nap-1", "nap-2", "bedtime", "dream-feed", "feed-1", "feed-n1". */
  id: string;
  kind: PlanRowKind;
  earliest: string;
  likely: string;
  latest: string;
  hardLimit?: string;
  method?: FeedMethod;
  volumeMl?: { min: number; max: number };
  /** True when a predicted feed's time has passed with no feed logged yet ("Feed now"). */
  dueNow?: boolean;
  why?: string;
  confidence?: "low" | "medium" | "high";
  /** The logged sleep event this row is, once it has started. */
  sleepEventId?: string;
  gradient?: Gradient;
}

/** One prompt the nudges code should schedule. */
export interface PromptPoint {
  /** `${rowId}:${point}`, for example "nap-2:should_wake_by". Also the id of the decision. */
  decisionId: string;
  rowId: string;
  rowKind: PlanRowKind;
  point: GradientPoint;
  at: Date;
  /** Send as `sleepId` in the push when not null. */
  sleepEventId: string | null;
}

export interface SavedPlan {
  id: string;
  seq?: number;
  familyId: string;
  babyId: string;
  rows: PlanRow[];
  status: PlanStatus;
  /** Why a flagged plan is out of bounds. */
  note: string | null;
  /** The kind of the reason that made this plan. */
  trigger: string;
  dayStart: Date | null;
  /** Highest baby event `rev` seen when this plan was made. */
  logRev: number;
  createdAt: Date;
  /** The gradient points to prompt at: sorted by time, future only, no-nag rules applied. */
  prompts: PromptPoint[];
}

export type ReplanReason =
  | { kind: "event"; eventIds: string[] }
  | { kind: "profile" }
  | { kind: "chat" }
  | { kind: "answers"; questionId: string }
  /** A hard-limit time passed (the nudges job). `at` is the scheduled ISO time. */
  | { kind: "hard_limit"; rowId: string; point: GradientPoint; at: string }
  | { kind: "morning" }
  | { kind: "onboarding" }
  | { kind: "manual" };

export interface ReplanResult {
  /** The plan in force after the call. Null when the baby has none. */
  plan: SavedPlan | null;
  /** `unchanged`: no new plan was saved (no key, no tools, or the model left the plan as it is). */
  outcome: PlanStatus | "unchanged";
}

export interface PlanSavedEvent {
  plan: SavedPlan;
  previousPlanId: string | null;
  /**
   * `night`: no call of the model. The server saved the plan in force again, with the same
   * rows, because the night opened or closed by the clock when the app read the plan.
   * `profile`: either an instant server drop of rows disabled by a profile switch (such as
   * turning `dreamFeed` off) or the follow-up model re-plan triggered by that profile change.
   */
  reason: ReplanReason | { kind: "night" };
  /** Optional `X-Lull-Device` header (device id or APNs push token) from the request. */
  sourceDevice?: string;
  /** The device whose request triggered this save, when known (so sync pushes skip it). */
  sourceDeviceId?: string;
}

export interface DecisionAction {
  id: string;
  label: string;
  choice: DecisionChoice;
}

/** The open decision card, as kept in `planner_state.decision`. */
export interface DecisionRecord {
  id: string;
  text: string;
  reason?: string;
  recommended?: DecisionChoice;
  actions: DecisionAction[];
  deadline?: string;
  rowId?: string;
  point?: GradientPoint;
  shownAt: string;
}

export interface QuestionItem {
  id: string;
  text: string;
  options: string[];
  allowText: boolean;
}

export interface QuestionAnswer {
  itemId: string;
  option?: string;
  text?: string;
  skipped: boolean;
}
