/**
 * LUL-74: keep a decision card true to the plan it was made from.
 *
 * A card about a plan row ("Wake Milo by 4:00 PM so bedtime stays near 7:00 PM") states that
 * row's times. When a later plan moves those times (a chat "let him sleep longer", a re-plan,
 * an undo), the card is stale: it is withdrawn, and the planner may send a new one. A card
 * about a gradient point also never outlives its point by long, and its times are written the
 * way the app shows them (12-hour, with AM/PM).
 */
import { localParts } from "../time";

import type { DecisionRecord, Gradient, GradientPoint, PlanRow } from "./types";

const MINUTE = 60_000;
/**
 * How long a card about a gradient point stays after the point: a "should wake by" card made
 * when that time comes (the nudges job re-plans at the point) has this long to be answered,
 * or until the must-wake time when that is later.
 */
export const DECISION_GRACE_MS = 30 * MINUTE;

const POINT_KEY: Record<Exclude<GradientPoint, "dream_feed">, keyof Gradient> = {
  must_down_by: "mustDownBy",
  should_wake_by: "shouldWakeBy",
  must_wake_by: "mustWakeBy",
};

/** The time fields of a row a card can depend on. Text (why, notes) is left out. */
const ROW_TIMES = ["earliest", "likely", "latest", "hardLimit", "dueAt"] as const;
const GRADIENT_TIMES = ["mustDownBy", "canWakeFrom", "shouldWakeBy", "mustWakeBy"] as const;

function normalized(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const ms = Date.parse(value);
  return Number.isNaN(ms) ? value : new Date(ms).toISOString();
}

/**
 * The times of a row a card about it states, as one comparable string. Two plans whose rows
 * share a basis agree on everything the card says.
 */
export function rowBasis(row: PlanRow): string {
  const gradient = (row.gradient ?? {}) as Partial<Gradient>;
  return JSON.stringify([
    row.kind,
    row.sleepEventId ?? null,
    ...ROW_TIMES.map((key) => normalized(row[key])),
    ...GRADIENT_TIMES.map((key) => normalized(gradient[key])),
  ]);
}

/** The ISO time of a card's point on its row: the gradient point, or the dream feed's likely. */
export function pointTimeOf(row: PlanRow, point: GradientPoint | undefined): string | undefined {
  if (!point) return undefined;
  const value = point === "dream_feed" ? row.likely : row.gradient?.[POINT_KEY[point]];
  return typeof value === "string" ? (normalized(value) ?? undefined) : undefined;
}

/**
 * The latest a card about a gradient point of `row` may stay: the point plus
 * `DECISION_GRACE_MS`, or the must-wake time for a should-wake card when that is later.
 * Undefined for a dream feed (it has its own window) or a row without that point.
 */
export function deadlineLimit(row: PlanRow, point: GradientPoint | undefined): Date | undefined {
  if (!point || point === "dream_feed") return undefined;
  const at = pointTimeOf(row, point);
  if (!at) return undefined;
  let limit = Date.parse(at) + DECISION_GRACE_MS;
  if (point === "should_wake_by" && row.gradient?.mustWakeBy) {
    limit = Math.max(limit, Date.parse(row.gradient.mustWakeBy));
  }
  return new Date(limit);
}

/**
 * Whether `decision` still holds for a plan with `rows`. A card about no row always holds.
 * A card about a row needs the row, with its times as they were when the card was made: the
 * card's own `basis`. A card saved before LUL-74 has none: it is compared with the row in
 * `previousRows` (the plan it was shown with) when known, else the times its text states
 * must still include the row's point (`textStatesPoint`).
 */
export function decisionHolds(
  decision: DecisionRecord,
  rows: readonly PlanRow[],
  options: { previousRows?: readonly PlanRow[]; timeZone?: string } = {},
): boolean {
  if (!decision.rowId) return true;
  const row = rows.find((candidate) => candidate.id === decision.rowId);
  if (!row) return false;
  if (decision.basis !== undefined) return decision.basis === rowBasis(row);
  const old = options.previousRows?.find((candidate) => candidate.id === decision.rowId);
  if (old) return rowBasis(old) === rowBasis(row);
  return options.timeZone ? textStatesPoint(decision, row, options.timeZone) : true;
}

/** Any clock time in a text, with an AM/PM after it when there is one. */
const ANY_TIME = /(?<![\d:.,])(\d{1,2}):([0-5]\d)(?![\d:])(?:\s?([AaPp])\.?[Mm]\b)?/g;

