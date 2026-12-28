/**
 * What each tool does on the server, and the checks a JSON Schema cannot express.
 *
 * A handler works on the turn's draft (`TurnDraft`): the plan, the status line, the decision
 * card and the question set are saved together when the turn ends. Facts and log changes are
 * stored at once, because the model reads their result in the same turn.
 */
import { randomUUID } from "node:crypto";

import { and, asc, eq, gte, isNull, lte } from "drizzle-orm";
import type { z } from "zod";

import type { Db } from "../db/client";
import { event, profileFact, type VolumeUnit } from "../db/schema";
import { OpenSleepConflict } from "../events/open-sleep";
import {
  deleteEvent,
  patchEventWithBefore,
  upsertEventsWithBefore,
  type AutoClosedSleep,
  type EventWriter,
} from "../events/store";
import { HttpError } from "../http";
import { feedEndOf } from "../live-activities/project";
import { ageReference } from "../planner/age";
import {
  eventForModel,
  isPlannerVisibleEvent,
  mergeRecentMilkFeeds,
  type PlanningContext,
} from "../planner/context";
import {
  decisionActionLabel,
  decisionPhrase,
  plainStatusText,
  stirSummary,
} from "../planner/guards";
import { cardTimes, deadlineLimit, pointTimeOf, rowBasis } from "../planner/decision-card";
import { decideNight, nightCloseTime, storedNightState } from "../planner/night";
import {
  carryFeedDueAt,
  carryGradients,
  freeFailedStarts,
  isSleepRow,
  keepPlannedStart,
  linkOpenSleep,
  PUT_DOWN_ZONE,
  withoutPutDownZone,
} from "../planner/plans";
import { dailySummary, dayState, isNightSleep, type DayState } from "../planner/summaries";
import { computePlanTotals, type PlanTotals } from "../planner/totals";
import type { DecisionRecord, Gradient, PlanRow } from "../planner/types";
import {
  formatVolume,
  hasBottleVolumeHistory,
  sanitizePlannedVolumeMl,
} from "../planner/volume";
import { pronounForms } from "../pronoun";
import { MAX_QUESTIONS, ONBOARDING_MAX_QUESTIONS, ONBOARDING_MIN_QUESTIONS } from "../questions";
import { eventJson, type EventRow } from "../serialize";
import { addDays, clock, clock24, daysBetween, instantOfLocal, toLocalIso } from "../time";

import type { TurnPurpose } from "./registry";
import { TOOL_ARGS, type ToolArgs, type ToolName } from "./schemas";

export interface Receipt {
  text: string;
  /**
   * How the app undoes the change through the events API. Absent on the receipt of a sleep
   * the server closed with a guessed end (LUL-112): the parent fixes that end in History.
   */
  undo?: { op: "delete"; eventId: string } | { op: "restore"; event: ReturnType<typeof eventJson> };
}

/** What a turn has decided so far. Saved when the turn ends. */
export interface TurnDraft {
  db: Db;
  context: PlanningContext;
  purpose: TurnPurpose;
  writer: EventWriter;
  /**
   * The app sent `X-Lull-Caps: open-sleep-ask` on the chat request (LUL-112): log_event does
   * not start a sleep while one is open, and tells the model to ask when the baby woke.
   */
  openSleepAsk?: boolean;
  /** The working plan: the current plan's rows until the model changes them. */
  rows: PlanRow[] | null;
  /**
   * The sleeps the model tied to a row in this turn, with the kind of that row. Tying a sleep
   * to the bedtime row is how the model says "this is the night" (lib/planner/night.ts).
   */
  modelTies: Map<string, PlanRow["kind"]>;
  /** The can-wake times the model set on a bedtime row in this turn. */
  modelCanWake: string[];
  /** The model changed the plan with a call that passed the checks. */
  planChanged: boolean;
  /** The model called update_plan or edit_plan_rows, valid or not. */
  planAttempted: boolean;
  /** The server sent the plan back with a bounds problem; edit_plan_rows may fix it. */
  correctionPending?: boolean;
  statusLine?: string;
  decision?: DecisionRecord;
  question?: { questions: ToolArgs<"ask_question">["questions"]; expiresInMin?: number };
  reply?: string;
  receipts: Receipt[];
  /** Events the model wrote in this turn, by id, in their latest form. */
  events: Map<string, EventRow>;
  factsSaved: string[];
  /**
   * The model changed something the plan is made from: it logged or deleted an event, moved
   * an event in time, changed its type, changed a status, or saved a fact about the day with
   * a new value. Changing only the details of another event (130 ml, not 120) does not count.
   */
  planMayChange: boolean;
}

export type ToolOutcome = { ok: true; result: unknown } | { ok: false; error: string };

/**
 * A tool's refusal. The message goes back to the model, and the start of it may reach the
 * runtime log (see `toolRuleField` in planner/refusal-log.ts): it must begin with a schema
 * path ("rows.3.dueNow: ...") or plain words, never with text the parent or the model wrote.
 * A structured field next to the message would make this a rule of the type (follow-up).
 */
const fail = (error: string): ToolOutcome => ({ ok: false, error });
const done = (result: unknown = {}): ToolOutcome => ({ ok: true, result });

const HOUR = 3_600_000;
const MINUTE = 60_000;
const DUE_NOW_MAX_AHEAD_MS = 30 * MINUTE;
const iso = (time: string) => new Date(time).toISOString();
const volumeUnitOf = (context: PlanningContext): VolumeUnit =>
  context.volumeUnit ?? context.family?.volumeUnit ?? "ml";

/** The first problems of a failed schema check, in words the model can act on. */
export function describeIssues(error: z.ZodError): string {
  return error.issues
    .slice(0, 4)
    .map(
      (issue) => `${issue.path.length > 0 ? issue.path.join(".") : "arguments"}: ${issue.message}`,
    )
    .join("; ");
}

/**
 * The shape of one schema problem, for the runtime log: where it is, what kind it is, and the
 * type of what came. Never the value, and never the message (a message can echo the value).
 */
export interface IssueShape {
  path: string;
  code: string;
  /** The type the schema wanted, for a wrong type. */
  expected?: string;
  /** The string format that was not met, for example "regex" or "datetime". */
  format?: string;
  /** What came: a JSON type, "array", "null", or "missing". */
  received: string;
}

/** Every key an object schema of a tool declares, at any depth. Built once. */
export const DECLARED_KEYS: ReadonlySet<string> = (() => {
  const keys = new Set<string>();
  const seen = new Set<unknown>();
  const isSchema = (value: unknown): value is { _zod: { def: Record<string, unknown> } } =>
    value !== null && typeof value === "object" && "_zod" in value;
  const walk = (schema: unknown) => {
    if (!isSchema(schema) || seen.has(schema)) return;
    seen.add(schema);
    const def = schema._zod.def;
    if (def.type === "object") {
      for (const key of Object.keys(def.shape as object)) keys.add(key);
    }
    // Inner schemas sit in the definition: shape, element, innerType, options, in/out, ...
    for (const member of Object.values(def)) {
      if (Array.isArray(member)) member.forEach(walk);
      else if (isSchema(member)) walk(member);
      else if (member !== null && typeof member === "object") Object.values(member).forEach(walk);
    }
  };
  Object.values(TOOL_ARGS).forEach(walk);
  return keys;
})();

