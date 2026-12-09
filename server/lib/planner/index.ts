/**
 * The planner (spec 5.4): when to call the model, and what the routes and the nudges code
 * get back.
 *
 * For the nudges code: `replan`, `onPlanSaved` and the types below are the interface.
 */
import { toChatJson, type ChatMessageJson } from "../chat/store";
import { compactIfNeeded } from "../chat/compact";
import { getDeps } from "../deps";
import type { UpsertResult } from "../events/store";
import { HttpError } from "../http";
import {
  answeredLines,
  applyAnswers,
  openQuestion,
  questionJson,
  type QuestionRow,
} from "../questions";
import { eventJson, type EventRow } from "../serialize";
import { clock, duration, minutesBetween } from "../time";
import { describeEvent } from "../tools/handlers";
import { supportedTools } from "../tools/registry";
import type { ToolName } from "../tools/schemas";

import { loadContext } from "./context";
import { latestPlanRow, ladderStep, toSavedPlan } from "./plans";
import { ONBOARDING_ANSWERS_PROMPT, ONBOARDING_QUESTIONS_PROMPT } from "./prompt";
import {
  claimCall,
  DEBOUNCE_MS,
  markPending,
  readState,
  releaseCall,
  replanDueAt,
  saveStatus,
} from "./state";
import { isNightSleep } from "./summaries";
import { prepare, runTurn, type Prepared, type TurnInput, type TurnResult } from "./turn";
import type { PlanRow, QuestionAnswer, ReplanReason, ReplanResult } from "./types";
import { updateJson } from "./update";

export { onPlanSaved } from "./hooks";
export type * from "./types";

/* ---- What must be in place before the model is called ------------------------------------- */

