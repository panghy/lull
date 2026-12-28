/**
 * The planner (spec 5.4): when to call the model, and what the routes and the nudges code
 * get back.
 *
 * For the nudges code: `replan`, `onPlanSaved` and the types below are the interface.
 */
import { and, eq, inArray, isNotNull, isNull, lte } from "drizzle-orm";

import { babyNotFound } from "../account";
import {
  insertChatRows,
  latestParentMessage,
  toChatJson,
  type ChatMessageJson,
  type ChatRow,
  type SafetyOrigin,
} from "../chat/store";
import type { HourCycle } from "../hour-cycle";
import type { ChatStreamEvent } from "../chat/stream";
import { DEFAULT_CHAT_SUGGESTION } from "../chat/suggestion";
import { compactIfNeeded } from "../chat/compact";
import {
  enforceLlmCaps,
  isManagedSteppedDown,
  subscriptionRequiredError,
  usesByokExecution,
} from "../billing/routing";
import { isManagedTier } from "../billing/products";
import { event, type VolumeUnit } from "../db/schema";
import { getDeps } from "../deps";
import { canonicalEventFingerprint, type UpsertResult } from "../events/store";
import { HttpError } from "../http";
import { CHAT_TIMEOUT_MS, COMPACT_TIMEOUT_MS } from "../llm/openrouter";
import { isFeedPrepDecisionPayload } from "../nudges/feed-prep-decision";
import { scheduleSyncPush } from "../push/sync";
import {
  answeredLines,
  applyAnswers,
  openQuestion,
  questionJson,
  type QuestionRow,
} from "../questions";
import { eventJson, type EventRow } from "../serialize";
import { clock, duration, localParts, minutesBetween } from "../time";
import { describeEvent } from "../tools/handlers";
import { supportedTools } from "../tools/registry";
import type { ToolName } from "../tools/schemas";

import { loadContext } from "./context";
import {
  decisionPhrase,
  doctorAgeDays,
  doctorLine,
  needsDoctor,
  needsParentSupport,
  parentSupportLine,
  stirSummary,
} from "./guards";
import { publicNight } from "./night";
import { latestPlanRow, ladderStep, toSavedPlan } from "./plans";
import { ONBOARDING_ANSWERS_PROMPT, ONBOARDING_QUESTIONS_PROMPT } from "./prompt";
import {
  claimCall,
  clearPending,
  clearPendingIfRetry,
  DEBOUNCE_MS,
  invalidateUndoCheckpoint,
  markPending,
  nextPlanAt,
  readState,
  recordPendingFailure,
  recordPlanRetry,
  releaseCall,
  removePending,
  replanDueAt,
  resetPendingFailures,
  resetPlanRetry,
  saveStatus,
} from "./state";
import { nightCloseTime, type Night } from "./night";
import { nightByTheClock, settleNight } from "./settle";
import { isNightSleep } from "./summaries";
import {
  prepare,
  readiness,
  runTurn,
  type Prepared,
  type Readiness,
  type TurnInput,
  type TurnResult,
  type UndoCheckpointCandidate,
} from "./turn";
import { nightPlanProblems } from "./night-plan";
import { settleBottleFollowUp } from "./bottle-follow-up";
import { attemptUndoTipSnapOrInFlightCancel } from "./undo";
import type {
  DecisionRecord,
  PlanRow,
  QuestionAnswer,
  ReplanReason,
  ReplanResult,
} from "./types";
import { updateJson } from "./update";

export { onPlanSaved } from "./hooks";
export type * from "./types";

/* ---- What must be in place before the model is called ------------------------------------- */

const needs = {
  subscription: () => subscriptionRequiredError(),
  key: () => new HttpError(409, "no_key", "Add an OpenRouter key in Settings first."),
  birthDate: () => new HttpError(409, "no_birth_date", "The baby's birth date is needed first."),
  tool: (name: ToolName) =>
    new HttpError(
      409,
      "tools_missing",
      `This app version does not list the tool ${name}@1 in its manifest.`,
    ),
};

/** Why the planner cannot run for this family, or undefined when it can. */
function blocker(prepared: Prepared, tool: ToolName): HttpError | undefined {
  return blockerOf(
    {
      entitlement: prepared.entitlement,
      hasKey: prepared.key !== undefined,
      preferByok: prepared.preferByok,
      hasBirthDate: Boolean(prepared.context.baby.birthDate),
      manifest: prepared.manifest,
    },
    tool,
  );
}

function blockerOf(
  ready: Pick<Readiness, "entitlement" | "hasKey" | "preferByok" | "hasBirthDate" | "manifest">,
  tool: ToolName,
): HttpError | undefined {
  if (!ready.entitlement.isActive) return needs.subscription();
  if (usesByokExecution(ready.entitlement, ready.preferByok) && !ready.hasKey) return needs.key();
  if (!ready.hasBirthDate) return needs.birthDate();
  if (!supportedTools(ready.manifest).includes(tool)) return needs.tool(tool);
  return undefined;
}

/** Runs a turn while holding the baby's planner lease when it is free. */
async function withLease<T>(babyId: string, claimed: boolean, work: () => Promise<T>): Promise<T> {
  try {
    return await work();
  } finally {
    if (claimed) await releaseCall(getDeps().db, babyId);
  }
}

/**
 * After a turn: old chat turns are folded away, and one more planner call is scheduled when
 *
 * - this turn's plan lost against a plan another turn saved meanwhile (`superseded`), or
 * - a chat turn changed what the plan is made from (an event logged, deleted, moved in time
 *   or changed in type, or a fact saved) and left the plan alone (spec 5.4, "When to
 *   re-plan", item 3). A chat turn that only corrected the details of an event ("130 ml, not
 *   120") has said all there is to say: a second call would only repeat its reply.
 *
 * The call runs at the end of the debounce window, like the one for events inside it.
 */
/** Skip background compaction after a turn that already took this long, leaving route budget safe. */
const COMPACT_SKIP_TURN_MS = 30_000;
/** Matches `export const maxDuration = 120` on the LLM routes. */
export const ROUTE_MAX_DURATION_MS = 120_000;
/** Safety margin before `maxDuration` so DB writes, pushes, and unwind finish cleanly. */
export const DEFERRED_SAFETY_MARGIN_MS = 10_000;
/** Minimum remaining model budget required to claim a deferred/trailing re-plan in the same route. */
export const MIN_DEFERRED_BUDGET_MS = 30_000;

function availableRouteBudgetMs(routeDeadlineMs: number | undefined, delayMs = 0): number | undefined {
  if (routeDeadlineMs === undefined) return undefined;
  return routeDeadlineMs - (performance.now() + delayMs) - DEFERRED_SAFETY_MARGIN_MS;
}

/**
 * Schedules a deferred `runPendingReplan` only when enough time remains in the current route
 * invocation after `delayMs` for a meaningful turn (`>= MIN_DEFERRED_BUDGET_MS` plus safety
 * margin). Otherwise leaves `pending_since` intact for the next `/api/sync` or `/api/plan`.
 */
function deferPendingReplan(
  familyId: string,
  babyId: string,
  delayMs: number,
  routeDeadlineMs: number | undefined,
): void {
  const available = availableRouteBudgetMs(routeDeadlineMs, delayMs);
  if (available !== undefined && available < MIN_DEFERRED_BUDGET_MS) return;
  getDeps().defer(() => runPendingReplan(familyId, babyId, { routeDeadlineMs }), delayMs);
}

/** True when a plan turn failed transiently and did not already save a fresh/flagged model plan. */
function isTransientPlanFailure(turn: TurnResult): boolean {
  return (
    (turn.failure === "timeout" || turn.failure === "unavailable") &&
    turn.planOutcome !== "fresh" &&
    turn.planOutcome !== "flagged"
  );
}

async function afterTurn(
  familyId: string,
  babyId: string,
  turn: TurnResult,
  options: {
    chat?: boolean;
    plan?: boolean;
    canPlan?: boolean;
    eventIds?: string[];
    pendingReason?: string | null;
    routeDeadlineMs?: number;
  } = {},
): Promise<void> {
  const { db, defer, now } = getDeps();
  // A plan the server saved only to tie a sleep to its row is not a plan of the model.
  const leftThePlanAlone = options.chat === true && turn.planMayChange && !turn.planAttempted;
  const at = now();
  const savedModelPlan =
    !turn.superseded && (turn.planOutcome === "fresh" || turn.planOutcome === "flagged");
  if (turn.superseded || (leftThePlanAlone && options.canPlan === true)) {
    const ids = [...(options.eventIds ?? []), ...turn.events.map((row) => row.id)];
    await markPending(db, babyId, ids, at, { reason: options.pendingReason ?? null });
  } else if (options.plan === true && isTransientPlanFailure(turn)) {
    // Transient failure (timeout/unavailable) on a plan turn: restore pending with backoff so
    // the next /sync, /plan poll (via update.replanAt), or nudge job retries it when due.
    await recordPlanRetry(db, babyId, options.eventIds ?? [], at, {
      reason: options.pendingReason ?? null,
    });
  } else {
    if (savedModelPlan) await clearPendingIfRetry(db, babyId);
    if (options.plan === true || savedModelPlan) {
      await resetPlanRetry(db, babyId);
    }
  }
  // Whatever is waiting now (marked here, or an event that was waiting before a chat turn
  // moved the window) gets its call when the window ends — except backoff retries
  // (`retryAfter !== null`), which are driven by `replanAt` polls, /sync, and the nudge job
  // rather than holding a serverless invocation open across 1–10 minute backoffs.
  const state = await readState(db, babyId);
  if (state?.pendingFailures) await resetPendingFailures(db, babyId);
  const dueAt = replanDueAt(state, at);
  if (dueAt && !state?.retryAfter) {
    deferPendingReplan(
      familyId,
      babyId,
      Math.max(0, dueAt.getTime() - at.getTime()),
      options.routeDeadlineMs,
    );
  }
  // Only fold old chat turns when this turn succeeded, no follow-up re-plan is waiting,
  // and enough route budget remains for a compaction call. After slow turns (>= 30 s), skip
  // normal >50 compaction unless the thread has already crossed the 60-turn hard cap.
  const remainingForCompact = availableRouteBudgetMs(options.routeDeadlineMs);
  if (
    turn.reached &&
    !dueAt &&
    (remainingForCompact === undefined || remainingForCompact >= COMPACT_TIMEOUT_MS)
  ) {
    const onlyIfOverCap = turn.durationMs >= COMPACT_SKIP_TURN_MS;
    defer(() => compactIfNeeded(familyId, babyId, { onlyIfOverCap }), 0);
  }
}