/**
 * A path segment that is the schema's own (a declared key or an index), else "?". A key the
 * model wrote (in a record, say) can be anything, a name among others.
 */
const safeSegment = (segment: PropertyKey): string =>
  typeof segment === "number"
    ? String(segment)
    : typeof segment === "string" && DECLARED_KEYS.has(segment)
      ? segment
      : "?";

/** Zod's own issue codes (zod 4). Anything else, a custom code say, is logged as "other". */
const ZOD_CODES: ReadonlySet<string> = new Set([
  "invalid_type",
  "too_big",
  "too_small",
  "invalid_format",
  "not_multiple_of",
  "unrecognized_keys",
  "invalid_union",
  "invalid_key",
  "invalid_element",
  "invalid_value",
  "custom",
]);
/** A type or format name of Zod's own ("string", "regex", "datetime"), never free text. */
const ZOD_NAME = /^[a-z][a-z0-9_]{0,23}$/;

function typeAt(value: unknown, path: readonly PropertyKey[]): string {
  let here: unknown = value;
  for (const segment of path) {
    if (here === null || typeof here !== "object") return "missing";
    here = (here as Record<PropertyKey, unknown>)[segment];
  }
  if (here === undefined) return "missing";
  if (here === null) return "null";
  if (Array.isArray(here)) return "array";
  return typeof here;
}

/** The first problems of a failed schema check, as shapes for the log (see `IssueShape`). */
export function issueShapes(error: z.ZodError, value: unknown): IssueShape[] {
  return error.issues.slice(0, 4).map((issue) => {
    const expected = "expected" in issue ? issue.expected : undefined;
    const format = "format" in issue ? issue.format : undefined;
    return {
      path: issue.path.length > 0 ? issue.path.map(safeSegment).join(".") : "arguments",
      code: ZOD_CODES.has(issue.code) ? issue.code : "other",
      ...(typeof expected === "string" && ZOD_NAME.test(expected) ? { expected } : {}),
      ...(typeof format === "string" && ZOD_NAME.test(format) ? { format } : {}),
      received: typeAt(value, issue.path),
    };
  });
}

function sleepEventProblem(draft: TurnDraft, id: string | undefined): string | undefined {
  if (id === undefined) return undefined;
  const known =
    draft.events.get(id) ?? draft.context.events.find((candidate) => candidate.id === id);
  if (!known || known.type !== "sleep" || known.deletedAt !== null) {
    return `sleepEventId: ${id} is not a logged sleep event`;
  }
  return undefined;
}

/**
 * Where the day stands as this turn has left it. The context was read before the turn, and
 * the model may since have logged a sleep, ended one or deleted one.
 */
export function dayOf(draft: TurnDraft): DayState {
  const { context } = draft;
  if (draft.events.size === 0) return context.day;
  return dayState(eventsOf(draft), context.now, context.timeZone);
}

/** The events of the context as this turn has left them (a deleted one keeps its mark). */
export function eventsOf(draft: TurnDraft): EventRow[] {
  if (draft.events.size === 0) return draft.context.events;
  return [
    ...draft.context.events.filter((known) => !draft.events.has(known.id)),
    ...draft.events.values(),
  ];
}

/**
 * The app's headline shows the next sleep at its put-down time: idealDown, or likely when the
 * row has none ("Next nap around 10:35"). When the two differ for the next sleep, the model
 * is told which one the parent sees, so its own words say the same time.
 */
function shownTimeNote(draft: TurnDraft, onlyFor?: string): string | undefined {
  const now = draft.context.now.getTime();
  // The next sleep as the app picks it: the first sleep row that is not over, which is one
  // whose mustDownBy (or latest) is still ahead, or whose likely is.
  const ahead = (row: PlanRow) =>
    Date.parse(row.gradient?.mustDownBy ?? row.latest) > now || Date.parse(row.likely) > now;
  const next = (draft.rows ?? [])
    .filter((row) => isSleepRow(row) && !row.sleepEventId && ahead(row))
    .sort((a, b) => Date.parse(a.likely) - Date.parse(b.likely))[0];
  const ideal = next?.gradient?.idealDown;
  if (!next || !ideal || (onlyFor !== undefined && next.id !== onlyFor)) return undefined;
  const local = (time: string) => clock(new Date(time), draft.context.timeZone);
  if (local(ideal) === local(next.likely)) return undefined;
  return (
    `The app shows ${next.id} around ${local(ideal)} (its idealDown), not ${local(next.likely)}. ` +
    `Say ${local(ideal)} when you tell the parent when it is.`
  );
}

function planTotalsFor(draft: TurnDraft): PlanTotals {
  const events = eventsOf(draft);
  const rows = draft.rows ?? [];
  const { now, timeZone, plan } = draft.context;
  const rowsBefore = (plan?.rows as PlanRow[] | undefined) ?? null;
  const decidedNight = decideNight({
    before: storedNightState(plan?.night, plan?.nightRuledOut),
    sleeps: events.filter((ev) => ev.type === "sleep"),
    dayStarts: events.filter((ev) => ev.type === "day_start"),
    rowsBefore,
    rows,
    modelTies: draft.modelTies,
    modelCanWake: draft.modelCanWake,
    now,
    timeZone,
  });
  const nightMorningAt =
    decidedNight.night && decidedNight.night.endedAt === undefined
      ? nightCloseTime(decidedNight.night, rows, rowsBefore, timeZone, draft.modelCanWake)
      : null;
  return computePlanTotals({
    events,
    rows,
    now,
    timeZone,
    volumeUnit: volumeUnitOf(draft.context),
    night: decidedNight.night,
    nightRuledOut: decidedNight.ruledOut,
    modelTies: draft.modelTies,
    reference: draft.context.reference?.row ?? null,
    referenceAgeDays: draft.context.age?.referenceAgeDays ?? null,
    nightMorningAt,
  });
}

function planFeedbackNotes(totals: PlanTotals): string[] {
  const notes: string[] = [];
  const { wakeWindows, feedGaps } = totals;
  if (wakeWindows.ageRangeMin) {
    const [min, max] = wakeWindows.ageRangeMin;
    let target: (typeof wakeWindows.stretches)[number] | null = null;
    for (const stretch of wakeWindows.stretches) {
      if (stretch.minutes <= max) continue;
      const alreadyPastMax =
        !stretch.estimated &&
        stretch.alreadyAwakeMin !== undefined &&
        stretch.alreadyAwakeMin >= max;
      if (alreadyPastMax && (stretch.minutesFromNow ?? 0) <= 15) continue;
      if (!target || stretch.minutes > target.minutes) target = stretch;
    }
    if (target) {
      const alreadyPastMax =
        !target.estimated &&
        target.alreadyAwakeMin !== undefined &&
        target.alreadyAwakeMin >= max;
      if (alreadyPastMax) {
        notes.push(
          `Already awake ${target.alreadyAwakeMin} min, past the usual ${max}-min max for this age. ` +
            `Put ${target.beforeRowId} within 15 min of now with edit_plan_rows unless the parent asked for that time.`,
        );
      } else {
        const exceeds = target.minutes - max;
        notes.push(
          `Awake stretch before ${target.beforeRowId} (${target.from}–${target.to}) is ${target.minutes} min, ` +
            `${exceeds} min above the usual ${min}–${max} min range for this age. Short naps shorten the next ` +
            "wake window; tighten with edit_plan_rows unless the parent asked for that time or an anchor sets it.",
        );
      }
    }
  }
  if (feedGaps.underMinByMin > 0 && feedGaps.shortest) {
    const { shortest, minGapMin, underMinByMin } = feedGaps;
    notes.push(
      `Feed gap before ${shortest.beforeRowId} (${shortest.from}–${shortest.to}) is ${shortest.minutes} min, ` +
        `${underMinByMin} min under the usual ${minGapMin}-min minimum for this age after a full feed. ` +
        "Move it later with edit_plan_rows unless the parent asked for that time.",
    );
  }
  return notes;
}