const needs = {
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
  if (prepared.key === undefined) return needs.key();
  if (!prepared.context.baby.birthDate) return needs.birthDate();
  if (!supportedTools(prepared.manifest).includes(tool)) return needs.tool(tool);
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

/** After a turn: a call waiting in the debounce window, and old chat turns to fold away. */
function afterTurn(familyId: string): void {
  const { defer } = getDeps();
  defer(() => compactIfNeeded(familyId), 0);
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
  chat: "The parent changed facts in chat. Update the plan if it changes.",
  answers: "The parent answered your questions. Update the plan if it changes.",
  morning: "Good morning. Sum up the night in one line, then plan the whole day.",
  onboarding:
    "This is the first plan for this baby. The parent has logged what happened today. Plan the " +
    "rest of the day and the night, and give the next sleep its put-down zone.",
  manual: "The parent asked for a fresh plan. Plan the rest of the day and the night.",
};

/**
 * Runs the planner now, without the debounce. Used by the hard-limit job of the nudges code,
 * by `POST /api/plan` and by the trailing call of the debounce window.
 *
 * A model failure never throws: the last plan is time-shifted and the outcome is "shifted".
 * With no key, no birth date or no `update_plan@1` in the manifest nothing is called and the
 * outcome is "unchanged".
 */
export async function replan(familyId: string, reason: ReplanReason): Promise<ReplanResult> {
  const result = await forcedReplan(familyId, reason, undefined, { strict: false });
  return { plan: result.plan, outcome: result.outcome };
}

async function forcedReplan(
  familyId: string,
  reason: ReplanReason,
  deviceId: string | undefined,
  options: {
    strict: boolean;
    opening?: string;
    shiftBy?: EventRow | null;
    memberId?: string | null;
  },
): Promise<ReplanResult> {
  const { db, now } = getDeps();
  const prepared = await prepare(familyId, deviceId);
  const blocked = blocker(prepared, "update_plan");
  if (blocked) {
    if (options.strict) throw blocked;
    const row = prepared.context.plan;
    return { plan: row ? await toSavedPlan(db, row, familyId, now()) : null, outcome: "unchanged" };
  }
  const { context } = prepared;
  const claimed = await claimCall(db, context.baby.id, context.now, true);
  const opening =
    options.opening ??
    (reason.kind === "hard_limit"
      ? hardLimitText(reason, context.timeZone)
      : reason.kind === "event"
        ? "Events were logged. Update the plan if it changes."
        : TRIGGER_TEXT[reason.kind]);
  const turn = await withLease(context.baby.id, claimed, () =>
    runTurn(prepared, {
      purpose: "plan",
      reason,
      opening: { from: "server", text: opening },
      memberId: options.memberId ?? null,
      shiftBy: options.shiftBy ?? null,
      fallback: true,
    }),
  );
  afterTurn(familyId);
  if (turn.plan) return { plan: turn.plan, outcome: turn.planOutcome };
  const row = await latestPlanRow(db, context.baby.id);
  return { plan: row ? await toSavedPlan(db, row, familyId, now()) : null, outcome: "unchanged" };
}

/** `POST /api/plan`: a plan now, for the end of onboarding or a parent who asks. */
export async function replanNow(
  familyId: string,
  deviceId: string,
  memberId: string,
  kind: "onboarding" | "manual",
) {
  await forcedReplan(familyId, { kind }, deviceId, { strict: true, memberId });
  return currentUpdate(familyId);
}

/* ---- Events ------------------------------------------------------------------------------- */

export interface ChangedEvent {
  event: EventRow;
  change: "created" | "updated" | "deleted";
}

/** The events of a push that changed something, with what changed. */
export function changedEvents(results: UpsertResult[]): ChangedEvent[] {
  const changed: ChangedEvent[] = [];
  for (const result of results) {
    if (result.status !== "created" && result.status !== "updated") continue;
    changed.push({
      event: result.event,
      change: result.event.deletedAt ? "deleted" : result.status,
    });
  }
  return changed;
}

/** An event this close to now is news; an older one was back-filled. */
const RECENT_MS = 20 * 60_000;

/** One changed event in words for the model. */
function triggerLine(
  change: ChangedEvent,
  rows: PlanRow[] | null,
  sleeps: EventRow[],
  timeZone: string,
  now: Date,
): string {
  const { event: row } = change;
  const at = (time: Date) => clock(time, timeZone);
  if (change.change === "deleted") return `Removed from the log: ${describeEvent(row, timeZone)}.`;
  const edited = change.change === "updated" ? " (edited)" : "";
  switch (row.type) {
    case "sleep": {
      if (!row.endAt)
        return `Sleep started at ${at(row.startAt)}${edited}. Sleep event id ${row.id}.`;
      // A sleep that ended a while ago was back-filled; it is not what just happened.
      if (now.getTime() - row.endAt.getTime() > RECENT_MS) {
        return `Logged${edited}: ${describeEvent(row, timeZone)}.`;
      }
      const length = minutesBetween(row.startAt, row.endAt);
      const morning = isNightSleep(row.startAt, timeZone) && !isNightSleep(row.endAt, timeZone);
      return (
        `Sleep ended at ${at(row.endAt)} after ${duration(length)} (it started at ${at(row.startAt)})${edited}.` +
        (morning
          ? " This is the morning wake-up: sum up the night in one line, then plan the whole day."
          : "")
      );
    }
    case "stir": {
      const sleepId = typeof row.payload.sleepId === "string" ? row.payload.sleepId : undefined;
      const sleep =
        sleeps.find((candidate) => candidate.id === sleepId) ??
        sleeps.filter((candidate) => candidate.endAt === null).at(-1);
      const base = `Stir at ${at(row.startAt)}: ${String(row.payload.level)}${edited}.`;
      if (!sleep) return base;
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
          : " There is no cached ladder step for this sleep.")
      );
    }
    case "decision": {
      const about = [
        typeof row.payload.promptId === "string" ? `prompt ${row.payload.promptId}` : "",
        typeof row.payload.sleepId === "string" ? `sleep ${row.payload.sleepId}` : "",
      ].filter(Boolean);
      return (
        `The parent decided "${String(row.payload.choice)}" at ${at(row.startAt)}` +
        (about.length > 0 ? ` (${about.join(", ")})` : "") +
        ". Respect it and re-plan around it."
      );
    }
    case "cue":
      return `Cue at ${at(row.startAt)}: ${String(row.payload.kind).replaceAll("_", " ")}${edited}.`;
    default:
      return `Logged${edited}: ${describeEvent(row, timeZone)}.`;
  }
}

async function eventTurn(
  prepared: Prepared,
  changes: ChangedEvent[],
  memberId: string | null,
): Promise<TurnResult> {
  const { context } = prepared;
  const sleeps = context.events.filter((row) => row.type === "sleep");
  const rows = context.plan ? (context.plan.rows as PlanRow[]) : null;
  const lines = changes.map((change) =>
    triggerLine(change, rows, sleeps, context.timeZone, context.now),
  );
  const sleepChange = [...changes].reverse().find((change) => change.event.type === "sleep");
  return runTurn(prepared, {
    purpose: "plan",
    reason: { kind: "event", eventIds: changes.map((change) => change.event.id) },
    opening: { from: "server", text: lines.join(" ") },
    memberId,
    shiftBy: sleepChange && sleepChange.change !== "deleted" ? sleepChange.event : null,
    fallback: true,
  });
}

