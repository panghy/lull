/**
 * One turn with the model: the tool loop (spec 5.3, 5.4).
 *
 * The server sends the conversation and the tools the app supports, runs the tools the model
 * calls and sends the results back, for at most eight steps. Every call is checked against
 * its schema, the tool's own rules and the safety filter. An invalid call gets one repair
 * turn; if it is invalid again it is dropped. A plan outside the wide bounds is answered in
 * the tool result of the call that made it, with row ids and local times, and gets one
 * correction round (LUL-68): the model fixes the named rows with edit_plan_rows. A plan still
 * out of bounds is then saved as "flagged" (sleep problems) or without its bad feed rows. If
 * the model cannot be reached, the last plan is shifted.
 *
 * Every model call of a turn is logged with the turn's id, its step and why it was made.
 *
 * Whatever happened is saved in one transaction at the end, so the conversation never holds
 * half a turn.
 */
import { randomUUID } from "node:crypto";

import { and, desc, eq, inArray, isNotNull } from "drizzle-orm";

import { findBabyById } from "../account";
import {
  historyMessagesWithBoundary,
  insertChatRows,
  latestParentMessage,
  rowsAfter,
  storable,
  STORED_RESULT_CHARS,
  WORK_TEXT,
  type ChatRow,
  type NewChatRow,
  type SafetyOrigin,
} from "../chat/store";
import {
  createStreamTextGate,
  hasSecretKeyLeak,
  JsonStringFieldExtractor,
  type ChatStreamEvent,
  type TextGateOutput,
} from "../chat/stream";
import { defaultChatSuggestion, extractChatSuggestion } from "../chat/suggestion";
import type { Db, Tx } from "../db/client";
import {
  baby,
  chatMessage,
  device,
  event,
  family,
  member,
  plannerState,
  type BillingMode,
  type LlmRetryReason,
  type ReasoningLevel,
} from "../db/schema";
import { resolveEntitlement, type ResolvedEntitlement } from "../billing/entitlement";
import { isManagedTier } from "../billing/products";
import {
  enforceLlmCaps,
  resolveExecution,
  subscriptionRequiredError,
  type ManagedSlot,
} from "../billing/routing";
import { getDeps } from "../deps";
import { HttpError } from "../http";
import type { EventWriter } from "../events/store";
import { applyCacheBreakpoints } from "../llm/cache";
import { appendCallValidation, logCall, type CallPurpose } from "../llm/calls";
import { cachedModel, defaultModel } from "../llm/models";
import { scheduleLiveActivitySync } from "../live-activities/sync";
import {
  CHAT_TIMEOUT_MS,
  failureOutcome,
  formatFailureDetail,
  isModelProblem,
  MANAGED_PROVIDER_PREFERENCES,
  OpenRouterError,
  STREAM_IDLE_TIMEOUT_MS,
  transientRetryDelayMs,
  waitFor,
  type ChatMessage,
  type ChatRequest,
  type OpenRouterErrorKind,
  type ToolCall,
} from "../llm/openrouter";
import {
  clampExpiry,
  createQuestionSet,
  ONBOARDING_EXPIRES_MIN,
  type QuestionRow,
} from "../questions";
import type { EventRow } from "../serialize";
import { babyWords } from "../pronoun";
import { openFamilyKey } from "../settings";
import { findUnstorableText, UNSTORABLE_TEXT } from "../text";
import { dayOf, eventsOf, parseArguments, runTool, type TurnDraft } from "../tools/handlers";
import { toolDefinitions, toolsForTurn, type TurnPurpose } from "../tools/registry";
import {
  READ_TOOLS,
  TOOL_NAMES,
  WRITE_TOOLS,
  type ToolArgs,
  type ToolName,
} from "../tools/schemas";

import { contextForModel, loadContext, newbornFeedPlanOf, type PlanningContext } from "./context";
import { RECEIPT_CLOCK, replyInHourCycle, type HourCycle } from "../hour-cycle";
import { logBareTimes } from "./bare-time-metric";
import { refusalLogLine, type Refusal } from "./refusal-log";
import {
  boundsErrorText,
  canonicalizeDecisionActions,
  checkedCallIndex,
  droppedCardNotice,
  dropPostBedtimeFeeds,
  flaggedRowIds,
  doctorAgeDays,
  doctorLine,
  cleanParentMarkup,
  cleanParentMarkupIn,
  findInternalLeak,
  holdsNamePlaceholder,
  inspectBounds,
  internalLeakInTool,
  MISSING_FEEDS_DETAIL,
  newbornFeedGapProblems,
  NAME_PLACEHOLDER,
  needsDoctor,
  needsParentSupport,
  parentSupportLine,
  PLAN_ROW_ID_RE,
  safeReplacement,
  statusLineFromReply,
  statusLineNamesDroppedFeed,
  stripInternalLeaks,
  stripInternalLeaksInTool,
  writeBabyName,
  unsafeAdvice,
  unsafeAdviceIn,
  type BoundsProblem,
  type BoundsReport,
} from "./guards";
import { coalescedBottleRepeats, pendingAfterAbsorb } from "./bottle-follow-up";
import { emitPlanSaved } from "./hooks";
import {
  carryNewbornFeeds,
  fillNewbornFeeds,
  movedFeeds,
  statusLineWithMovedFeeds,
  withHungerCueLine,
  type MovedFeed,
  withoutNewTailFeeds,
} from "./newborn-feeds";
import {
  decideNight,
  nightCloseTime,
  sameNight,
  storedNightState,
  toStoredNight,
  type NightState,
} from "./night";
import { nightPlanProblems, repairNightPlan, type NightPlanInput } from "./night-plan";
import {
  advancePlanLogRev,
  endPutDownOfStarted,
  freeFailedStarts,
  insertPlan,
  isSleepRow,
  lastModelRows,
  latestPlanRow,
  linkOpenSleep,
  planRowsDiffer,
  shiftPlan,
  snapshotLinkedSleepRows,
  syncOverdueFeeds,
  toSavedPlan,
} from "./plans";
import { decisionHolds } from "./decision-card";
import { babyNamingPrompt, SYSTEM_PROMPT, volumeUnitPrompt } from "./prompt";
import { LEASE_MS, saveStatus } from "./state";
import { dayState } from "./summaries";
import "./subscribers";
import type {
  DecisionRecord,
  PlanRow,
  PlanStatus,
  ReplanReason,
  SavedPlan,
  UndoCheckpoint,
} from "./types";

/** The model may take this many steps in one turn (spec 5.3). */
export const MAX_STEPS = 8;
/** Tools whose text goes to the parent, so the safety filter reads their arguments. */
const PARENT_FACING: ToolName[] = [
  "update_plan",
  "edit_plan_rows",
  "set_sleep_gradient",
  "show_decision",
  "ask_question",
  "reply",
];

/**
 * Tools that log an event: its note is shown in the timeline. Markup is taken out of it and a
 * tag or "<name>" left in it is refused (LUL-115). The safety filter and the id check do not
 * read it: a note may hold the parent's own words.
 */
const EVENT_NOTED: ToolName[] = ["log_event", "edit_event"];

export const SHIFTED_STATUS =
  "Couldn't refresh the plan just now. Showing adjusted times from your last plan.";
export const CHAT_FAILED_TEXT =
  "The AI planner is temporarily unavailable. Try again in a moment.";
export const DROPPED_STATUS =
  "Couldn't refresh the plan just now. Showing adjusted times from your last plan.";

/**
 * What went wrong, for the parent, when the cause is theirs to fix: a key without credit, a
 * key OpenRouter no longer accepts, a model OpenRouter refuses. Undefined for an outage or a
 * time-out, which pass on their own.
 *
 * On managed tiers (Standard / Pro), NEVER surface OpenRouter credit, key, or model-refusal copy:
 * emit calm generic transient messages (`CHAT_FAILED_TEXT` / `SHIFTED_STATUS`) and log a
 * high-severity server ops alert instead.
 */
function problemToFix(
  failure: OpenRouterError | undefined,
  model: string,
  billingMode: BillingMode,
  familyId: string,
  optionalByok = false,
): string | undefined {
  if (!failure) return undefined;
  if (billingMode === "managed") {
    if (
      failure.kind === "no_credit" ||
      failure.kind === "invalid_key" ||
      failure.kind === "rejected"
    ) {
      console.error("managed_llm_ops_alert", {
        familyId,
        kind: failure.kind,
        status: failure.status ?? null,
        code: failure.code,
        model,
        reason: failure.reason ?? null,
      });
    }
    return undefined;
  }
  // A BYOK key or credit problem fails closed: never retried on Lull's managed key. On Standard /
  // Pro with optional BYOK the parent can also switch back to Lull's included AI. Neutral copy
  // only (App Store Guideline 3.1.1): no payment links or credit purchase prompts.
  switch (failure.kind) {
    case "no_credit":
      return optionalByok
        ? "Your OpenRouter key has no remaining credit. Check your key in Settings, or switch back to Lull's included AI."
        : "Your OpenRouter key has no remaining credit. Check your key or enter a different one in Settings.";
    case "invalid_key":
      return optionalByok
        ? "OpenRouter no longer accepts your key. Enter a new key in Settings, or switch back to Lull's included AI."
        : "OpenRouter no longer accepts your key. Enter a new key in Settings.";
    case "rejected":
      // Only when the error names the model (LUL-119). A moderation refusal is about this one
      // message: the calm line, not a model to change.
      return isModelProblem(failure)
        ? `OpenRouter refused the request for the model ${model}. Pick another model in Settings.`
        : undefined;
    default:
      return undefined;
  }
}

/** What a turn needs to know before it starts. */
export interface Prepared {
  context: PlanningContext;
  /** Resolved family entitlement (override -> subscription -> transition_grace -> free). */
  entitlement: ResolvedEntitlement;
  /** The family's personal OpenRouter key (BYOK), or undefined when none is stored. */
  key: string | undefined;
  /** Owner opt-in (Standard / Pro) to run AI on the family's own key (`family.prefer_byok`). */
  preferByok: boolean;
  model: string;
  reasoning: ReasoningLevel;
  /** The tool manifest of the device the turn is for. */
  manifest: string[];
}