function updatePlan(draft: TurnDraft, args: ToolArgs<"update_plan">): ToolOutcome {
  draft.planAttempted = true;
  const now = draft.context.now.getTime();
  const unit = volumeUnitOf(draft.context);
  const hasBottleHistory = hasBottleVolumeHistory(
    mergeRecentMilkFeeds(draft.context, eventsOf(draft)),
    draft.context.now,
  );
  const seen = new Set<string>();
  const rows: PlanRow[] = [];
  for (const [index, row] of args.rows.entries()) {
    const at = `rows.${index}`;
    if (seen.has(row.id))
      return fail(`${at}.id: "${row.id}" is used twice; every row needs its own id`);
    seen.add(row.id);
    const [earliest, likely, latest] = [row.earliest, row.likely, row.latest].map((t) =>
      Date.parse(t),
    );
    if (!(earliest! <= likely! && likely! <= latest!)) {
      return fail(`${at}: the times must be in order: earliest, likely, latest`);
    }
    if (latest! < now - 24 * HOUR || earliest! > now + 48 * HOUR) {
      return fail(`${at}: the times must be between yesterday and two days from now`);
    }
    if (row.hardLimit && Date.parse(row.hardLimit) < earliest!) {
      return fail(`${at}.hardLimit: must not be before earliest`);
    }
    if (row.volumeMl && row.volumeMl.min > row.volumeMl.max) {
      return fail(`${at}.volumeMl: min must not be above max`);
    }
    const isSleep = row.kind === "nap" || row.kind === "bedtime";
    if (!isSleep && row.sleepEventId) {
      return fail(`${at}.sleepEventId: only a sleep row may link a sleep event`);
    }
    if (!isSleep && row.durationMin !== undefined) {
      return fail(`${at}.durationMin: only a sleep row may set durationMin`);
    }
    if (isSleep && (row.method || row.volumeMl)) {
      return fail(`${at}: method and volumeMl are only for feed rows`);
    }
    if (row.dueNow && row.kind !== "feed") {
      return fail(`${at}.dueNow: only a feed row may set dueNow`);
    }
    if (row.dueNow && likely! > now + DUE_NOW_MAX_AHEAD_MS) {
      return fail(`${at}.dueNow: a dueNow feed must have likely at or near now`);
    }
    const sleepProblem = sleepEventProblem(draft, row.sleepEventId);
    if (sleepProblem) return fail(`${at}.${sleepProblem}`);
    const volumeMl = sanitizePlannedVolumeMl({
      method: row.method,
      volumeMl: row.volumeMl,
      unit,
      hasBottleHistory,
    });
    rows.push({
      id: row.id,
      kind: row.kind,
      earliest: iso(row.earliest),
      likely: iso(row.likely),
      latest: iso(row.latest),
      ...(row.hardLimit ? { hardLimit: iso(row.hardLimit) } : {}),
      ...(row.durationMin !== undefined ? { durationMin: row.durationMin } : {}),
      ...(row.method ? { method: row.method } : {}),
      ...(volumeMl ? { volumeMl } : {}),
      ...(row.dueNow ? { dueNow: true } : {}),
      why: row.why,
      ...(row.confidence ? { confidence: row.confidence } : {}),
      ...(row.sleepEventId ? { sleepEventId: row.sleepEventId } : {}),
    });
  }
  // LUL-64: a feed keeps its first due time (dueAt) unless the model gave it a new time.
  const before = new Map((draft.rows ?? []).map((row) => [row.id, row]));
  for (const [index, row] of rows.entries()) rows[index] = carryFeedDueAt(row, before.get(row.id), now);
  const { openSleep } = dayOf(draft);
  const kept = keepPlannedStart(linkOpenSleep(rows, openSleep), draft.rows, openSleep);
  const sorted = [...kept.rows].sort((a, b) => Date.parse(a.likely) - Date.parse(b.likely));
  draft.rows = carryGradients(sorted, draft.rows);
  draft.planChanged = true;
  // Home shows plain text: markdown around the words is taken off (LUL-82).
  if (args.statusLine) draft.statusLine = plainStatusText(args.statusLine) || undefined;
  // A sleep the model ties to the bedtime row is the night's; one it ties to a nap row is not.
  for (const row of args.rows) {
    if (row.sleepEventId) draft.modelTies.set(row.sleepEventId, row.kind);
  }

  let note: string | undefined;
  if (kept.changed) {
    const row = draft.rows.find((candidate) => candidate.id === kept.changed!.rowId)!;
    const local = (time: string) => clock(new Date(time), draft.context.timeZone);
    note =
      `${row.id} is the sleep in progress: its start times are ` +
      (kept.changed.from === "plan"
        ? `kept as planned (${local(row.earliest)}, ${local(row.likely)}, ${local(row.latest)}).`
        : `the time the sleep started (${local(row.likely)}).`);
  }
  const totals = planTotalsFor(draft);
  const notes = [note, shownTimeNote(draft), ...planFeedbackNotes(totals)]
    .filter(Boolean)
    .join(" ");
  return done({
    saved: true,
    rows: draft.rows.map((row) => row.id),
    totals,
    ...(notes ? { note: notes } : {}),
  });
}

/**
 * Changes or removes only the named rows of the working plan (LUL-68, LUL-177). Every other row
 * keeps its object as it is, so a small adjustment or correction never rewrites what was right.
 * The edited rows get the same per-row checks as update_plan; the turn runs the bounds check on
 * the result.
 *
 * It edits an existing plan, never makes a first one: it refuses when there is no plan yet or
 * when edits would remove every row.
 */