/* ---- Re-plans ----------------------------------------------------------------------------- */

function hardLimitText(
  reason: Extract<ReplanReason, { kind: "hard_limit" }>,
  timeZone: string,
): string {
  const what = {
    must_down_by: "the must-put-down time",
    should_wake_by: "the should-wake time",
    must_wake_by: "the must-wake time",
    dream_feed: "the dream feed time",
  }[reason.point];
  return (
    `It is ${clock(new Date(reason.at), timeZone)}: ${what} of ${reason.rowId} has come. ` +
    "The app may be closed. Check the plan against the log and update it if it changed; " +
    "the server then sends the prompt for this point with the time of your plan."
  );
}

const TRIGGER_TEXT: Record<Exclude<ReplanReason["kind"], "event" | "hard_limit">, string> = {
  profile: "The baby's profile changed. Update the plan if it changes.",
  chat: "The parent changed facts in chat. Update the plan if it changes.",
  answers: "The parent answered your questions. Update the plan if it changes.",
  morning: "Good morning. Sum up the night in one line, then plan the whole day.",
  onboarding:
    "This is the first plan for this baby. The parent has logged what happened today. Plan the " +
    "rest of the day and the night, and give the next sleep its put-down zone.",
  manual: "The parent asked for a fresh plan. Plan the rest of the day and the night.",
};

/**
 * LUL-121: the trigger of the onboarding plan when it is made while a night is in progress
 * (the baby asleep for the night, or awake in it). It says what the guard of such a plan
 * holds it to (night-plan.ts), so the first plan needs no correction round.
 */
export const ONBOARDING_NIGHT_TRIGGER =
  "This is the first plan for this baby, and it is made in the night: the night is in progress. " +
  "Keep the bedtime row tied to the night's sleep and give it its morning wake zone. Plan nothing " +
  "before the morning wake: no bedtime and no nap. Then plan the day from the morning wake.";

function profileTriggerText(reason: string): string {
  if (reason === "profile: dream feed on") {
    return (
      "Profile updated (profile: dream feed on): the parent turned dream feeds on (open to " +
      "doing one if it helps). Review the plan and include a dream_feed row if it fits the " +
      "baby's pattern."
    );
  }
  if (reason === "profile: dream feed off") {
    return (
      "Profile updated (profile: dream feed off): the parent turned dream feeds off. Do not " +
      "include any dream_feed row, and re-balance any night feeds if needed."
    );
  }
  return `Profile updated (${reason}). Update the plan if it changes.`;
}

/**
 * Runs the planner now, without the debounce. Used by the hard-limit job of the nudges code,
 * by `POST /api/plan` and by the trailing call of the debounce window.
 *
 * A model failure never throws: the last plan is time-shifted and the outcome is "shifted".
 * With no key, no birth date or no `update_plan@1` in the manifest nothing is called and the
 * outcome is "unchanged".
 */
export async function replan(
  familyId: string,
  reason: ReplanReason,
  babyId: string,
  options: { routeDeadlineMs?: number } = {},
): Promise<ReplanResult> {
  const result = await forcedReplan(familyId, babyId, reason, undefined, {
    strict: false,
    routeDeadlineMs: options.routeDeadlineMs,
  });
  return { plan: result.plan, outcome: result.outcome };
}

async function forcedReplan(
  familyId: string,
  babyId: string,
  reason: ReplanReason,
  deviceId: string | undefined,
  options: {
    strict: boolean;
    opening?: string;
    shiftBy?: EventRow | null;
    memberId?: string | null;
    sourceDevice?: string;
    routeDeadlineMs?: number;
  },
): Promise<ReplanResult> {
  const routeDeadlineMs = options.routeDeadlineMs ?? performance.now() + ROUTE_MAX_DURATION_MS;
  const { db, now } = getDeps();
  // A request that cannot plan is refused before anything is claimed.
  const ready = await readiness(familyId, babyId, deviceId);
  if (!ready) {
    if (options.strict) throw babyNotFound();
    return { plan: null, outcome: "unchanged" };
  }
  const refused = blockerOf(ready, "update_plan");
  if (refused) {
    if (options.strict) throw refused;
    const row = await latestPlanRow(db, ready.babyId);
    return { plan: row ? await toSavedPlan(db, row, familyId, now()) : null, outcome: "unchanged" };
  }
  // Claim first, then read the log: a turn that reads first could clear the mark of an event
  // that arrived in between, and that event would never be planned for.
  const babyRow = { id: ready.babyId };
  const claimAt = now();
  const claim = await claimCall(db, babyRow.id, claimAt, true, { resetRetry: true });
  if (!claim.claimed && !options.strict) {
    const row = await latestPlanRow(db, babyRow.id);
    return { plan: row ? await toSavedPlan(db, row, familyId, now()) : null, outcome: "unchanged" };
  }
  const turn = await withLease(babyRow.id, claim.claimed, async () => {
    const prepared = await prepare(familyId, babyRow.id, deviceId);
    const blocked = blocker(prepared, "update_plan");
    if (blocked) {
      if (options.strict) throw blocked;
      return null;
    }
    const { context } = prepared;
    const opening =
      options.opening ??
      (reason.kind === "hard_limit"
        ? hardLimitText(reason, context.timeZone)
        : reason.kind === "event"
          ? "Events were logged. Update the plan if it changes."
          : reason.kind === "onboarding" &&
              context.night !== null &&
              context.night.endedAt === undefined
            ? ONBOARDING_NIGHT_TRIGGER
            : TRIGGER_TEXT[reason.kind]);
    return runTurn(prepared, {
      purpose: "plan",
      reason,
      opening: { from: "server", text: opening },
      memberId: options.memberId ?? null,
      shiftBy: options.shiftBy ?? null,
      fallback: true,
      claimedAt: claimAt,
      sourceDevice: options.sourceDevice,
      sourceDeviceId: deviceId,
    });
  });
  if (turn && !turn.cancelled) {
    await afterTurn(familyId, babyRow.id, turn, {
      plan: true,
      eventIds: claim.clearedPendingIds,
      routeDeadlineMs,
    });
  }
  if (turn?.plan) return { plan: turn.plan, outcome: turn.planOutcome };
  const row = await latestPlanRow(db, babyRow.id);
  return { plan: row ? await toSavedPlan(db, row, familyId, now()) : null, outcome: "unchanged" };
}

/**
 * `POST /api/plan`: a plan now, for the end of onboarding or a parent who asks.
 *
 * In onboarding the app pushes today's events and then asks for the first plan. That push
 * has just made the plan: when a fresh plan is less than 20 s old and nothing is waiting, it
 * is returned as it is, without a second model call.
 */
export async function replanNow(
  familyId: string,
  babyId: string,
  deviceId: string,
  memberId: string,
  kind: "onboarding" | "manual",
  sourceDevice?: string,
) {
  if (kind === "onboarding") {
    const { db, now } = getDeps();
    const [state, latest] = await Promise.all([
      readState(db, babyId),
      latestPlanRow(db, babyId),
    ]);
    const at = now().getTime();
    const justMade =
      latest?.status === "fresh" &&
      state?.lastCallAt != null &&
      !state.pendingSince &&
      (!state.leaseUntil || state.leaseUntil.getTime() <= at) &&
      at - state.lastCallAt.getTime() < DEBOUNCE_MS &&
      latest.createdAt.getTime() >= state.lastCallAt.getTime();
    // LUL-121: in a night that is in progress the plan just made is the answer only when it is
    // a plan of the night. The step may have pushed its events twice (the parent went back and
    // changed the answer): the second push plans for reason "events", which the night's guard
    // does not hold, so that plan may say "Bedtime tonight" at 3 AM. Then this request plans.
    if (justMade && (await isPlanOfTheNight(db, familyId, babyId, at))) {
      return currentUpdate(familyId, babyId, deviceId, sourceDevice);
    }
  }
  const routeDeadlineMs = performance.now() + ROUTE_MAX_DURATION_MS;
  await forcedReplan(familyId, babyId, { kind }, deviceId, {
    strict: true,
    memberId,
    sourceDevice,
    routeDeadlineMs,
  });
  return currentUpdate(familyId, babyId, deviceId, sourceDevice, { routeDeadlineMs });
}

/** False when a night is in progress and the plan in force breaks a rule of night-plan.ts. */
async function isPlanOfTheNight(db: ReturnType<typeof getDeps>["db"], familyId: string, babyId: string, atMs: number): Promise<boolean> {
  const context = await loadContext(db, familyId, new Date(atMs), babyId);
  if (!context.plan || context.night === null || context.night.endedAt !== undefined) return true;
  const problems = nightPlanProblems({
    rows: context.plan.rows as PlanRow[],
    night: context.night,
    sleeps: context.events.filter((row) => row.type === "sleep"),
    timeZone: context.timeZone,
    reference: context.reference?.row ?? null,
  });
  return problems.length === 0;
}

/* ---- Events ------------------------------------------------------------------------------- */