/**
 * Re-plans after events were stored (spec 5.4 "When to re-plan"), with the 20 s debounce: an
 * event outside the window re-plans at once, inside this request. Events inside the window
 * (or while a call is running) are noted, and one more call runs when the window ends.
 */
export async function planAfterEvents(
  familyId: string,
  deviceId: string | undefined,
  memberId: string | null,
  changes: ChangedEvent[],
): Promise<void> {
  if (changes.length === 0) return;
  const { db, defer } = getDeps();
  const prepared = await prepare(familyId, deviceId);
  const babyId = prepared.context.baby.id;

  // A new sleep state or an answer makes the open decision card stale.
  if (changes.some((change) => change.event.type === "sleep" || change.event.type === "decision")) {
    if (prepared.context.state?.decision) {
      await saveStatus(db, babyId, { decision: null });
      prepared.context.state.decision = null;
    }
  }
  if (blocker(prepared, "update_plan")) return;

  const now = prepared.context.now;
  if (!(await claimCall(db, babyId, now, false))) {
    const dueAt = await markPending(
      db,
      babyId,
      changes.map((change) => change.event.id),
      now,
    );
    defer(() => runPendingReplan(familyId), Math.max(0, dueAt.getTime() - now.getTime()));
    return;
  }
  await withLease(babyId, true, () => eventTurn(prepared, changes, memberId));
  afterTurn(familyId);
  // Events that arrived while this call ran wait for the end of the window.
  const state = await readState(db, babyId);
  if (state?.pendingSince) defer(() => runPendingReplan(familyId), DEBOUNCE_MS);
}

/**
 * The one call at the end of a debounce window, for the events that arrived inside it. Does
 * nothing when the window is still open, a call is running, or nothing is waiting.
 */
export async function runPendingReplan(familyId: string): Promise<boolean> {
  const { db, now, defer } = getDeps();
  const prepared = await prepare(familyId);
  const { context } = prepared;
  const state = context.state;
  const dueAt = replanDueAt(state, context.now);
  if (!state?.pendingSince || !dueAt || dueAt.getTime() > now().getTime()) return false;
  if (blocker(prepared, "update_plan")) return false;

  const pendingIds = new Set(state.pendingEventIds);
  if (!(await claimCall(db, context.baby.id, context.now, false))) {
    // A call is still running: look again when it must be over.
    if (state.leaseUntil && state.leaseUntil.getTime() > context.now.getTime()) {
      defer(() => runPendingReplan(familyId), DEBOUNCE_MS);
    }
    return false;
  }
  const changes: ChangedEvent[] = context.events
    .filter((row) => pendingIds.has(row.id))
    .map((row) => ({ event: row, change: "created" as const }));
  await withLease(context.baby.id, true, async () => {
    if (changes.length > 0) return eventTurn(prepared, changes, null);
    return runTurn(prepared, {
      purpose: "plan",
      reason: { kind: "event", eventIds: [...pendingIds] },
      opening: {
        from: "server",
        text: "Events in the log were removed or changed. Update the plan if it changes.",
      },
      memberId: null,
      fallback: true,
    });
  });
  afterTurn(familyId);
  return true;
}

/**
 * For the routes that store events: the events are stored already, so a failure of the
 * planner must not turn the answer into an error. It is logged, and the app gets the plan
 * that is in force.
 */
export async function planAfterEventsSafely(
  familyId: string,
  deviceId: string | undefined,
  memberId: string | null,
  changes: ChangedEvent[],
): Promise<ReturnType<typeof updateJson> | undefined> {
  try {
    await planAfterEvents(familyId, deviceId, memberId, changes);
  } catch (error) {
    if (error instanceof HttpError && error.status === 401) throw error;
    console.error("the planner failed after an event write", error);
  }
  try {
    return await currentUpdate(familyId);
  } catch (error) {
    if (error instanceof HttpError && error.status === 401) throw error;
    console.error("the plan could not be read after an event write", error);
    return undefined;
  }
}

/* ---- What the app reads ------------------------------------------------------------------- */

/**
 * The current `update`. A pull at or after the end of a debounce window runs the waiting
 * call first, so the app can simply pull at `replanAt`.
 */