function editPlanRows(draft: TurnDraft, args: ToolArgs<"edit_plan_rows">): ToolOutcome {
  draft.planAttempted = true;
  if (!draft.rows || draft.rows.length === 0) {
    // Refusals start with the field (edits) so the refusal log can name it (LUL-80).
    return fail("edits: there is no plan yet to edit. Call update_plan first.");
  }
  // The sleep in progress is tied to its row first, as update_plan and set_sleep_gradient do:
  // whether a row has started decides what may change.
  const rows = linkOpenSleep(draft.rows, dayOf(draft).openSleep);
  const endedSleepIds = new Set(
    eventsOf(draft)
      .filter((e) => e.type === "sleep" && e.endAt !== null && e.deletedAt === null)
      .map((e) => e.id),
  );
  const isInProgressSleep = (row: PlanRow) =>
    Boolean(row.sleepEventId && !endedSleepIds.has(row.sleepEventId));
  const now = draft.context.now.getTime();
  const unit = volumeUnitOf(draft.context);
  const hasBottleHistory = hasBottleVolumeHistory(
    mergeRecentMilkFeeds(draft.context, eventsOf(draft)),
    draft.context.now,
  );
  const local = (at: number) => clock(new Date(at), draft.context.timeZone);
  const byId = new Map(rows.map((row) => [row.id, row]));
  const ids = rows.map((row) => row.id).join(", ");
  const replaced = new Map<string, PlanRow>();
  const removed = new Set<string>();
  const seen = new Set<string>();
  const notDueNow: string[] = [];
  for (const [index, edit] of args.edits.entries()) {
    const at = `edits.${index}`;
    const row = byId.get(edit.rowId);
    if (!row) return fail(`${at}.rowId: the plan has no row "${edit.rowId}". Rows: ${ids}.`);
    if (seen.has(row.id)) return fail(`${at}.rowId: "${row.id}" is edited twice; send one edit per row`);
    seen.add(row.id);
    const changesTime =
      edit.earliest !== undefined || edit.likely !== undefined || edit.latest !== undefined;
    const changesOther =
      edit.volumeMl !== undefined || edit.why !== undefined || edit.dueNow !== undefined;
    if (edit.remove) {
      if (changesTime || changesOther) {
        return fail(`${at}: remove takes no other field; send either remove or the new values`);
      }
      if (isInProgressSleep(row)) {
        return fail(`${at}: ${row.id} is the sleep in progress and cannot be removed`);
      }
      removed.add(row.id);
      continue;
    }
    if (!changesTime && !changesOther) {
      return fail(
        `${at}: nothing to change; set earliest, likely, latest, volumeMl, why or dueNow, or remove`,
      );
    }
    if (changesTime && isInProgressSleep(row)) {
      return fail(
        `${at}: ${row.id} is the sleep in progress: its start is no longer a plan. Say when it ` +
          "should end with set_sleep_gradient.",
      );
    }
    if (edit.volumeMl && isSleepRow(row)) {
      return fail(`${at}.volumeMl: volumeMl is only for feed rows`);
    }
    if (edit.volumeMl && edit.volumeMl.min > edit.volumeMl.max) {
      return fail(`${at}.volumeMl: min must not be above max`);
    }
    if (edit.dueNow === true && row.kind !== "feed") {
      return fail(`${at}.dueNow: only a feed row may set dueNow`);
    }
    const { dueNow: _dueNow, volumeMl: _oldVol, ...withoutDueNowOrVol } = row;
    const { volumeMl: _existingVol, ...withoutVol } = row;
    const baseRow =
      row.method === "breast" || !hasBottleHistory || edit.volumeMl !== undefined
        ? edit.dueNow === false
          ? withoutDueNowOrVol
          : withoutVol
        : edit.dueNow === false
          ? { ...withoutDueNowOrVol, ...(row.volumeMl ? { volumeMl: row.volumeMl } : {}) }
          : row;
    const nextVolumeMl =
      edit.volumeMl !== undefined
        ? sanitizePlannedVolumeMl({
            method: row.method,
            volumeMl: edit.volumeMl,
            unit,
            hasBottleHistory,
          })
        : undefined;
    let next: PlanRow = {
      ...baseRow,
      ...(edit.earliest !== undefined ? { earliest: iso(edit.earliest) } : {}),
      ...(edit.likely !== undefined ? { likely: iso(edit.likely) } : {}),
      ...(edit.latest !== undefined ? { latest: iso(edit.latest) } : {}),
      ...(nextVolumeMl ? { volumeMl: nextVolumeMl } : {}),
      ...(edit.why !== undefined ? { why: edit.why } : {}),
      ...(edit.dueNow === true ? { dueNow: true } : {}),
    };
    if (next.sleepEventId && endedSleepIds.has(next.sleepEventId)) {
      const { sleepEventId: _staleSleep, ...withoutStaleSleep } = next;
      next = withoutStaleSleep;
    }
    const [earliest, likely, latest] = [next.earliest, next.likely, next.latest].map((t) =>
      Date.parse(t),
    ) as [number, number, number];
    if (!(earliest <= likely && likely <= latest)) {
      return fail(
        `${at}: the times must be in order: set earliest, likely and latest so that earliest <= ` +
          `likely <= latest (${row.id} would be ${local(earliest)}, ${local(likely)}, ${local(latest)})`,
      );
    }
    if (latest < now - 24 * HOUR || earliest > now + 48 * HOUR) {
      return fail(`${at}: the times must be between yesterday and two days from now`);
    }
    if (next.hardLimit && Date.parse(next.hardLimit) < earliest) {
      return fail(
        `${at}: set earliest no later than ${row.id}'s hardLimit (${local(Date.parse(next.hardLimit))})`,
      );
    }
    if (next.dueNow && likely > now + DUE_NOW_MAX_AHEAD_MS) {
      if (edit.dueNow === true) {
        return fail(`${at}.dueNow: a dueNow feed must have likely at or near now`);
      }
      // A feed moved well past now is not due now any more.
      const { dueNow: _was, ...notDue } = next;
      next = notDue;
      notDueNow.push(row.id);
    }
    next = carryFeedDueAt(next, row, now);
    if (row.gradient && changesTime) {
      // A sleep that moves takes its zones along, as with update_plan (not past 3 h).
      const { gradient: _zones, ...bare } = next;
      next = carryGradients([bare], [row])[0]!;
    }
    replaced.set(row.id, next);
  }
  const kept = rows.filter((row) => !removed.has(row.id)).map((row) => replaced.get(row.id) ?? row);
  if (kept.length === 0) {
    return fail("edits: this would remove every row. Send update_plan for a new plan.");
  }
  // A stable sort: rows that did not move keep their order.
  draft.rows = [...kept].sort((a, b) => Date.parse(a.likely) - Date.parse(b.likely));
  draft.planChanged = true;
  // Home shows plain text: markdown around the words is taken off (LUL-82).
  if (args.statusLine) draft.statusLine = plainStatusText(args.statusLine) || undefined;

  const movedSleeps = [...replaced.values()].filter(
    (row) => isSleepRow(row) && byId.get(row.id)!.gradient !== undefined,
  );
  const carried = movedSleeps.filter((row) => row.gradient !== undefined).map((row) => row.id);
  const dropped = movedSleeps.filter((row) => row.gradient === undefined).map((row) => row.id);
  const totals = planTotalsFor(draft);
  const notes = [
    carried.length > 0
      ? `The zones of ${carried.join(", ")} moved with the times: send set_sleep_gradient if they change.`
      : undefined,
    dropped.length > 0
      ? `${dropped.join(", ")} moved more than 3 h, so ${dropped.length === 1 ? "its zones were" : "their zones were"} ` +
        "dropped: send set_sleep_gradient for it."
      : undefined,
    notDueNow.length > 0
      ? `${notDueNow.join(", ")} moved more than 30 min past now, so ${notDueNow.length === 1 ? "it is" : "they are"} not marked dueNow any more.`
      : undefined,
    movedSleeps.length > 0 ? shownTimeNote(draft) : undefined,
    ...planFeedbackNotes(totals),
  ]
    .filter(Boolean)
    .join(" ");
  return done({
    saved: true,
    rows: draft.rows.map((row) => row.id),
    changed: [...replaced.keys()],
    removed: [...removed],
    totals,
    ...(notes ? { note: notes } : {}),
  });
}