export interface ChangedEvent {
  event: EventRow;
  change: "created" | "updated" | "deleted";
  /** The stored event row strictly before this write, when updated or deleted. */
  beforeEvent?: EventRow;
}

/** The events of a push that changed something, with what changed. */
export function changedEvents(
  results: UpsertResult[],
  beforeById?: Map<string, EventRow>,
): ChangedEvent[] {
  const changed: ChangedEvent[] = [];
  for (const result of results) {
    if (result.status !== "created" && result.status !== "updated") continue;
    const beforeEvent = beforeById?.get(result.id);
    changed.push({
      event: result.event,
      change: result.event.deletedAt ? "deleted" : result.status,
      ...(beforeEvent ? { beforeEvent } : {}),
    });
  }
  return changed;
}

/** An event this close to now is news; an older one was back-filled. */
const RECENT_MS = 20 * 60_000;
/** A wake-up this close before the end of the night may be the start of the day. */
const EARLY_WAKE_HINT_MS = 3 * 3_600_000;

/**
 * One changed event in words for the model. `night` is the night of the plan in force;
 * `byTheClock` is that night brought up to the log as this event has left it, for a night
 * nobody looked at while it went on.
 */
function triggerLine(
  change: ChangedEvent,
  rows: PlanRow[] | null,
  sleeps: EventRow[],
  timeZone: string,
  now: Date,
  night: Night | null,
  byTheClock: Night | null = night,
  volumeUnit: VolumeUnit = "ml",
  events: EventRow[] = sleeps,
): string {
  const { event: row } = change;
  const at = (time: Date) => clock(time, timeZone);
  if (change.change === "deleted") {
    return `Removed from the log: ${describeEvent(row, timeZone, volumeUnit, events)}.`;
  }
  const edited = change.change === "updated" ? " (edited)" : "";
  switch (row.type) {
    case "sleep": {
      if (!row.endAt) {
        // An evening sleep with no night open: the model says whether this is the night.
        const { hour } = localParts(row.startAt, timeZone);
        const nightIsOpen = night !== null && night.endedAt === undefined;
        const ask = !nightIsOpen && (hour >= 16 || hour < 5);
        return (
          `Sleep started at ${at(row.startAt)}${edited}. Sleep event id ${row.id}.` +
          (ask
            ? " Is this the night, or a nap or a false start? Tie this sleep to the bedtime " +
              "row for the night, or to a nap row if not."
            : "")
        );
      }
      // A sleep that ended a while ago was back-filled; it is not what just happened.
      if (now.getTime() - row.endAt.getTime() > RECENT_MS) {
        return `Logged${edited}: ${describeEvent(row, timeZone, volumeUnit, events)}.`;
      }
      const length = minutesBetween(row.startAt, row.endAt);
      // A sleep of the open night: the wake-up is the morning's from the night's close time.
      // The night may be open by the clock only: nobody looked since this sleep began.
      // When `byTheClock` has already closed the night (e.g. a `day_start` event or a wake-up at
      // or after `closeAt`), the night is no longer open.
      const start = row.startAt.getTime();
      const closedByClock = byTheClock?.endedAt !== undefined;
      const openNight = closedByClock
        ? undefined
        : [night, byTheClock].find(
            (known) => known && known.endedAt === undefined && start >= Date.parse(known.startedAt),
          );
      const closeAt = openNight ? nightCloseTime(openNight, rows, null, timeZone) : null;
      // Or this very wake-up has ended such a night.
      const endedTheNight = byTheClock?.endedAt === row.endAt.toISOString();
      const morning = closeAt
        ? row.endAt.getTime() >= closeAt.getTime()
        : endedTheNight ||
          (isNightSleep(row.startAt, timeZone, events, row.id) && !isNightSleep(row.endAt, timeZone));
      const early =
        closeAt !== null &&
        !morning &&
        closeAt.getTime() - row.endAt.getTime() <= EARLY_WAKE_HINT_MS;
      return (
        `Sleep ended at ${at(row.endAt)} after ${duration(length)} (it started at ${at(row.startAt)})${edited}.` +
        (morning
          ? " This is the morning wake-up: sum up the night in one line, then plan the whole day."
          : "") +
        (early
          ? ` The night is still open: it ends with a wake-up from ${at(closeAt)}. If this is ` +
            "the start of the day, set canWakeFrom of the bedtime row to this wake-up or earlier."
          : "")
      );
    }
    case "stir": {
      const sleepId = typeof row.payload.sleepId === "string" ? row.payload.sleepId : undefined;
      const sleep =
        sleeps.find((candidate) => candidate.id === sleepId) ??
        sleeps.filter((candidate) => candidate.endAt === null).at(-1);
      const base = `Stir at ${at(row.startAt)}: ${stirSummary(row.payload)}${edited}.`;
      const notAwake = " A stir does not mean the baby is awake (the sleep stays in progress unless ended).";
      if (!sleep) return `${base}${notAwake}`;
      const elapsed = minutesBetween(sleep.startAt, row.startAt);
      const ladder =
        rows?.find((candidate) => candidate.sleepEventId === sleep.id)?.gradient?.ladder ?? [];
      const step = ladderStep(ladder, elapsed);
      return (
        `${base} That is ${elapsed} min into the sleep.` +
        (step
          ? ` The app shows the cached ladder step for ${elapsed} min: ${step.effort} effort` +
            (step.steps.length > 0 ? ` (${step.steps.join(", ")})` : "") +
            `; then: ${step.then}`
          : " There is no cached ladder step for this sleep.") +
        notAwake
      );
    }
    case "settled": {
      const sleepId = typeof row.payload.sleepId === "string" ? row.payload.sleepId : undefined;
      const sleep =
        sleeps.find((candidate) => candidate.id === sleepId) ??
        sleeps.filter((candidate) => candidate.endAt === null).at(-1);
      const base = `Back asleep (settled) at ${at(row.startAt)}${edited}.`;
      if (!sleep) return base;
      const elapsed = minutesBetween(sleep.startAt, row.startAt);
      return `${base} That is ${elapsed} min into the sleep that started at ${at(sleep.startAt)}.`;
    }
    case "day_start":
      return (
        `Up for the day at ${at(row.startAt)}${edited}. ` +
        `The parent ended the night and started the day at ${at(row.startAt)}: sum up the night in one line, then plan the whole day from ${at(row.startAt)}.`
      );
    case "decision": {
      const phrase = decisionPhrase(String(row.payload.choice));
      const sleepId = typeof row.payload.sleepId === "string" ? row.payload.sleepId : undefined;
      const sleep = sleepId ? sleeps.find((candidate) => candidate.id === sleepId) : undefined;
      const about = sleep ? ` for the sleep that started at ${at(sleep.startAt)}` : "";
      return `At ${at(row.startAt)}, the parent decided ${phrase}${about}. Respect it and re-plan around it.`;
    }
    case "cue":
      return `Cue at ${at(row.startAt)}: ${String(row.payload.kind).replaceAll("_", " ")}${edited}.`;
    default:
      return `Logged${edited}: ${describeEvent(row, timeZone, volumeUnit, events)}.`;
  }
}

interface ActiveEventTurn {
  /** Live event ids that triggered this turn (created or updated). */
  triggerIds: Set<string>;
  /** Subset of `triggerIds` that were newly created (not already in a prior plan), mapped to their rev. */
  createdRevs: Map<string, number>;
  /** All event ids (cleared pending + live triggers) that would be re-queued if this turn cancels. */
  candidateIds: Set<string>;
  /** True when `claimCall` cleared an empty-ids `pending_since` that must be restored on cancel. */
  hasEmptyPendingSince: boolean;
  /** Newly created event ids whose Undo skipped its own re-plan because it aborted this turn. */
  skippedDeletedIds: Set<string>;
  controller: AbortController;
}

/** In-flight event turns per baby, so an Undo can abort the OpenRouter call immediately. */
const activeEventTurns = new Map<string, Set<ActiveEventTurn>>();

/** Clears in-process active event turns to simulate a second serverless instance in tests. */
export function clearActiveEventTurnsForTests(): void {
  activeEventTurns.clear();
}

async function withActiveEventTurn<T>(
  babyId: string,
  triggerIds: string[],
  createdRevs: Map<string, number>,
  cleared: { pendingIds: string[]; pendingSince: Date | null },
  work: (signal: AbortSignal) => Promise<T>,
): Promise<{ value: T; aborted: boolean; skippedDeletedIds: string[] }> {
  const controller = new AbortController();
  const entry: ActiveEventTurn = {
    triggerIds: new Set(triggerIds),
    createdRevs,
    candidateIds: new Set([...cleared.pendingIds, ...triggerIds]),
    hasEmptyPendingSince: cleared.pendingIds.length === 0 && cleared.pendingSince !== null,
    skippedDeletedIds: new Set(),
    controller,
  };
  let bucket = activeEventTurns.get(babyId);
  if (!bucket) {
    bucket = new Set();
    activeEventTurns.set(babyId, bucket);
  }
  bucket.add(entry);
  try {
    const value = await work(controller.signal);
    return {
      value,
      aborted: controller.signal.aborted,
      skippedDeletedIds: [...entry.skippedDeletedIds],
    };
  } finally {
    bucket.delete(entry);
    if (bucket.size === 0) activeEventTurns.delete(babyId);
  }
}

/**
 * When a cancelled event turn still had other live trigger events (a multi-event batch where
 * only one event was undone) or its claim had cleared earlier pending events, re-queue those
 * surviving events and restore `pending_since`; otherwise only re-schedule if unrelated pending
 * events arrived while the cancelled turn ran.
 */