/**
 * The tool manifest a turn works with. A Watch registers none (its token may only change
 * `appBuild`), so the first non-empty manifest wins, in this order: the requested device, its
 * paired iPhone (`parentDeviceId`), the family's most recently seen device that has one. `[]`
 * only when nobody in the family has listed a tool.
 */
export async function manifestOf(
  db: Db,
  familyId: string,
  deviceId: string | undefined,
): Promise<string[]> {
  const rows = await db
    .select({
      id: device.id,
      parentDeviceId: device.parentDeviceId,
      manifest: device.toolManifest,
    })
    .from(device)
    .innerJoin(member, eq(member.id, device.memberId))
    .where(eq(member.familyId, familyId))
    .orderBy(desc(device.lastSeenAt), desc(device.createdAt));
  const requested = rows.find((row) => row.id === deviceId);
  if (requested && requested.manifest.length > 0) return requested.manifest;
  const parent = requested?.parentDeviceId
    ? rows.find((row) => row.id === requested.parentDeviceId)
    : undefined;
  if (parent && parent.manifest.length > 0) return parent.manifest;
  return rows.find((row) => row.manifest.length > 0)?.manifest ?? [];
}

/** What decides whether the planner can run at all. None of it depends on the log. */
export interface Readiness {
  babyId: string;
  entitlement: ResolvedEntitlement;
  hasKey: boolean;
  /** Owner opt-in (Standard / Pro) to run AI on the family's own key. */
  preferByok: boolean;
  hasBirthDate: boolean;
  manifest: string[];
}

/**
 * A light look at the family before a call is claimed: a request the server must refuse (no
 * subscription, no key, no birth date, no tool) should not use up the debounce window.
 */
export async function readiness(
  familyId: string,
  babyId: string,
  deviceId?: string,
): Promise<Readiness | null> {
  const { db, now } = getDeps();
  const [[familyRow], babyRow, manifest, entitlement] = await Promise.all([
    db.select().from(family).where(eq(family.id, familyId)).limit(1),
    findBabyById(db, familyId, babyId),
    manifestOf(db, familyId, deviceId),
    resolveEntitlement(db, familyId, now()),
  ]);
  if (!familyRow || !babyRow) return null;
  return {
    babyId: babyRow.id,
    entitlement,
    hasKey: openFamilyKey(familyRow) !== undefined,
    preferByok: familyRow.preferByok,
    hasBirthDate: Boolean(babyRow.birthDate),
    manifest,
  };
}

export async function prepare(
  familyId: string,
  babyId: string,
  deviceId?: string,
): Promise<Prepared> {
  const { db, now } = getDeps();
  const at = now();
  const [context, entitlement, manifest] = await Promise.all([
    loadContext(db, familyId, at, babyId),
    resolveEntitlement(db, familyId, at),
    manifestOf(db, familyId, deviceId),
  ]);
  return {
    context,
    entitlement,
    key: openFamilyKey(context.family),
    preferByok: context.family.preferByok,
    model: context.family.model ?? (await defaultModel(db)),
    reasoning: context.family.reasoningLevel,
    manifest,
  };
}

/** Metadata captured before a single-event turn so `save(tx)` can persist `undo_checkpoint`. */
export interface UndoCheckpointCandidate {
  triggerEventId: string;
  triggerMode: "created" | "updated";
  preEventFingerprint?: string;
  /** Pre-turn `event.plannedRow` for an `"updated"` sleep event. */
  prePlannedRow?: PlanRow | null;
  /** Open decision captured BEFORE `DECISION_CLEARING_TYPES` cleared it (undefined if not cleared). */
  preDecisionCleared?: DecisionRecord | null;
  /** `planner_state.lastCallAt` strictly before `claimCall` overwrote it. */
  preLastCallAt: Date | null;
}

export interface TurnInput {
  purpose: TurnPurpose;
  reason: ReplanReason;
  /** What starts the turn. A parent's words are shown in the chat; a trigger is hidden. */
  opening: { from: "parent" | "server"; text: string };
  /** Where the parent's words were given, stored on any doctor line they trigger (LUL-86). */
  safetyOrigin?: SafetyOrigin;
  /** Extra words for the model in this turn only, after the context. */
  instruction?: string;
  memberId: string | null;
  /** The event to shift the plan by when the model cannot be reached. */
  shiftBy?: EventRow | null;
  /** Save a time-shifted plan when the model fails or its plan is dropped. */
  fallback: boolean;
  /** Optional `X-Lull-Device` header (device id or APNs push token) from the request. */
  sourceDevice?: string;
  /** The device whose request started this turn, when known (so sync pushes skip it). */
  sourceDeviceId?: string;
  /** Optional abort signal to cancel an in-flight event turn (for example, parent tapped Undo). */
  signal?: AbortSignal;
  /**
   * Live event ids this event turn is based on. If any is deleted before commit, the turn's
   * result is discarded (no plan, status, decision, question, or chat rows are saved).
   */
  cancelIfDeleted?: string[];
  /** `planner_state.turn_generation` observed at `claimCall`; mismatch at commit rejects as stale. */
  claimedGeneration?: number;
  /** Server timestamp when this turn claimed its lease (`claimCall`), for LUL-101 absorb checks. */
  claimedAt?: Date;
  /** Pre-turn snapshot candidate when this is an eligible single-event turn. */
  undoCandidate?: UndoCheckpointCandidate;
  /** Optional sink for streaming parent-facing chat events (`Accept: text/event-stream`). */
  onStreamEvent?: (event: ChatStreamEvent) => void;
  /** The app's 12/24-hour setting (`X-Lull-Hour-Cycle`): the reply's times are in it (LUL-120). */
  hourCycle?: HourCycle;
  /** Optional wall-clock budget for this turn (defaults to `CHAT_TIMEOUT_MS`, 90 s). */
  budgetMs?: number;
  /** True when this `plan` turn is a morning wake / `day_start` batch (for managed routing). */
  isMorningBatch?: boolean;
  /** The request carried `X-Lull-Caps: open-sleep-ask` (LUL-112): see `TurnDraft.openSleepAsk`. */
  openSleepAsk?: boolean;
}

export interface TurnResult {
  /** The model answered. False: OpenRouter failed or timed out before the turn was done. */
  reached: boolean;
  failure?: OpenRouterErrorKind;
  /** True when the turn was cancelled because a trigger event was deleted before commit. */
  cancelled?: boolean;
  /** Elapsed wall-clock time of this turn in milliseconds. */
  durationMs: number;
  /** The plan saved in this turn, if any. */
  plan: SavedPlan | null;
  planOutcome: PlanStatus | "unchanged";
  /** Another turn saved a plan while this one ran, so this turn's plan was not saved. */
  superseded: boolean;
  /**
   * The model changed something the plan is made from: an event logged, deleted, moved in
   * time or changed in type, or a fact saved. Not: only the details of an event.
   */
  planMayChange: boolean;
  /** The model sent a plan, or changed the plan in force. */
  planAttempted: boolean;
  /** The rows this turn added to the conversation. */
  rows: ChatRow[];
  /** Events the model wrote, in their latest form. */
  events: EventRow[];
  question: QuestionRow | null;
}

const CALL_PURPOSE: Record<TurnPurpose, CallPurpose> = {
  plan: "plan",
  chat: "chat",
  onboarding_questions: "onboarding",
  onboarding_answers: "onboarding",
};

function reasoningSetting(level: ReasoningLevel, mandatory: boolean): ChatRequest["reasoning"] {
  if (level === "off") return mandatory ? undefined : { effort: "none" };
  return { effort: level };
}

function openingMessage(context: PlanningContext, input: TurnInput): string {
  const said = input.opening.from === "parent" ? "Parent says" : "Trigger";
  return [
    `Context (JSON):\n${JSON.stringify(contextForModel(context))}`,
    ...(input.instruction ? [input.instruction] : []),
    `${said}: ${input.opening.text}`,
  ].join("\n\n");
}

const isToolName = (name: string): name is ToolName => (TOOL_NAMES as string[]).includes(name);

/** LUL-121: "bedtime" or "bed time" in the line of a plan made while the night is in progress. */
const NIGHT_LINE_BEDTIME_RE = /\bbed ?time\b/i;