const GRADIENT_ORDER = [
  "cueFrom",
  "idealDown",
  "mustDownBy",
  "canWakeFrom",
  "shouldWakeBy",
  "mustWakeBy",
] as const;

function setSleepGradient(draft: TurnDraft, args: ToolArgs<"set_sleep_gradient">): ToolOutcome {
  // The sleep in progress is tied to its row first: whether this row has started decides
  // which zones it takes.
  const rows = draft.rows && linkOpenSleep(draft.rows, dayOf(draft).openSleep);
  const row = rows?.find((candidate) => candidate.id === args.rowId);
  if (!rows || !row) {
    const ids = draft.rows?.map((candidate) => candidate.id).join(", ") || "none";
    return fail(
      `rowId: the plan has no row "${args.rowId}". Rows: ${ids}. Call update_plan first.`,
    );
  }
  if (row.kind === "dream_feed") return fail("rowId: a dream feed has no sleep gradient");
  if (!isSleepRow(row)) return fail("rowId: a feed has no sleep gradient");
  const sleepProblem = sleepEventProblem(draft, args.sleepEventId);
  if (sleepProblem) return fail(sleepProblem);

  // A sleep that has started has no put-down zone any more: it is neither kept nor taken.
  // (He may fall asleep before the zone, and the wake zone may then begin inside it.)
  const started = (args.sleepEventId ?? row.sleepEventId) !== undefined;
  const before: Gradient = row.gradient ?? { ladder: [] };
  const gradient: Gradient = { ...(started ? withoutPutDownZone(before) : before) };
  const notTaken: string[] = [];
  let given = 0;
  for (const key of GRADIENT_ORDER) {
    if (started && (PUT_DOWN_ZONE as readonly string[]).includes(key)) {
      if (args[key] !== undefined) notTaken.push(key);
      continue;
    }
    if (args[key] !== undefined) {
      gradient[key] = iso(args[key]);
      given += 1;
    }
  }
  if (args.stirPoints) {
    gradient.stirPoints = args.stirPoints.map(iso).sort();
    given += 1;
  }
  if (args.ladder) {
    for (const [index, step] of args.ladder.entries()) {
      if (step.toMin !== undefined && step.toMin <= step.fromMin) {
        return fail(`ladder.${index}: toMin must be after fromMin`);
      }
    }
    gradient.ladder = [...args.ladder].sort((a, b) => a.fromMin - b.fromMin);
    given += 1;
  }
  if (given === 0 && notTaken.length === 0 && args.sleepEventId === undefined) {
    return fail("send at least one zone time, stirPoints or ladder");
  }

  let previous: { key: string; at: number } | undefined;
  for (const key of GRADIENT_ORDER) {
    const value = gradient[key];
    if (value === undefined) continue;
    const at = Date.parse(value);
    if (previous && at < previous.at) {
      return fail(
        `${key}: must not be before ${previous.key}. The order is cueFrom, idealDown, ` +
          "mustDownBy, canWakeFrom, shouldWakeBy, mustWakeBy.",
      );
    }
    previous = { key, at };
  }

  if (args.sleepEventId) draft.modelTies.set(args.sleepEventId, row.kind);
  // A can-wake time on the bedtime row says from when a wake-up is the morning.
  if (row.kind === "bedtime" && args.canWakeFrom) draft.modelCanWake.push(iso(args.canWakeFrom));
  draft.rows = rows.map((candidate) =>
    candidate.id === row.id
      ? {
          ...candidate,
          gradient,
          ...(args.sleepEventId ? { sleepEventId: args.sleepEventId } : {}),
        }
      : candidate,
  );
  draft.planChanged = true;
  const wakeOrLinkUpdated =
    args.canWakeFrom !== undefined ||
    args.shouldWakeBy !== undefined ||
    args.mustWakeBy !== undefined ||
    args.sleepEventId !== undefined;
  const totals = wakeOrLinkUpdated ? planTotalsFor(draft) : undefined;
  const notes = [
    notTaken.length > 0
      ? `${row.id} has started: its put-down zone is over (${notTaken.join(", ")} not saved).`
      : undefined,
    shownTimeNote(draft, row.id),
    ...(totals ? planFeedbackNotes(totals) : []),
  ]
    .filter(Boolean)
    .join(" ");
  return done({
    saved: true,
    ...(totals ? { totals } : {}),
    ...(notes ? { note: notes } : {}),
  });
}

function showDecision(draft: TurnDraft, args: ToolArgs<"show_decision">): ToolOutcome {
  const choices = args.actions.map((action) => action.choice);
  if (new Set(choices).size !== choices.length) return fail("actions: each choice may appear once");
  const cardRow = args.rowId ? draft.rows?.find((row) => row.id === args.rowId) : undefined;
  if (args.rowId && !cardRow) {
    return fail(`rowId: the plan has no row "${args.rowId}"`);
  }
  const pointAt = cardRow ? pointTimeOf(cardRow, args.point) : undefined;
  // A dream-feed card stays as long as the app shows "Dream feed now" / "overdue": until one hour
  // after it is due, likely + FEED_REMINDER_WINDOW_MS (LUL-64; the Live Activity's `feed_end`).
  const dreamFeedRow =
    args.point === "dream_feed"
      ? draft.rows?.find((row) => row.id === args.rowId && row.kind === "dream_feed")
      : undefined;
  const dreamFeedEnd = dreamFeedRow ? feedEndOf(dreamFeedRow) : undefined;
  if (dreamFeedRow && dreamFeedEnd && dreamFeedEnd.getTime() <= draft.context.now.getTime()) {
    const { timeZone } = draft.context;
    const endedAt = timeZone ? clock(dreamFeedEnd, timeZone) : dreamFeedEnd.toISOString();
    return fail(`The dream feed reminder for ${dreamFeedRow.id} ended at ${endedAt}; don't show it.`);
  }
  // LUL-74: a card about a gradient point has a cap: its point + DECISION_GRACE_MS, or the
  // must-wake time for a should-wake card when that is later. The deadline defaults to the cap,
  // and a later deadline from the model is brought down to it. (Not the point itself: the
  // nudges job makes the card at the point.)
  const limit = cardRow ? deadlineLimit(cardRow, args.point) : undefined;
  if (limit && limit.getTime() <= draft.context.now.getTime()) {
    const { timeZone } = draft.context;
    const at = timeZone ? clock(new Date(pointAt!), timeZone) : pointAt;
    return fail(`${args.point} of ${cardRow!.id} was at ${at}, too long ago; don't show it.`);
  }
  const given = args.deadline ? iso(args.deadline) : undefined;
  const deadline = dreamFeedEnd
    ? dreamFeedEnd.toISOString()
    : limit && (!given || limit.getTime() < Date.parse(given))
      ? limit.toISOString()
      : given;
  if (deadline && Date.parse(deadline) <= draft.context.now.getTime()) {
    return fail("deadline: must be in the future");
  }
  draft.decision = {
    // A decision about a gradient point shares its id with the push for that point.
    id: args.rowId && args.point ? `${args.rowId}:${args.point}` : randomUUID(),
    // Stored 12-hour; a bare "4:00" is read against the card's point, or left as written when
    // the card has none (LUL-75). The response writes it in the app's hour cycle.
    text: draft.context.timeZone
      ? cardTimes(args.text, draft.context.timeZone, pointAt ? new Date(pointAt) : undefined)
      : args.text,
    ...(args.reason ? { reason: args.reason } : {}),
    ...(args.recommended ? { recommended: args.recommended } : {}),
    actions: args.actions.map((action) => ({
      id: action.choice.toUpperCase(),
      label: decisionActionLabel(action.choice, draft.context.baby.pronoun),
      choice: action.choice,
    })),
    ...(deadline ? { deadline } : {}),
    ...(args.rowId ? { rowId: args.rowId } : {}),
    ...(args.point ? { point: args.point } : {}),
    ...(pointAt ? { pointAt } : {}),
    // LUL-74: what the card states of its row now. A later plan that moves it withdraws the card.
    ...(cardRow ? { basis: rowBasis(cardRow, args.point) } : {}),
    shownAt: draft.context.now.toISOString(),
  };
  return done({ shown: true });
}