async function afterCancelledEventTurn(
  familyId: string,
  babyId: string,
  liveTriggerIds: string[],
  cleared: {
    pendingIds: string[];
    pendingSince: Date | null;
    pendingReason?: string | null;
    claimAt: Date;
  } = {
    pendingIds: [],
    pendingSince: null,
    pendingReason: null,
    claimAt: new Date(0),
  },
  routeDeadlineMs?: number,
  revertedCheck?: { eventId: string; preEventFingerprint: string },
): Promise<void> {
  const { db, now } = getDeps();
  const at = now();
  const candidateIds = [...new Set([...cleared.pendingIds, ...liveTriggerIds])];
  const survivingRows =
    candidateIds.length > 0
      ? await db
          .select()
          .from(event)
          .where(
            and(eq(event.babyId, babyId), inArray(event.id, candidateIds), isNull(event.deletedAt)),
          )
      : [];
  const surviving = survivingRows
    .filter((row) => {
      if (
        revertedCheck &&
        row.id === revertedCheck.eventId &&
        canonicalEventFingerprint(row) === revertedCheck.preEventFingerprint
      ) {
        return false;
      }
      return true;
    })
    .map((row) => row.id);
  const survivingSet = new Set(surviving);
  // Also preserve any older deletion that was already pending before this turn claimed.
  const priorPendingMissing = cleared.pendingIds.filter((id) => !survivingSet.has(id));
  const priorPendingDeletes =
    priorPendingMissing.length > 0
      ? (
          await db
            .select({ id: event.id })
            .from(event)
            .where(
              and(
                eq(event.babyId, babyId),
                inArray(event.id, priorPendingMissing),
                isNotNull(event.deletedAt),
                lte(event.deletedAt, cleared.claimAt),
              ),
            )
        ).map((row) => row.id)
      : [];
  const toRestore = [...new Set([...surviving, ...priorPendingDeletes])];
  const restoreReason = cleared.pendingReason ?? null;
  if (
    toRestore.length > 0 ||
    restoreReason !== null ||
    (cleared.pendingIds.length === 0 && cleared.pendingSince !== null)
  ) {
    const dueAt = await markPending(db, babyId, toRestore, cleared.pendingSince ?? at, {
      reason: restoreReason,
    });
    if (dueAt) {
      deferPendingReplan(
        familyId,
        babyId,
        Math.max(0, dueAt.getTime() - at.getTime()),
        routeDeadlineMs,
      );
    }
    return;
  }
  const state = await readState(db, babyId);
  if (state?.pendingSince) deferPendingReplan(familyId, babyId, DEBOUNCE_MS, routeDeadlineMs);
}

/**
 * If an Undo aborted an active event turn after its commit-time check had already passed, the
 * Undo skipped its own re-plan expecting cancellation. Mark those skipped deleted ids pending
 * so the committed plan is corrected on the next pending re-plan.
 */
async function scheduleLateUndoReplan(
  familyId: string,
  babyId: string,
  aborted: boolean,
  skippedDeletedIds: string[],
  routeDeadlineMs?: number,
): Promise<void> {
  if (!aborted || skippedDeletedIds.length === 0) return;
  const { db, now } = getDeps();
  const at = now();
  const dueAt = await markPending(db, babyId, skippedDeletedIds, at);
  if (dueAt) {
    deferPendingReplan(
      familyId,
      babyId,
      Math.max(0, dueAt.getTime() - at.getTime()),
      routeDeadlineMs,
    );
  }
}

/**
 * Detects whether an event batch represents the baby's morning wake / `day_start` before
 * managed model resolution so morning planning uses the deeper tier model (Standard: Sonnet,
 * Pro: Opus) while routine events stay on the faster tier model.
 */
export function isMorningEventBatch(
  changes: ChangedEvent[],
  context: Awaited<ReturnType<typeof loadContext>>,
): boolean {
  const rows = context.plan ? (context.plan.rows as PlanRow[]) : null;
  const night = publicNight(context.plan?.night);
  const byTheClock = nightByTheClock(context)?.night ?? night;
  for (const change of changes) {
    if (change.change === "deleted") continue;
    const { event: row } = change;
    if (row.type === "day_start") return true;
    if (row.type === "sleep" && row.endAt) {
      if (context.now.getTime() - row.endAt.getTime() > RECENT_MS) continue;
      const start = row.startAt.getTime();
      const closedByClock = byTheClock?.endedAt !== undefined;
      const openNight = closedByClock
        ? undefined
        : [night, byTheClock].find(
            (known) => known && known.endedAt === undefined && start >= Date.parse(known.startedAt),
          );
      const closeAt = openNight ? nightCloseTime(openNight, rows, null, context.timeZone) : null;
      const endedTheNight = byTheClock?.endedAt === row.endAt.toISOString();
      const morning = closeAt
        ? row.endAt.getTime() >= closeAt.getTime()
        : endedTheNight ||
          (isNightSleep(row.startAt, context.timeZone, context.events, row.id) &&
            !isNightSleep(row.endAt, context.timeZone));
      if (morning) return true;
    }
  }
  return false;
}

async function eventTurn(
  prepared: Prepared,
  changes: ChangedEvent[],
  memberId: string | null,
  options: {
    signal?: AbortSignal;
    cancelIfDeleted?: string[];
    claimedGeneration?: number;
    claimedAt?: Date;
    undoCandidate?: UndoCheckpointCandidate;
    sourceDevice?: string;
    sourceDeviceId?: string;
    budgetMs?: number;
    extraTriggerText?: string;
  } = {},
): Promise<TurnResult> {
  const { context } = prepared;
  const sleeps = context.events.filter((row) => row.type === "sleep");
  const rows = context.plan ? (context.plan.rows as PlanRow[]) : null;
  const night = publicNight(context.plan?.night);
  const byTheClock = nightByTheClock(context)?.night ?? night;
  const morningBatch = isMorningEventBatch(changes, context);
  const lines = changes.map((change) =>
    triggerLine(
      change,
      rows,
      sleeps,
      context.timeZone,
      context.now,
      night,
      byTheClock,
      context.volumeUnit,
      context.events,
    ),
  );
  if (options.extraTriggerText) lines.push(options.extraTriggerText);
  const sleepChange = [...changes].reverse().find((change) => change.event.type === "sleep");
  return runTurn(prepared, {
    purpose: "plan",
    reason: { kind: "event", eventIds: changes.map((change) => change.event.id) },
    isMorningBatch: morningBatch,
    opening: { from: "server", text: lines.join(" ") },
    memberId,
    shiftBy: sleepChange && sleepChange.change !== "deleted" ? sleepChange.event : null,
    fallback: true,
    sourceDevice: options.sourceDevice,
    sourceDeviceId: options.sourceDeviceId,
    signal: options.signal,
    cancelIfDeleted: options.cancelIfDeleted,
    claimedGeneration: options.claimedGeneration,
    claimedAt: options.claimedAt,
    undoCandidate: options.undoCandidate,
    budgetMs: options.budgetMs,
  });
}

/** How many times a post-claim prepare failure re-marks pending events before giving up. */
const MAX_PREPARE_RETRIES = 1;

/**
 * Loads the context after a lease has been claimed. If `prepare` throws or the family can no
 * longer plan, re-marks `eventIds` as pending up to `MAX_PREPARE_RETRIES` times (tracked in
 * `planner_state.pending_failures` so the cap holds across timers and app pulls) and
 * schedules the retry. Once the cap is reached, gives up and logs. A successful `prepare`
 * resets `pendingFailures` to 0.
 */
async function prepareClaimed(
  familyId: string,
  babyId: string,
  deviceId: string | undefined,
  eventIds: string[],
  at: Date,
  routeDeadlineMs?: number,
  pendingReason?: string | null,
): Promise<Prepared | null> {
  const { db } = getDeps();
  const restore = async (): Promise<boolean> => {
    const dueAt = await recordPendingFailure(db, babyId, eventIds, at, MAX_PREPARE_RETRIES, {
      reason: pendingReason ?? null,
    });
    if (!dueAt) return false;
    deferPendingReplan(
      familyId,
      babyId,
      Math.max(0, dueAt.getTime() - at.getTime()),
      routeDeadlineMs,
    );
    return true;
  };
  let prepared: Prepared;
  try {
    prepared = await prepare(familyId, babyId, deviceId);
  } catch (error) {
    if (error instanceof HttpError && error.code === "baby_not_found") return null;
    try {
      if (!(await restore())) {
        console.error("giving up on pending replan after retry failed to prepare", error);
      }
    } catch (restoreError) {
      console.error("failed to re-mark pending events after prepare failure", restoreError);
    }
    throw error;
  }
  if (blocker(prepared, "update_plan")) {
    await restore();
    return null;
  }
  if (prepared.context.state?.pendingFailures) {
    await resetPendingFailures(db, babyId);
  }
  return prepared;
}

const DECISION_CLEARING_TYPES = new Set([
  "sleep",
  "decision",
  "day_start",
  "feed_bottle",
  "feed_breast",
]);

/**
 * Whether logged events make the open decision card stale. A sleep card goes with a new sleep
 * state, an answer, or starting the day. A dream-feed card is not about sleep: a night waking
 * keeps it; a feed, an answer, or starting the day closes it.
 */
export function clearsOpenDecision(
  open: DecisionRecord | null | undefined,
  types: readonly string[],
): boolean {
  if (!open) return false;
  const isDreamFeed = open.point === "dream_feed" || open.id.endsWith(":dream_feed");
  const clearing = isDreamFeed
    ? ["feed_bottle", "feed_breast", "decision", "day_start"]
    : ["sleep", "decision", "day_start"];
  return types.some((type) => clearing.includes(type));
}