/**
 * For a card saved before LUL-74 (no basis): whether the times in its text still include the
 * row's point. "Wake Arden by 16:55" once the should-wake time moved to 17:30 does not. A text
 * with no time, or a card about no point, says nothing to compare: it holds.
 */
export function textStatesPoint(decision: DecisionRecord, row: PlanRow, timeZone: string): boolean {
  const at = pointTimeOf(row, decision.point);
  if (!at) return true;
  const local = localParts(new Date(at), timeZone);
  const pointMinute = local.hour * 60 + local.minute;
  let anyTime = false;
  for (const match of decision.text.matchAll(ANY_TIME)) {
    const [, h, m, half] = match as unknown as [string, string, string, string | undefined];
    const hour = Number(h);
    if (hour > 23) continue;
    anyTime = true;
    const minute = Number(m);
    const hours =
      half !== undefined
        ? [(hour % 12) + (half.toLowerCase() === "p" ? 12 : 0)]
        : hour >= 1 && hour <= 12 && !h.startsWith("0")
          ? [hour % 12, (hour % 12) + 12]
          : [hour];
    if (hours.some((candidate) => candidate * 60 + minute === pointMinute)) return true;
  }
  return !anyTime;
}

/**
 * The card as the app may show it now, or undefined: past its deadline (or its point's
 * limit), or stale for the plan in force. The deadline sent is the capped one, so an app that
 * hides cards at their deadline (every build) hides it on time; the text has 12-hour times.
 */
export function liveDecision(
  decision: DecisionRecord,
  input: { now: Date; timeZone?: string; rows?: readonly PlanRow[] },
): DecisionRecord | undefined {
  const row = decision.rowId ? input.rows?.find((r) => r.id === decision.rowId) : undefined;
  const limit = row ? deadlineLimit(row, decision.point) : undefined;
  const given = decision.deadline ? Date.parse(decision.deadline) : undefined;
  const deadline =
    limit && (given === undefined || limit.getTime() < given) ? limit.getTime() : given;
  if (deadline !== undefined && deadline <= input.now.getTime()) return undefined;
  if (input.rows && !decisionHolds(decision, input.rows, { timeZone: input.timeZone })) {
    return undefined;
  }
  const reference = decision.pointAt
    ? new Date(decision.pointAt)
    : row && decision.point
      ? new Date(pointTimeOf(row, decision.point) ?? decision.shownAt)
      : new Date(decision.shownAt);
  return {
    ...decision,
    text: input.timeZone ? cardTimes(decision.text, input.timeZone, reference) : decision.text,
    ...(deadline !== undefined ? { deadline: new Date(deadline).toISOString() } : {}),
  };
}

/** "16:55", "4:55", "04:55" not already followed by AM/PM; not part of a longer number. */
const TIME_TOKEN = /(?<![\d:.,])(\d{1,2}):([0-5]\d)(?![\d:]|\s?[AaPp]\.?[Mm]\b)/g;

/**
 * The family's hour cycle is not stored, and the app shows times like "5:45 PM". The model
 * reads 24-hour times in its context and sometimes copies them ("16:55"): write every time of
 * a card the app's way. "16:55" is 4:55 PM, "00:30" 12:30 AM, "12:05" 12:05 PM. A time that
 * could be either ("4:00", from the prompt's examples) is the one nearer `reference` (the
 * card's point, else when it was shown). Numbers that are not times are left alone.
 */
export function cardTimes(text: string, timeZone: string, reference: Date): string {
  const local = localParts(reference, timeZone);
  const refMinute = local.hour * 60 + local.minute;
  const distance = (minute: number) => {
    const d = Math.abs(minute - refMinute) % 1440;
    return Math.min(d, 1440 - d);
  };
  return text.replace(TIME_TOKEN, (match, h: string, m: string) => {
    let hour = Number(h);
    if (hour > 23) return match;
    const minute = Number(m);
    if (hour >= 1 && hour <= 11 && !h.startsWith("0")) {
      // Either side of noon: take the one nearer the card's own time.
      const pm = hour + 12;
      if (distance(pm * 60 + minute) < distance(hour * 60 + minute)) hour = pm;
    }
    const twelve = hour % 12 === 0 ? 12 : hour % 12;
    return `${twelve}:${m} ${hour < 12 ? "AM" : "PM"}`;
  });
}