export async function currentUpdate(familyId: string) {
  const { db, now } = getDeps();
  let context = await loadContext(db, familyId, now());
  const dueAt = replanDueAt(context.state, context.now);
  if (dueAt && dueAt.getTime() <= context.now.getTime()) {
    if (await runPendingReplan(familyId)) context = await loadContext(db, familyId, now());
  }
  return updateJson(context);
}

/* ---- Chat --------------------------------------------------------------------------------- */

export interface ChatTurnJson {
  messages: ChatMessageJson[];
  update: ReturnType<typeof updateJson>;
  events?: ReturnType<typeof eventJson>[];
}

async function chatTurnJson(familyId: string, turn: TurnResult | null): Promise<ChatTurnJson> {
  const { db, now } = getDeps();
  const messages = turn ? await toChatJson(db, turn.rows, now()) : [];
  return {
    // The app already shows the parent's own words.
    messages: messages.filter((message) => message.kind !== "parent"),
    update: updateJson(await loadContext(db, familyId, now())),
    ...(turn && turn.events.length > 0 ? { events: turn.events.map(eventJson) } : {}),
  };
}

async function parentTurn(
  prepared: Prepared,
  input: Pick<TurnInput, "purpose" | "reason" | "instruction"> & { text: string; memberId: string },
): Promise<TurnResult> {
  const { db } = getDeps();
  const babyId = prepared.context.baby.id;
  const claimed = await claimCall(db, babyId, prepared.context.now, true);
  const turn = await withLease(babyId, claimed, () =>
    runTurn(prepared, {
      purpose: input.purpose,
      reason: input.reason,
      opening: { from: "parent", text: input.text },
      instruction: input.instruction,
      memberId: input.memberId,
      fallback: false,
    }),
  );
  afterTurn(prepared.context.family.id);
  return turn;
}

/** `POST /api/chat`: a parent message. The model answers in the same thread and may use tools. */
export async function chatTurn(
  familyId: string,
  deviceId: string,
  memberId: string,
  text: string,
): Promise<ChatTurnJson> {
  const prepared = await prepare(familyId, deviceId);
  if (prepared.key === undefined) throw needs.key();
  const turn = await parentTurn(prepared, {
    purpose: "chat",
    reason: { kind: "chat" },
    text,
    memberId,
  });
  return chatTurnJson(familyId, turn);
}

/* ---- Questions ---------------------------------------------------------------------------- */

/** `POST /api/onboarding/questions`: three to six questions for this baby, from one model call. */
export async function onboardingQuestions(familyId: string, deviceId: string, memberId: string) {
  const { db, now } = getDeps();
  const prepared = await prepare(familyId, deviceId);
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
 * `POST /api/questions/:id/answers`. Each answer is a parent turn in the conversation. When
 * the set is done and at least one item was answered, the model gets the answers: it saves
 * facts, logs a status and re-plans as the answers say.
 */
export async function answerQuestion(
  familyId: string,
  deviceId: string,
  memberId: string,
  setId: string,
  answers: QuestionAnswer[],
): Promise<ChatTurnJson> {
  const { db, now } = getDeps();
  const prepared = await prepare(familyId, deviceId);
  let outcome;
  try {
    outcome = await applyAnswers(db, prepared.context.baby.id, setId, answers, memberId, now());
  } catch (error) {
    if (error instanceof HttpError && error.code === "question_closed") {
      await openQuestion(db, prepared.context.baby.id, now());
      throw new HttpError(error.status, error.code, error.message, {
        update: updateJson(await loadContext(db, familyId, now())),
      });
    }
    throw error;
  }
  if (!outcome.done || !outcome.anyAnswered || prepared.key === undefined) {
    return chatTurnJson(familyId, null);
  }
  const set: QuestionRow = outcome.set;
  const onboarding = set.purpose === "onboarding";
  // The context was read before the answers were stored.
  const fresh = await prepare(familyId, deviceId);
  const turn = await parentTurn(fresh, {
    purpose: onboarding ? "onboarding_answers" : "chat",
    reason: { kind: "answers", questionId: set.id },
    text: `My answers:\n${answeredLines(set).join("\n")}`,
    instruction: onboarding
      ? ONBOARDING_ANSWERS_PROMPT
      : "These are the parent's answers to your questions. Act on them now: save lasting facts, " +
        "log a status if this was a teething or unwell check-in, and update the plan if it changes.",
    memberId,
  });
  return chatTurnJson(familyId, turn);
}