export async function runTurn(prepared: Prepared, input: TurnInput): Promise<TurnResult> {
  const deps = getDeps();
  const { db, openrouter } = deps;
  const { context } = prepared;
  const { now, timeZone } = context;
  const babyId = context.baby.id;
  const familyId = context.family.id;

  const execution = await resolveExecution(db, {
    family: context.family,
    entitlement: prepared.entitlement,
    callType: input.purpose,
    isMorningBatch: input.isMorningBatch === true || input.reason.kind === "morning",
    now,
    byokKey: prepared.key,
  });
  if (!execution.ok) {
    if (execution.reason === "subscription_required") throw subscriptionRequiredError();
    if (execution.reason === "no_key") {
      throw new HttpError(409, "no_key", "Add an OpenRouter key in Settings first.");
    }
    throw new HttpError(
      503,
      "model_unavailable",
      "The AI planner is temporarily unavailable. Try again in a moment.",
    );
  }
  await enforceLlmCaps(db, {
    familyId,
    entitlement: prepared.entitlement,
    billingMode: execution.billingMode,
    purpose: CALL_PURPOSE[input.purpose] === "onboarding" ? "onboarding" : CALL_PURPOSE[input.purpose] === "chat" ? "chat" : "plan",
    steppedDown: execution.steppedDown,
    now,
  });

  const { key, model, reasoning, billingMode } = execution;
  const managedSlot: ManagedSlot | undefined = execution.slot;

  const offered = toolsForTurn(prepared.manifest, input.purpose);
  const tools = toolDefinitions(offered);
  const cached = await cachedModel(db, model);
  const request: Omit<ChatRequest, "messages"> = {
    model,
    ...(tools.length > 0 ? { tools } : {}),
    ...(() => {
      const setting = reasoningSetting(reasoning, cached?.reasoningMandatory === true);
      return setting ? { reasoning: setting } : {};
    })(),
    ...(billingMode === "managed" ? { provider: MANAGED_PROVIDER_PREFERENCES } : {}),
  };

  const stored =
    input.purpose === "onboarding_questions"
      ? []
      : await rowsAfter(db, babyId, context.state?.summaryThroughSeq ?? 0);
  const previousParent =
    input.opening.from === "parent" ? await latestParentMessage(db, babyId) : null;
  const history = historyMessagesWithBoundary(stored, timeZone, tools.length > 0);
  const hasSummary = Boolean(context.state?.summary);
  // messages[0] = invariant SYSTEM_PROMPT (cross-family static prefix, cached with BP0),
  // messages[1] = per-baby babyNamingPrompt + volumeUnitPrompt (system priority, stable per baby,
  // cached with BP1), messages[2]? = rolling summary, then history, then opening.
  const historyStart = hasSummary ? 3 : 2;
  const historyEnd = historyStart + history.messages.length - 1;
  const stableHistoryEnd =
    history.stablePrefixCount > 0
      ? historyStart + history.stablePrefixCount - 1
      : hasSummary
        ? 2
        : -1;
  const breakpointTargets = [0, 1];
  if (stableHistoryEnd > 1) breakpointTargets.push(stableHistoryEnd);
  if (history.messages.length > 0 && historyEnd !== stableHistoryEnd) {
    breakpointTargets.push(historyEnd);
  }
  const messages: ChatMessage[] = applyCacheBreakpoints(
    [
      { role: "system", content: SYSTEM_PROMPT },
      {
        role: "system",
        content: `${babyNamingPrompt(context.baby)}\n${volumeUnitPrompt(context.volumeUnit)}`,
      },
      ...(context.state?.summary
        ? [
            {
              role: "system" as const,
              content: `Summary of the earlier conversation:\n${context.state.summary}`,
            },
          ]
        : []),
      ...history.messages,
      { role: "user", content: openingMessage(context, input) },
    ],
    breakpointTargets,
    { model },
  );

  const writer: EventWriter = { familyId, babyId, memberId: input.memberId };
  const inForce = context.plan ? (context.plan.rows as PlanRow[]) : null;
  const draft: TurnDraft = {
    db,
    context,
    purpose: input.purpose,
    writer,
    ...(input.openSleepAsk ? { openSleepAsk: true } : {}),
    // The row of a false start is free again before the model works on the plan.
    rows: inForce ? await freeFailedStarts(db, babyId, inForce) : null,
    planChanged: false,
    planAttempted: false,
    receipts: [],
    events: new Map(),
    factsSaved: [],
    planMayChange: false,
    modelTies: new Map(),
    modelCanWake: [],
  };

  const hidden: NewChatRow[] = [];
  // Repair and drop are counted per call (spec 5.3). `owed` holds, per tool, how many calls
  // got their repair turn in the step before: a call of that tool that fails now has failed
  // twice and is dropped. Other calls of the same tool are not touched.
  let owed = new Map<ToolName, number>();
  let failure: OpenRouterError | undefined;
  let cancelled = false;
  let finalText: string | undefined;
  let boundsRetried = false;
  let leakRetried = false;
  let lastCallId: string | null = null;
  let boundsReport: BoundsReport = { sleepProblems: [], feedProblems: [], details: [] };
  // LUL-68: every model call of this turn is logged with its id, its step and why it was made.
  const turnId = randomUUID();
  let retryReason: LlmRetryReason | null = null;
  // The reply and status line the model wrote for a plan the bounds check sent back. They are
  // dropped then: a new reply replaces them, or the status line is cleared at the end.
  let staleStatusDropped = false;
  let firstCallStarted: number | undefined;
  let correctionFromFinishedStep = false;
  /** Cumulative non-reply write actions that succeeded in non-correction steps across this turn. */
  let totalActed = 0;
  const startedAt = performance.now();
  const babyAgeDays = context.age?.ageDays ?? null;
  const stream = input.onStreamEvent;
  const gate = stream
    ? createStreamTextGate({
        babyName: context.baby.name,
        ageDays: babyAgeDays,
        secretKey: key,
        hourCycle: input.hourCycle,
      })
    : undefined;
  let emittedWork = false;
  // LUL-119: true once answer text of the model call in flight went to the client. A call that
  // fails after that is never sent again: the parent has read the start of its answer.
  let textSentInCall = false;
  const emitGate = (events: TextGateOutput[]) => {
    if (!stream) return;
    for (const ev of events) {
      if (ev.type === "delta") textSentInCall = true;
      stream(ev);
    }
  };
  // LUL-119: one retry per turn for a failure that passes on its own, so one failure is at
  // most two calls. A plan turn that still fails goes on to the backoff of `afterTurn`.
  let transientRetried = false;

  const cancelledResult = (reached = false): TurnResult => ({
    reached,
    ...(failure ? { failure: failure.kind } : {}),
    cancelled: true,
    durationMs: performance.now() - startedAt,
    plan: null,
    planOutcome: "unchanged",
    superseded: false,
    planMayChange: false,
    planAttempted: false,
    rows: [],
    events: [],
    question: null,
  });

  // The night as the turn has left it, for the rows it would save: the model may have tied a
  // sleep to a row or moved the morning in this turn.
  const nightWith = (rows: PlanRow[] | null): NightState =>
    decideNight({
      before: storedNightState(context.plan?.night, context.plan?.nightRuledOut),
      sleeps: eventsOf(draft).filter((row) => row.type === "sleep"),
      dayStarts: eventsOf(draft).filter((row) => row.type === "day_start"),
      rowsBefore: inForce,
      rows: rows ?? inForce,
      modelTies: draft.modelTies,
      modelCanWake: draft.modelCanWake,
      now,
      timeZone,
    });
  // LUL-121: a plan made in the night with no plan in force (the first plan of an onboarding
  // in the night), or made again for onboarding, is held to the rules of a plan of the night
  // (night-plan.ts). Every other plan of a night is the model's, as it was: a false start in
  // the evening still gets its new bedtime. (A second event push of the onboarding step plans
  // for reason "events" and is not held; the plan request then does not answer with that plan
  // unless it is a plan of the night: index.ts, `replanNow`.)
  const guardsNightPlan = !context.plan || input.reason.kind === "onboarding";
  /**
   * When the night in progress ends, for the bounds of a plan the guard holds: from this time
   * a wake-up is the morning. Null by day, and in a night the guard does not hold.
   */
  const nightMorningWith = (rows: PlanRow[]): Date | null => {
    const { night } = nightWith(rows);
    return night && night.endedAt === undefined && guardsNightPlan
      ? nightCloseTime(night, rows, inForce, timeZone, draft.modelCanWake)
      : null;
  };
  const nightPlanInput = (rows: PlanRow[]): NightPlanInput => ({
    rows,
    night: nightWith(rows).night,
    sleeps: eventsOf(draft).filter((row) => row.type === "sleep"),
    timeZone,
    reference: context.reference?.row ?? null,
  });

  // The day as the turn has left it: the model may have logged or ended a sleep in this turn.
  const outOfBounds = (rows: PlanRow[] | null = draft.rows): BoundsReport => {
    if (!(draft.planChanged && rows && context.age && context.reference)) {
      return { sleepProblems: [], feedProblems: [], details: [] };
    }
    const day = dayOf(draft);
    return inspectBounds({
      rows,
      now,
      ageDays: context.age.referenceAgeDays,
      reference: context.reference.row,
      lastWakeAt: day.lastWakeAt,
      openSleepId: day.openSleep?.id ?? null,
      openSleepStartAt: day.openSleep?.startAt ?? null,
      napsLoggedToday: day.napsToday.length,
      dreamFeed: context.baby.dreamFeed,
      timeZone,
      nightMorningAt: nightMorningWith(rows),
    });
  };

  /** True when the last 24 h of live events include at least one milk feed (bottle or breast). */
  const hasRecentMilkFeed = (): boolean => {
    const dayAgo = now.getTime() - 24 * 3_600_000;
    return eventsOf(draft).some(
      (ev) =>
        ev.deletedAt === null &&
        (ev.type === "feed_bottle" || ev.type === "feed_breast") &&
        (ev.startAt.getTime() >= dayAgo || ev.endAt === null || ev.endAt.getTime() >= dayAgo),
    );
  };

  /**
   * What the bounds check finds in the plan as this step has left it, for the model: the wide
   * bounds (with row ids and local times) and missing predicted feeds.
   */
  const stepProblems = (): BoundsProblem[] => {
    const problems = [...outOfBounds().details];
    if (
      draft.planChanged &&
      draft.rows !== null &&
      hasRecentMilkFeed() &&
      !draft.rows.some((row) => row.kind === "feed" || row.kind === "dream_feed")
    ) {
      problems.push({ kind: "missing_feeds", detail: MISSING_FEEDS_DETAIL });
    }
    if (guardsNightPlan && draft.planChanged && draft.rows !== null) {
      problems.push(...nightPlanProblems(nightPlanInput(draft.rows)));
    }
    return problems;
  };

  /** At the end of a plain-text reply: true when it holds an internal id and needs one rewrite. */
  const retryForLeak = (step: number): boolean => {
    if (!finalText || leakRetried || step + 1 >= MAX_STEPS) return false;
    // LUL-115: markup the server takes out itself (below, in `said`) is no reason to ask again.
    const leak = findInternalLeak(cleanParentMarkup(extractChatSuggestion(finalText).text));
    if (!leak) return false;
    leakRetried = true;
    retryReason = "leak";
    const text =
      `Server check: your reply holds an internal identifier ("${leak}"). ` +
      "Rewrite it for the parent in plain everyday words with no ids, UUIDs, field names, or snake_case keys.";
    messages.push({ role: "user", content: text });
    hidden.push({ kind: "trigger", visible: false, content: { text, check: true } });
    return true;
  };

  const turnBudgetMs = input.budgetMs ?? CHAT_TIMEOUT_MS;
  for (let step = 0; step < MAX_STEPS; step += 1) {
    if (input.signal?.aborted) {
      cancelled = true;
      break;
    }
    const remaining = turnBudgetMs - (performance.now() - startedAt);
    if (remaining < 500) {
      failure = new OpenRouterError("timeout", "the turn ran out of time", undefined, "total_timeout");
      console.warn("openrouter turn budget exhausted before next step", {
        purpose: CALL_PURPOSE[input.purpose],
        model,
        reason: "total_timeout",
        elapsedMs: Math.round(performance.now() - startedAt),
      });
      break;
    }
    const stepRetryReason = retryReason;
    retryReason = null;
    let callStarted = performance.now();
    let callBudgetMs = remaining;
    const recordOf = () => ({
      familyId,
      memberId: input.memberId,
      purpose: CALL_PURPOSE[input.purpose],
      model,
      reasoning,
      billingMode,
      managedSlot,
      // The call's own start: the turn's clock for the first call, and as much later as the
      // calls before it took for the next ones, so a turn's calls are never stamped alike.
      at: new Date(now.getTime() + Math.round(callStarted - (firstCallStarted ??= callStarted))),
      turnId,
      step: step + 1,
      retryReason: stepRetryReason,
    });
    let record = recordOf();
    let result;
    // The call, and at most once per turn the same call again after a passing failure.
    for (;;) {
      textSentInCall = false;
      try {
        let activeReplyIndex: number | null = null;
        let replyExtractor: JsonStringFieldExtractor | undefined;
        result = await openrouter.chat(
          key,
          { ...request, messages },
          {
            timeoutMs: callBudgetMs,
            idleTimeoutMs: STREAM_IDLE_TIMEOUT_MS,
            signal: input.signal,
            ...(gate
              ? {
                  stream: {
                    onTextDelta(deltaText) {
                      emitGate(gate.push(deltaText));
                    },
                    onToolCallStart() {
                      // Always clear any buffered/streamed plain-text preamble when tool calls begin.
                      emitGate(gate.reset());
                    },
                    onToolCallDelta({ index, name, argumentsDelta }) {
                      if (name !== "reply" || !argumentsDelta) return;
                      if (activeReplyIndex === null) {
                        activeReplyIndex = index;
                        replyExtractor = new JsonStringFieldExtractor("text");
                      }
                      if (activeReplyIndex !== index || !replyExtractor) return;
                      const textDelta = replyExtractor.push(argumentsDelta);
                      if (textDelta) emitGate(gate.push(textDelta));
                    },
                  },
                }
              : {}),
          },
        );
        break;
      } catch (error) {
        if (!(error instanceof OpenRouterError)) throw error;
        const textWasSent = textSentInCall;
        if (gate) emitGate(gate.reset());
        const failedLatencyMs = performance.now() - callStarted;
        const detail = formatFailureDetail(error);
        const leftMs = turnBudgetMs - (performance.now() - startedAt);
        const retryInMs =
          transientRetried || textWasSent || input.signal?.aborted
            ? null
            : transientRetryDelayMs(error, leftMs);
        if (error.kind !== "cancelled") {
          console.warn("openrouter call failed", {
            purpose: record.purpose,
            model: record.model,
            turnId,
            step: record.step,
            retryReason: record.retryReason,
            kind: error.kind,
            status: error.status ?? null,
            code: error.code,
            reason: error.reason ?? null,
            detail,
            latencyMs: Math.round(failedLatencyMs),
            retryInMs,
          });
        }
        await logCall(db, {
          ...record,
          usage: null,
          latencyMs: failedLatencyMs,
          // The kind, with the HTTP status and code when there are any (LUL-119). No text.
          outcome: failureOutcome(error),
          generationId: null,
          toolCalls: [],
          validation: detail,
        });
        if (error.kind === "cancelled") {
          cancelled = true;
          break;
        }
        if (retryInMs === null) {
          failure = error;
          break;
        }
        transientRetried = true;
        await (deps.retryWait ?? waitFor)(retryInMs, input.signal);
        if (input.signal?.aborted) {
          // The caller cancelled while the retry was waiting: nothing more is asked.
          cancelled = true;
          break;
        }
        callBudgetMs = turnBudgetMs - (performance.now() - startedAt);
        callStarted = performance.now();
        record = recordOf();
      }
    }
    if (cancelled || failure || !result) break;
    const latencyMs = performance.now() - callStarted;
    const calls = result.message.tool_calls ?? [];
    if (input.signal?.aborted) {
      await logCall(db, {
        ...record,
        provider: result.provider ?? null,
        usage: result.usage,
        latencyMs,
        outcome: "ok",
        generationId: result.id,
        toolCalls: calls.map((call) => call.function.name.slice(0, 40)),
        validation: "cancelled",
      });
      cancelled = true;
      break;
    }
    const validation: string[] = [];
    const repaired = new Map<ToolName, number>();
    let wantsRepair = false;
    let mustContinue = false;
    /** How many calls that changed something went through in this step (not counting reply). */
    let acted = 0;
    /** Why the next call is made, when this step needs one (LUL-68). */
    let sawUnknown = false;
    let sawRead = false;
    let sawDropped = false;
    let askedCorrection = false;
    const rowsAtStart = draft.rows;
    const decisionAtStart = draft.decision;

    /** Runs one call. A refusal is not answered yet: repair or drop is decided for the step. */
    type Attempt = { done: string } | { refused: Refusal; name: ToolName };
    const attempt = async (call: ToolCall): Promise<Attempt> => {
      const name = call.function.name;
      if (!isToolName(name) || !offered.includes(name)) {
        // Not offered in this turn: either unknown, or not in the app's manifest.
        // The model made the name up: in the validation it may never split an entry ("; ")
        // or pose as another one (": "). The model's own answer below keeps it as sent.
        validation.push(`${name.slice(0, 40).replace(/[^A-Za-z0-9_-]/g, "_")}: unknown`);
        mustContinue = true;
        sawUnknown = true;
        return {
          done: JSON.stringify({ error: `There is no tool "${name.slice(0, 40)}" in this turn.` }),
        };
      }
      // Also when the call never reaches the tool: a plan the model tried to send and could
      // not get through must not leave the old plan looking fresh.
      if (name === "update_plan") draft.planAttempted = true;
      const parsed = parseArguments(name, call.function.arguments);
      if (!parsed.ok) {
        const kind = parsed.issues.length > 0 ? "schema" : "json";
        return { refused: { kind, error: parsed.error, issues: parsed.issues }, name };
      }
      if (parsed.unquoted) validation.push(`${name}: unquoted`);
      if (findUnstorableText(parsed.args) !== undefined) {
        return {
          refused: {
            kind: "unstorable",
            error: `The arguments hold a character that cannot be stored: ${UNSTORABLE_TEXT}.`,
          },
          name,
        };
      }
      if (name === "show_decision") {
        const decisionArgs = parsed.args as ToolArgs<"show_decision">;
        parsed.args = {
          ...decisionArgs,
          actions: canonicalizeDecisionActions(decisionArgs.actions, context.baby.pronoun),
        };
      }
      if (PARENT_FACING.includes(name) || EVENT_NOTED.includes(name)) {
        // LUL-115: markup the server can take out itself costs no repair turn:
        // "<name>Milo</name>" reads "Milo", and a tag with no attributes goes.
        const unmarked = cleanParentMarkupIn(parsed.args);
        if (unmarked !== parsed.args) {
          parsed.args = unmarked;
          validation.push(`${name}: stripped_markup`);
        }
        // The prompt writes its examples with <name>. A text for the parent must not.
        if (holdsNamePlaceholder(parsed.args)) {
          return {
            refused: {
              kind: "placeholder",
              error:
                `The text holds "${NAME_PLACEHOLDER}". Write the baby's name itself (it is in ` +
                "the Baby field), or the pronoun.",
            },
            name,
          };
        }
        const unsafe = EVENT_NOTED.includes(name)
          ? undefined
          : unsafeAdviceIn(parsed.args, context.baby.name, babyAgeDays);
        if (unsafe) {
          return {
            refused: {
              kind: "unsafe",
              error:
                `The text gives advice Lull never gives (${unsafe}). Remove it. No dosing, no ` +
                "medicines, no unsafe feeding, no sleep positions, props or loose bedding.",
            },
            name,
          };
        }
        const leak = internalLeakInTool(name, parsed.args);
        if (leak) {
          if ((owed.get(name) ?? 0) === 0) {
            return {
              refused: {
                kind: "leak",
                error:
                  `The parent-facing text holds an internal identifier ("${leak}"). Rewrite it ` +
                  "in plain everyday words with no ids, UUIDs, field names, or snake_case keys.",
              },
              name,
            };
          }
          const cleaned = stripInternalLeaksInTool(name, parsed.args);
          if (!cleaned.ok) {
            return {
              refused: {
                kind: "leak",
                error:
                  `The parent-facing text holds an internal identifier ("${leak}") and nothing ` +
                  "is left once it is removed. Rewrite it in plain everyday words.",
              },
              name,
            };
          }
          parsed.args = cleaned.args;
          validation.push(`${name}: stripped_id`);
        }
      }
      const outcome = await runTool(draft, name, parsed.args);
      if (!outcome.ok) return { refused: { kind: "tool", error: outcome.error }, name };
      if (READ_TOOLS.includes(name)) {
        mustContinue = true;
        sawRead = true;
      } else if (name !== "reply") acted += 1;
      // A call of this tool that went through is taken to be the repaired one.
      const stillOwed = owed.get(name) ?? 0;
      if (stillOwed > 0) owed.set(name, stillOwed - 1);
      return { done: JSON.stringify(outcome.result) };
    };

    if (calls.length > 0) {
      messages.push(result.message);
      hidden.push({ kind: "tool_call", visible: false, content: { message: result.message } });
      const attempts: Attempt[] = [];
      for (const call of calls) attempts.push(await attempt(call));

      // Repair or drop, per call. Of the calls of one tool that failed in this step, as many
      // are second failures as repair turns of that tool are still owed after its successes;
      // those are dropped. Every other failed call fails for the first time and gets its
      // repair turn. Which is which cannot be known, so the earlier ones count as the second.
      const answers = attempts.map((tried) => {
        if ("done" in tried) return tried.done;
        const { name, refused } = tried;
        const { error } = refused;
        const secondFailures = owed.get(name) ?? 0;
        // Which tool, field and value shape was refused, never the value or the message.
        const logRefusal = (outcome: "repair" | "dropped") =>
          console.warn(
            "planner tool refused",
            refusalLogLine({ turnId, step: step + 1, tool: name, outcome, refusal: refused }),
          );
        if (secondFailures > 0) {
          logRefusal("dropped");
          owed.set(name, secondFailures - 1);
          validation.push(`${name}: dropped`);
          mustContinue = true;
          sawDropped = true;
          return JSON.stringify({
            error,
            dropped: true,
            note: "This call was dropped. Do not send it again in this turn; go on without it.",
          });
        }
        logRefusal("repair");
        repaired.set(name, (repaired.get(name) ?? 0) + 1);
        validation.push(`${name}: repair`);
        wantsRepair = true;
        return JSON.stringify({ error, repair: "Fix exactly this and send the call once more." });
      });

      // LUL-68: the bounds check runs on the plan as this step has left it (a set_sleep_gradient
      // after update_plan in the same step counts), and answers in the tool result of the call
      // that made the plan. The draft keeps the rows; the model fixes only the named ones.
      let checkedIndex = -1;
      const wroteEvents = calls.some(
        (call, index) =>
          WRITE_TOOLS.includes(call.function.name as ToolName) && "done" in attempts[index]!,
      );
      if (
        !boundsRetried &&
        step + 1 < MAX_STEPS &&
        draft.planChanged &&
        (draft.rows !== rowsAtStart || wroteEvents)
      ) {
        const problems = stepProblems();
        // The check goes only into the answer of a call that went through: a refused call's
        // answer is a repair or a drop, and the check would be lost in it.
        const target =
          problems.length > 0
            ? checkedCallIndex(
                calls.map((call, index) => ({
                  name: call.function.name,
                  done: "done" in attempts[index]!,
                  offered: offered.includes(call.function.name as ToolName),
                })),
                WRITE_TOOLS,
              )
            : -1;
        if (target !== -1) {
          checkedIndex = target;
          boundsRetried = true;
          askedCorrection = true;
          mustContinue = true;
          // Whether this step had already finished the turn decides whether the step that
          // answers the correction may end it.
          correctionFromFinishedStep =
            draft.reply !== undefined ||
            (input.purpose === "onboarding_questions" && draft.question !== undefined) ||
            (input.purpose === "plan" &&
              (acted > 1 || (totalActed + acted > 1 && draft.statusLine !== undefined)));
          draft.correctionPending = true;
          // A note is added to what a call returned (totals, notes, an event id), never put
          // in its place.
          const addTo = (index: number, extra: Record<string, unknown>) => {
            let original: Record<string, unknown> = {};
            try {
              const parsed: unknown = JSON.parse(answers[index]!);
              if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
                original = parsed as Record<string, unknown>;
              }
            } catch {
              // Every answer is JSON; keep the note alone if one is not.
            }
            answers[index] = JSON.stringify({ ...original, ...extra });
          };
          // A decision card sent in this step stands unless it is about a row the check
          // flagged: that row is about to change, so the card may no longer hold. The model is
          // told, in the check and in the card's own result, and may send it again. A question
          // names no row (ids never reach the parent), so it always stands.
          const flagged = flaggedRowIds(problems);
          const cardRowId =
            draft.decision !== decisionAtStart ? draft.decision?.rowId : undefined;
          const droppedCardRowId =
            cardRowId !== undefined && flagged.has(cardRowId) ? cardRowId : undefined;
          addTo(checkedIndex, {
            check: "failed",
            error: boundsErrorText(problems, {
              editTool: offered.includes("edit_plan_rows"),
              replyTool: offered.includes("reply"),
              ...(droppedCardRowId !== undefined ? { droppedCardRowId } : {}),
            }),
            rows: (draft.rows ?? []).map((row) => row.id),
          });
          if (droppedCardRowId !== undefined) {
            draft.decision = decisionAtStart;
            const cardIndex = calls.findLastIndex(
              (call, index) => call.function.name === "show_decision" && "done" in attempts[index]!,
            );
            if (cardIndex !== -1) {
              addTo(cardIndex, { kept: false, note: droppedCardNotice(droppedCardRowId) });
            }
            validation.push("show_decision: dropped_by_check");
          }
          validation.push(`bounds: ${[...new Set(problems.map((p) => p.kind))].join(", ")}`);
          // What the model said about the plan it now has to fix is stale: the reply and the
          // status line. They stand only if the model sends them again.
          draft.reply = undefined;
          draft.statusLine = undefined;
          staleStatusDropped = true;
        }
      }

      if (!askedCorrection) totalActed += acted;

      for (const [index, call] of calls.entries()) {
        const content = answers[index]!;
        messages.push({ role: "tool", tool_call_id: call.id, content });
        const read = READ_TOOLS.includes(call.function.name as ToolName);
        hidden.push({
          kind: "tool_result",
          visible: false,
          content: {
            toolCallId: call.id,
            name: call.function.name.slice(0, 40),
            ...(index === checkedIndex ? { check: true } : {}),
            // What a read tool returned is data the model can read again; keep the thread small.
            content:
              read && content.length > STORED_RESULT_CHARS
                ? `${content.slice(0, STORED_RESULT_CHARS)}… (cut; read again if needed)`
                : content,
          },
        });
      }
    }

    lastCallId = await logCall(db, {
      ...record,
      provider: result.provider ?? null,
      usage: result.usage,
      latencyMs,
      outcome: "ok",
      generationId: result.id,
      toolCalls: calls.map((call) => call.function.name.slice(0, 40)),
      validation: validation.length > 0 ? validation.join("; ") : "ok",
    });

    if (stream && draft.planChanged && !emittedWork) {
      emittedWork = true;
      stream({ type: "work", text: WORK_TEXT });
    }

    if (calls.length === 0) {
      finalText = result.message.content?.trim() || undefined;
      if (finalText) messages.push({ role: "assistant", content: finalText });
      if (retryForLeak(step)) {
        if (gate) emitGate(gate.reset());
        continue;
      }
      break;
    }
    owed = repaired;
    retryReason = askedCorrection
      ? "bounds"
      : wantsRepair || sawDropped
        ? "repair"
        : sawUnknown
          ? "unknown_tool"
          : sawRead
            ? "read"
            : null;
    if (wantsRepair) {
      if (gate) emitGate(gate.reset());
      continue;
    }
    // A chat turn ends with the model's words for the parent. A re-plan also ends without
    // them when one step held several changes (a plan with its zones, say), or once more than
    // one non-reply write action has succeeded across steps AND a statusLine is already set
    // (e.g. Step 1 update_plan with statusLine -> Step 2 set_sleep_gradient): a closing reply
    // would be ignored and only cost time. When no statusLine has been sent yet, a single-call
    // step still gets another step so the model can send its zones and reply.
    // The step that answers a correction ends the turn once it has fixed something on that
    // step, when the step that got the check had already finished it: the edits are the whole
    // answer, and a reply comes only when the times it named changed. Otherwise the usual rule
    // applies (the zones and the reply may still be to come). A chat turn ends with its words,
    // next step.
    const answeredCorrection =
      stepRetryReason === "bounds" &&
      correctionFromFinishedStep &&
      input.purpose !== "chat" &&
      (acted > 0 || draft.reply !== undefined);
    const finished =
      draft.reply !== undefined ||
      (input.purpose === "onboarding_questions" && draft.question !== undefined) ||
      (input.purpose === "plan" &&
        (acted > 1 || (totalActed > 1 && draft.statusLine !== undefined))) ||
      answeredCorrection;
    if (finished && !mustContinue) {
      if (gate && draft.reply === undefined) emitGate(gate.reset());
      break;
    }
    if (gate) emitGate(gate.reset());
  }
  if (cancelled) return cancelledResult();
  // Whatever ended the loop (the step limit, a time-out after a corrected plan), the plan
  // that is saved is judged as it is now.
  boundsReport = outOfBounds();

  /* ---- What the turn amounts to ---------------------------------------------------------- */

  const isParentTurn = input.opening.from === "parent";
  const parentSupport = isParentTurn && needsParentSupport(input.opening.text);
  const rawSaid = draft.reply ?? finalText;
  const extracted = rawSaid
    ? extractChatSuggestion(rawSaid, {
        babyName: babyWords(context.baby).name,
        ageDays: babyAgeDays,
        secretKey: key,
      })
    : { text: "", suggestion: null };
  let said: string | undefined = extracted.text || undefined;
  let chatSuggestion: string | null = isParentTurn && !parentSupport ? extracted.suggestion : null;
  // Plain text ends the turn, so there is no repair turn for a <name> in it: the server
  // writes the name in. LUL-115: "<name>Milo</name>" reads "Milo" first, and simple tags go.
  if (said?.includes("<")) {
    said = writeBabyName(said, babyWords(context.baby).name ?? "your baby") || undefined;
  }
  // Whether `said` is still the model's own words (not a line the server put in its place).
  let saidIsModel = true;
  if (said && hasSecretKeyLeak(said, key)) {
    saidIsModel = false;
    said = "I can only help with your baby and Lull.";
    chatSuggestion = null;
  }
  if (said && findInternalLeak(said)) {
    said = stripInternalLeaks(said) || undefined;
  }
  // LUL-120: the reply is saved as the model wrote it, cut to its 4,000 characters, whatever
  // the setting of the app that asked. Each reader gets their own cycle from it (`rowJson`).
  // Neither rewritten form is one to save: 24-hour, "11:00 AM" is "11:00", which reads back as
  // a bare time; 12-hour, "7:00 to 19:30" was "7:00 to 7:30 PM", an evening range when read
  // back. No space is left at the end by the cut: the stream reads its end the same way.
  if (said) said = storable(said).slice(0, 4_000).trimEnd();
  if (said && unsafeAdvice(said, context.baby.name, babyAgeDays)) {
    saidIsModel = false;
    said = safeReplacement(context.baby);
    chatSuggestion = null;
  }
  if (isParentTurn && !parentSupport && chatSuggestion === null) {
    const parentTurnIndex = stored.filter((row) => row.kind === "parent").length;
    chatSuggestion = defaultChatSuggestion(parentTurnIndex);
  }
  if (gate) {
    if (failure === undefined && !gate.isBlocked && said !== undefined) {
      emitGate(gate.flush());
    }
    // The stream is in the asking app's cycle and the saved text is as the model wrote it
    // (LUL-120): they are compared in the app's cycle, in which the app is sent the saved text
    // (`rowJson`).
    const shown = said === undefined ? "" : replyInHourCycle(said, input.hourCycle);
    if (gate.hasEmitted && gate.emittedText.trim() !== shown.trim()) {
      emitGate(gate.reset());
    }
  }

  let planRows: PlanRow[] | null = null;
  // LUL-114: the plan the model made in this turn is a newborn's, with the server's feeds.
  let newbornPlan = false;
  /** The model's feeds the server brought earlier, for the times in the status line. */
  let movedFeedTimes: MovedFeed[] = [];
  let planStatus: PlanStatus | "unchanged" = "unchanged";
  let note: string | null = null;
  /** LUL-121: the server took out or re-tied a row the model's line may name. */
  let nightLineStale = false;
  /** LUL-130: feed rows dropped by `feed_dropped` or `post_bedtime_feed_dropped`. */
  const droppedFeedRows: PlanRow[] = [];
  const { openSleep } = dayOf(draft);
  const liveEvents = eventsOf(draft);
  if (draft.planChanged && draft.rows) {
    // Surviving feed-only problems drop the offending feed rows instead of flagging the whole
    // plan or exposing internal row ids (such as "feed-1", "nap-2") in plan.note. If dropping
    // bad/satisfied feeds leaves no rows at all, keep the previous plan instead of saving them.
    let keptRows = draft.rows;
    let allDropped = false;
    if (boundsReport.feedProblems.length > 0) {
      const dropped = boundsReport.feedProblems.map((entry) => ({
        rowId: entry.rowId,
        reason: entry.problem,
      }));
      // The safety net after the one correction round (LUL-68): logged as feed_dropped.
      console.warn("planner dropped invalid feed rows", { event: "feed_dropped", turnId, dropped });
      await appendCallValidation(
        db,
        lastCallId,
        `feed_dropped: ${dropped.map((entry) => `${entry.rowId} (${entry.reason})`).join("; ")}`,
      );
      const badFeedIds = new Set(boundsReport.feedProblems.map((entry) => entry.rowId));
      const filtered = draft.rows.filter((row) => !badFeedIds.has(row.id));
      if (filtered.length > 0) {
        droppedFeedRows.push(...draft.rows.filter((row) => badFeedIds.has(row.id)));
        keptRows = filtered;
      } else allDropped = true;
    }
    if (!allDropped && guardsNightPlan) {
      // LUL-121: what a plan of the night still gets wrong after its one correction round is
      // put right here: the night has its row with a morning wake, and no bedtime or nap is
      // planned before that morning. Logged, never flagged: the parent reads no warning.
      const repaired = repairNightPlan(nightPlanInput(keptRows));
      if (repaired.repairs.length > 0) {
        console.warn("planner repaired a plan made in the night", {
          event: "night_rows_fixed",
          turnId,
          repairs: repaired.repairs,
        });
        await appendCallValidation(db, lastCallId, `night_rows_fixed: ${repaired.repairs.join("; ")}`);
        keptRows = repaired.rows;
        nightLineStale = repaired.lineStale;
        // The plan that is saved is judged as it is now: a wake window measured from a row
        // that is gone, or to it, is no longer a problem of this plan.
        boundsReport = { ...boundsReport, sleepProblems: outOfBounds(keptRows).sleepProblems };
      }
    }
    if (!allDropped) {
      // LUL-117: past the newborn feeds, a regular feed the model planned shortly after bedtime
      // is taken out here, whatever the model: it is not asked again and the plan is not
      // flagged. A newborn's plan is left as it is (the fill below governs its feeds).
      // A bedtime that has not started is not held against the feed he is awake for, and one
      // that has is measured from when he fell asleep. The guard reads the starts and the ends:
      // a short sleep that has ended is a failed attempt, not the bedtime having started.
      const loggedSleeps = liveEvents.filter((row) => row.type === "sleep" && !row.deletedAt);
      const afterBedtime = dropPostBedtimeFeeds(keptRows, context.age?.referenceAgeDays ?? null, {
        now,
        timeZone,
        sleepStarts: new Map(loggedSleeps.map((row) => [row.id, row.startAt])),
        sleepEnds: new Map(
          loggedSleeps.flatMap((row) => (row.endAt ? [[row.id, row.endAt] as const] : [])),
        ),
        events: liveEvents,
      });
      if (afterBedtime.keptByHistory.length > 0) {
        console.info("planner kept regular feeds planned shortly after bedtime by recent night history", {
          event: "kept_by_history",
          turnId,
          kept: afterBedtime.keptByHistory,
        });
        await appendCallValidation(
          db,
          lastCallId,
          `kept_by_history: ${afterBedtime.keptByHistory.map((entry) => entry.detail).join("; ")}`,
        );
      }
      if (afterBedtime.dropped.length > 0) {
        console.warn("planner dropped regular feeds planned shortly after bedtime", {
          event: "post_bedtime_feed_dropped",
          turnId,
          dropped: afterBedtime.dropped,
        });
        await appendCallValidation(
          db,
          lastCallId,
          `post_bedtime_feed_dropped: ${afterBedtime.dropped.map((entry) => entry.detail).join("; ")}`,
        );
        const droppedIds = new Set(afterBedtime.dropped.map((entry) => entry.rowId));
        droppedFeedRows.push(...keptRows.filter((row) => droppedIds.has(row.id)));
        keptRows = afterBedtime.rows;
      }
    }
    if (!allDropped) {
      // LUL-114: up to 8 weeks the server plans the feeds the plan is still missing, day and
      // night, whether or not the model planned any and whether or not a feed is logged yet.
      const newborn = newbornFeedPlanOf(context, liveEvents, now);
      // A gap of the model's plan that is longer than the age band allows is not sent back to
      // the model and does not flag the plan: the fill below is the guarantee. It is logged.
      const gaps = newborn ? newbornFeedGapProblems(keptRows, newborn, timeZone) : [];
      if (gaps.length > 0) {
        console.warn("planner filled newborn feed gaps", {
          event: "feed_gap",
          turnId,
          gaps: gaps.map((gap) => gap.detail),
        });
        await appendCallValidation(db, lastCallId, `feed_gap: ${gaps.length} filled`);
      }
      const withFeeds = newborn
        ? fillNewbornFeeds(carryNewbornFeeds(keptRows, inForce, newborn), newborn, inForce)
        : keptRows;
      const synced = syncOverdueFeeds(withFeeds, liveEvents, openSleep, now);
      if (synced.length > 0) {
        newbornPlan = newborn !== null;
        movedFeedTimes = newborn ? movedFeeds(keptRows, withFeeds) : [];
        planRows = synced;
        planStatus = boundsReport.sleepProblems.length > 0 ? "flagged" : "fresh";
        // LUL-110: the parent reads a plain line, so the reasons are kept here and in the
        // stored note.
        if (planStatus === "flagged") {
          console.warn("planner saved a flagged plan", {
            event: "plan_flagged",
            turnId,
            problems: boundsReport.sleepProblems,
          });
        }
        note =
          boundsReport.sleepProblems.length > 0
            ? stripInternalLeaks(boundsReport.sleepProblems.join(" ")) || null
            : null;
      }
    }
  } else if (inForce && context.plan) {
    // The model left the plan as it is, or could not be reached. Read again: this turn may
    // itself have ended or deleted the sleep a row was tied to.
    const current = await freeFailedStarts(db, babyId, inForce);
    if (input.fallback && (failure || draft.planAttempted)) {
      // Spec 5.4: shift the last plan by the difference the new event made. The shift is
      // measured from the last plan the model made, not from an earlier shift, so editing
      // the same sleep again moves nothing more.
      const base = input.shiftBy
        ? await freeFailedStarts(db, babyId, await lastModelRows(db, babyId, current))
        : current;
      const shifted = shiftPlan(base, input.shiftBy ?? null);
      // An event that moves nothing keeps the plan in force. A false start that is over is
      // undone: the plan is the model's again, without the shift the attempt made.
      const kept = current === inForce ? current : base;
      planRows = syncOverdueFeeds(
        linkOpenSleep(shifted === base ? kept : shifted, openSleep),
        liveEvents,
        openSleep,
        now,
      );
      planStatus = "shifted";
    } else {
      // A sleep that just started still gets linked to its row, so the stir ladder and the
      // wake prompts of that row apply to it; overdue feeds stay pinned at now until a feed
      // is logged.
      const reconciled = syncOverdueFeeds(
        linkOpenSleep(current, openSleep),
        liveEvents,
        openSleep,
        now,
      );
      if (reconciled !== inForce) {
        planRows = reconciled;
        planStatus = context.plan.status;
        note = context.plan.note;
      }
    }
  }

  // Whichever way the rows were made: a sleep that has started has no put-down zone.
  if (planRows) planRows = endPutDownOfStarted(planRows);

  // The night: the model's word (a sleep it tied to the bedtime row, or to a nap row), or
  // else the clock rule. It is part of the plan, so a change of the night alone saves a plan.
  const nightBefore: NightState = storedNightState(
    context.plan?.night,
    context.plan?.nightRuledOut,
  );
  const night =
    planRows || inForce
      ? decideNight({
          before: nightBefore,
          sleeps: eventsOf(draft).filter((row) => row.type === "sleep"),
          dayStarts: eventsOf(draft).filter((row) => row.type === "day_start"),
          rowsBefore: inForce,
          rows: planRows ?? inForce,
          modelTies: draft.modelTies,
          modelCanWake: draft.modelCanWake,
          now,
          timeZone: context.timeZone,
        })
      : nightBefore;
  const resolvedDayStart = dayState(eventsOf(draft), now, context.timeZone, night.night).dayStart;
  // What is remembered about sleeps that are not the night goes along with the next plan.
  if (
    (!sameNight(night.night, nightBefore.night) || night.closedBy !== nightBefore.closedBy) &&
    !planRows &&
    inForce &&
    context.plan
  ) {
    planRows = inForce;
    planStatus = context.plan.status;
    note = context.plan.note;
  }

  const isPlanTurn = input.purpose === "plan";
  const toFix = problemToFix(
    failure,
    model,
    billingMode,
    familyId,
    isManagedTier(prepared.entitlement.tier) && prepared.preferByok,
  );
  let statusLine: string | undefined = draft.statusLine;
  if (isPlanTurn && !statusLine && said && !PLAN_ROW_ID_RE.test(said)) statusLine = said;
  // LUL-121: the line of a plan of the night never names a bedtime: the night has begun. A line
  // written for rows the server took out or re-tied is not shown either. Home says "Asleep
  // since ..." from the night itself.
  const withoutNightBedtime = (line: string | undefined): string | undefined =>
    line &&
    planRows !== null &&
    night.night !== null &&
    night.night.endedAt === undefined &&
    guardsNightPlan &&
    (nightLineStale || NIGHT_LINE_BEDTIME_RE.test(line))
      ? undefined
      : line;
  // LUL-130: clear statusLine when it names a feed dropped by `feed_dropped` or
  // `post_bedtime_feed_dropped`, so Home falls back cleanly to its own line from the plan.
  let droppedFeedStatusCleared = false;
  const withoutDroppedFeed = (line: string | undefined): string | undefined => {
    if (
      line &&
      planRows !== null &&
      droppedFeedRows.length > 0 &&
      statusLineNamesDroppedFeed(line, droppedFeedRows, planRows, timeZone)
    ) {
      droppedFeedStatusCleared = true;
      return undefined;
    }
    return line;
  };
  statusLine = withoutDroppedFeed(withoutNightBedtime(statusLine));
  if (planStatus === "shifted") {
    // A key or model problem does not pass on its own: say what to do, not "try again".
    statusLine = toFix
      ? `${toFix} Until then the plan is not refreshed.`
      : failure
        ? SHIFTED_STATUS
        : DROPPED_STATUS;
  } else if (isPlanTurn && failure && !context.plan && input.fallback) {
    statusLine = toFix
      ? `${toFix} Until then there is no plan.`
      : "Couldn't build the plan just now. Try again in a moment.";
  }
  // LUL-82: the rows changed in this turn (a chat edit too) and the model sent no line: the
  // line comes from the reply, or the old one is cleared below. It never describes a plan
  // that is gone. A reply the server wrote in place of the model's is not a status line.
  // "Changed" is what the parent would see: a row added or removed, a kind, a time or
  // "Feed now". The same plan sent again (a silent re-plan) keeps the line.
  const rowsChanged =
    draft.planChanged &&
    planRows !== null &&
    planStatus !== "shifted" &&
    planRowsDiffer(inForce, planRows) &&
    // LUL-114: the same plan sent again, to which the server only added a newborn's feeds for
    // the hours the 24 h moved on, is the same plan: the line stays.
    (!newbornPlan || planRowsDiffer(inForce, withoutNewTailFeeds(planRows, inForce)));
  if (rowsChanged && !isPlanTurn && !statusLine && saidIsModel) {
    // LUL-121 & LUL-130: a line taken from the reply is held to the same rules.
    statusLine = withoutDroppedFeed(withoutNightBedtime(statusLineFromReply(said)));
  }
  if (statusLine && unsafeAdvice(statusLine, context.baby.name, babyAgeDays)) statusLine = undefined;
  // LUL-114: a newborn's first plan says once that the feed times are a guide.
  const firstNewbornPlan = newbornPlan && !context.plan && planRows !== null && planStatus !== "shifted";
  // The last gate on the line about to be saved, whoever wrote it: no internal id, no plan
  // row id (LUL-82). It is then cleared as usual.
  if (statusLine && (findInternalLeak(statusLine) || PLAN_ROW_ID_RE.test(statusLine))) {
    statusLine = undefined;
  }
  // After a correction with no new reply or status line, the line written for the plan the
  // check sent back is cleared, so the parent never reads a note about the rejected plan.
  // So is the line of a plan this turn changed, when no new one could be made.
  // A feed the server brought earlier does not leave its old time in the line.
  if (statusLine && movedFeedTimes.length > 0) {
    statusLine = statusLineWithMovedFeeds(statusLine, movedFeedTimes, timeZone, planRows ?? []);
  }
  if (firstNewbornPlan) statusLine = withHungerCueLine(statusLine, context.baby.pronoun);
  const clearStatusLine =
    (staleStatusDropped || rowsChanged || droppedFeedStatusCleared) && statusLine === undefined;

  const rowsToAdd: NewChatRow[] = [];
  if (input.opening.from === "parent") {
    rowsToAdd.push({
      kind: "parent",
      visible: true,
      content: { text: input.opening.text },
      memberId: input.memberId,
    });
    if (parentSupport) {
      rowsToAdd.push({
        kind: "model_text",
        visible: true,
        content: {
          text: parentSupportLine(),
          safety: "doctor",
          byServer: true,
          ...(input.safetyOrigin ? { origin: input.safetyOrigin } : {}),
        },
      });
    }
    const doctorContext = { previousParent, now };
    if (needsDoctor(input.opening.text, doctorAgeDays(context.age), doctorContext)) {
      rowsToAdd.push({
        kind: "model_text",
        visible: true,
        content: {
          text: doctorLine(
            input.opening.text,
            doctorAgeDays(context.age),
            context.baby,
            doctorContext,
          ),
          safety: "doctor",
          byServer: true,
          ...(input.safetyOrigin ? { origin: input.safetyOrigin } : {}),
        },
      });
    }
  } else if (input.purpose !== "onboarding_questions") {
    rowsToAdd.push({ kind: "trigger", visible: false, content: { text: input.opening.text } });
  }
  // The questions of onboarding are not part of the baby's conversation: they come before it.
  if (input.purpose !== "onboarding_questions") rowsToAdd.push(...hidden);

  const receiptRows: NewChatRow[] = draft.receipts.map((receipt) => ({
    kind: "receipt",
    visible: true,
    // LUL-93: the times of the text are 24-hour (`describeEvent`); the mark says so.
    content: { text: receipt.text, undo: receipt.undo, clock: RECEIPT_CLOCK },
  }));

  const turnLogRev = Math.max(
    context.logRev,
    ...[...draft.events.values()].map((row) => row.rev),
  );
  // A finished planner turn (or a chat/answers turn with no pending re-plan and no unplanned
  // log/fact mutations) has accounted for the log up to `turnLogRev`, even when it keeps the
  // current plan unchanged (e.g., a diaper or cue). A chat turn that logged a sleep without
  // updating the plan or ran while an earlier event was still debounced does NOT claim it.
  const plannerAccountedForLog =
    failure === undefined &&
    (input.purpose === "plan" ||
      (input.purpose !== "onboarding_questions" &&
        !draft.planMayChange &&
        !context.state?.pendingSince));
  const planLogRev =
    draft.planChanged || planStatus === "shifted" || plannerAccountedForLog
      ? turnLogRev
      : (context.plan?.logRev ?? turnLogRev);

  const save = async (tx: Tx) => {
    const toAdd = [...rowsToAdd];
    // A plan is made from the plan before it. If another turn saved a plan while this one
    // ran, this plan is built on a state that is gone: it is not saved, and the caller
    // schedules one more call. The lock makes the check and the insert one step per baby.
    const checkDeleted = (input.cancelIfDeleted?.length ?? 0) > 0;
    // Lock parent family before baby whenever linked sleep rows may update event.planned_row
    // (matches family -> baby -> event lock order in store.ts and account.ts).
    const hasLinkedSleep = Boolean(
      planRows?.some((row) => isSleepRow(row) && typeof row.sleepEventId === "string"),
    );
    if (hasLinkedSleep) {
      const [fam] = await tx
        .select({ id: family.id })
        .from(family)
        .where(eq(family.id, familyId))
        .for("no key update");
      if (!fam) {
        return {
          planRow: undefined,
          set: undefined,
          rows: [],
          superseded: false,
          cancelled: true,
        };
      }
    }
    // Lock the baby row (in lock order before child writes): if the baby was deleted while this
    // turn ran, discard the turn cleanly instead of failing on a foreign-key constraint.
    const [stillExists] = await tx
      .select({ id: baby.id })
      .from(baby)
      .where(eq(baby.id, babyId))
      .for("no key update");
    if (!stillExists) {
      return {
        planRow: undefined,
        set: undefined,
        rows: [],
        superseded: false,
        cancelled: true,
      };
    }
    // Lock `planner_state` right after `baby` (canonical lock order: family -> baby -> planner_state)
    // so Undo cancel/tip-snap and `save(tx)` serialize with zero gap window.
    const [lockedState] = await tx
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, babyId))
      .for("no key update");
    const currentGeneration = lockedState?.turnGeneration ?? 0;
    let superseded = false;
    const latest =
      planRows || ((plannerAccountedForLog || input.undoCandidate) && context.plan)
        ? await latestPlanRow(tx, babyId)
        : undefined;
    if (planRows) {
      superseded = (latest?.id ?? null) !== (context.plan?.id ?? null);
    }
    if (!superseded) {
      if (
        input.undoCandidate != null &&
        input.claimedGeneration !== undefined &&
        currentGeneration !== input.claimedGeneration &&
        lockedState?.activeTriggerEventId !== input.undoCandidate.triggerEventId
      ) {
        return {
          planRow: undefined,
          set: undefined,
          rows: [],
          superseded: false,
          cancelled: true,
        };
      }
      if (checkDeleted) {
        if (input.signal?.aborted) {
          return {
            planRow: undefined,
            set: undefined,
            rows: [],
            superseded: false,
            cancelled: true,
          };
        }
        const deleted = await tx
          .select({ id: event.id })
          .from(event)
          .where(and(inArray(event.id, input.cancelIfDeleted!), isNotNull(event.deletedAt)))
          .limit(1);
        if (deleted.length > 0) {
          return {
            planRow: undefined,
            set: undefined,
            rows: [],
            superseded: false,
            cancelled: true,
          };
        }
      }
    }
    // LUL-81: repeat answers to a bottle this turn saw answered (another phone, same sync
    // window) written while it ran are covered by it: the saved plan takes their rev and their
    // ids leave the pending queue, so the bottle re-plans once.
    const repeats =
      input.purpose === "plan" && failure === undefined && !superseded && planLogRev === turnLogRev
        ? await coalescedBottleRepeats(tx, babyId, context.events, turnLogRev)
        : undefined;
    const savedLogRev = repeats ? Math.max(planLogRev, repeats.rev) : planLogRev;
    const accountedLogRev = repeats ? Math.max(turnLogRev, repeats.rev) : turnLogRev;
    const turnClaimedAt =
      input.claimedAt ??
      (lockedState?.leaseUntil ? new Date(lockedState.leaseUntil.getTime() - LEASE_MS) : now);
    const absorbed =
      repeats && lockedState
        ? pendingAfterAbsorb(lockedState, repeats, turnClaimedAt)
        : undefined;
    if (absorbed) {
      await tx.update(plannerState).set(absorbed).where(eq(plannerState.babyId, babyId));
    }
    // Capture pre-mutation tip values while holding the `baby` + `planner_state` lock.
    const [lastChat] = await tx
      .select({ seq: chatMessage.seq })
      .from(chatMessage)
      .where(eq(chatMessage.babyId, babyId))
      .orderBy(desc(chatMessage.seq))
      .limit(1);
    const preChatSeq = lastChat?.seq ?? 0;
    const preStatusLine = lockedState?.statusLine ?? null;
    const preDecision =
      input.undoCandidate?.preDecisionCleared !== undefined
        ? input.undoCandidate.preDecisionCleared
        : ((lockedState?.decision ?? null) as DecisionRecord | null);

    // Snapshot bumps are server-side enrichments for sync, never app writes: keep
    // plan.logRev = planLogRev so a concurrent write committed during the model call is never
    // overclaimed via a post-model family.rev bump.
    const modifiedSleepIds =
      planRows && !superseded
        ? await snapshotLinkedSleepRows(tx, familyId, babyId, planRows, inForce)
        : new Set<string>();
    const planRow =
      planRows && !superseded
        ? await insertPlan(tx, {
            babyId,
            rows: planRows,
            status: planStatus as PlanStatus,
            note: note ? stripInternalLeaks(note) || null : null,
            trigger: input.reason.kind,
            model,
            reasoning,
            dayStart: resolvedDayStart,
            night: toStoredNight(night),
            nightRuledOut: night.ruledOut,
            logRev: savedLogRev,
            createdAt: now,
          })
        : undefined;
    if (
      !planRow &&
      plannerAccountedForLog &&
      latest &&
      latest.id === context.plan?.id &&
      accountedLogRev > latest.logRev
    ) {
      await advancePlanLogRev(tx, latest.id, accountedLogRev);
    }
    const set = draft.question
      ? await createQuestionSet(
          tx,
          babyId,
          draft.question.questions,
          input.purpose === "onboarding_questions" ? "onboarding" : "plan",
          input.purpose === "onboarding_questions"
            ? ONBOARDING_EXPIRES_MIN
            : clampExpiry(draft.question.expiresInMin),
          now,
        )
      : undefined;
    // LUL-74: a new plan withdraws a card whose row it moved or removed: the card kept from
    // before, and a card this turn sent before a later call moved its row.
    const staleDecision =
      planRow !== undefined &&
      ((draft.decision && !decisionHolds(draft.decision, planRows!)) ||
        (!draft.decision &&
          lockedState?.decision &&
          !decisionHolds(lockedState.decision as DecisionRecord, planRows!, {
            previousRows: (latest?.rows ?? context.plan?.rows) as PlanRow[] | undefined,
            timeZone: context.timeZone,
          })));
    // The status line and the decision card of a superseded turn describe a plan nobody sees.
    // LUL-99: the texts this turn saves, for the count of bare times once it is committed.
    const savedTexts: { card?: string; statusLine?: string } = {};
    if (!superseded) {
      if (statusLine !== undefined) savedTexts.statusLine = statusLine.slice(0, 300);
      if (!staleDecision && draft.decision) savedTexts.card = draft.decision.text;
      await saveStatus(tx, babyId, {
        ...(statusLine !== undefined
          ? { statusLine: statusLine.slice(0, 300) }
          : clearStatusLine
            ? { statusLine: null }
            : {}),
        ...(staleDecision
          ? { decision: null }
          : draft.decision
            ? { decision: draft.decision }
            : {}),
      });
    }

    if (planRow) toAdd.push({ kind: "work", visible: true, content: { status: planRow.status } });
    toAdd.push(...receiptRows);
    if (set && input.purpose !== "onboarding_questions") {
      const first = (set.questions as { text: string }[])[0]?.text ?? "";
      toAdd.push({
        kind: "question",
        visible: true,
        content: { text: first, questionId: set.id },
      });
    }
    if (said) {
      toAdd.push({
        kind: "model_text",
        visible: !isPlanTurn,
        // Text sent through the reply tool is already in the stored tool call.
        content: {
          text: said,
          ...(chatSuggestion ? { suggestion: chatSuggestion } : {}),
          ...(draft.reply !== undefined ? { viaTool: true } : {}),
        },
      });
    } else if (failure && input.opening.from === "parent") {
      toAdd.push({
        kind: "model_text",
        visible: true,
        content: {
          text: toFix ?? CHAT_FAILED_TEXT,
          byServer: true,
          ...(chatSuggestion ? { suggestion: chatSuggestion } : {}),
        },
      });
    }
    const rows = await insertChatRows(tx, babyId, toAdd, now);
    const postChatSeq = rows.length > 0 ? Math.max(...rows.map((r) => r.seq)) : preChatSeq;

    const canCheckpoint =
      input.purpose === "plan" &&
      input.reason.kind === "event" &&
      input.reason.eventIds.length === 1 &&
      input.undoCandidate != null &&
      input.claimedGeneration !== undefined &&
      currentGeneration === input.claimedGeneration &&
      context.plan != null &&
      !superseded &&
      (planRow != null || latest?.id === context.plan.id) &&
      draft.factsSaved.length === 0 &&
      draft.events.size === 0 &&
      !set;

    let nextCheckpoint: UndoCheckpoint | null = null;
    if (canCheckpoint) {
      const candidate = input.undoCandidate!;
      const priorPlan = context.plan!;
      const [latestEventRow] = await tx
        .select({ rev: event.rev })
        .from(event)
        .where(eq(event.babyId, babyId))
        .orderBy(desc(event.rev))
        .limit(1);
      const [triggerEventRow] = await tx
        .select({ rev: event.rev })
        .from(event)
        .where(and(eq(event.id, candidate.triggerEventId), eq(event.babyId, babyId)))
        .limit(1);
      nextCheckpoint = {
        turnId: randomUUID(),
        triggerEventId: candidate.triggerEventId,
        triggerMode: candidate.triggerMode,
        ...(candidate.preEventFingerprint !== undefined
          ? { preEventFingerprint: candidate.preEventFingerprint }
          : {}),
        ...(candidate.triggerMode === "updated" && modifiedSleepIds.has(candidate.triggerEventId)
          ? { prePlannedRow: candidate.prePlannedRow ?? null }
          : {}),
        prePlan: {
          id: priorPlan.id,
          rows: priorPlan.rows as PlanRow[],
          status: priorPlan.status,
          note: priorPlan.note,
          model: priorPlan.model,
          reasoning: priorPlan.reasoning,
          dayStart: priorPlan.dayStart ? priorPlan.dayStart.toISOString() : null,
          night: priorPlan.night ?? null,
          nightRuledOut: priorPlan.nightRuledOut ?? [],
          logRev: priorPlan.logRev,
        },
        preStatusLine,
        preDecision,
        preLastCallAt: candidate.preLastCallAt ? candidate.preLastCallAt.toISOString() : null,
        postPlanId: planRow?.id ?? null,
        preChatSeq,
        postChatSeq,
        postEventRev: latestEventRow?.rev ?? 0,
        postTriggerEventRev: triggerEventRow?.rev ?? 0,
        committedAt: now.toISOString(),
      };
    }

    const nextGeneration = currentGeneration + 1;
    const clearActive =
      input.claimedGeneration !== undefined
        ? {
            activeTriggerEventId: null,
            activeTriggerMode: null,
            activePreEventFingerprint: null,
          }
        : {};
    await tx
      .insert(plannerState)
      .values({
        babyId,
        undoCheckpoint: nextCheckpoint,
        turnGeneration: nextGeneration,
        ...clearActive,
      })
      .onConflictDoUpdate({
        target: plannerState.babyId,
        set: {
          undoCheckpoint: nextCheckpoint,
          turnGeneration: nextGeneration,
          ...clearActive,
        },
      });

    return { planRow, set, rows, superseded, cancelled: false, savedTexts };
  };

  let saved: Awaited<ReturnType<typeof save>>;
  try {
    saved = await db.transaction(save);
  } catch (error) {
    // The model's changes to the log are stored already. Their receipts, with Undo, must not
    // be lost with the rest of the turn.
    if (receiptRows.length > 0) {
      await insertChatRows(db, babyId, receiptRows, now).catch((second: unknown) => {
        console.error("the receipts of a failed turn could not be saved", second);
      });
    }
    throw error;
  }

  if (saved.cancelled) {
    if (gate) emitGate(gate.reset());
    return cancelledResult(failure === undefined);
  }
  if ("savedTexts" in saved && saved.savedTexts) logBareTimes(saved.savedTexts, context.timeZone);

  const plan = saved.planRow ? await toSavedPlan(db, saved.planRow, familyId, now) : null;
  if (plan) {
    await emitPlanSaved({
      plan,
      previousPlanId: context.plan?.id ?? null,
      reason: input.reason,
      ...(input.sourceDevice ? { sourceDevice: input.sourceDevice } : {}),
      ...(input.sourceDeviceId ? { sourceDeviceId: input.sourceDeviceId } : {}),
    });
  }
  // Post-commit Live Activity sync for chat-logged events (without excluding any device).
  if (draft.events.size > 0) {
    scheduleLiveActivitySync(babyId, { priority: 10, syncJobs: true });
  }

  // The model's event ids, re-read so the answer carries any plannedRow snapshot merged when
  // the plan was saved while keeping each write's own rev (never a server-only snapshot bump).
  const written = draft.events.size
    ? (
        await db
          .select()
          .from(event)
          .where(and(inArray(event.id, [...draft.events.keys()]), eq(event.babyId, babyId)))
      ).map((row) => {
        const writeRev = draft.events.get(row.id)?.rev;
        return writeRev === undefined ? row : { ...row, rev: writeRev };
      })
    : [];

  return {
    reached: failure === undefined,
    ...(failure ? { failure: failure.kind } : {}),
    durationMs: performance.now() - startedAt,
    plan,
    planOutcome: saved.superseded ? "unchanged" : planStatus,
    superseded: saved.superseded,
    planMayChange: draft.planMayChange,
    planAttempted: draft.planAttempted || draft.planChanged,
    rows: saved.rows,
    events: written,
    question: saved.set ?? null,
  };
}
