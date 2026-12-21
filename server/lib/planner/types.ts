/**
 * The planner's data shapes. The nudges code builds on `SavedPlan`, `PromptPoint`,
 * `ReplanReason` and `ReplanResult`; change them only together with it.
 */
import type { ReasoningLevel } from "../db/schema";
import type { DecisionChoice, FeedMethod, GradientPoint } from "../tools/schemas";
import type { StoredNight } from "./night";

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
  /** Expected sleep duration in minutes (15-900) for nap/bedtime rows. */
  durationMin?: number;
  method?: FeedMethod;
  volumeMl?: { min: number; max: number };
  /** True when a predicted feed's time has passed with no feed logged yet ("Feed now"). */
  dueNow?: boolean;
  /**
   * LUL-64: when a "Feed now" feed was first due (its `likely` before the server re-pinned it to
   * now). Set by the server, never by the model. The reminder runs from here: overdue at +15 min,
   * gone at +60 min. Absent on rows that were never promoted (the hour runs from `likely`).
   */
  dueAt?: string;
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
  /** Why a flagged plan is out of bounds: the check's own words, never sent to the app (LUL-110). */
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
  reason: ReplanReason | { kind: "night" } | { kind: "undo_snap"; eventId: string };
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
  /** LUL-74: the time of `point` on the row when the card was made (ISO, UTC). */
  pointAt?: string;
  /** LUL-74: the row's times when the card was made (`rowBasis`). Another basis: withdrawn. */
  basis?: string;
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

/**
 * Snapshot recorded atomically with a committed single-event planner turn so an immediate Undo
 * can rewind the conversation tip, active plan, status line, decision card, and debounce clock
 * back to the exact pre-event state in Postgres without calling the model.
 */
export interface UndoCheckpoint {
  turnId: string;
  triggerEventId: string;
  triggerMode: "created" | "updated";
  /** Canonical JSON of (type, startAt, endAt, payload) before an "updated" write (e.g. accidental "Woke up" / "Finish feed"). */
  preEventFingerprint?: string;
  /** Pre-turn event.plannedRow for an "updated" sleep event, if modified by the turn. */
  prePlannedRow?: PlanRow | null;
  prePlan: {
    id: string;
    rows: PlanRow[];
    status: PlanStatus;
    note: string | null;
    model: string | null;
    reasoning: ReasoningLevel | null;
    dayStart: string | null;
    night: StoredNight | null;
    nightRuledOut: string[];
    logRev: number;
  };
  preStatusLine: string | null;
  /** Captured BEFORE DECISION_CLEARING_TYPES clears planner_state.decision. */
  preDecision: DecisionRecord | null;
  /** Restored on tip-snap so logging the *correct* event right after Undo replans immediately without 20 s debounce wait. */
  preLastCallAt: string | null;
  /** Plan row id inserted by this turn, or null if the turn kept prePlan unchanged (advancePlanLogRev only). */
  postPlanId: string | null;
  /** Highest chat_message.seq for this baby strictly BEFORE this turn inserted its rows. */
  preChatSeq: number;
  /** Highest chat_message.seq inserted BY this turn (tip check requires current MAX(seq) === postChatSeq). */
  postChatSeq: number;
  /** Highest event.rev of this baby at end of commit tx (after snapshotLinkedSleepRows). */
  postEventRev: number;
  /** event.rev of triggerEventId at end of commit tx (detects intermediate edits before delete). */
  postTriggerEventRev: number;
  committedAt: string;
}
