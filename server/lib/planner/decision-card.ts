/**
 * LUL-74: keep a decision card true to the plan it was made from.
 *
 * A card about a plan row ("Wake Milo by 4:00 PM so bedtime stays near 7:00 PM") states that
 * row's times. When a later plan moves those times (a chat "let him sleep longer", a re-plan,
 * an undo), the card is stale: it is withdrawn, and the planner may send a new one. A card
 * about a gradient point also never outlives its point by long, and its times are written the
 * way the app shows them (12-hour, with AM/PM; LUL-75 writes them in the app's hour cycle).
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

function normalized(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const ms = Date.parse(value);
  return Number.isNaN(ms) ? value : new Date(ms).toISOString();
}

/**
 * What a card about `row` can state, as one comparable string: the row's kind, and
 * - for a gradient point, that point's time, plus the must-wake time for a should-wake card
 *   (its deadline runs to it);
 * - for a dream feed, its likely time;
 * - for a card about the row with no point, the row's earliest, likely and latest start.
 * Other times (canWakeFrom, a later `latest`, the stir points) can move under a re-plan without
 * making the card wrong, so they are left out: a card is withdrawn only when what it says moved.
 */
export function rowBasis(row: PlanRow, point: GradientPoint | undefined): string {
  if (!point) {
    return JSON.stringify([row.kind, normalized(row.earliest), normalized(row.likely), normalized(row.latest)]);
  }
  return JSON.stringify([
    row.kind,
    point,
    pointTimeOf(row, point) ?? null,
    point === "should_wake_by" ? normalized(row.gradient?.mustWakeBy) : null,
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
  const basis = rowBasis(row, decision.point);
  if (decision.basis !== undefined) return decision.basis === basis;
  const old = options.previousRows?.find((candidate) => candidate.id === decision.rowId);
  if (old) return rowBasis(old, decision.point) === basis;
  // Only a card saved before LUL-74 gets here (every newer card has a basis). Such a card is
  // gone within its point + DECISION_GRACE_MS of the deploy (liveDecision caps its deadline),
  // so this guess from its text is a short bridge, not a lasting rule.
  return options.timeZone ? textStatesPoint(decision, row, options.timeZone) : true;
}

/**
 * A clock time stands alone: at the start of the text or after a space or an opening
 * punctuation mark (not "?t=12:30" in a link, not "1.12:30"), and before the end of the text,
 * a space or punctuation (not "1:30:00"). An AM/PM after it is a whole word ("4:55 PM", "4:55
 * a.m."), never the start of one ("4:55 AMANDA").
 */
const BEFORE = String.raw`(?<=^|[\s(\[{"'“‘—–\-~≈*_«‹])`;
const CLOCK = String.raw`(\d{1,2}):([0-5]\d)`;
const HALF = String.raw`\s?([AaPp])\.?[Mm]\.?(?![A-Za-z])`;
const AFTER = String.raw`(?=$|[\s,;!?)\]}"'”’…—–\-*_»›]|[.:](?!\d))`;

/** What a clock time stands between, for another reader of model text (`replyInHourCycle`). */
export { BEFORE as TIME_BEFORE, AFTER as TIME_AFTER };

/** Any clock time in a text, with its AM/PM when it has one. */
const ANY_TIME = new RegExp(`${BEFORE}${CLOCK}(?:${HALF})?${AFTER}`, "g");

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
 * hides cards at their deadline (every build) hides it on time; the text has 12-hour times
 * (the response applies the app's hour cycle, LUL-75).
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
  // LUL-75: the structured time behind the card, if any. A card with none leaves a bare
  // "4:00" as written (it was read against when it was shown before).
  const pointTime = row && decision.point ? pointTimeOf(row, decision.point) : undefined;
  const reference = decision.pointAt
    ? new Date(decision.pointAt)
    : pointTime
      ? new Date(pointTime)
      : undefined;
  return {
    ...decision,
    text: input.timeZone ? cardTimes(decision.text, input.timeZone, reference) : decision.text,
    ...(deadline !== undefined ? { deadline: new Date(deadline).toISOString() } : {}),
  };
}

/** How the app writes a clock: "4:55 PM" (h12) or "16:55" (h23). LUL-75. */
export type HourCycle = "h12" | "h23";

/**
 * What joins two times in a range, after the start's closing marks (`*`, `_`, `»`, `›`):
 * - a dash (`-`, `–`, `—`) on the same line (never across a line break: a dash, `•`, or `*`
 *   starting a line after optional spaces/tabs is a list mark, never a range joiner; LUL-128), or
 * - a range word (`to`, `and`, `until`, `till`, `through`, `thru`), which may cross a line end,
 * followed by the end's opening marks (`~`, `≈`, `*`, `_`, `«`, `‹`).
 */
const RANGE_JOINER =
  /^[*_»›]*(?:[^\S\r\n]*[-–—][^\S\r\n]*|\s+(?:to|and|until|till|through|thru)\s+)[~≈*_«‹]*/;

/**
 * If `after` (the text immediately following a bare time) starts with a range joiner, returns the
 * remainder beginning at the range's end time; otherwise `undefined`. Shared by `cardTimes`
 * (`sharedHour`, LUL-128) and `replyInHourCycle` (LUL-120).
 */
export function afterRangeJoiner(after: string): string | undefined {
  const match = RANGE_JOINER.exec(after);
  return match ? after.slice(match[0].length) : undefined;
}

/**
 * The end of a range with one shared AM/PM, right after `afterRangeJoiner`: a 12-hour time with
 * its AM/PM, minutes or not ("11:00 PM", "5 pm"). Groups: the end's hour, minute (when written)
 * and AM/PM letter.
 */
const SHARED_HALF = new RegExp(`^(\\d{1,2})(?::([0-5]\\d))?${HALF}`);

/**
 * The 24-hour hour of a bare 1-12 start of a range with one AM/PM (`after` is the text after
 * it): the range's AM/PM, or the other one when that would put the start after the end
 * ("11:30-12:15 PM" stays morning). Undefined when it does not start such a range.
 */
function sharedHour(hour: number, minute: number, after: string): number | undefined {
  const tail = afterRangeJoiner(after);
  if (tail === undefined) return undefined;
  const shared = SHARED_HALF.exec(tail);
  if (!shared) return undefined;
  const [, endH, endM, endHalf] = shared as unknown as [string, string, string | undefined, string];
  const endHour = Number(endH);
  if (endHour < 1 || endHour > 12) return undefined;
  const pm = endHalf.toLowerCase() === "p";
  const end = ((endHour % 12) + (pm ? 12 : 0)) * 60 + Number(endM ?? 0);
  const start = (hour % 12) + (pm ? 12 : 0);
  return start * 60 + minute > end ? (start + 12) % 24 : start;
}

/**
 * An hour with no minutes, with its AM/PM ("7 PM", "7pm.", "2 a.m.") or bare (then only as the
 * start of a range with one AM/PM: "from 9 to 10 PM", "3-5 PM"). "7 PM-ish" is a time; "5 PMs"
 * is not.
 */
const HOUR_TOKEN = new RegExp(
  `${BEFORE}(\\d{1,2})(?:\\s?([AaPp])(\\.?)[Mm](\\.?)(?![A-Za-z]))?${AFTER}`,
  "g",
);

/**
 * Whether a dot after "p.m." / "pm." stays once the AM/PM is gone: it may also end the sentence
 * ("by 7:00 PM."). After "a.m." only at the end of the text or before a capital.
 */
function keptDot(innerDot: string | undefined, trailingDot: string | undefined, after: string): string {
  return trailingDot && (!innerDot || after === "" || /^\s+[A-Z]/.test(after)) ? "." : "";
}

/**
 * Any clock time to rewrite, with its AM/PM when it has one ("4:55 PM", "16:55pm"). A time
 * followed by a word that only starts like AM/PM ("4:55 AMANDA") is left alone.
 */
const CLOCK_TOKEN = new RegExp(
  `${BEFORE}${CLOCK}(?:\\s?([AaPp])(\\.?)[Mm](\\.?)(?![A-Za-z])|(?!\\s?[AaPp]\\.?[Mm]))${AFTER}`,
  "g",
);

/**
 * Every clock time of a model-written text (a card, the Home status line) in `cycle`: "4:55 PM"
 * (h12, the default: what older apps show) or "16:55" / "07:25" (h23, no AM/PM). The model reads
 * 24-hour times in its context and sometimes copies them ("16:55"). Marks around a time stay
 * ("~4:30", "**16:55**", "«16:55»"); a 24-hour time with a stray AM/PM ("16:55pm") is read as
 * 24-hour. A time that already has a 12-hour AM/PM is kept as written in h12 ("5:45pm").
 *
 * A time that could be either side of noon ("4:00", from the prompt's examples; "12:10", noon
 * or midnight) is the one nearer `reference`, the structured time behind the text (the card's
 * point). With no `reference` it is left as written: nothing says which it is. Numbers that are
 * not times are left alone. The start of a range with one AM/PM ("10:30-11:00 PM") takes the
 * range's AM/PM in h23 ("22:30-23:00") and stays as written in h12. An hour with no minutes
 * and an AM/PM ("7 PM", "2 a.m.") is "19:00" / "02:00" in h23 and stays as written in h12.
 */
export function cardTimes(
  text: string,
  timeZone: string,
  reference?: Date,
  cycle: HourCycle = "h12",
): string {
  let refMinute: number | undefined;
  if (reference) {
    const local = localParts(reference, timeZone);
    refMinute = local.hour * 60 + local.minute;
  }
  const distance = (minute: number) => {
    const d = Math.abs(minute - refMinute!) % 1440;
    return Math.min(d, 1440 - d);
  };
  // h23: first a bare hour that starts a range with one AM/PM ("9 to 10 PM", "11 to 12:30 PM"),
  // while its end still has the AM/PM; it becomes "21:00", which the h:mm pass keeps.
  const source = cycle === "h12" ? text : hourOnly(text, "bare");
  const withClock = source.replace(CLOCK_TOKEN, (match: string, ...groups: unknown[]) => {
    const [h, m, half, innerDot, trailingDot] = groups as [string, string, string?, string?, string?];
    const offset = groups[5] as number;
    const after = source.slice(offset + match.length);
    const dot = keptDot(innerDot, trailingDot, after);
    let hour = Number(h);
    if (hour > 23) return match;
    const minute = Number(m);
    if (half !== undefined && hour >= 1 && hour <= 12) {
      // Already 12-hour with AM/PM: h12 keeps it as written.
      if (cycle === "h12") return match;
      hour = (hour % 12) + (half.toLowerCase() === "p" ? 12 : 0);
    } else if (
      half === undefined &&
      hour >= 1 &&
      hour <= 12 &&
      !h.startsWith("0") &&
      sharedHour(hour, minute, after) !== undefined
    ) {
      // The start of a range with one AM/PM ("10:30-11:00 PM", "4:30 and 5 PM"): its AM/PM.
      // h12 keeps it as written: the one AM/PM already reads for both.
      if (cycle === "h12") return match;
      hour = sharedHour(hour, minute, after)!;
    } else if (half === undefined && hour >= 1 && hour <= 12 && !h.startsWith("0")) {
      // Either side of noon ("4:00"), or noon or midnight ("12:10"): take the one nearer the
      // card's own time. On a tie, 1-11 stay AM and 12 stays noon. No time to go by: as written.
      if (refMinute === undefined) return match;
      const am = hour % 12;
      const pm = am + 12;
      const [dAm, dPm] = [distance(am * 60 + minute), distance(pm * 60 + minute)];
      hour = dPm < dAm || (dPm === dAm && hour === 12) ? pm : am;
    }
    // "16:55", "07:25", "00:30", and "16:55pm" / "0:30 am": already a 24-hour hour.
    if (cycle === "h23") return `${String(hour).padStart(2, "0")}:${m}${half ? dot : ""}`;
    const twelve = hour % 12 === 0 ? 12 : hour % 12;
    return `${twelve}:${m} ${hour < 12 ? "AM" : "PM"}${half ? dot : ""}`;
  });
  // h12 keeps hour-only times as written ("7 PM"). In h23 they go last, so a range's end is
  // still "5 PM" when its start ("4:30 to 5 PM") is read.
  return cycle === "h12" ? withClock : hourOnly(withClock, "half");
}

/**
 * Hour-only times in 24-hour time: the bare starts of ranges with one AM/PM ("from 9 to 10 PM"
 * → "from 21:00 to 10 PM"), or the hours with an AM/PM ("7 PM" → "19:00"). Others are left
 * alone. Before a spaced dash a bare number is a range's start only after "from" / "between":
 * in "Day 2 – 3 PM nap" or "Naps: 2 - 7 PM" it is not a time, in "from 2 - 3 PM" it is. "to",
 * "until", "till", "and" and a dash with no spaces ("3-5 PM") need nothing before.
 */
const SPACED_DASH = /^[*_»›]*\s+[-–—]/;
const RANGE_OPENER = /(?:^|\s)(?:from|between)\s+[~≈*_«‹]*$/i;
function hourOnly(text: string, which: "bare" | "half"): string {
  return text.replace(HOUR_TOKEN, (match: string, ...groups: unknown[]) => {
    const [h, half, innerDot, trailingDot] = groups as [string, string?, string?, string?];
    const offset = groups[4] as number;
    const after = text.slice(offset + match.length);
    const bare = Number(h);
    if (bare < 1 || bare > 12 || (half === undefined) !== (which === "bare")) return match;
    const hour =
      half !== undefined
        ? (bare % 12) + (half.toLowerCase() === "p" ? 12 : 0)
        : h.startsWith("0") || (SPACED_DASH.test(after) && !RANGE_OPENER.test(text.slice(0, offset)))
          ? undefined
          : sharedHour(bare, 0, after);
    if (hour === undefined) return match;
    return `${String(hour).padStart(2, "0")}:00${half ? keptDot(innerDot, trailingDot, after) : ""}`;
  });
}

/**
 * LUL-99: how many clock times of `text` are bare: an "h:mm" that could be either side of noon
 * ("4:00"; "12:10", noon or midnight) with no AM/PM of its own. These are the times `cardTimes`
 * leaves as written when it has no reference, so they can be given no AM/PM and are not written
 * in 24-hour time. Run it on a text after `cardTimes`: with a reference none is left.
 *
 * Not bare: a time with AM/PM ("4:00 PM", "4:00pm", "4:00 p.m."); a 24-hour time ("16:55",
 * "07:30", "0:30": it says which side of noon it is); the start of a range with one AM/PM
 * ("4:00-4:30 PM", "4:30 and 5 PM": `cardTimes` gives it the range's). A range with no AM/PM
 * ("4:00-4:30") is two bare times. Not times at all, as for `cardTimes`: an hour with no
 * minutes ("by 4", "4 PM"), a duration in words ("in 40 min"), "1:30:00", a time in a link.
 * A duration written like a clock ("slept 1:30") does count: nothing tells it from a time.
 */
export function bareTimes(text: string): number {
  let count = 0;
  for (const match of text.matchAll(CLOCK_TOKEN)) {
    const [whole, h, m, half] = match as unknown as [string, string, string, string | undefined];
    const hour = Number(h);
    if (half !== undefined || hour < 1 || hour > 12 || h.startsWith("0")) continue;
    const after = text.slice(match.index + whole.length);
    if (sharedHour(hour, Number(m), after) === undefined) count += 1;
  }
  return count;
}