export interface PlanAfterEventsOutcome {
  /** True when a deleted event aborted an in-flight event turn and skipped its own re-plan. */
  cancelledInFlight: boolean;
  /** True when the aborted turn still has surviving events that will be re-queued on cancel. */
  hasSurvivingOnCancel: boolean;
  /** Revision pairs for each newly created event whose delete aborted an in-flight turn. */
  cancelledPairs: Array<{ createdRev: number; deleteRev: number }>;
  /** True when a committed single-event turn was rewound atomically via Zero-Token Tip-Snap. */
  tipSnapped: boolean;
}

const NO_IN_FLIGHT_CANCEL: PlanAfterEventsOutcome = {
  cancelledInFlight: false,
  hasSurvivingOnCancel: false,
  cancelledPairs: [],
  tipSnapped: false,
};

/**
 * Re-plans after events were stored (spec 5.4 "When to re-plan"), with the 20 s debounce: an
 * event outside the window re-plans at once, inside this request. Events inside the window
 * (or while a call is running) are noted, and one more call runs when the window ends.
 */
export async function planAfterEvents(
  familyId: string,
  babyId: string,
  deviceId: string | undefined,
  memberId: string | null,
  rawChanges: ChangedEvent[],
  sourceDevice?: string,
  options: { routeDeadlineMs?: number; beforeRev?: number | null } = {},
): Promise<PlanAfterEventsOutcome> {
  // Feed prep reminder decisions (Skip / Remind me in 10 min) are handled by the nudge pipeline
  // directly: they must incur zero planner cost and never clear an unrelated open decision card.
  const changes = rawChanges.filter(
    (change) =>
      !(change.event.type === "decision" && isFeedPrepDecisionPayload(change.event.payload)),
  );
  if (changes.length === 0) return NO_IN_FLIGHT_CANCEL;
  const routeDeadlineMs = options.routeDeadlineMs ?? performance.now() + ROUTE_MAX_DURATION_MS;
  const { db, now } = getDeps();
  const ready = await readiness(familyId, babyId, deviceId);
  if (!ready) return NO_IN_FLIGHT_CANCEL;

  // Evaluate atomic cross-instance in-flight Undo cancel AND committed Zero-Token Tip-Snap
  // serialized on `baby` + `planner_state` before any decision clearing or normal replanning.
  if (
    changes.length === 1 &&
    (changes[0]!.change === "deleted" || changes[0]!.change === "updated")
  ) {
    const singleChange = changes[0]!;
    const undoResult = await attemptUndoTipSnapOrInFlightCancel({
      db,
      familyId,
      babyId,
      change: singleChange,
      beforeRev: options.beforeRev ?? singleChange.beforeEvent?.rev ?? null,
      now: now(),
      deviceId,
      sourceDevice,
    });
    if (undoResult.kind === "tip_snapped") {
      return {
        cancelledInFlight: false,
        hasSurvivingOnCancel: false,
        cancelledPairs: [],
        tipSnapped: true,
      };
    }
    if (undoResult.kind === "in_flight_cancelled") {
      // Stop any same-instance OpenRouter streaming fast; `turn_generation` already guarantees
      // stale-write rejection at commit time so do NOT add to `skippedDeletedIds`.
      const running = activeEventTurns.get(babyId);
      if (running) {
        for (const active of running) {
          if (active.triggerIds.has(singleChange.event.id)) {
            active.controller.abort();
          }
        }
      }
      return {
        cancelledInFlight: true,
        hasSurvivingOnCancel: undoResult.hasSurvivingPending,
        cancelledPairs: [],
        tipSnapped: false,
      };
    }
  }

  // LUL-81: a bottle follow-up answer (or its Undo) that keeps taken >= half of offered, or a
  // repeat of an answer already planned, is a quiet fact: stored and pushed by the route, with
  // no model turn now. Decided inside the planner_state lock, where it also advances the plan's
  // logRev past the answer; with a call running or a re-plan pending it takes the normal path.
  if (
    changes.length === 1 &&
    changes[0]!.change === "updated" &&
    (await settleBottleFollowUp(db, babyId, changes[0]!.beforeEvent, changes[0]!.event, now()))
  ) {
    return NO_IN_FLIGHT_CANCEL;
  }

  // An Undo (deletion) of a newly logged event that is still pending or being planned right now
  // cancels that pending/in-flight turn and has no net change of its own.
  const deletedChanges = changes.filter((change) => change.change === "deleted");
  const cancelledNewIds = new Set<string>();
  let cancelledInFlight = false;
  let hasSurvivingOnCancel = false;
  const cancelledPairs: Array<{ createdRev: number; deleteRev: number }> = [];
  if (deletedChanges.length > 0) {
    const deletedIdSet = new Set(deletedChanges.map((change) => change.event.id));
    const running = activeEventTurns.get(babyId);
    if (running) {
      for (const active of running) {
        let hit = false;
        let cancelledNew = false;
        for (const change of deletedChanges) {
          if (!active.triggerIds.has(change.event.id)) continue;
          hit = true;
          const createdRev = active.createdRevs.get(change.event.id);
          if (createdRev !== undefined) {
            cancelledNewIds.add(change.event.id);
            active.skippedDeletedIds.add(change.event.id);
            cancelledPairs.push({ createdRev, deleteRev: change.event.rev });
            cancelledNew = true;
          }
        }
        if (hit) {
          active.controller.abort();
          if (cancelledNew) {
            cancelledInFlight = true;
            if (
              active.hasEmptyPendingSince ||
              [...active.candidateIds].some((id) => !deletedIdSet.has(id))
            ) {
              hasSurvivingOnCancel = true;
            }
          }
        }
      }
    }
    const pendingState = await readState(db, babyId);
    // Only drop newly logged events from a normal debounced batch (`retryAfter === null`).
    // When `retryAfter` is set, the earlier turn already saved a shifted plan (which may have
    // linked a sleep row), so deleting that event must still run a re-plan to undo its effect.
    if (pendingState && pendingState.pendingEventIds.length > 0 && !pendingState.retryAfter) {
      const pendingSet = new Set(pendingState.pendingEventIds);
      const lastCallMs = pendingState.lastCallAt?.getTime() ?? null;
      const pendingNewToDrop = deletedChanges
        .filter(
          (change) =>
            pendingSet.has(change.event.id) &&
            (lastCallMs === null || change.event.createdAt.getTime() >= lastCallMs),
        )
        .map((change) => change.event.id);
      for (const id of await removePending(db, babyId, pendingNewToDrop)) {
        cancelledNewIds.add(id);
      }
    }
  }
  const effective = changes.filter(
    (change) => !(change.change === "deleted" && cancelledNewIds.has(change.event.id)),
  );
  if (effective.length === 0) {
    return { cancelledInFlight, hasSurvivingOnCancel, cancelledPairs, tipSnapped: false };
  }

  let preDecisionCleared: DecisionRecord | null | undefined;
  if (effective.some((change) => DECISION_CLEARING_TYPES.has(change.event.type))) {
    const open = ((await readState(db, babyId))?.decision ?? null) as DecisionRecord | null;
    if (
      clearsOpenDecision(
        open,
        effective.map((change) => change.event.type),
      )
    ) {
      preDecisionCleared = open;
      await saveStatus(db, babyId, { decision: null });
    }
  }
  if (blockerOf(ready, "update_plan")) return NO_IN_FLIGHT_CANCEL;

  const eventIds = effective.map((change) => change.event.id);
  const liveTriggerIds = effective
    .filter((change) => change.change !== "deleted")
    .map((change) => change.event.id);
  const createdTriggerRevs = new Map(
    effective
      .filter((change) => change.change === "created")
      .map((change) => [change.event.id, change.event.rev] as const),
  );
  const soleChange = effective.length === 1 ? effective[0]! : undefined;
  const solePreEventFingerprint =
    soleChange?.change === "updated" && soleChange.beforeEvent
      ? canonicalEventFingerprint(soleChange.beforeEvent)
      : undefined;
  const singleActiveTrigger =
    soleChange &&
    (soleChange.change === "created" ||
      (soleChange.change === "updated" && solePreEventFingerprint !== undefined))
      ? {
          eventId: soleChange.event.id,
          mode: soleChange.change,
          preEventFingerprint: solePreEventFingerprint ?? null,
        }
      : undefined;
  // Claim first (atomically capturing any cleared pending batch), then read the plan and log.
  const at = now();
  const claim = await claimCall(db, babyId, at, false, {
    resetRetry: true,
    activeTrigger: singleActiveTrigger,
  });
  if (!claim.claimed) {
    const dueAt = await markPending(db, babyId, eventIds, at);
    if (dueAt) {
      deferPendingReplan(
        familyId,
        babyId,
        Math.max(0, dueAt.getTime() - at.getTime()),
        routeDeadlineMs,
      );
    }
    return NO_IN_FLIGHT_CANCEL;
  }
  const clearedPending = {
    pendingIds: claim.clearedPendingIds,
    pendingSince: claim.clearedPendingSince,
    pendingReason: claim.clearedPendingReason,
    claimAt: at,
  };
  const noPriorPending =
    claim.clearedPendingIds.length === 0 &&
    claim.clearedPendingSince === null &&
    claim.clearedPendingReason === null;
  const undoCandidate: UndoCheckpointCandidate | undefined =
    singleActiveTrigger && noPriorPending
      ? {
          triggerEventId: singleActiveTrigger.eventId,
          triggerMode: singleActiveTrigger.mode,
          ...(solePreEventFingerprint !== undefined
            ? { preEventFingerprint: solePreEventFingerprint }
            : {}),
          ...(singleActiveTrigger.mode === "updated" && soleChange?.beforeEvent
            ? { prePlannedRow: soleChange.beforeEvent.plannedRow ?? null }
            : {}),
          ...(preDecisionCleared !== undefined ? { preDecisionCleared } : {}),
          preLastCallAt: claim.previousLastCallAt,
        }
      : undefined;
  const claimedEventIds = [...new Set([...clearedPending.pendingIds, ...eventIds])];
  let abortedBeforeTurn = false;
  const activeResult = await withLease(babyId, true, () =>
    withActiveEventTurn(babyId, liveTriggerIds, createdTriggerRevs, clearedPending, async (signal) => {
      const prepared = await prepareClaimed(
        familyId,
        babyId,
        deviceId,
        claimedEventIds,
        at,
        routeDeadlineMs,
        clearedPending.pendingReason,
      );
      if (!prepared) return null;
      if (signal.aborted) {
        abortedBeforeTurn = true;
        return null;
      }
      return eventTurn(prepared, effective, memberId, {
        signal,
        cancelIfDeleted: liveTriggerIds,
        claimedGeneration: undoCandidate ? claim.claimedGeneration : undefined,
        claimedAt: at,
        undoCandidate,
        sourceDevice,
        sourceDeviceId: deviceId,
        ...(clearedPending.pendingReason
          ? { extraTriggerText: profileTriggerText(clearedPending.pendingReason) }
          : {}),
      });
    }),
  );
  const turn = activeResult.value;
  if (abortedBeforeTurn || turn?.cancelled) {
    await afterCancelledEventTurn(
      familyId,
      babyId,
      liveTriggerIds,
      clearedPending,
      routeDeadlineMs,
      singleActiveTrigger?.mode === "updated" && solePreEventFingerprint !== undefined
        ? { eventId: singleActiveTrigger.eventId, preEventFingerprint: solePreEventFingerprint }
        : undefined,
    );
    return NO_IN_FLIGHT_CANCEL;
  }
  if (!turn) return NO_IN_FLIGHT_CANCEL;
  await afterTurn(familyId, babyId, turn, {
    plan: true,
    eventIds: claimedEventIds,
    pendingReason: clearedPending.pendingReason,
    routeDeadlineMs,
  });
  await scheduleLateUndoReplan(
    familyId,
    babyId,
    activeResult.aborted,
    activeResult.skippedDeletedIds,
    routeDeadlineMs,
  );
  // Events that arrived while this call ran wait for the end of the window (skip backoff retries).
  const state = await readState(db, babyId);
  if (state?.pendingSince && !state.retryAfter) {
    deferPendingReplan(familyId, babyId, DEBOUNCE_MS, routeDeadlineMs);
  }
  return NO_IN_FLIGHT_CANCEL;
}