function askQuestion(draft: TurnDraft, args: ToolArgs<"ask_question">): ToolOutcome {
  const count = args.questions.length;
  if (draft.purpose === "onboarding_questions") {
    if (count < ONBOARDING_MIN_QUESTIONS || count > ONBOARDING_MAX_QUESTIONS) {
      return fail(
        `questions: ask ${ONBOARDING_MIN_QUESTIONS} to ${ONBOARDING_MAX_QUESTIONS} questions here, not ${count}`,
      );
    }
  } else if (count > MAX_QUESTIONS) {
    return fail(
      `questions: ask at most ${MAX_QUESTIONS} questions in one call, not ${count}. Cut it down.`,
    );
  }
  for (const [index, item] of args.questions.entries()) {
    if (new Set(item.options).size !== item.options.length) {
      return fail(`questions.${index}.options: each option may appear once`);
    }
  }
  draft.question = { questions: args.questions, expiresInMin: args.expiresInMin };
  return done({ asked: true, note: "The parent answers later. Do not wait for it in this turn." });
}

/** Facts about how Lull talks to the parent. The plan is not made from them. */
const FACTS_NOT_ABOUT_THE_DAY = new Set(["question_preference"]);

async function setProfileFact(
  draft: TurnDraft,
  args: ToolArgs<"set_profile_fact">,
): Promise<ToolOutcome> {
  const source = draft.purpose === "onboarding_answers" ? "onboarding" : "model";
  const [before] = await draft.db
    .select({ value: profileFact.value })
    .from(profileFact)
    .where(and(eq(profileFact.babyId, draft.context.baby.id), eq(profileFact.key, args.key)));
  await draft.db
    .insert(profileFact)
    .values({
      babyId: draft.context.baby.id,
      key: args.key,
      value: args.value,
      source,
      updatedAt: draft.context.now,
    })
    .onConflictDoUpdate({
      target: [profileFact.babyId, profileFact.key],
      set: { value: args.value, source, updatedAt: draft.context.now },
    });
  draft.factsSaved.push(args.key);
  // A fact with the value it had, or one about how Lull talks, moves no plan.
  const same = before !== undefined && JSON.stringify(before.value) === JSON.stringify(args.value);
  if (!same && !FACTS_NOT_ABOUT_THE_DAY.has(args.key)) draft.planMayChange = true;
  return done({ saved: true });
}

/* ------------------------------------------------------------------------------------------ */

/**
 * "nap 14:10–15:05", "bottle 130 ml at 15:48" / "bottle 4 oz at 15:48": an event in the words
 * of a receipt. LUL-93: its times are 24-hour, two digits for the hour. That is how a receipt
 * is stored and how the planner reads it; the app gets it in its own hour cycle
 * (`receiptInHourCycle`, when a chat row is sent).
 */
export function describeEvent(
  row: EventRow,
  timeZone: string,
  volumeUnit: VolumeUnit = "ml",
  events?: readonly EventRow[],
): string {
  const start = clock24(row.startAt, timeZone);
  const span =
    row.endAt && row.endAt.getTime() !== row.startAt.getTime()
      ? `${start}–${clock24(row.endAt, timeZone)}`
      : undefined;
  const payload = row.payload;
  switch (row.type) {
    case "sleep": {
      const name = isNightSleep(row.startAt, timeZone, events, row.id) ? "night sleep" : "nap";
      return span ? `${name} ${span}` : `sleep from ${start}`;
    }
    case "feed_bottle": {
      const volume =
        typeof payload.takenMl === "number" ? `${formatVolume(payload.takenMl, volumeUnit)} ` : "";
      return `bottle ${volume}at ${start}`;
    }
    case "feed_breast":
      return span ? `breast feed ${span}` : `breast feed at ${start}`;
    case "diaper":
      return `${payload.kind === "both" ? "wet and dirty" : String(payload.kind)} diaper at ${start}`;
    case "cue":
      return `${String(payload.kind).replaceAll("_", " ")} at ${start}`;
    case "stir":
      return `${stirSummary(payload)} at ${start}`;
    case "settled":
      return `back asleep at ${start}`;
    case "day_start":
      return `up for the day at ${start}`;
    case "status":
      return `${String(payload.kind)} status from ${start}`;
    case "decision":
      return `decided ${decisionPhrase(String(payload.choice))} at ${start}`;
    default:
      return `note at ${start}`;
  }
}

/** Two events of one type that start this close together are the same event logged twice. */
const DUPLICATE_MS = 2 * 60_000;

async function logEvent(draft: TurnDraft, args: ToolArgs<"log_event">): Promise<ToolOutcome> {
  const { context } = draft;
  const startAt = new Date(args.startAt);
  if (startAt.getTime() > context.now.getTime() + 10 * 60_000) {
    return fail("startAt: is in the future. Log only what has happened.");
  }
  const twin = [...context.events, ...draft.events.values()].find(
    (row) =>
      row.type === args.type &&
      row.deletedAt === null &&
      Math.abs(row.startAt.getTime() - startAt.getTime()) <= DUPLICATE_MS,
  );
  const volumeUnit = volumeUnitOf(context);
  if (twin) {
    return fail(
      `This is already in the log as event ${twin.id} (${describeEvent(twin, context.timeZone, volumeUnit, eventsOf(draft))}). ` +
        "Use edit_event to change it.",
    );
  }
  const id = randomUUID();
  let stored: Awaited<ReturnType<typeof upsertEventsWithBefore>>;
  try {
    stored = await upsertEventsWithBefore(
      draft.db,
      draft.writer,
      [
        {
          id,
          type: args.type,
          startAt: args.startAt,
          endAt: args.endAt ?? null,
          payload: args.payload ?? {},
          source: "model",
        },
      ],
      context.now,
      { openSleepAsk: draft.openSleepAsk === true },
    );
  } catch (error) {
    if (!(error instanceof OpenSleepConflict)) throw error;
    return done({ logged: false, ...openSleepResult(error, context) });
  }
  const [result] = stored.results;
  if (!result || result.status === "rejected") {
    return fail(
      result?.status === "rejected" ? result.error.message : "The event could not be stored.",
    );
  }
  await noteAutoClosed(draft, stored.autoClosed);
  draft.events.set(id, result.event);
  draft.planMayChange = true;
  draft.receipts.push({
    text: `Logged ${describeEvent(result.event, context.timeZone, volumeUnit, eventsOf(draft))}`,
    undo: { op: "delete", eventId: id },
  });
  return done({
    logged: true,
    eventId: id,
    ...autoClosedResult(stored.autoClosed, context),
  });
}

/**
 * LUL-112, a build that asks the parent itself: what the model reads when a call would open
 * a second sleep. Not a mistake of the call, so not a refusal to repair: the model gets the
 * open sleep as the result and asks the parent.
 */
function openSleepResult(error: OpenSleepConflict, context: PlanningContext) {
  const open = error.openSleep;
  return {
    error: "open_sleep",
    openSleep: {
      ...open,
      start: toLocalIso(new Date(open.start), context.timeZone),
      expectedWakeAt: open.expectedWakeAt
        ? toLocalIso(new Date(open.expectedWakeAt), context.timeZone)
        : null,
    },
    note:
      "A sleep is already in progress, so nothing was changed. Ask the parent when the baby " +
      "woke up from it. When they answer, set its endAt with edit_event, then send this " +
      "call again. Do not leave two sleeps open and do not guess the wake-up time.",
  };
}

/**
 * LUL-112, an older build: the server closed the sleep that was in progress. The parent sees
 * it as a receipt of its own, with no Undo: the end is a guess they fix in History.
 */
async function noteAutoClosed(draft: TurnDraft, autoClosed: AutoClosedSleep[]): Promise<void> {
  const { context } = draft;
  for (const closed of autoClosed) {
    draft.events.set(closed.event.id, closed.event);
    draft.receipts.push({
      text: `Ended ${describeEvent(closed.event, context.timeZone, volumeUnitOf(context), eventsOf(draft))} (the end is a guess)`,
    });
  }
  // A row tied to a sleep that turned out to be a false start is free again.
  if (autoClosed.length > 0) await freeRows(draft);
}

function autoClosedResult(autoClosed: AutoClosedSleep[], context: PlanningContext) {
  if (autoClosed.length === 0) return {};
  return {
    autoClosed: autoClosed.map((closed) => ({
      eventId: closed.event.id,
      endAt: toLocalIso(closed.event.endAt!, context.timeZone),
      endAtApproximate: true,
    })),
    note:
      "A sleep was still in progress: the server ended it at a guessed time. Tell the " +
      "parent, and ask when the baby really woke if it matters for the plan.",
  };
}

async function findEvent(draft: TurnDraft, id: string): Promise<EventRow | undefined> {
  const [row] = await draft.db
    .select()
    .from(event)
    .where(and(eq(event.id, id), eq(event.babyId, draft.context.baby.id), isNull(event.deletedAt)))
    .limit(1);
  return row;
}

/** After the model ended or deleted a sleep: a row tied to a false start is free again. */
async function freeRows(draft: TurnDraft): Promise<void> {
  if (draft.rows) {
    draft.rows = await freeFailedStarts(draft.db, draft.context.baby.id, draft.rows);
  }
}

const storeError = (error: unknown): ToolOutcome => {
  if (error instanceof HttpError) return fail(error.message);
  throw error;
};

async function editEvent(draft: TurnDraft, args: ToolArgs<"edit_event">): Promise<ToolOutcome> {
  const { eventId, ...changes } = args;
  if (Object.values(changes).every((value) => value === undefined)) {
    return fail("send at least one of type, startAt, endAt, payload");
  }
  const old = await findEvent(draft, eventId);
  if (!old) return fail(`eventId: there is no event ${eventId} in the log`);
  try {
    const { event: updated, autoClosed } = await patchEventWithBefore(
      draft.db,
      draft.writer,
      eventId,
      {
        ...(changes.type ? { type: changes.type } : {}),
        ...(changes.startAt ? { startAt: new Date(changes.startAt) } : {}),
        ...(changes.endAt === undefined
          ? {}
          : { endAt: changes.endAt === null ? null : new Date(changes.endAt) }),
        ...(changes.payload ? { payload: changes.payload } : {}),
      },
      draft.context.now,
      { openSleepAsk: draft.openSleepAsk === true },
    );
    await noteAutoClosed(draft, autoClosed);
    if (autoClosed.length > 0) draft.planMayChange = true;
    draft.events.set(eventId, updated);
    await freeRows(draft);
    // A status loosens the plan by what its details say, so any change to one counts.
    if (
      updated.type !== old.type ||
      updated.type === "status" ||
      updated.startAt.getTime() !== old.startAt.getTime() ||
      updated.endAt?.getTime() !== old.endAt?.getTime()
    ) {
      draft.planMayChange = true;
    }
    const { timeZone } = draft.context;
    const volumeUnit = volumeUnitOf(draft.context);
    const draftEvents = eventsOf(draft);
    draft.receipts.push({
      text: `Changed ${describeEvent(updated, timeZone, volumeUnit, draftEvents)} (was ${describeEvent(old, timeZone, volumeUnit, draftEvents)})`,
      undo: { op: "restore", event: eventJson(old) },
    });
    return done({ changed: true, eventId, ...autoClosedResult(autoClosed, draft.context) });
  } catch (error) {
    if (error instanceof OpenSleepConflict) {
      return done({ changed: false, ...openSleepResult(error, draft.context) });
    }
    return storeError(error);
  }
}

async function removeEvent(draft: TurnDraft, args: ToolArgs<"delete_event">): Promise<ToolOutcome> {
  const old = await findEvent(draft, args.eventId);
  if (!old) return fail(`eventId: there is no event ${args.eventId} in the log`);
  try {
    const deleted = await deleteEvent(
      draft.db,
      draft.writer,
      args.eventId,
      undefined,
      draft.context.now,
    );
    draft.events.set(args.eventId, deleted);
    draft.planMayChange = true;
    await freeRows(draft);
    draft.receipts.push({
      text: `Deleted ${describeEvent(old, draft.context.timeZone, volumeUnitOf(draft.context), eventsOf(draft))}`,
      undo: { op: "restore", event: eventJson(old) },
    });
    return done({ deleted: true, eventId: args.eventId });
  } catch (error) {
    return storeError(error);
  }
}

/* ------------------------------------------------------------------------------------------ */

const MAX_EVENT_DAYS = 7;
const MAX_SUMMARY_DAYS = 14;
const MAX_EVENTS_RETURNED = 500;