/**
 * The one call at the end of a debounce window, for the events that arrived inside it. Does
 * nothing when the baby is gone, the window is still open, a call is running, nothing is
 * waiting, or too little time remains in the enclosing route invocation (`routeDeadlineMs`)
 * to run a model call safely (leaving `pending_since` intact for the next `/sync` or `/plan`).
 */
export async function runPendingReplan(
  familyId: string,
  babyId: string,
  options: { routeDeadlineMs?: number } = {},
): Promise<boolean> {
  const { db, now } = getDeps();
  const ready = await readiness(familyId, babyId);
  if (!ready) return false;
  const resolvedBabyId = ready.babyId;
  const state = await readState(db, resolvedBabyId);
  const at = now();
  const dueAt = replanDueAt(state, at);
  if (!state?.pendingSince || !dueAt || dueAt.getTime() > at.getTime()) return false;
  if (blockerOf(ready, "update_plan")) {
    // Nothing can plan for this family now (no key, no tools): do not leave the mark behind.
    await clearPending(db, resolvedBabyId);
    return false;
  }

  // Respect the enclosing route's maxDuration: if less than MIN_DEFERRED_BUDGET_MS remains
  // after leaving DEFERRED_SAFETY_MARGIN_MS, do not claim — leave pending_since for the next
  // /api/sync or /api/plan so Vercel never kills the call after pending_event_ids was cleared.
  const available = availableRouteBudgetMs(options.routeDeadlineMs);
  if (available !== undefined && available < MIN_DEFERRED_BUDGET_MS) {
    console.warn("skipping deferred replan: insufficient route budget", {
      availableBudgetMs: Math.round(available),
    });
    return false;
  }
  const budgetMs =
    available === undefined ? undefined : Math.min(CHAT_TIMEOUT_MS, Math.max(0, available));

  // Claim first (atomically capturing the cleared pending batch), then read the plan and log.
  const claim = await claimCall(db, resolvedBabyId, at, false);
  if (!claim.claimed) {
    // A call is still running: look again when it must be over (if the route still has budget).
    const current = await readState(db, resolvedBabyId);
    if (
      current?.pendingSince &&
      !current.retryAfter &&
      current.leaseUntil &&
      current.leaseUntil.getTime() > at.getTime()
    ) {
      deferPendingReplan(familyId, resolvedBabyId, DEBOUNCE_MS, options.routeDeadlineMs);
    }
    return false;
  }
  const previousLastCallMs = claim.previousLastCallAt?.getTime() ?? null;
  const pendingIds = new Set(claim.clearedPendingIds);
  const pendingReason = claim.clearedPendingReason;
  const clearedPending = {
    pendingIds: claim.clearedPendingIds,
    pendingSince: claim.clearedPendingSince,
    pendingReason,
    claimAt: at,
  };
  let liveTriggerIds: string[] = [];
  let abortedBeforeTurn = false;
  let activeMeta: { aborted: boolean; skippedDeletedIds: string[] } = {
    aborted: false,
    skippedDeletedIds: [],
  };
  const turn = await withLease(resolvedBabyId, true, async () => {
    const prepared = await prepareClaimed(
      familyId,
      resolvedBabyId,
      undefined,
      [...pendingIds],
      at,
      options.routeDeadlineMs,
      pendingReason,
    );
    if (!prepared) return null;
    const liveIds = new Set(prepared.context.events.map((row) => row.id));
    const liveChanges: ChangedEvent[] = prepared.context.events
      .filter((row) => pendingIds.has(row.id))
      .map((row) => ({ event: row, change: "created" as const }));
    const missingIds = [...pendingIds].filter((id) => !liveIds.has(id));
    const deletedChanges: ChangedEvent[] =
      missingIds.length > 0
        ? (
            await db
              .select()
              .from(event)
              .where(
                and(
                  eq(event.babyId, resolvedBabyId),
                  inArray(event.id, missingIds),
                  isNotNull(event.deletedAt),
                ),
              )
          ).map((row) => ({ event: row, change: "deleted" as const }))
        : [];
    const changes = [...liveChanges, ...deletedChanges];
    liveTriggerIds = liveChanges.map((change) => change.event.id);
    const createdTriggerRevs = new Map(
      liveChanges
        .filter(
          (change) =>
            previousLastCallMs === null || change.event.createdAt.getTime() >= previousLastCallMs,
        )
        .map((change) => [change.event.id, change.event.rev] as const),
    );
    if (changes.length > 0) {
      const result = await withActiveEventTurn(
        resolvedBabyId,
        liveTriggerIds,
        createdTriggerRevs,
        clearedPending,
        async (signal) => {
          if (signal.aborted) {
            abortedBeforeTurn = true;
            return null;
          }
          return eventTurn(prepared, changes, null, {
            signal,
            cancelIfDeleted: liveTriggerIds,
            claimedAt: at,
            budgetMs,
            ...(pendingReason ? { extraTriggerText: profileTriggerText(pendingReason) } : {}),
          });
        },
      );
      activeMeta = { aborted: result.aborted, skippedDeletedIds: result.skippedDeletedIds };
      return result.value;
    }
    return runTurn(prepared, {
      purpose: "plan",
      reason: pendingReason ? { kind: "profile" } : { kind: "event", eventIds: [...pendingIds] },
      opening: {
        from: "server",
        text: pendingReason
          ? profileTriggerText(pendingReason)
          : "The log or the profile changed since your last plan. Update the plan if it changes.",
      },
      memberId: null,
      fallback: true,
      claimedAt: at,
      budgetMs,
    });
  });
  if (abortedBeforeTurn || turn?.cancelled) {
    await afterCancelledEventTurn(
      familyId,
      resolvedBabyId,
      liveTriggerIds,
      clearedPending,
      options.routeDeadlineMs,
    );
    return false;
  }
  if (!turn) return false;
  await afterTurn(familyId, resolvedBabyId, turn, {
    plan: true,
    eventIds: [...pendingIds],
    pendingReason,
    routeDeadlineMs: options.routeDeadlineMs,
  });
  await scheduleLateUndoReplan(
    familyId,
    resolvedBabyId,
    activeMeta.aborted,
    activeMeta.skippedDeletedIds,
    options.routeDeadlineMs,
  );
  return true;
}

export interface EventWritePlanResult {
  update: ReturnType<typeof updateJson> | undefined;
  replanPending: boolean;
}

/**
 * Like `planAfterEventsSafely`, and also reports whether a follow-up re-plan is pending
 * (`replanPending`) — used by `PATCH` and `DELETE /api/events/:id` so the app can apply the
 * same rule to edits and deletes, and distinguish an Undo that cancelled the turn cleanly
 * (`replanPending: false`, previous plan stands) from a debounced edit, a late Undo, or a
 * deletion of an older event whose re-plan is still pending (`replanPending: true`).
 */
export async function planAfterEventChange(
  familyId: string,
  babyId: string,
  deviceId: string | undefined,
  memberId: string | null,
  changes: ChangedEvent[],
  options: { sourceDevice?: string; beforeRev?: number | null; afterRev?: number } = {},
): Promise<EventWritePlanResult> {
  const routeDeadlineMs = performance.now() + ROUTE_MAX_DURATION_MS;
  let outcome: PlanAfterEventsOutcome = NO_IN_FLIGHT_CANCEL;
  try {
    outcome = await planAfterEvents(
      familyId,
      babyId,
      deviceId,
      memberId,
      changes,
      options.sourceDevice,
      { routeDeadlineMs, beforeRev: options.beforeRev },
    );
  } catch (error) {
    if (error instanceof HttpError && error.status === 401) throw error;
    console.error("the planner failed after an event write", error);
  }
  let update: ReturnType<typeof updateJson> | undefined;
  try {
    update = await currentUpdate(familyId, babyId, deviceId, options.sourceDevice, {
      routeDeadlineMs,
    });
  } catch (error) {
    if (error instanceof HttpError && error.status === 401) throw error;
    if (error instanceof HttpError && error.code === "baby_not_found") {
      return { update: undefined, replanPending: false };
    }
    console.error("the plan could not be read after an event write", error);
    return { update: undefined, replanPending: false };
  }
  if (outcome.tipSnapped) {
    if (update.replanAt !== undefined) {
      const { replanAt: _omitted, ...rest } = update;
      return { update: rest, replanPending: false };
    }
    return { update, replanPending: false };
  }
  if (!outcome.cancelledInFlight) {
    return { update, replanPending: Boolean(update.replanAt) };
  }
  // An in-flight turn was aborted and may still hold its lease for a few ms while unwinding.
  // A follow-up re-plan is pending iff:
  // 1. another pending batch is already queued in `planner_state`,
  // 2. the aborted turn has surviving trigger/cleared events that `afterCancelledEventTurn` will
  //    re-queue, or
  // 3. the aborted turn had already committed a plan that saw the undone event (`beforeRev`)
  //    before this delete (`afterRev`), so `scheduleLateUndoReplan` will queue a follow-up.
  const state = await readState(getDeps().db, babyId);
  const planLogRev = update.plan?.logRev;
  const sawUndoneEvent =
    planLogRev !== undefined &&
    ((options.beforeRev != null &&
      options.afterRev !== undefined &&
      planLogRev >= options.beforeRev &&
      planLogRev < options.afterRev) ||
      outcome.cancelledPairs.some(
        ({ createdRev, deleteRev }) => planLogRev >= createdRev && planLogRev < deleteRev,
      ));
  const replanPending =
    Boolean(state?.pendingSince) || outcome.hasSurvivingOnCancel || sawUndoneEvent;
  if (!replanPending && update.replanAt !== undefined) {
    // Strip the momentary `replanAt` caused by the aborting turn's still-unwinding lease so the
    // app does not poll for a plan that was just cancelled.
    const { replanAt: _omitted, ...rest } = update;
    return { update: rest, replanPending: false };
  }
  return { update, replanPending };
}

/**
 * For the routes that store events: the events are stored already, so a failure of the
 * planner must not turn the answer into an error. It is logged, and the app gets the plan
 * that is in force.
 */
export async function planAfterEventsSafely(
  familyId: string,
  babyId: string,
  deviceId: string | undefined,
  memberId: string | null,
  changes: ChangedEvent[],
  sourceDevice?: string,
): Promise<ReturnType<typeof updateJson> | undefined> {
  const routeDeadlineMs = performance.now() + ROUTE_MAX_DURATION_MS;
  try {
    await planAfterEvents(familyId, babyId, deviceId, memberId, changes, sourceDevice, {
      routeDeadlineMs,
    });
  } catch (error) {
    if (error instanceof HttpError && error.status === 401) throw error;
    console.error("the planner failed after an event write", error);
  }
  try {
    return await currentUpdate(familyId, babyId, deviceId, sourceDevice, { routeDeadlineMs });
  } catch (error) {
    if (error instanceof HttpError && error.status === 401) throw error;
    if (error instanceof HttpError && error.code === "baby_not_found") return undefined;
    console.error("the plan could not be read after an event write", error);
    return undefined;
  }
}

/**
 * Marks a profile-driven re-plan (such as toggling `baby.dreamFeed`) pending with `reason` and
 * schedules a deferred `runPendingReplan` respecting the 20 s debounce, active lease, route
 * deadline (#157), and automatic retry rules (#162). Returns the ISO `replanAt` timestamp for
 * the caller's response (so the app shows the planning light), or `undefined` when the baby has
 * no plan yet or cannot plan right now.
 */
export async function scheduleProfileReplan(
  familyId: string,
  babyId: string,
  deviceId: string | undefined,
  reason: string,
  options: { routeDeadlineMs?: number } = {},
): Promise<string | undefined> {
  const routeDeadlineMs = options.routeDeadlineMs ?? performance.now() + ROUTE_MAX_DURATION_MS;
  try {
    const { db, now } = getDeps();
    const ready = await readiness(familyId, babyId, deviceId);
    if (!ready || blockerOf(ready, "update_plan")) return undefined;

    const existingPlan = await latestPlanRow(db, babyId);
    if (!existingPlan) {
      const priorState = await readState(db, babyId);
      if (!priorState?.pendingSince) return undefined;
    }

    const at = now();
    const dueAt = await markPending(db, babyId, [], at, { reason });
    if (!dueAt) return undefined;

    const state = await readState(db, babyId);
    const leaseActive =
      state?.leaseUntil !== null &&
      state?.leaseUntil !== undefined &&
      state.leaseUntil.getTime() > at.getTime();
    if (!leaseActive) {
      deferPendingReplan(
        familyId,
        babyId,
        Math.max(0, dueAt.getTime() - at.getTime()),
        routeDeadlineMs,
      );
    }
    return (nextPlanAt(state, at) ?? dueAt).toISOString();
  } catch (error) {
    if (error instanceof HttpError && error.status === 401) throw error;
    console.error("could not schedule profile replan", error);
    return undefined;
  }
}

/* ---- What the app reads ------------------------------------------------------------------- */

/**
 * The current `update`. A pull at or after the end of a debounce window runs the waiting
 * call first, so the app can simply pull at `replanAt`.
 */
export async function currentUpdate(
  familyId: string,
  babyId: string,
  deviceId?: string,
  sourceDevice?: string,
  options: { routeDeadlineMs?: number } = {},
) {
  const routeDeadlineMs = options.routeDeadlineMs ?? performance.now() + ROUTE_MAX_DURATION_MS;
  const { db, now } = getDeps();
  let context = await loadContext(db, familyId, now(), babyId);
  const dueAt = replanDueAt(context.state, context.now);
  if (dueAt && dueAt.getTime() <= context.now.getTime()) {
    let reload = false;
    try {
      reload = await runPendingReplan(familyId, babyId, { routeDeadlineMs });
    } catch (error) {
      if (error instanceof HttpError && error.status === 401) throw error;
      console.error("the pending replan failed during a plan read", error);
      reload = true;
    }
    if (reload) {
      try {
        context = await loadContext(db, familyId, now(), babyId);
      } catch (reloadError) {
        console.error("could not reload plan context after pending replan", reloadError);
      }
    }
  }
  // The night does not wait for a turn: it opens and closes by the clock on a read too.
  return updateJson(await settleNight(db, familyId, context, deviceId, sourceDevice));
}

/* ---- Chat --------------------------------------------------------------------------------- */

export interface ChatTurnJson {
  messages: ChatMessageJson[];
  update: ReturnType<typeof updateJson>;
  events?: ReturnType<typeof eventJson>[];
  suggestion?: string | null;
}

async function chatTurnJson(
  familyId: string,
  babyId: string,
  turn: { rows: ChatRow[]; events: EventRow[] } | null,
  options?: { suppressSuggestion?: boolean; hourCycle?: HourCycle },
): Promise<ChatTurnJson> {
  const { db, now } = getDeps();
  const messages = turn ? await toChatJson(db, turn.rows, now(), options?.hourCycle) : [];
  const suggestion = options?.suppressSuggestion
    ? null
    : ([...messages].reverse().find((message) => typeof message.suggestion === "string")
        ?.suggestion ?? DEFAULT_CHAT_SUGGESTION);
  return {
    // The app already shows the parent's own words.
    messages: messages.filter((message) => message.kind !== "parent"),
    update: updateJson(await loadContext(db, familyId, now(), babyId)),
    ...(turn && turn.events.length > 0 ? { events: turn.events.map(eventJson) } : {}),
    suggestion,
  };
}

/** Checks that a baby exists, has active entitlement (and BYOK key if needed), and is within caps before starting a streamed chat turn. */
export async function assertChatReady(
  familyId: string,
  babyId: string,
  deviceId: string,
): Promise<void> {
  const { db, now } = getDeps();
  const ready = await readiness(familyId, babyId, deviceId);
  if (!ready) throw babyNotFound();
  if (!ready.entitlement.isActive) throw needs.subscription();
  if (usesByokExecution(ready.entitlement, ready.preferByok) && !ready.hasKey) throw needs.key();
  const at = now();
  // Optional BYOK on Standard / Pro runs on the family's key: no managed step-down applies.
  const effectiveManaged = isManagedTier(ready.entitlement.tier) && !ready.preferByok;
  const steppedDown = effectiveManaged
    ? await isManagedSteppedDown(db, familyId, ready.entitlement, at)
    : false;
  await enforceLlmCaps(db, {
    familyId,
    entitlement: ready.entitlement,
    billingMode: effectiveManaged ? "managed" : "byok",
    purpose: "chat",
    steppedDown,
    now: at,
  });
}