async function loadEvents(draft: TurnDraft, from: Date, to: Date): Promise<EventRow[]> {
  return draft.db
    .select()
    .from(event)
    .where(
      and(
        eq(event.babyId, draft.context.baby.id),
        isNull(event.deletedAt),
        gte(event.startAt, from),
        lte(event.startAt, to),
      ),
    )
    .orderBy(asc(event.startAt))
    .limit(5_000);
}

async function getEvents(draft: TurnDraft, args: ToolArgs<"get_events">): Promise<ToolOutcome> {
  const from = new Date(args.from);
  const to = new Date(args.to);
  if (to.getTime() < from.getTime()) return fail("to: must not be before from");
  if (to.getTime() - from.getTime() > MAX_EVENT_DAYS * 24 * HOUR) {
    return fail(
      `The range is longer than ${MAX_EVENT_DAYS} days. Ask for a shorter one, or use get_daily_summaries.`,
    );
  }
  const rows = (await loadEvents(draft, from, to)).filter(
    (row) => isPlannerVisibleEvent(row) && (!args.types || args.types.includes(row.type)),
  );
  const volumeUnit = volumeUnitOf(draft.context);
  return done({
    events: rows
      .slice(0, MAX_EVENTS_RETURNED)
      .map((row) => eventForModel(row, draft.context.timeZone, volumeUnit)),
    ...(rows.length > MAX_EVENTS_RETURNED ? { cutAfter: MAX_EVENTS_RETURNED } : {}),
  });
}

async function getDailySummaries(
  draft: TurnDraft,
  args: ToolArgs<"get_daily_summaries">,
): Promise<ToolOutcome> {
  const span = daysBetween(args.fromDate, args.toDate);
  if (!Number.isFinite(span) || span < 0) return fail("toDate: must not be before fromDate");
  if (span >= MAX_SUMMARY_DAYS)
    return fail(`Ask for at most ${MAX_SUMMARY_DAYS} days in one call.`);
  const { timeZone } = draft.context;
  const volumeUnit = volumeUnitOf(draft.context);
  const rows = await loadEvents(
    draft,
    instantOfLocal(addDays(args.fromDate, -1), 12, 0, timeZone),
    instantOfLocal(addDays(args.toDate, 2), 0, 0, timeZone),
  );
  const days = [];
  for (let offset = 0; offset <= span; offset += 1) {
    days.push(dailySummary(rows, addDays(args.fromDate, offset), timeZone, volumeUnit));
  }
  return done({ days });
}

function getProfile(draft: TurnDraft): ToolOutcome {
  const { context } = draft;
  return done({
    name: context.baby.name,
    // Not chosen yet reads as "they", as in the context.
    pronoun: pronounForms(context.baby.pronoun).subject,
    birthDate: context.baby.birthDate,
    dueDate: context.baby.dueDate,
    feedingTypes: context.baby.feedingTypes,
    dreamFeed: context.baby.dreamFeed,
    age: context.age,
    facts: { ...context.facts },
    activeStatuses: context.activeStatuses.map((status) => ({
      eventId: status.id,
      kind: status.payload.kind,
      since: status.startAt.toISOString(),
      details: status.payload.details ?? null,
    })),
  });
}

function getAgeReference(draft: TurnDraft, args: ToolArgs<"get_age_reference">): ToolOutcome {
  const ageDays = args.ageDays ?? draft.context.age?.referenceAgeDays;
  if (ageDays === undefined)
    return fail("ageDays: the birth date is not known; pass an age in days");
  const { row, next4Weeks } = ageReference(ageDays);
  return done({ ageDays, reference: row, startsInTheNext4Weeks: next4Weeks });
}

/**
 * Runs one tool whose arguments already passed its schema. A refusal's message must start
 * with a schema path or plain words, never with user text (see `fail`).
 */
export async function runTool(
  draft: TurnDraft,
  name: ToolName,
  args: unknown,
): Promise<ToolOutcome> {
  switch (name) {
    case "update_plan":
      return updatePlan(draft, args as ToolArgs<"update_plan">);
    case "edit_plan_rows":
      return editPlanRows(draft, args as ToolArgs<"edit_plan_rows">);
    case "set_sleep_gradient":
      return setSleepGradient(draft, args as ToolArgs<"set_sleep_gradient">);
    case "show_decision":
      return showDecision(draft, args as ToolArgs<"show_decision">);
    case "ask_question":
      return askQuestion(draft, args as ToolArgs<"ask_question">);
    case "set_profile_fact":
      return setProfileFact(draft, args as ToolArgs<"set_profile_fact">);
    case "reply": {
      const { text } = args as ToolArgs<"reply">;
      draft.reply = draft.reply ? `${draft.reply} ${text}` : text;
      return done({ sent: true });
    }
    case "log_event":
      return logEvent(draft, args as ToolArgs<"log_event">);
    case "edit_event":
      return editEvent(draft, args as ToolArgs<"edit_event">);
    case "delete_event":
      return removeEvent(draft, args as ToolArgs<"delete_event">);
    case "get_events":
      return getEvents(draft, args as ToolArgs<"get_events">);
    case "get_daily_summaries":
      return getDailySummaries(draft, args as ToolArgs<"get_daily_summaries">);
    case "get_profile":
      return getProfile(draft);
    case "get_age_reference":
      return getAgeReference(draft, args as ToolArgs<"get_age_reference">);
  }
}

/**
 * Takes one extra pair of quotes off text values: `"\"feeding\""` becomes `"feeding"`. Some
 * models now and then write a value as a JSON string inside the string.
 */
function unquoted(value: unknown): unknown {
  if (typeof value === "string") {
    if (value.length < 2 || !value.startsWith('"') || !value.endsWith('"')) return value;
    try {
      const inner: unknown = JSON.parse(value);
      return typeof inner === "string" ? inner : value;
    } catch {
      return value;
    }
  }
  if (Array.isArray(value)) return value.map(unquoted);
  if (value && typeof value === "object") {
    return Object.fromEntries(Object.entries(value).map(([key, item]) => [key, unquoted(item)]));
  }
  return value;
}

/**
 * Parses a call's arguments: JSON first, then the tool's schema.
 *
 * A call that fails only because a value came in an extra pair of quotes is accepted without
 * them (`unquoted: true`), so it does not cost a repair turn. Quotes in a call that is valid as
 * it is are never touched.
 */
export function parseArguments(
  name: ToolName,
  raw: string,
):
  | { ok: true; args: unknown; unquoted?: true }
  | { ok: false; error: string; issues: IssueShape[] } {
  let value: unknown;
  try {
    value = raw.trim() === "" ? {} : JSON.parse(raw);
  } catch {
    return { ok: false, error: "The arguments are not valid JSON.", issues: [] };
  }
  const parsed = TOOL_ARGS[name].safeParse(value);
  if (parsed.success) return { ok: true, args: parsed.data };
  const bare = unquoted(value);
  const second = TOOL_ARGS[name].safeParse(bare);
  if (second.success) return { ok: true, args: second.data, unquoted: true };
  // The problems that are left without the quotes are the real ones.
  return { ok: false, error: describeIssues(second.error), issues: issueShapes(second.error, bare) };
}