/** A turn the parent started: a chat message, or the answers that finish a question set. */
async function parentTurn(
  familyId: string,
  babyId: string,
  deviceId: string,
  input: Pick<
    TurnInput,
    | "purpose"
    | "reason"
    | "instruction"
    | "sourceDevice"
    | "onStreamEvent"
    | "hourCycle"
    | "safetyOrigin"
    | "openSleepAsk"
  > & {
    text: string;
    memberId: string;
  },
): Promise<TurnResult> {
  const routeDeadlineMs = performance.now() + ROUTE_MAX_DURATION_MS;
  const { db, now } = getDeps();
  // Refuse before claiming; then claim first and read the log after (see `forcedReplan`).
  // The pending mark stays: this turn may only say "you're welcome", and an event that is
  // waiting for its re-plan must still get it.
  const ready = await readiness(familyId, babyId, deviceId);
  if (!ready) throw babyNotFound();
  if (!ready.entitlement.isActive) throw needs.subscription();
  if (usesByokExecution(ready.entitlement, ready.preferByok) && !ready.hasKey) throw needs.key();
  const babyRow = { id: ready.babyId };
  const { claimed } = await claimCall(db, babyRow.id, now(), true, {
    keepPending: true,
  });
  const { turn, canPlan } = await withLease(babyRow.id, claimed, async () => {
    const prepared = await prepare(familyId, babyRow.id, deviceId);
    if (!prepared.entitlement.isActive) throw needs.subscription();
    if (usesByokExecution(prepared.entitlement, prepared.preferByok) && prepared.key === undefined) {
      throw needs.key();
    }
    const turn = await runTurn(prepared, {
      purpose: input.purpose,
      reason: input.reason,
      opening: { from: "parent", text: input.text },
      safetyOrigin: input.safetyOrigin,
      instruction: input.instruction,
      memberId: input.memberId,
      sourceDevice: input.sourceDevice,
      sourceDeviceId: deviceId,
      fallback: false,
      onStreamEvent: input.onStreamEvent,
      hourCycle: input.hourCycle,
      openSleepAsk: input.openSleepAsk,
    });
    return { turn, canPlan: blocker(prepared, "update_plan") === undefined };
  });
  if (!turn.cancelled) {
    await afterTurn(familyId, babyRow.id, turn, {
      chat: input.purpose === "chat",
      canPlan,
      routeDeadlineMs,
    });
    // When this turn saved a plan, `onPlanSaved` already scheduled the sync push.
    if (!turn.plan && turn.rows.length > 0) {
      scheduleSyncPush(familyId, {
        excludeDevice: input.sourceDevice,
        excludeDeviceId: deviceId,
        babyIds: [babyRow.id],
      });
    }
  }
  return turn;
}

/** `POST /api/chat`: a parent message. The model answers in the same thread and may use tools. */
export async function chatTurn(
  familyId: string,
  babyId: string,
  deviceId: string,
  memberId: string,
  text: string,
  sourceDevice?: string,
  /** `hourCycle`: the app's 12/24-hour setting, for the receipts (LUL-93) and the reply (LUL-120). */
  options?: {
    onStreamEvent?: (event: ChatStreamEvent) => void;
    hourCycle?: HourCycle;
    /** `X-Lull-Caps: open-sleep-ask` came with the chat request (LUL-112). */
    openSleepAsk?: boolean;
  },
): Promise<ChatTurnJson> {
  const turn = await parentTurn(familyId, babyId, deviceId, {
    purpose: "chat",
    reason: { kind: "chat" },
    safetyOrigin: "chat",
    text,
    memberId,
    sourceDevice,
    onStreamEvent: options?.onStreamEvent,
    hourCycle: options?.hourCycle,
    openSleepAsk: options?.openSleepAsk,
  });
  return chatTurnJson(familyId, babyId, turn, {
    suppressSuggestion: needsParentSupport(text),
    hourCycle: options?.hourCycle,
  });
}

/* ---- Questions ---------------------------------------------------------------------------- */

/** `POST /api/onboarding/questions`: three to six questions for this baby, from one model call. */
export async function onboardingQuestions(
  familyId: string,
  babyId: string,
  deviceId: string,
  memberId: string,
) {
  const { now } = getDeps();
  const prepared = await prepare(familyId, babyId, deviceId);
  const blocked = blocker(prepared, "ask_question");
  if (blocked) throw blocked;

  const open = prepared.context.question;
  if (open && open.purpose === "onboarding") {
    const same = questionJson(open, now());
    if (same) return { question: same };
  }
  const turn = await runTurn(prepared, {
    purpose: "onboarding_questions",
    reason: { kind: "onboarding" },
    opening: { from: "server", text: "Ask your first questions now." },
    instruction: ONBOARDING_QUESTIONS_PROMPT,
    memberId,
    fallback: false,
  });
  const asked = turn.question ? questionJson(turn.question, now()) : undefined;
  if (!asked) {
    throw new HttpError(
      503,
      "model_unavailable",
      "The model gave no questions. Skip them and go on.",
    );
  }
  return { question: asked };
}

/**
 * `POST /api/questions/:id/answers`.
 *
 * Each answer is a parent turn in the conversation, stored as it arrives: an unfinished set
 * that expires has still told the model what the parent said. An answer that matches an
 * escalation rule (fever, not feeding, fewer wet diapers, hard to wake) shows the "call your
 * doctor" line in the same answer, whether or not the set is finished (spec 5.7.1).
 *
 * When the set is done and at least one item was answered, the model gets the answers: it
 * saves facts, logs a status and re-plans as the answers say.
 */
export async function answerQuestion(
  familyId: string,
  babyId: string,
  deviceId: string,
  memberId: string,
  setId: string,
  answers: QuestionAnswer[],
  sourceDevice?: string,
  /** Where the app shows the question this answers: `X-Lull-Surface` (LUL-86); an app that does not say is Home. */
  surface?: Exclude<SafetyOrigin, "onboarding">,
  /** The app's 12/24-hour setting, for the receipts of the turn (LUL-93). */
  hourCycle?: HourCycle,
): Promise<ChatTurnJson> {
  const { db, now } = getDeps();
  const prepared = await prepare(familyId, babyId, deviceId);
  let outcome;
  try {
    outcome = await applyAnswers(db, babyId, setId, answers, memberId, now());
  } catch (error) {
    if (error instanceof HttpError && error.code === "question_closed") {
      await openQuestion(db, babyId, now());
      throw new HttpError(error.status, error.code, error.message, {
        update: updateJson(await loadContext(db, familyId, now(), babyId)),
      });
    }
    throw error;
  }
  // Nothing new: the items of this request were answered before.
  if (outcome.lines.length === 0) return chatTurnJson(familyId, babyId, null, { hourCycle });
  const said = outcome.lines.join("\n");
  const parentSupport = needsParentSupport(said);
  const set: QuestionRow = outcome.set;
  const onboarding = set.purpose === "onboarding";
  const safetyOrigin: SafetyOrigin = onboarding ? "onboarding" : (surface ?? "home");

  const persistAnswersWithoutModel = async (): Promise<ChatTurnJson> => {
    const at = now();
    const previousParent = await latestParentMessage(db, babyId);
    const doctorContext = { previousParent, now: at };
    const rows = await insertChatRows(
      db,
      babyId,
      [
        { kind: "parent", visible: true, content: { text: said }, memberId },
        ...(parentSupport
          ? [
              {
                kind: "model_text" as const,
                visible: true,
                content: {
                  text: parentSupportLine(),
                  safety: "doctor",
                  byServer: true,
                  origin: safetyOrigin,
                },
              },
            ]
          : []),
        ...(needsDoctor(said, doctorAgeDays(prepared.context.age), doctorContext)
          ? [
              {
                kind: "model_text" as const,
                visible: true,
                content: {
                  text: doctorLine(
                    said,
                    doctorAgeDays(prepared.context.age),
                    prepared.context.baby,
                    doctorContext,
                  ),
                  safety: "doctor",
                  byServer: true,
                  origin: safetyOrigin,
                },
              },
            ]
          : []),
      ],
      at,
    );
    await invalidateUndoCheckpoint(db, babyId);
    if (rows.length > 0 || outcome.dreamFeedUpdated !== undefined) {
      scheduleSyncPush(familyId, {
        excludeDevice: sourceDevice,
        excludeDeviceId: deviceId,
        babyIds: [babyId],
        ...(outcome.dreamFeedUpdated !== undefined ? { babiesChanged: true } : {}),
      });
    }
    return chatTurnJson(familyId, babyId, { rows, events: [] }, { suppressSuggestion: parentSupport, hourCycle });
  };

  const canCallModel =
    prepared.entitlement.isActive &&
    (!usesByokExecution(prepared.entitlement, prepared.preferByok) || prepared.key !== undefined);
  if (!outcome.done || !outcome.anyAnswered || !canCallModel) {
    return persistAnswersWithoutModel();
  }

  const all = `All answers of this set:\n${answeredLines(set).join("\n")}`;
  let turn: TurnResult;
  try {
    turn = await parentTurn(familyId, babyId, deviceId, {
      purpose: onboarding ? "onboarding_answers" : "chat",
      reason: { kind: "answers", questionId: set.id },
      safetyOrigin,
      text: said,
      instruction:
        (onboarding
          ? ONBOARDING_ANSWERS_PROMPT
          : "The parent has finished answering your questions. Act on the answers now: save " +
            "lasting facts, log or edit events when the answer tells you what happened (for " +
            "example, logging a settled event or ending a sleep after a stir), log a status if " +
            "this was a teething or unwell check-in, and update the plan if it changes.") + `\n\n${all}`,
      memberId,
      sourceDevice,
    });
  } catch (error) {
    // applyAnswers() already marked the question done: if a billing/rate-limit/availability gate
    // blocks the follow-up model turn, still persist the parent's answers and any safety doctorLine.
    if (error instanceof HttpError && [402, 409, 429, 503].includes(error.status)) {
      return persistAnswersWithoutModel();
    }
    throw error;
  }
  if (outcome.dreamFeedUpdated !== undefined) {
    scheduleSyncPush(familyId, {
      excludeDevice: sourceDevice,
      excludeDeviceId: deviceId,
      babyIds: [babyId],
      babiesChanged: true,
    });
  }
  return chatTurnJson(familyId, babyId, turn, { suppressSuggestion: parentSupport, hourCycle });
}
