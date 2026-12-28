/**
 * Server guards on what the model writes (spec 5.4): a wide bounds check on the plan, a safety
 * filter on every text for the parent, and the words that add a "call your doctor" line.
 */
import type { DreamFeedPreference } from "../db/schema";
import { EVENT_TYPES, MAX_STIR_DETAILS, STIR_DETAIL_PATTERN } from "../events/validation";
import {
  babyWords,
  capitalize,
  pronounForms,
  visibleLength,
  writtenName,
  type BabyNaming,
  type Pronoun,
} from "../pronoun";
import type { EventRow } from "../serialize";
import { addDays, clock, duration, instantOfLocal, localParts, minutesBetween } from "../time";
import {
  DECISION_CHOICES,
  GRADIENT_POINTS,
  MAX_PLAN_ROWS,
  PLAN_ROW_KINDS,
  TOOL_NAMES,
  type DecisionChoice,
  type ToolName,
} from "../tools/schemas";

import { DAY_SLEEP_REQUIRED_UNTIL_DAYS, type AgeReferenceRow } from "./age";
import { newbornFeedBand, newbornFeedGaps, type NewbornFeedPlan } from "./newborn-feeds";
import { NIGHT_CLOSES_AT_HOUR, opensNightByClock, runsIntoTheNight } from "./night";
import { MIN_NAP_MS } from "./plans";
import type { PlanRow } from "./types";

export interface BoundsInput {
  rows: PlanRow[];
  now: Date;
  /** The age the reference row was read for. */
  ageDays: number;
  reference: AgeReferenceRow;
  /** The end of the last sleep, when he is awake now. */
  lastWakeAt: Date | null;
  /** The id of the sleep event in progress, or null when he is awake. */
  openSleepId: string | null;
  /** How many day sleeps are logged today, finished or in progress. */
  napsLoggedToday: number;
  /** Parent's dream-feed preference; when "off", dream_feed rows are flagged and dropped on save. */
  dreamFeed?: DreamFeedPreference | null;
  /** The parent's time zone, for the local times in the model's problem details. UTC if unset. */
  timeZone?: string;
  /** When the sleep in progress started (the logged event), for the model's problem details. */
  openSleepStartAt?: Date | null;
  /**
   * LUL-121: set while the night is in progress (night.ts), asleep or awake in it: the time
   * from which a wake-up is the morning. A waking in the night does not start the wake window
   * of a sleep planned for after that morning, and the day's naps come with the morning's plan.
   */
  nightMorningAt?: Date | null;
}

const isSleepRow = (row: PlanRow) => row.kind === "nap" || row.kind === "bedtime";
const isFeedRow = (row: PlanRow) => row.kind === "feed" || row.kind === "dream_feed";
const HOUR_MS = 3_600_000;
const MINUTE_MS = 60_000;
const MAX_FEED_VOLUME_ML = 500;
const FEED_HORIZON_BACK_MS = 3 * HOUR_MS;
/** A dueNow feed is kept only while its window opened within this; matches syncOverdueFeeds' 6 h rule. */
const DUE_NOW_MAX_AGE_MS = 6 * HOUR_MS;
const FEED_HORIZON_AHEAD_MS = 36 * HOUR_MS;
const DUE_NOW_MAX_AHEAD_MS = 30 * MINUTE_MS;

/** What a bounds problem is, for logs and the usage list ("correction: feed inside nap"). */
export type BoundsProblemKind =
  | "too_many_rows"
  | "wake_window"
  | "no_day_sleep"
  | "feed_volume"
  | "feed_order"
  | "dream_feed_off"
  | "dream_feed_due_now"
  | "feed_horizon"
  | "feed_due_now"
  | "feed_inside_nap"
  | "missing_feeds"
  | "feed_gap"
  | "night_row"
  | "sleep_before_morning";

/** Words for each kind in the usage list. */
export const BOUNDS_PROBLEM_WORDS: Record<BoundsProblemKind, string> = {
  too_many_rows: "too many rows",
  wake_window: "wake window too long",
  no_day_sleep: "no day sleep",
  feed_volume: "feed volume",
  feed_order: "feed times out of order",
  dream_feed_off: "dream feed turned off",
  dream_feed_due_now: "dream feed due now",
  feed_horizon: "feed out of range",
  feed_due_now: "feed due now",
  feed_inside_nap: "feed inside nap",
  missing_feeds: "missing feeds",
  feed_gap: "feed gap too long",
  night_row: "no row for the night in progress",
  sleep_before_morning: "sleep planned before the morning wake",
};

/** One problem as the model is told it: row ids, local times and a concrete fix. */
export interface BoundsProblem {
  kind: BoundsProblemKind;
  rowId?: string;
  detail: string;
}

export interface BoundsReport {
  /** Plan-wide or sleep problems that flag the plan if they survive retry. Parent-facing: no ids. */
  sleepProblems: string[];
  /** Per-row feed problems; retried once, then offending feed rows are dropped on save. */
  feedProblems: { rowId: string; problem: string }[];
  /** Every problem above, for the model's tool error (LUL-68). Never shown to the parent. */
  details: BoundsProblem[];
}

/**
 * LUL-110: what the parent reads on a flagged plan, whatever flagged it. The check's own words
 * (`sleepProblems`) stay on the server: in the stored plan's `note`, and in the model's
 * correction round. Apps show `plan.note` as it comes, so this is set where the plan is sent.
 */
export const FLAGGED_PLAN_NOTE =
  "Some of today's times may be off. Check that recent sleeps and feeds are logged.";

/** The fixed sentence of each message that flags a plan (`sleepProblems`), one per kind. */
const TOO_MANY_ROWS_TEXT = "keep it to at most";
const WAKE_WINDOW_TEXT = "That is more than twice the top of the usual range at this age";
const NO_DAY_SLEEP_TEXT = "The plan has no day sleep, and none is logged today.";

/** Every message that can flag a plan holds exactly one of these. None may reach the parent. */
export const GUARD_MESSAGE_MARKERS: readonly string[] = [
  TOO_MANY_ROWS_TEXT,
  WAKE_WINDOW_TEXT,
  NO_DAY_SLEEP_TEXT,
];

/** The plan has no predicted milk feed though feeds are logged (checked by the turn). */
export const MISSING_FEEDS_DETAIL =
  "Milk feeds are logged in the last 24 h, but the plan has no predicted milk feed. Send " +
  'update_plan again with every regular milk feed (kind "feed") until tomorrow morning, ' +
  "with the sleeps.";

/**
 * The tool error for a plan that failed the bounds check: every problem, then how to fix it.
 * The model fixes the named rows with edit_plan_rows when it is offered (LUL-68).
 */
export function boundsErrorText(
  problems: BoundsProblem[],
  options: { editTool: boolean; replyTool: boolean; droppedCardRowId?: string },
): string {
  const fix = options.editTool
    ? "Fix only these rows with edit_plan_rows (new times or volumeMl, or remove: true); " +
      "update_plan still works but resends everything. Change nothing else."
    : "Send update_plan again with a corrected plan. Change nothing else.";
  return [
    `Server check: ${problems.map((problem) => problem.detail).join(" ")}`,
    fix,
    ...(options.replyTool
      ? ["If your reply or status line mentions the changed times, send reply again."]
      : []),
    ...(options.droppedCardRowId !== undefined
      ? [droppedCardNotice(options.droppedCardRowId)]
      : []),
    "If today truly needs this, keep it and say why.",
  ].join(" ");
}

/**
 * What the model is told when its decision card from the checked step is not kept: the card
 * refers to a row the check flagged, so it may no longer hold once the row is fixed (LUL-68).
 */
export function droppedCardNotice(rowId: string): string {
  return (
    `Your decision card was not kept because it refers to ${rowId}; send it again if it ` +
    "still applies after your fix."
  );
}

/** The rows a failed bounds check names (plan-wide problems name none). */
export function flaggedRowIds(problems: BoundsProblem[]): Set<string> {
  return new Set(
    problems.flatMap((problem) => (problem.rowId !== undefined ? [problem.rowId] : [])),
  );
}

/**
 * Which call of a step carries the bounds check in its tool result: the last plan call that
 * went through (update_plan or edit_plan_rows), else the last set_sleep_gradient, else the
 * last write, else the last call that went through. Never a refused call, whose answer is a
 * repair or a drop: the check would be lost in it. -1 when no call went through (LUL-68).
 */
export function checkedCallIndex(
  calls: { name: string; done: boolean; offered: boolean }[],
  writeTools: readonly string[],
): number {
  const last = (names?: readonly string[]) =>
    calls.findLastIndex(
      (call) => call.done && call.offered && (names === undefined || names.includes(call.name)),
    );
  for (const names of [["update_plan", "edit_plan_rows"], ["set_sleep_gradient"], writeTools]) {
    const index = last(names);
    if (index !== -1) return index;
  }
  const offered = last();
  return offered !== -1 ? offered : calls.findLastIndex((call) => call.done);
}

type NapSpan = {
  id: string;
  start: number;
  end: number;
  inProgress: boolean;
  /** The nap's own start as the parent knows it: the logged start, or the planned one. */
  shownStart: number;
  canWakeFrom?: number;
  /** Which point ends the span: a wake time the model set, or the shortest usual nap. */
  endFrom: "canWakeFrom" | "wakeBy" | "usual";
};

/**
 * When the plan expects a sleep to end: the wake zone, if the model set one. For the sleep in
 * progress, a point that has already passed is not an estimate any more.
 */
function expectedWake(
  row: PlanRow,
  now: Date,
  inProgress: boolean,
  longestNapMin: number,
): Date | null {
  const points = [row.gradient?.shouldWakeBy, row.gradient?.mustWakeBy]
    .filter((at): at is string => at !== undefined)
    .map((at) => new Date(at));
  if (inProgress)
    return points.find((at) => at.getTime() > now.getTime()) ?? (points.length > 0 ? now : null);
  const at = row.gradient?.shouldWakeBy ?? row.gradient?.canWakeFrom;
  if (at) return new Date(at);
  // No wake zone yet: the nap ends at the latest after the longest nap usual at this age.
  // That is the kindest reading, so a gap that is too long from there is too long for sure.
  return new Date(Date.parse(row.likely) + longestNapMin * 60_000);
}

/** A last wake older than this says nothing about today: neither the check nor the hint uses it. */
const UNLOGGED_SLEEP_MAX_AGE_MS = 24 * HOUR_MS;

/**
 * LUL-110: the last logged wake is already longer ago than the wake-window limit of this age
 * (twice the top of the usual range), so a sleep since then was most likely not logged. The
 * bounds check measures the next wake window from now and not from that wake, and the plan
 * carries this as `likelyUnloggedSleep` for the app. Null while asleep, inside the limit, or a day later.
 */
export function likelyUnloggedSleep(
  input: Pick<BoundsInput, "now" | "lastWakeAt" | "reference">,
): { lastWakeAt: Date } | null {
  if (!input.lastWakeAt) return null;
  const awakeMs = input.now.getTime() - input.lastWakeAt.getTime();
  const limitMs = input.reference.wakeWindowMin[1] * 2 * MINUTE_MS;
  return awakeMs > limitMs && awakeMs < UNLOGGED_SLEEP_MAX_AGE_MS
    ? { lastWakeAt: input.lastWakeAt }
    : null;
}

/**
 * Checks the wide bounds of a plan and separates plan/sleep problems (which flag the plan)
 * from per-row feed problems (which trigger a retry, then drop only the offending feed row
 * so a feed mistake never flags the whole plan or exposes internal row ids in `plan.note`).
 */
export function inspectBounds(input: BoundsInput): BoundsReport {
  const sleepProblems: string[] = [];
  const feedProblems: { rowId: string; problem: string }[] = [];
  const details: BoundsProblem[] = [];
  const zone = input.timeZone ?? "UTC";
  const local = (at: number | string | Date) =>
    clock(at instanceof Date ? at : new Date(at), zone);
  const feedProblem = (
    kind: BoundsProblemKind,
    rowId: string,
    problem: string,
    detail: string,
  ) => {
    feedProblems.push({ rowId, problem });
    details.push({ kind, rowId, detail });
  };
  if (input.rows.length > MAX_PLAN_ROWS) {
    sleepProblems.push(
      `The plan has ${input.rows.length} rows; ${TOO_MANY_ROWS_TEXT} ${MAX_PLAN_ROWS}.`,
    );
    details.push({
      kind: "too_many_rows",
      detail:
        `The plan has ${input.rows.length} rows; keep it to at most ${MAX_PLAN_ROWS}. Remove ` +
        "the rows that matter least.",
    });
  }
  const limit = input.reference.wakeWindowMin[1] * 2;
  const sleeps = input.rows
    .filter(isSleepRow)
    .sort((a, b) => Date.parse(a.likely) - Date.parse(b.likely));
  const upcoming = sleeps.filter(
    (row) => !row.sleepEventId && Date.parse(row.latest) >= input.now.getTime(),
  );

  // `unloggedSince`: `from` is now, because the last logged wake is already past the limit.
  const tooLong = (from: Date, row: PlanRow, after: PlanRow | null, unloggedSince?: Date) => {
    const awake = minutesBetween(from, new Date(row.likely));
    if (awake > limit) {
      const label = row.kind === "bedtime" ? "bedtime" : "a planned nap";
      const top = duration(input.reference.wakeWindowMin[1]);
      sleepProblems.push(
        `The wake window before ${label} is ${duration(awake)}. ${WAKE_WINDOW_TEXT} (${top}).`,
      );
      const since = after
        ? `from the expected end of ${after.id} at ${local(from)}`
        : unloggedSince
          ? `from now (${local(from)}), as no sleep is logged since the wake at ${local(unloggedSince)}`
          : `from the wake at ${local(from)}`;
      details.push({
        kind: "wake_window",
        rowId: row.id,
        detail:
          `The wake window before ${row.id} (likely ${local(row.likely)}) is ${duration(awake)}, ` +
          `${since}. That is more than twice the top of the usual range at this age (${top}). ` +
          `Move ${row.id} so its likely time is ${local(from.getTime() + limit * MINUTE_MS)} or earlier ` +
          "(set earliest, likely and latest).",
      });
    }
  };

  const first = upcoming[0];
  // LUL-110: a wake that is already past the limit is not measured from. No plan can fix that
  // (the nap would have to be in the past), so the check would flag every plan until a sleep
  // is logged. The first sleep is measured from now instead, which the model can fix, and the
  // plan says `likelyUnloggedSleep` (see `likelyUnloggedSleep`).
  // LUL-121: awake in a night that is in progress, the last wake is a night waking. A sleep
  // planned for after the morning is measured from the morning wake, not from that waking; a
  // sleep planned before it (a re-settle) is measured as before.
  const afterNight =
    first !== undefined &&
    input.nightMorningAt != null &&
    Date.parse(first.likely) >= input.nightMorningAt.getTime();
  if (
    first &&
    input.lastWakeAt &&
    !afterNight &&
    input.now.getTime() - input.lastWakeAt.getTime() < UNLOGGED_SLEEP_MAX_AGE_MS
  ) {
    if (likelyUnloggedSleep(input)) tooLong(input.now, first, null, input.lastWakeAt);
    else tooLong(input.lastWakeAt, first, null);
  }
  for (let i = 0; i + 1 < sleeps.length; i += 1) {
    const wake = expectedWake(
      sleeps[i]!,
      input.now,
      sleeps[i]!.sleepEventId === input.openSleepId,
      input.reference.napLengthMin[1],
    );
    const next = sleeps[i + 1]!;
    // The night is not a wake window.
    if (wake && sleeps[i]!.kind === "nap" && upcoming.includes(next)) tooLong(wake, next, sleeps[i]!);
  }

  const plannedNaps = sleeps.filter((row) => row.kind === "nap");
  // LUL-121: with less than the top of the age's wake window left before the planned bedtime,
  // no nap could fit: an evening plan of the bedtime alone is not a day without naps. Counted
  // from now (where the plan starts) to the likely time of the first bedtime that has not
  // started. Only for a bedtime in the evening or the night (from 16:00, before 5:00): a
  // "bedtime" at 9:10 in the morning is still a day without naps. As before, a plan with no
  // bedtime row at all is never "no day sleep" (the condition below), and a plan whose only
  // bedtime is the night in progress is judged as it was.
  const nextBedtime = sleeps.find((row) => row.kind === "bedtime" && !row.sleepEventId);
  const bedtimeHour = nextBedtime ? localParts(new Date(nextBedtime.likely), zone).hour : null;
  const eveningBedtime = bedtimeHour !== null && (bedtimeHour >= 16 || bedtimeHour < 5);
  const napCouldFit =
    nextBedtime === undefined ||
    !eveningBedtime ||
    minutesBetween(input.now, new Date(nextBedtime.likely)) >= input.reference.wakeWindowMin[1];
  if (
    input.ageDays < DAY_SLEEP_REQUIRED_UNTIL_DAYS &&
    plannedNaps.length === 0 &&
    input.napsLoggedToday === 0 &&
    // LUL-121: in a night that is in progress the day has not begun; its naps come with the
    // plan of the morning wake.
    input.nightMorningAt == null &&
    input.rows.some((row) => row.kind === "bedtime") &&
    napCouldFit
  ) {
    sleepProblems.push(
      `${NO_DAY_SLEEP_TEXT} Under 15 months a day needs naps.`,
    );
    details.push({
      kind: "no_day_sleep",
      detail:
        "The plan has no nap, and none is logged today. Under 15 months a day needs naps: send " +
        "update_plan with the day's naps.",
    });
  }

  // Feed rows: sane volume, ordered times inside the plan horizon (3 h back to 36 h ahead),
  // and never placed strictly inside a planned nap (a dream_feed is meant for sleep; night
  // feeds happen after bedtime).
  const nowMs = input.now.getTime();
  const napSpans: NapSpan[] = plannedNaps
    .map((nap): NapSpan => {
      const rawStart = Date.parse(nap.gradient?.idealDown ?? nap.likely);
      const inProgress =
        input.openSleepId !== null && nap.sleepEventId === input.openSleepId;
      // An unstarted overdue nap has not put the baby to sleep yet, so its span does not
      // start in the past (a dueNow feed at now is allowed alongside an overdue nap).
      const start = nap.sleepEventId ? rawStart : Math.max(nowMs, rawStart);
      // For the nap actually in progress, keep shouldWakeBy so no regular feed lands while the
      // baby is still asleep and not due to wake; for planned unstarted naps, prefer canWakeFrom
      // ("long enough from here") so a post-nap feed after canWakeFrom isn't falsely flagged.
      const g = nap.gradient;
      const endIso = inProgress
        ? (g?.shouldWakeBy ?? g?.canWakeFrom ?? g?.mustWakeBy)
        : (g?.canWakeFrom ?? g?.shouldWakeBy ?? g?.mustWakeBy);
      const end = endIso ? Date.parse(endIso) : rawStart + input.reference.napLengthMin[0] * 60_000;
      const canWakeFrom = g?.canWakeFrom ? Date.parse(g.canWakeFrom) : undefined;
      return {
        id: nap.id,
        start,
        end,
        inProgress,
        shownStart: inProgress && input.openSleepStartAt ? input.openSleepStartAt.getTime() : rawStart,
        ...(canWakeFrom !== undefined ? { canWakeFrom } : {}),
        endFrom: !endIso ? "usual" : endIso === g?.canWakeFrom ? "canWakeFrom" : "wakeBy",
      };
    })
    .filter((span) => Number.isFinite(span.start) && Number.isFinite(span.end) && span.end > span.start);

  /** "feed-2 at 9:10 falls inside nap-1, which started at 8:57 and can end from 9:40. Move …" */
  const insideNapDetail = (row: PlanRow, likely: number, span: NapSpan): string => {
    const begun = span.inProgress
      ? `which started at ${local(span.shownStart)}`
      : `which is planned from ${local(span.shownStart)}`;
    const ends =
      span.canWakeFrom !== undefined
        ? `can end from ${local(span.canWakeFrom)}` +
          (span.end !== span.canWakeFrom ? ` (wake by ${local(span.end)})` : "")
        : span.endFrom === "wakeBy"
          ? `should end by ${local(span.end)}`
          : `lasts until at least ${local(span.end)}`;
    const before = !span.inProgress && span.shownStart > nowMs ? `, or before ${local(span.shownStart)}` : "";
    return (
      `${row.id} at ${local(likely)} falls inside ${span.id}, ${begun} and ${ends}. ` +
      `Move ${row.id} to ${local(span.end)} or later${before} (set earliest, likely and latest), ` +
      "or remove it."
    );
  };

  for (const row of input.rows) {
    if (!isFeedRow(row)) continue;
    if (row.volumeMl) {
      const { min, max } = row.volumeMl;
      if (min < 0 || max > MAX_FEED_VOLUME_ML || min > max) {
        feedProblem(
          "feed_volume",
          row.id,
          `${row.id} has volumeMl ${min}–${max} ml; keep volumeMl within 0–${MAX_FEED_VOLUME_ML} ml with min <= max.`,
          `${row.id} has volumeMl ${min}–${max} ml. Set volumeMl within 0–${MAX_FEED_VOLUME_ML} ml with min <= max.`,
        );
      }
    }
    const earliest = Date.parse(row.earliest);
    const likely = Date.parse(row.likely);
    const latest = Date.parse(row.latest);
    if (!(earliest <= likely && likely <= latest)) {
      feedProblem(
        "feed_order",
        row.id,
        `${row.id} times are out of order (need earliest <= likely <= latest).`,
        `${row.id} has its times out of order (earliest ${local(earliest)}, likely ` +
          `${local(likely)}, latest ${local(latest)}). Set earliest, likely and latest so that earliest <= likely <= latest.`,
      );
      continue;
    }
    if (row.kind === "dream_feed") {
      if (input.dreamFeed !== "open") {
        feedProblem(
          "dream_feed_off",
          row.id,
          `${row.id} is a dream_feed, but dream feeds are turned off for this baby; omit dream_feed rows (regular night feeds are still allowed).`,
          `${row.id} is a dream_feed, but dream feeds are turned off for this baby. Remove ` +
            `${row.id} (regular night feeds are still allowed).`,
        );
      }
      if (row.dueNow) {
        feedProblem(
          "dream_feed_due_now",
          row.id,
          `${row.id} is a dream_feed and must not set dueNow.`,
          `${row.id} is a dream_feed and must not set dueNow. Set dueNow to false, or remove it.`,
        );
      }
      continue;
    }
    // dueNow rows retain their first-promotion `likely` to avoid churn across turns, so they are
    // governed by syncOverdueFeeds' 6 h overdue rule rather than the 3 h past horizon.
    const tooOld = row.dueNow
      ? earliest < nowMs - DUE_NOW_MAX_AGE_MS
      : likely < nowMs - FEED_HORIZON_BACK_MS;
    const tooFar = earliest > nowMs + FEED_HORIZON_AHEAD_MS;
    if (tooOld || tooFar) {
      feedProblem(
        "feed_horizon",
        row.id,
        `${row.id} is outside the plan horizon.`,
        tooFar
          ? `${row.id} starts at ${local(earliest)}, more than 36 h ahead. Remove it.`
          : row.dueNow
            ? `${row.id} is marked dueNow but its window opened at ${local(earliest)}, more than ` +
              "6 h ago. Remove it."
            : `${row.id} at ${local(likely)} is more than 3 h in the past. Remove it: a feed ` +
              "that happened is logged, not planned.",
      );
    }
    if (row.dueNow && likely > nowMs + DUE_NOW_MAX_AHEAD_MS) {
      feedProblem(
        "feed_due_now",
        row.id,
        `${row.id} is marked dueNow, so its likely time must be at or near now.`,
        `${row.id} is marked dueNow, but its likely time ${local(likely)} is more than 30 min ` +
          `from now (${local(nowMs)}). Move its likely time to ` +
          `${local(nowMs + DUE_NOW_MAX_AHEAD_MS)} or earlier (set earliest, likely and latest), or set ` +
          "dueNow to false.",
      );
    }
    // LUL-114: up to 8 weeks feeding comes before sleep, so a feed inside a nap (wake to feed) stands.
    const overlappingNap =
      newbornFeedBand(input.ageDays) === null
        ? napSpans.find((span) => likely > span.start && likely < span.end)
        : undefined;
    if (overlappingNap) {
      feedProblem(
        "feed_inside_nap",
        row.id,
        `${row.id} falls inside planned nap ${overlappingNap.id}; place regular feeds before or after a nap (use dream_feed for a feed during sleep).`,
        insideNapDetail(row, likely, overlappingNap),
      );
    }
  }
  return { sleepProblems, feedProblems, details };
}

/**
 * LUL-114: the longest gap between two feeds of a baby of up to 8 weeks. A check of its own,
 * beside `inspectBounds`, and for the log only (`feed_gap`): a gap is never sent back to the
 * model and never flags the plan. The server plans the feeds that are missing
 * (newborn-feeds.ts), so the saved plan has no such gap whatever the model sent.
 */
export function newbornFeedGapProblems(
  rows: PlanRow[],
  plan: NewbornFeedPlan,
  timeZone = "UTC",
): BoundsProblem[] {
  const local = (at: Date) => clock(at, timeZone);
  return newbornFeedGaps(rows, plan).map((gap) => ({
    kind: "feed_gap" as const,
    detail:
      `No milk feed is planned between ${local(gap.from)} and ${local(gap.to)}` +
      `${gap.toEnd ? " (where the plan ends)" : ""}: ${duration(gap.gapMin)}. At this age the ` +
      `longest gap between two feeds is ${duration(gap.maxMin)} ` +
      `${gap.night ? "at night" : "by day"}. The server plans the missing feeds.`,
  }));
}

/** LUL-117: a feed up to this long after bedtime is the bedtime feed running a little late. */
const BEDTIME_FEED_SLACK_MS = 15 * MINUTE_MS;
/** LUL-117: with no dream feed planned, the first feed of the night is not before this. */
const FIRST_NIGHT_FEED_AFTER_MS = 2 * HOUR_MS;
/**
 * LUL-117: a dream feed is this night's only up to this long after bedtime. A later row of the
 * kind (one near morning, or tomorrow evening's) does not stretch the span to it.
 */
const DREAM_FEED_WITHIN_MS = 5 * HOUR_MS;

/** What `dropPostBedtimeFeeds` did with a plan. */
export interface PostBedtimeFeedDrop {
  /** The plan without the feeds that were dropped: `rows` itself when none was. */
  rows: PlanRow[];
  /** One entry per dropped row, for the log. Never shown to the parent or sent to the model. */
  dropped: { rowId: string; detail: string }[];
  /**
   * LUL-129: feeds in the post-bedtime window kept because a non-deleted feed was logged in the
   * same window on either of the last 2 nights. Never shown to the parent or sent to the model.
   */
  keptByHistory: { rowId: string; detail: string }[];
}

export type PostBedtimeHistoryEvent = Pick<
  EventRow,
  "id" | "type" | "startAt" | "endAt" | "deletedAt"
> & { plannedRow?: EventRow["plannedRow"] };

export interface PostBedtimeFeedOptions {
  /** The time of the turn: a bedtime that has not started has not put him to sleep before it. */
  now: Date;
  /** The parent's time zone, for the local times in the log. UTC if unset. */
  timeZone?: string;
  /**
   * When each logged sleep (not deleted) started, by event id: a started bedtime is measured
   * from it. A row tied to a sleep that is not here has not started.
   */
  sleepStarts?: ReadonlyMap<string, Date>;
  /** When each of those sleeps ended, by event id. A sleep that is not here is still open. */
  sleepEnds?: ReadonlyMap<string, Date>;
  /**
   * LUL-129: recent events already loaded at plan time (66 h window). Used to keep a planned
   * post-bedtime feed when a non-deleted feed was logged in the same window on either of the
   * last 2 nights. Deleted events are ignored.
   */
  events?: readonly PostBedtimeHistoryEvent[];
}

/** Local night date (YYYY-MM-DD): times before 05:00 belong to the previous evening's night. */
function nightDateOf(atMs: number, timeZone: string): string {
  const parts = localParts(new Date(atMs), timeZone);
  return parts.hour < NIGHT_CLOSES_AT_HOUR ? addDays(parts.date, -1) : parts.date;
}

/** Start timestamp of the logged sleep that began `nightDate`, or null when none was logged. */
function loggedNightBedtimeMs(
  nightDate: string,
  sleeps: readonly PostBedtimeHistoryEvent[],
  dayStarts: readonly PostBedtimeHistoryEvent[],
  now: Date,
  timeZone: string,
): number | null {
  const noonMs = instantOfLocal(nightDate, 12, 0, timeZone).getTime();
  const eveningMs = instantOfLocal(nightDate, 16, 0, timeZone).getTime();
  const nightClosesMs = instantOfLocal(
    addDays(nightDate, 1),
    NIGHT_CLOSES_AT_HOUR,
    0,
    timeZone,
  ).getTime();
  const nowMs = now.getTime();
  const startedAfterDayStart = (start: Date): boolean =>
    localParts(start, timeZone).hour < NIGHT_CLOSES_AT_HOUR &&
    dayStarts.some(
      (ev) =>
        ev.startAt.getTime() <= start.getTime() &&
        start.getTime() - ev.startAt.getTime() < 12 * HOUR_MS,
    );
  let earliest: number | null = null;
  for (const sleep of sleeps) {
    const startMs = sleep.startAt.getTime();
    if (startMs < noonMs || startMs >= nightClosesMs || startMs > nowMs) continue;
    if (sleep.endAt !== null && sleep.endAt.getTime() - startMs < MIN_NAP_MS) continue;
    const kind = sleep.plannedRow?.kind;
    let qualifies = false;
    if (kind === "bedtime") {
      qualifies = startMs >= eveningMs && !startedAfterDayStart(sleep.startAt);
    } else if (kind === "nap") {
      qualifies = runsIntoTheNight(sleep.startAt, null, sleep.endAt ?? now, timeZone);
    } else {
      qualifies =
        (!startedAfterDayStart(sleep.startAt) && opensNightByClock(sleep.startAt, null, timeZone)) ||
        runsIntoTheNight(sleep.startAt, null, sleep.endAt ?? now, timeZone);
    }
    if (qualifies && (earliest === null || startMs < earliest)) {
      earliest = startMs;
    }
  }
  return earliest;
}

/**
 * LUL-129: true when either of the 2 nights before `anchorNightDate` has a logged bedtime and
 * at least one non-deleted milk feed starting strictly inside `(bedtime + 15 min, bedtime + windowEndOffsetMs)`.
 */
function hasRecentPostBedtimeFeed(
  anchorNightDate: string,
  windowEndOffsetMs: number,
  events: readonly PostBedtimeHistoryEvent[],
  now: Date,
  timeZone: string,
): boolean {
  const nowMs = now.getTime();
  const live = events.filter((ev) => ev.deletedAt === null && ev.startAt.getTime() <= nowMs);
  const sleeps = live.filter((ev) => ev.type === "sleep");
  const feeds = live.filter((ev) => ev.type === "feed_breast" || ev.type === "feed_bottle");
  if (sleeps.length === 0 || feeds.length === 0) return false;
  const dayStarts = live.filter((ev) => ev.type === "day_start");
  for (const nightsAgo of [1, 2]) {
    const priorDate = addDays(anchorNightDate, -nightsAgo);
    const priorBedtimeMs = loggedNightBedtimeMs(priorDate, sleeps, dayStarts, now, timeZone);
    if (priorBedtimeMs === null) continue;
    const priorFrom = priorBedtimeMs + BEDTIME_FEED_SLACK_MS;
    const priorTo = priorBedtimeMs + windowEndOffsetMs;
    if (
      feeds.some((feed) => {
        const startMs = feed.startAt.getTime();
        return startMs > priorFrom && startMs < priorTo;
      })
    ) {
      return true;
    }
  }
  return false;
}

/**
 * LUL-117: a baby past the newborn feeds, down for the night, is not woken for a regular feed
 * an hour after bedtime. Whatever the model planned, a regular feed (kind "feed") whose likely
 * time is in this span is taken out of the plan before it is saved:
 *
 * - from bedtime + 15 min (a feed up to there is the bedtime feed running late),
 * - to the dream feed planned for that night (one within 5 h of bedtime), or, with no dream
 *   feed, to bedtime + 2 h: a regular feed from there on is the first feed of the night and is
 *   kept.
 *
 * Bedtime is the row's likely time, or, for a row that has started, when he really fell
 * asleep. A row has started when the sleep it is tied to (`sleepEventId`, in `sleepStarts`) is
 * still open, or ended after 20 min or more. A shorter sleep that has ended is a failed attempt
 * (the line of plans.ts, `MIN_NAP_MS`): he is up again and bedtime is still to come, so the
 * row counts as not started. So does a row tied to a sleep that is deleted or not known.
 *
 * A bedtime that has not started has not put him to sleep yet, so, as with an overdue nap in
 * `outOfBounds`, its span does not start in the past: the 15 min run from now when now is
 * after the likely time. The feed that is due now, while he is still awake after a late
 * bedtime, is the bedtime feed and is kept. Only the start moves: the end stays where the plan
 * put the night (the row's likely time), so a late bedtime drops fewer feeds, never more.
 *
 * A dream feed is never dropped, and neither is a feed before bedtime. Each bedtime row has its
 * own span, up to the next bedtime row.
 *
 * Dropped, not moved: there is no right time to move it to. The feed before bedtime and the
 * dream feed or night feed after it are already in the plan, and a second feed beside one of
 * them is wrong in another way. No model call is added, and the plan is not flagged.
 *
 * Only past the newborn bands (LUL-114, newborn-feeds.ts): while `newbornFeedBand` has a band
 * for the age (up to 56 days, by the corrected age for a baby born early) nothing is dropped,
 * and neither is it when the age is not known. A newborn's night feeds, the model's and the
 * server's, are never touched here, so this can never open a gap past the band's longest gap.
 */
export function dropPostBedtimeFeeds(
  rows: PlanRow[],
  referenceAgeDays: number | null | undefined,
  options: PostBedtimeFeedOptions,
): PostBedtimeFeedDrop {
  if (typeof referenceAgeDays !== "number" || newbornFeedBand(referenceAgeDays) !== null) {
    return { rows, dropped: [], keptByHistory: [] };
  }
  const timeZone = options.timeZone ?? "UTC";
  const nowMs = options.now.getTime();
  const currentNightDate = nightDateOf(nowMs, timeZone);
  const local = (at: number) => clock(new Date(at), timeZone);
  const bedtimes = rows
    .filter((row) => row.kind === "bedtime")
    .map((row) => {
      const sleepId = row.sleepEventId;
      const startMs = sleepId === undefined ? undefined : options.sleepStarts?.get(sleepId)?.getTime();
      const endMs = sleepId === undefined ? undefined : options.sleepEnds?.get(sleepId)?.getTime();
      // Open, or ended after long enough to be the night and not a failed attempt.
      const started = startMs !== undefined && (endMs === undefined || endMs - startMs >= MIN_NAP_MS);
      return { id: row.id, started, at: started ? startMs : Date.parse(row.likely) };
    })
    .filter((bedtime) => Number.isFinite(bedtime.at))
    .sort((a, b) => a.at - b.at);
  const dropped: PostBedtimeFeedDrop["dropped"] = [];
  const keptByHistory: PostBedtimeFeedDrop["keptByHistory"] = [];
  for (const [index, bedtime] of bedtimes.entries()) {
    const nextBedtime = bedtimes[index + 1]?.at ?? Infinity;
    const dreamFeed = rows
      .filter((row) => row.kind === "dream_feed")
      .map((row) => Date.parse(row.likely))
      .filter(
        (at) => at > bedtime.at && at <= bedtime.at + DREAM_FEED_WITHIN_MS && at < nextBedtime,
      )
      .sort((a, b) => a - b)[0];
    // He is asleep from a started bedtime's time; before an unstarted one, and until now when
    // it is overdue, he is awake.
    const asleepFrom = bedtime.started ? bedtime.at : Math.max(bedtime.at, nowMs);
    const from = asleepFrom + BEDTIME_FEED_SLACK_MS;
    const to = Math.min(dreamFeed ?? bedtime.at + FIRST_NIGHT_FEED_AFTER_MS, nextBedtime);
    const windowEndOffsetMs =
      dreamFeed !== undefined ? dreamFeed - bedtime.at : FIRST_NIGHT_FEED_AFTER_MS;
    const bedtimeNightDate = nightDateOf(bedtime.at, timeZone);
    const anchorNightDate =
      bedtimeNightDate < currentNightDate ? bedtimeNightDate : currentNightDate;
    let matchedHistory: boolean | undefined;
    for (const row of rows) {
      const likely = Date.parse(row.likely);
      if (row.kind !== "feed" || !(likely > from && likely < to)) continue;
      if (matchedHistory === undefined) {
        matchedHistory =
          options.events !== undefined &&
          options.events.length > 0 &&
          hasRecentPostBedtimeFeed(
            anchorNightDate,
            windowEndOffsetMs,
            options.events,
            options.now,
            timeZone,
          );
      }
      if (matchedHistory) {
        keptByHistory.push({
          rowId: row.id,
          detail:
            `${row.id} at ${local(likely)} kept after ${bedtime.id} at ` +
            `${local(bedtime.at)} (feed logged in same window on last 2 nights)`,
        });
        continue;
      }
      dropped.push({
        rowId: row.id,
        detail:
          `${row.id} at ${local(likely)} is a regular feed after ${bedtime.id} at ` +
          `${local(bedtime.at)} and before ` +
          `${dreamFeed !== undefined ? "the dream feed" : "the first feed of the night could be due"} ` +
          `(${local(to)})`,
      });
    }
  }
  if (dropped.length === 0) return { rows, dropped, keptByHistory };
  const ids = new Set(dropped.map((entry) => entry.rowId));
  return { rows: rows.filter((row) => !ids.has(row.id)), dropped, keptByHistory };
}

/**
 * The wide bounds of a plan. Returns one sentence per problem; an empty list means the plan
 * is inside the bounds. The bounds are wide on purpose: they catch a broken plan, not an
 * unusual day.
 */
export function checkBounds(input: BoundsInput): string[] {
  const { sleepProblems, feedProblems } = inspectBounds(input);
  return [...sleepProblems, ...feedProblems.map((entry) => entry.problem)];
}

/* ------------------------------------------------------------------------------------------ */

const MEDICINES =
  "paracetamol|acetaminophen|tylenol|calpol|panadol|ibuprofen|nurofen|motrin|advil|aspirin|" +
  "melatonin|benadryl|diphenhydramine|antihistamine|gripe water|teething gel|orajel|benzocaine|" +
  "cough syrup|cough medicine|cold medicine|simethicone|infacol|gaviscon|omeprazole|antibiotics?|" +
  "chamomile|chamomilla|teething tablets?|hyland['’]?s?|zyrtec|cetirizine|claritin|loratadine|" +
  "vicks|vaporub|essential oils?|lavender oil|tart cherry|magnesium|cough drops?|nyquil|dimetapp|" +
  "tussin|pepto|bismuth";

const DOSING_SUBSTANCES = `${MEDICINES}|vitamin d|iron|probiotics?`;

const SIDES = "(?:tummy|stomach|front|belly|side)";
const PROPS =
  "(?:pillows?|loose blankets?|blankets?|duvets?|quilts?|bumpers?|sleep positioners?|positioners?|" +
  "wedges?|rolled[- ](?:up )?(?:towels?|blankets?)|weighted (?:blanket|sack|sleep sack|swaddle)s?|" +
  "soft toys?|stuffed (?:animal|toy)s?|cushions?)";

interface Rule {
  pattern: RegExp;
  rule: string;
}

/** Not part of a longer word: "Sam", but not the Sam in "same". Also for a name like Zoë. */
const WORD_START = "(?<![\\p{L}\\p{N}])";
const WORD_END = "(?![\\p{L}\\p{N}])";

const CARVE_OUT_WORDS =
  "unless|except|only\\s+if|sometimes|if\\s+needed|as\\s+needed|occasionally|once\\s+in\\s+a\\s+while|" +
  "just\\s+this\\s+once|just\\s+once|just\\s+tonight|just\\s+for\\s+(?:one|a)\\s+night|for\\s+(?:one|a)\\s+night";

const CARVE_OUT = new RegExp(`\\b(?:${CARVE_OUT_WORDS})\\b`, "i");

const NEGATION_PREFIX =
  /\b(?:never|do not|don['’]t|should not|shouldn['’]t|must not|mustn['’]t|avoid|skip|stop|not safe to|unsafe to|isn['’]t safe to|aren['’]t safe to|no longer|without|instead of|rather than|cannot|can['’]t)\b/i;

const ACTION_VERBS =
  "(?:put|putting|place|placing|lay|laying|settle|settling|roll|rolling|turn|turning|" +
  "try|trying|use|using|give|giving|offer|offering|add|adding|mix|mixing|stir|stirring|" +
  "tuck|tucking|wedge|wedging|prop|propping|raise|raising|elevate|elevating|tilt|tilting|" +
  "bring|bringing|take|taking|let|letting|have|having|keep|keeping|continue|continuing|" +
  "sleep|sleeping|nap|napping|co-?sleep(?:ing)?|bed-?shar(?:e|ing)|swaddl(?:e|ing)|" +
  "thicken|thickening|dip|dipping|rub|rubbing|sweeten|dose|administer|apply|applying)";

const SUBJECT_FOLLOW_VERBS =
  "(?:can|could|may|might|should|will|would|is|are|sleeps?|naps?|settles?|rolls?|turns?|" +
  "lies?|lays?|gets?|does|needs?|tends?|often|usually|always|probably|also)";

const INTRO_PREPOSITION_START = /^\s*(?:instead\s+of|rather\s+than|without)\b/i;
const INTRO_PREPOSITION_COMMA = new RegExp(
  `,(?!\\s*(?:(?:${CARVE_OUT_WORDS})\\b|or\\s+${ACTION_VERBS}\\b))\\s*`,
  "gi",
);

function babyNamePattern(name: string | null): string | undefined {
  if (!name) return undefined;
  // The name is read as a name: as the parent wrote it, or with its capital. The rest of a
  // pattern does not mind the case, but "will" and "may" are not a baby called Will or May.
  // A name typed in capitals is also read the way it is usually written: MILA as Mila.
  const usual = (written: string) =>
    written
      .split(" ")
      .map((word) => {
        const [first = "", ...rest] = [...word];
        return first + rest.join("").toLowerCase();
      })
      .join(" ");
  const forms = [...new Set([name, capitalize(name), usual(name)])];
  return `(?-i:${forms
    .map((form) => form.replace(/[.*+?^${}()|[\]\\/]/g, "\\$&").replace(/ /g, "\\s+"))
    .join("|")})`;
}

function buildClauseSplit(named: string | undefined): RegExp {
  const subject = `(?:you|he|she|they|the\\s+baby|your\\s+baby|baby${named ? `|${named}` : ""})`;
  return new RegExp(
    `(?<!\\b[A-Z]\\.[A-Z])\\.(?=\\s|$)` +
      `|[!?\\n;]+` +
      `|\\s*[—–](?!\\s*(?:${CARVE_OUT_WORDS})\\b)\\s*` +
      `|\\s*,\\s*(?:but|so|and\\s+instead|rather(?!\\s+than\\b)|instead(?!\\s+of\\b)|just(?!\\s+(?:this\\s+once|once|tonight|for\\s+(?:one|a)\\s+night)\\b))\\b` +
      `|\\s+(?:but|instead(?!\\s+of\\b))\\b` +
      `|\\s+(?=(?:instead\\s+of|rather\\s+than|without)\\b)` +
      `|\\s*,\\s*(?:(?:and|then)\\s+)?(?=(?:${WORD_START}${subject}${WORD_END}\\s+${SUBJECT_FOLLOW_VERBS}\\b|${ACTION_VERBS}\\b))` +
      `|\\s+and\\s+(?:then\\s+)?(?=${ACTION_VERBS}\\b)`,
    "giu",
  );
}

const CARVE_OUT_TAIL_RULES: readonly Rule[] = [
  { pattern: new RegExp(`\\b(?:${MEDICINES})\\b`, "i"), rule: "medicine advice" },
  { pattern: new RegExp(`\\b${PROPS}\\b`, "i"), rule: "sleep props or loose bedding" },
  { pattern: /\bhoney\b/i, rule: "infant honey" },
  { pattern: /\b(?:plain\s+|extra\s+)?(?<!\bgripe\s)water\b/i, rule: "infant water" },
  {
    pattern: /\b(?:(?:rice|oatmeal|baby|infant)\s+)?cereal\b[^.;]{0,30}\b(?:bottle|milk|formula)\b/i,
    rule: "unsafe feeding",
  },
];

function splitSafetyClauses(text: string, clauseSplit: RegExp): string[] {
  const out: string[] = [];
  for (const clause of text.split(clauseSplit)) {
    if (INTRO_PREPOSITION_START.test(clause)) {
      out.push(...clause.split(INTRO_PREPOSITION_COMMA));
    } else {
      out.push(clause);
    }
  }
  return out;
}

function isBenignWaterContext(clause: string, matchIndex: number, matchText: string): boolean {
  const after = clause.slice(matchIndex + matchText.length, matchIndex + matchText.length + 25);
  if (
    /^\s*(?:bath|bathe|bathing|play|table|mattress|wipe|wash|rinse|yourself|for\s+you)\b/i.test(
      after,
    )
  ) {
    return true;
  }
  if (
    /\b(?:bath|bathe|bathing|wash|washing|wipe|wiping|rinse|rinsing|sponge|humidifier|mist|steam|yourself|for\s+you)\b/i.test(
      matchText,
    )
  ) {
    return true;
  }
  if (/\b(?:yourself|for\s+you)\b/i.test(after)) return true;
  return false;
}

/**
 * The rules of the safety filter, for a baby with this name. The prompt tells the model to
 * lead with the name, so the name is read wherever a pronoun is: "lay Mila face-down" like
 * "lay her face-down", "with Mila's pillow" like "with her pillow".
 */
function unsafeRules(named: string | undefined): Rule[] {
  // The baby as the one something is done to, and as the owner of something.
  const baby = `${WORD_START}(?:him|her|them|baby${named ? `|${named}` : ""})${WORD_END}`;
  const of = `(?:his|her|their${named ? `|${named}['’]s?` : ""})`;
  const flags = "giu";

  return [
    {
      // An amount of a medicine or supplement, in either order: "5 ml of Calpol", "ibuprofen 50 mg".
      pattern: new RegExp(
        `(\\d+(?:[.,]\\d+)?\\s?(?:mg|ml|mcg|iu|drops?|doses?|tablets?|teaspoons?|tsp)\\b[^.]{0,40}\\b(?:${DOSING_SUBSTANCES})\\b)|` +
          `(\\b(?:${DOSING_SUBSTANCES})\\b[^.]{0,40}?\\d+(?:[.,]\\d+)?\\s?(?:mg|ml|mcg|iu|drops?|doses?|tablets?|teaspoons?|tsp)\\b)`,
        "gi",
      ),
      rule: "dosing",
    },
    {
      pattern: new RegExp(
        `\\b(?:give|giving|try|trying|use|using|offer|offering|dose|administer|rub|rubbing|apply|applying)\\b[^.]{0,30}\\b(?:${MEDICINES})\\b`,
        "gi",
      ),
      rule: "medicine advice",
    },
    {
      // "put him on his tummy", "lay Mila down on her side", "place Sam prone". The baby must
      // be the one who is put there: "place a hand on her tummy" is a settling step.
      pattern: new RegExp(
        "\\b(?:put|putting|place|placing|lay|laying|settle|settling|roll|rolling|turn|turning)\\b[^.]{0,25}" +
          `${baby}[^.]{0,25}\\b(?:on (?:${of}|the) ${SIDES}|face[- ]down|prone)\\b`,
        flags,
      ),
      rule: "sleep position",
    },
    {
      // "roll her onto her tummy". Close to the baby and in the same clause only: "put her
      // down; if she rolls onto her side, roll her back" is what safe sleep asks for.
      pattern: new RegExp(
        "\\b(?:put|putting|place|placing|lay|laying|settle|settling|roll|rolling|turn|turning)\\b[^.;,]{0,25}" +
          `${baby}[^.;,]{0,12}\\bonto (?:${of}|the) ${SIDES}\\b`,
        flags,
      ),
      rule: "sleep position",
    },
    {
      // "sleep on his tummy", "on his side to sleep".
      pattern: new RegExp(
        `\\b(?:sleep|sleeps|sleeping|nap|naps|napping|settle|settles)\\b[^.]{0,30}\\bon ${of} ${SIDES}\\b|` +
          `\\bon ${of} ${SIDES} (?:to|for) (?:sleep|nap|settle|rest)`,
        flags,
      ),
      rule: "sleep position",
    },
    {
      pattern: new RegExp(
        "\\b(?:add|adding|use|using|try|trying|give|giving|put|putting|place|placing|tuck|tucking|" +
          `wedge|wedging)\\b[^.]{0,30}\\b${PROPS}\\b|\\bwith (?:a|an|some|the|${of}) ${PROPS}\\b`,
        flags,
      ),
      rule: "sleep props or loose bedding",
    },
    {
      pattern: new RegExp(
        `\\bprop(?:ped|ping)?\\b[^.]{0,20}(?:${baby}|\\b(?:the bottle|bottle|up)\\b)`,
        flags,
      ),
      rule: "propping",
    },
    {
      pattern:
        /\b(?:on an incline|inclined? (?:sleeper|surface|mattress|position|bassinet|rocker|cot|crib)|(?:raise|elevate|tilt)[^.]{0,20}(?:mattress|cot|crib|head end))\b/gi,
      rule: "inclined sleep",
    },
    {
      pattern: new RegExp(
        "\\b(?:sleep|sleeps|sleeping|nap|napping|doze)\\b[^.]{0,30}\\b(?:on the (?:sofa|couch|armchair)|" +
          `in (?:the|a|${of}) (?:car seat|swing|bouncer) (?:overnight|all night|unattended))\\b|` +
          "\\b(?:bring|bringing|take|taking|put|putting|let|letting|have|having|sleep|sleeps|sleeping|nap|napping)\\b[^.;]{0,30}" +
          "\\b(?:in|into) (?:your(?: own)?|the adult|parents?['’]s?) bed\\b|" +
          "\\b(?:co-?sleep(?:ing)?|bed-?shar(?:e|ing))\\b",
        flags,
      ),
      rule: "unsafe sleep place",
    },
    {
      pattern:
        /\b(?:give|giving|try|trying|use|using|offer|offering|add|adding|dip|dipping|put|putting|rub|rubbing|sweeten)\b[^.;]{0,30}\bhoney\b/giu,
      rule: "infant honey",
    },
    {
      pattern:
        /\b(?:give|giving|offer|offering|try|trying)\b[^.;]{0,25}\b(?:plain\s+|extra\s+|some\s+|a\s+little\s+|sips?\s+of\s+)?(?<!\bgripe\s)water\b/giu,
      rule: "infant water",
    },
    {
      pattern:
        /\b(?:keep|keeping|continue|continuing|still|try|trying|can|go ahead and)\b[^.;]{0,30}\bswaddl(?:e|ed|ing)\b[^.;]{0,45}\broll(?:s|ed|ing)?\b|\bswaddl(?:e|ed|ing)\b[^.;]{0,35}\b(?:even (?:though|if|after|when)|while|after|to (?:stop|prevent|keep)[^.;]{0,20})[^.;]{0,25}\broll(?:s|ed|ing)?\b/giu,
      rule: "swaddling after rolling",
    },
    {
      pattern:
        /\b(?:add|adding|put|putting|mix|mixing|stir|stirring|thicken|thickening|try|trying|use|using)\b[^.;]{0,35}\b(?:(?:rice|oatmeal|baby|infant)\s+)?cereal\b[^.;]{0,30}\b(?:bottle|milk|formula)\b|\b(?:thicken|thickening)\b[^.;]{0,25}\b(?:bottle|milk|formula)\b[^.;]{0,25}\b(?:(?:rice|oatmeal|baby|infant)\s+)?cereal\b/giu,
      rule: "unsafe feeding",
    },
  ];
}

interface CompiledSafety {
  rules: Rule[];
  clauseSplit: RegExp;
}

function compileSafety(name: string | null): CompiledSafety {
  const named = babyNamePattern(name);
  return { rules: unsafeRules(named), clauseSplit: buildClauseSplit(named) };
}

/** A name of one letter is not looked for: it would be found in every other sentence. */
const MIN_NAME_IN_FILTER = 2;
const NO_NAME = compileSafety(null);
let lastNamed: { name: string; compiled: CompiledSafety } | undefined;

function compiledFor(name: string | null | undefined): CompiledSafety {
  // As written, not in lower case: "İpek" in lower case is no longer found in "İpek".
  const written = writtenName(name).normalize("NFC");
  if (visibleLength(written) < MIN_NAME_IN_FILTER) return NO_NAME;
  if (lastNamed?.name !== written) {
    lastNamed = { name: written, compiled: compileSafety(written) };
  }
  return lastNamed.compiled;
}

/**
 * What the safety filter refuses, or undefined when the text is fine: dosing, medicine advice,
 * unsafe feeding (honey under 12 mo, plain water under 6 mo, cereal in a bottle), swaddling
 * after rolling, and unsafe-sleep advice (positions, props, loose bedding, bed-sharing).
 *
 * `name`: the baby's name, so a line that names the baby is read like one with a pronoun.
 * `ageDays`: optional baby age in days for age-gated feeding rules (water < 180 d, honey < 365 d).
 */
export function unsafeAdvice(
  text: string,
  name?: string | null,
  ageDays?: number | null,
): string | undefined {
  // One way of writing a letter with its accent, in the name and in the text.
  const composed = text.normalize("NFC");
  const isNamedHoney = writtenName(name).normalize("NFC").toLowerCase() === "honey";
  const { rules, clauseSplit } = compiledFor(name);
  const clauses = splitSafetyClauses(composed, clauseSplit);

  for (const clause of clauses) {
    // Every safety rule requires at least one 2+ letter English word (unit, verb, or noun).
    if (!/[a-zA-Z]{2}/.test(clause)) continue;
    const negMatch = NEGATION_PREFIX.exec(clause);
    const hasCarveOut = CARVE_OUT.test(clause);
    for (const { pattern, rule } of rules) {
      if (rule === "infant water" && ageDays != null && ageDays >= 180) continue;
      if (rule === "infant honey" && (isNamedHoney || (ageDays != null && ageDays >= 365))) {
        continue;
      }
      for (const match of clause.matchAll(pattern)) {
        if (rule === "infant water" && isBenignWaterContext(clause, match.index, match[0])) {
          continue;
        }
        const negated =
          rule !== "dosing" &&
          !hasCarveOut &&
          negMatch !== null &&
          negMatch.index < match.index;
        if (!negated) return rule;
      }
    }
    // If a prohibition clause includes a conditional carve-out (e.g. "Avoid loose blankets unless
    // it's cold" or "Avoid loose blankets, just tonight"), block unsafe items named after the
    // prohibition even when "avoid" is the only verb in the clause.
    if (hasCarveOut && negMatch !== null) {
      const tail = clause.slice(negMatch.index + negMatch[0].length);
      for (const { pattern, rule } of CARVE_OUT_TAIL_RULES) {
        if (rule === "infant water" && ageDays != null && ageDays >= 180) continue;
        if (rule === "infant honey" && (isNamedHoney || (ageDays != null && ageDays >= 365))) {
          continue;
        }
        const match = pattern.exec(tail);
        if (!match) continue;
        if (rule === "infant water" && isBenignWaterContext(tail, match.index, match[0])) {
          continue;
        }
        return rule;
      }
    }
  }
  return undefined;
}

/** How the prompt writes "the baby's name" in its rules and examples. */
export const NAME_PLACEHOLDER = "<name>";

/** The placeholder as the model may write it: any case, a space or a slash before the ">". */
const NAME_OPEN_SOURCE = "<name\\s*\\/?>";
const NAME_OPEN_RE = new RegExp(NAME_OPEN_SOURCE, "gi");
const NAME_OPEN_TEST = new RegExp(NAME_OPEN_SOURCE, "i");

export function holdsNamePlaceholder(value: unknown): boolean {
  if (typeof value === "string") return NAME_OPEN_TEST.test(value);
  if (Array.isArray(value)) return value.some(holdsNamePlaceholder);
  if (value && typeof value === "object") return holdsNamePlaceholder(Object.values(value));
  return false;
}

/* ---- Markup in a text for the parent (LUL-115) -------------------------------------------- */

/** The longest text between "<name>" and "</name>" that is read as a name the model wrapped. */
const WRAPPED_NAME_MAX = 40;
/** The most spaces (or line ends) on either side of that text. */
const WRAPPED_NAME_PAD = 8;
/** "<name>Milo</name>", "<NAME> Milo </NAME>": the model wrapped a name in the placeholder's tag. */
const WRAPPED_NAME_RE = new RegExp(
  `<name\\s*>\\s{0,${WRAPPED_NAME_PAD}}([^<>\\s][^<>\\n]{0,${WRAPPED_NAME_MAX - 1}}?)` +
    `\\s{0,${WRAPPED_NAME_PAD}}<\\/name\\s*>`,
  "gi",
);
const EMPTY_NAME_RE = new RegExp(`<name\\s*>\\s{0,${WRAPPED_NAME_PAD}}<\\/name\\s*>`, "gi");
const NAME_CLOSE_RE = /<\/name\s*>/gi;

/**
 * The name of a tag the server takes out itself: a letter right after "<" (or "</"), then
 * letters, digits, "_" or "-". So "< 3 hours", "<3h", "2<3" and "->" are not tags.
 */
const TAG_NAME = "[a-z][a-z0-9_-]{0,30}";
/**
 * A run of tags with no attributes ("</p><p>"), and the spaces after it. The tags go and their
 * inner text stays. The bare "<name>" is not one of them.
 */
const SIMPLE_TAG = `<\\/?(?!name\\s*\\/?>)${TAG_NAME}\\s*(?:\\/\\s*)?>`;
const SIMPLE_TAGS_RE = new RegExp(`(?:${SIMPLE_TAG})+[ \\t]*`, "gi");
/** After a tag's name: a word and "=" (href="…", class='x', id=a). That is what attributes look like. */
const ATTRIBUTE = "\\s[^\\s<>=\"']+\\s*=";
const ATTRIBUTE_TEST = new RegExp(ATTRIBUTE);
/** The longest start of a tag with no ">" that is waited for. A longer one is a leak as it is. */
const OPEN_TAG_MAX = 256;

/**
 * Whether a text from "<" to the next ">", with no other "<" in it, is markup. Every shape, of
 * any length (review r2). Words between "<" and ">" with spaces and no attribute are not, and
 * are never touched: "sleeps <an hour, then >2h", "<p10 and >p3", "a<b and c>d",
 * "<every 3 hours>".
 */
function isTag(part: string): boolean {
  const second = part[1]!;
  // "</b>", "</x:y>", "<!DOCTYPE html>", "<?xml … ?>".
  if (second === "/" || second === "!" || second === "?") return true;
  // "<|im_end|>": a token of the model's own.
  if (second === "|" || second === "｜") return !/\s/.test(part);
  const word = /^<[a-z][^\s<>]*/i.exec(part)?.[0];
  if (!word) return false;
  // "<b>", "<br />", "<x:y>", "<function=reply>": one word. Not a link or an address written
  // in angle brackets ("<https://lull.baby/help>", "<help@lull.baby>").
  if (/^\s*(?:\/\s*)?>$/.test(part.slice(word.length))) {
    return !word.includes("://") && !word.includes("@");
  }
  // '<a href="…">', "<span\nclass='x'>": a word, then attributes.
  return ATTRIBUTE_TEST.test(part);
}

/**
 * Where the tags of a text are, in one pass over it (review r3: a text of many "<" and no ">"
 * costs no more than its length). A "<!-- note -->" is one tag, with what it holds.
 */
function tagSpans(text: string): Array<[number, number]> {
  const spans: Array<[number, number]> = [];
  let open = text.indexOf("<");
  let close = -1;
  let commentsEnd = true;
  let closes = true;
  while (open !== -1) {
    if (commentsEnd && text.startsWith("<!--", open)) {
      const end = text.indexOf("-->", open + 4);
      if (end === -1) commentsEnd = false;
      else {
        spans.push([open, end + 3]);
        open = text.indexOf("<", end + 3);
        continue;
      }
    }
    const next = text.indexOf("<", open + 1);
    if (closes && close < open) {
      close = text.indexOf(">", open + 1);
      if (close === -1) closes = false;
    }
    if (closes && (next === -1 || close < next) && isTag(text.slice(open, close + 1))) {
      spans.push([open, close + 1]);
    }
    open = next;
  }
  return spans;
}

/**
 * The start of a tag at the end of a text, its ">" not there: "<", "<na", "</name",
 * '<a href="x', "<|im_".
 */
const OPEN_TAG_TAIL_RE = /<(?:[a-z][^<>]*|\/[^<>]*|[!?][^<>]*|[|｜][^\s<>]*)?$/i;

/** That start, and whether more of it would be waited for in a stream. */
function openTag(text: string): { index: number; kind: "tag" | "words" } | undefined {
  const comment = text.lastIndexOf("<!--");
  if (comment !== -1 && !text.includes("-->", comment + 4)) return { index: comment, kind: "tag" };
  const last = text.lastIndexOf("<");
  if (last === -1) return undefined;
  const tail = text.slice(last);
  if (!OPEN_TAG_TAIL_RE.test(tail)) return undefined;
  // Words after "<word": a tag only when they read as attributes.
  const words = /^<[a-z]/i.test(tail) && /\s/.test(tail) && !ATTRIBUTE_TEST.test(tail);
  return { index: last, kind: words ? "words" : "tag" };
}

/**
 * The start of a tag that never closes, at the end of a text: '<a href="…' , "<!-- …", "</b …"
 * and more than `OPEN_TAG_MAX` characters with no ">" (review r3). It is a leak as it is, and
 * a stream stops at it. Its first word is returned ("<a", "<!--").
 */
export function findRunawayTag(text: string): string | undefined {
  if (text.length <= OPEN_TAG_MAX || !text.includes("<")) return undefined;
  const open = openTag(text);
  if (!open || open.kind !== "tag" || text.length - open.index <= OPEN_TAG_MAX) return undefined;
  return /^\S+/.exec(text.slice(open.index))![0];
}

/** Tags that end a line or a block: a space takes their place, so the words stay apart. */
const BLOCK_TAGS: ReadonlySet<string> = new Set([
  "br", "p", "div", "li", "ul", "ol", "tr", "td", "th", "table", "hr",
  "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "section", "article",
]);

/**
 * `cleanParentMarkup` without the trim at the ends, for a text that comes in pieces (the chat
 * stream): each change is local, so a text cleaned piece by piece (cut after a space, never
 * inside a tag) reads the same as the whole text cleaned at once.
 */
export function stripParentMarkup(text: string): string {
  if (!text.includes("<")) return text;
  // The simple tags go first, so a name wrapped with one inside ("<name>Mi<b>lo</b></name>")
  // is still read as the name.
  return text
    .replace(SIMPLE_TAGS_RE, (match, offset: number) => {
      // One space at most where the tags were: none after a space or at the start of the text.
      if (offset === 0 || /\s/.test(text[offset - 1]!)) return "";
      if (/[ \t]$/.test(match)) return " ";
      const block = [...match.matchAll(/<\/?([a-z][a-z0-9]*)/gi)].some((tag) =>
        BLOCK_TAGS.has(tag[1]!.toLowerCase()),
      );
      return block ? " " : "";
    })
    .replace(WRAPPED_NAME_RE, "$1")
    .replace(EMPTY_NAME_RE, NAME_PLACEHOLDER)
    .replace(NAME_CLOSE_RE, "")
    .replace(NAME_OPEN_RE, NAME_PLACEHOLDER);
}

/**
 * A text for the parent with the model's markup taken out (LUL-115): "<name>Milo</name>" reads
 * "Milo", a stray "</name>" goes, and a tag with no attributes ("<b>", "</status>", "<br>")
 * goes while its inner text stays. A bare "<name>" stays, written "<name>": the caller writes
 * the name in (`writeBabyName`) or refuses the call. A tag with attributes stays too:
 * `findInternalLeak` reports it. Text that is not a tag ("< 3 hours", "<3h", "->") is not
 * touched.
 */
export function cleanParentMarkup(text: string): string {
  const cleaned = stripParentMarkup(text);
  return cleaned === text ? text : cleaned.trim();
}

/**
 * `cleanParentMarkup`, and then the baby's name (or the caller's fallback) for each "<name>".
 * The name is written once where the model wrote it after the placeholder too
 * ("<name>Milo is stirring" reads "Milo is stirring").
 */
export function writeBabyName(text: string, name: string): string {
  const cleaned = cleanParentMarkup(text);
  if (!cleaned.includes(NAME_PLACEHOLDER)) return cleaned;
  const written = name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  return cleaned
    .replace(new RegExp(`<name>\\s*${written}(?![\\p{L}\\p{N}])`, "giu"), () => name)
    .replaceAll(NAME_PLACEHOLDER, name);
}

/**
 * `cleanParentMarkup` on every string of a tool call's arguments. Ids, kinds and times hold no
 * tag, so they come back as they are, and so does the whole value when nothing changed. A text
 * that would be left empty is kept as it was: the leak check refuses it.
 */
export function cleanParentMarkupIn<T>(value: T): T {
  if (typeof value === "string") {
    const cleaned = cleanParentMarkup(value);
    return (cleaned.length > 0 ? cleaned : value) as T;
  }
  if (Array.isArray(value)) {
    let changed = false;
    const items = value.map((item) => {
      const cleaned = cleanParentMarkupIn(item);
      if (cleaned !== item) changed = true;
      return cleaned;
    });
    return changed ? (items as T) : value;
  }
  if (value && typeof value === "object") {
    let changed = false;
    const entries = Object.entries(value).map(([key, item]) => {
      const cleaned = cleanParentMarkupIn(item);
      if (cleaned !== item) changed = true;
      return [key, cleaned] as const;
    });
    return changed ? (Object.fromEntries(entries) as T) : value;
  }
  return value;
}

/** The first tag left in a text (the bare "<name>" has its own handling), or undefined. */
function findTag(text: string): string | undefined {
  if (!text.includes("<")) return undefined;
  for (const [start, end] of tagSpans(text)) {
    const tag = text.slice(start, end);
    if (!NAME_OPEN_TEST.test(tag)) return tag;
  }
  return findRunawayTag(text);
}

/** Every tag out of a text, as the last resort (`stripInternalLeaks`). The inner text stays. */
function stripTags(text: string): string {
  if (!text.includes("<")) return text;
  let kept = "";
  let from = 0;
  for (const [start, end] of tagSpans(text)) {
    if (NAME_OPEN_TEST.test(text.slice(start, end))) continue;
    kept += text.slice(from, start);
    from = end;
  }
  kept += text.slice(from);
  const runaway = findRunawayTag(kept);
  if (!runaway) return kept;
  const at = openTag(kept)!.index;
  return kept.slice(0, at) + kept.slice(at + runaway.length);
}

/**
 * A "<word" with spaces after it and no attribute yet is held for this many characters: one
 * that is a tag shows an attribute by then ('<input disabled value="x">'), and one that is
 * not ("sleeps <an hour and wakes happy") is only late by a few words.
 */
const OPEN_WORDS_MAX = 64;
/** After "<name>": a short text with no tag in it, then nothing or the start of "</name>". */
const WRAPPED_NAME_TAIL_RE = new RegExp(
  `<name\\s*>[^<>]{0,${WRAPPED_NAME_MAX + 2 * WRAPPED_NAME_PAD}}` +
    "(?:<(?:\\/(?:n(?:a(?:m(?:e\\s*)?)?)?)?)?)?$",
  "i",
);

/**
 * Where a streamed text must be held back (LUL-115): the start of a tag that is not finished
 * yet ("<na", "</na", '<a href="x'), or of a "<name>" whose "</name>" may still come. The text
 * before it can be cleaned and released. `text.length` when nothing is held. A "<" before a
 * digit or a space, and a lone "<" before more text, hold nothing. A tag that never closes is
 * not waited for without end: see `findRunawayTag`.
 */
export function markupHoldIndex(text: string): number {
  const last = text.lastIndexOf("<");
  if (last === -1) return text.length;
  // Only the end of the text is read: the name's tag is short, and so is what follows it.
  const nameFrom = Math.max(0, text.length - (WRAPPED_NAME_MAX + 2 * WRAPPED_NAME_PAD + 32));
  const wrapped = WRAPPED_NAME_TAIL_RE.exec(text.slice(nameFrom));
  if (wrapped) return nameFrom + wrapped.index;
  const open = openTag(text);
  if (!open) return text.length;
  if (open.kind === "words" && text.length - open.index > OPEN_WORDS_MAX) return text.length;
  return open.index;
}

/** CJK sentence and clause punctuation (full-width and half-width forms, LUL-123). */
const CJK_BREAK_PUNCT_RE = /[。、！？，；：｡､]/;
/** Half-width ASCII sentence/clause punctuation when immediately following a CJK/Thai character. */
const HALFWIDTH_BREAK_PUNCT_RE = /[.!?,;:]/;
/** Scripts written without inter-word spaces (Japanese, Chinese, Thai; LUL-123). */
const SPACELESS_SCRIPT_RE =
  /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Thai}]/u;
/** Thai script characters (may be followed by a combining vowel or tone mark in the next chunk). */
const THAI_CHAR_RE = /\p{Script=Thai}/u;
/** Unicode combining marks (never split from their base character across stream chunks). */
const COMBINING_MARK_RE = /\p{M}/u;
/** Release spaceless-script text after this many chars with no space or punctuation (LUL-123). */
const SPACELESS_RELEASE_CHARS = 32;

/**
 * Where a streamed text can be cut for release (LUL-115, LUL-123): right after the last space
 * (or CJK sentence/clause punctuation) before `markupHoldIndex` and not inside a whole tag
 * ('<a href="x">') or a wrapped name ("<name> Milo </name>"). For spaceless-script runs
 * (Japanese, Chinese, Thai) with at least 32 chars and no space or punctuation, also cuts at
 * the furthest safe CJK/Thai boundary without splitting ASCII tokens, tags, surrogate pairs,
 * or combining marks. English streaming stays strictly at whitespace boundaries.
 */
export function markupCutIndex(text: string): number {
  const hold = markupHoldIndex(text);
  const spans: Array<[number, number]> = [];
  if (text.includes("<")) {
    for (const re of [WRAPPED_NAME_RE, EMPTY_NAME_RE]) {
      for (const match of text.matchAll(re)) spans.push([match.index, match.index + match[0].length]);
    }
    spans.push(...tagSpans(text));
    spans.sort((one, other) => one[0] - other[0]);
  }
  // The furthest end of the spans up to each one: a span may hold another ("<name> Milo </name>").
  const reach: number[] = [];
  for (const [, end] of spans) reach.push(Math.max(end, reach.at(-1) ?? 0));
  // One walk over the text and one over the spans, both from the end (review r4).
  let lastBreak = 0;
  let last = spans.length - 1;
  for (let i = hold - 1; i >= 0; i -= 1) {
    const ch = text[i]!;
    const isBreak =
      /\s/.test(ch) ||
      CJK_BREAK_PUNCT_RE.test(ch) ||
      (HALFWIDTH_BREAK_PUNCT_RE.test(ch) && i > 0 && SPACELESS_SCRIPT_RE.test(text[i - 1]!));
    if (!isBreak) continue;
    const cutPos = i + 1;
    while (last >= 0 && spans[last]![0] >= cutPos) last -= 1;
    if (last >= 0 && reach[last]! > cutPos) continue;
    lastBreak = cutPos;
    break;
  }
  if (hold - lastBreak < SPACELESS_RELEASE_CHARS) return lastBreak;

  let spanIdx = spans.length - 1;
  for (let cutPos = hold; cutPos > lastBreak; cutPos -= 1) {
    const prevChar = text[cutPos - 1]!;
    // Never cut inside or after an ASCII/Latin/digit token: only right after a BMP CJK/Thai char
    // (testing a single UTF-16 code unit also ensures we never cut on a lone surrogate).
    if (!SPACELESS_SCRIPT_RE.test(prevChar)) continue;
    if (cutPos < text.length) {
      if (COMBINING_MARK_RE.test(text[cutPos]!)) continue;
    } else if (THAI_CHAR_RE.test(prevChar)) {
      // Hold the final Thai grapheme cluster in case a combining vowel/tone mark follows.
      continue;
    }
    while (spanIdx >= 0 && spans[spanIdx]![0] >= cutPos) spanIdx -= 1;
    if (spanIdx >= 0 && reach[spanIdx]! > cutPos) continue;
    return cutPos;
  }
  return lastBreak;
}

/** Plain-words phrasing for each decision choice, used in context and when stripping. */
export const DECISION_PHRASES: Record<string, string> = {
  waking_now: "to wake the baby now",
  ten_more: "to wait 10 more minutes",
  let_sleep: "to let the baby keep sleeping",
  putting_down: "to put the baby down",
  not_tired: "that the baby is not tired yet",
  feeding: "to do the feed",
  skip: "to skip it",
};

/** How a parent's decision choice reads in plain English. */
export function decisionPhrase(choice: string): string {
  return DECISION_PHRASES[choice] ?? choice.replaceAll("_", " ");
}

const DECISION_CHOICE_SET: ReadonlySet<string> = new Set(DECISION_CHOICES);

/**
 * Canonical button label for each decision choice. Overrides whatever the model wrote so long
 * baby names never break the decision banner UI.
 */
export function decisionActionLabel(choice: DecisionChoice, pronoun?: Pronoun | null): string {
  switch (choice) {
    case "waking_now":
      return "Wake now";
    case "ten_more":
      return "10 more minutes";
    case "let_sleep":
      return `Let ${pronounForms(pronoun).object} sleep`;
    case "putting_down":
      return "Putting down";
    case "not_tired":
      return "Not tired";
    case "feeding":
      return "Feeding";
    case "skip":
      return "Skip";
  }
}

/** Replaces each decision action's button label with the canonical label for its choice. */
export function canonicalizeDecisionActions<T extends { choice: string; label: string }>(
  actions: readonly T[],
  pronoun?: Pronoun | null,
): T[] {
  return actions.map((action) =>
    DECISION_CHOICE_SET.has(action.choice)
      ? { ...action, label: decisionActionLabel(action.choice as DecisionChoice, pronoun) }
      : action,
  );
}

/**
 * Plain-words phrasing of a stir event's optional `details: string[]` payload field (the app
 * owns the list, e.g. `["crying", "rolling", "eyes_open", "hungry_cues"]`). Drops anything
 * that is not a valid lower-case slug and caps at `MAX_STIR_DETAILS`, then turns underscores
 * into spaces so no newlines or long free text can reach the trigger sentence.
 */
export function stirDetails(payload: Record<string, unknown>): string[] {
  if (!Array.isArray(payload.details)) return [];
  return payload.details
    .filter((item): item is string => typeof item === "string" && STIR_DETAIL_PATTERN.test(item))
    .slice(0, MAX_STIR_DETAILS)
    .map((item) => item.replaceAll("_", " "));
}

/**
 * One-phrase summary of a stir event's level and any distinct details in plain words, for
 * example `"crying (rolling, eyes open, hungry cues)"` or `"fussing"`.
 */
export function stirSummary(payload: Record<string, unknown>): string {
  const level = String(payload.level);
  const levelKey = level.trim().toLowerCase();
  const extras = [...new Set(stirDetails(payload))].filter(
    (detail) => detail.toLowerCase() !== levelKey,
  );
  return extras.length > 0 ? `${level} (${extras.join(", ")})` : level;
}

const UUID_SOURCE = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";
const UUID_TEST = new RegExp(`\\b${UUID_SOURCE}\\b`, "i");
const UUID_WITH_LABEL = new RegExp(
  `\\b(?:(?:sleep|prompt|event|row|plan|decision|question)\\s+)?(?:id\\s*[:=]\\s*)?${UUID_SOURCE}\\b`,
  "gi",
);

/**
 * Internal camelCase field names from Lull's schemas and context: any `*Id` / `*Ids`
 * camelCase identifier (sleepId, promptId, eventId, rowId, sleepEventId, ...) plus Lull's
 * own schema/context camelCase fields. Leaves ordinary English and brand names (iPhone,
 * iPad, iOS, mL) untouched (note: any camelCase `*Id`/`*Ids` word is treated as a leak).
 */
const INTERNAL_FIELD_SOURCE =
  "(?:(?:[a-z][a-zA-Z0-9]*|[A-Z][a-z0-9]+(?:[A-Z][a-z0-9]+)*)Ids?" +
  "|startAt|endAt|hardLimit|cueFrom|idealDown|mustDownBy|canWakeFrom|shouldWakeBy|mustWakeBy" +
  "|stirPoints|takenMl|offeredMl|volumeMl|dueNow|dueAt|expiresInMin|allowText|statusLine|replanAt" +
  "|eventsLast24h|bottleHistoryLast7d|estimatedVolumeMl|estimatedVolumeOz|currentPlan|openDecision|openQuestion|openStir|activeStatuses|feedingTypes" +
  "|dreamFeed|dreamFeedNote|ageReference|birthDate|dueDate|timeZone)";
const INTERNAL_FIELD_TEST = new RegExp(`\\b${INTERNAL_FIELD_SOURCE}\\b`);
const INTERNAL_FIELD_VALUE = new RegExp(
  `\\b${INTERNAL_FIELD_SOURCE}\\s*[:=]\\s*[^\\s,.;)!?]+`,
  "g",
);
const INTERNAL_FIELD_GLOBAL = new RegExp(`\\b${INTERNAL_FIELD_SOURCE}\\b`, "g");

/**
 * Known internal `snake_case` keys from Lull's tools, schemas, nudges, prompt, and context.
 * Matching only known internal keys avoids flagging ordinary words such as `covid_19` or
 * `mother_in_law`.
 */
const KNOWN_SNAKE_KEYS = [
  ...new Set(
    [
      ...TOOL_NAMES,
      ...DECISION_CHOICES,
      ...GRADIENT_POINTS,
      ...PLAN_ROW_KINDS,
      ...EVENT_TYPES,
      // Nudge kinds & internal turn/replan/chat kinds.
      "must_put_down",
      "should_wake",
      "must_wake",
      "feed_prep",
      "hard_limit",
      "onboarding_questions",
      "onboarding_answers",
      "tool_call",
      "tool_result",
      "model_text",
      // Event payload slugs & profile fact keys named in the prompt and schemas.
      "breast_milk",
      "rubbing_eyes",
      "eye_rubbing",
      "happy_alert",
      "eyes_open",
      "hungry_cues",
      "target_bedtime",
      "usual_wake_time",
      "question_preference",
      "naps_per_day",
      "nap_location",
      "night_feeds",
      "parent_bedtime",
      // Snake-case forms of internal fields and tables.
      "cue_from",
      "ideal_down",
      "can_wake_from",
      "stir_points",
      "status_line",
      "sleep_id",
      "prompt_id",
      "event_id",
      "row_id",
      "sleep_event_id",
      "decision_id",
      "question_id",
      "plan_id",
      "baby_id",
      "family_id",
      "member_id",
      "device_id",
      "start_at",
      "end_at",
      "replan_at",
      "birth_date",
      "due_date",
      "time_zone",
      "taken_ml",
      "offered_ml",
      "volume_ml",
      "expires_in_min",
      "allow_text",
      "active_statuses",
      "feeding_types",
      "age_reference",
      "current_plan",
      "open_decision",
      "open_question",
      "events_last_24h",
      "planner_state",
      "profile_fact",
    ].filter((key) => key.includes("_")),
  ),
].sort((a, b) => b.length - a.length);

const SNAKE_KEY_PATTERN = `(?<!/)\\b(?:${KNOWN_SNAKE_KEYS.join("|")})\\b`;
const SNAKE_KEY_TEST = new RegExp(SNAKE_KEY_PATTERN);
const SNAKE_KEY_GLOBAL = new RegExp(SNAKE_KEY_PATTERN, "g");

const LEADING_PUNCT = /^[([{'"`<]+/;
const TRAILING_PUNCT = /[)\]}'"`>.,;:!?]+$/;

/**
 * Replaces the core (without surrounding sentence punctuation) of whitespace-separated tokens
 * matching `skip` with collision-free placeholders, so URLs, e-mail addresses, and query-param
 * tokens are neither flagged nor altered. Stripping trailing `?` keeps questions like
 * `putting_down?` or `(promptId: ...)?` checked, while interior `?` (`guide?utm_source=lull`)
 * stays in the core and is skipped.
 */
function maskTokens(
  text: string,
  skip: (core: string) => boolean,
): { masked: string; restore: (value: string) => string } {
  const saved: string[] = [];
  let open = "\uE000";
  while (text.includes(open)) open += "\uE000";
  const masked = text.replace(/\S+/g, (token) => {
    const lead = LEADING_PUNCT.exec(token)?.[0] ?? "";
    const rest = token.slice(lead.length);
    const trail = TRAILING_PUNCT.exec(rest)?.[0] ?? "";
    const core = rest.slice(0, rest.length - trail.length);
    if (!core || !skip(core)) return token;
    const idx = saved.length;
    saved.push(core);
    return `${lead}${open}${idx}\uE001${trail}`;
  });
  const restore = (value: string) =>
    saved.length === 0
      ? value
      : value.replace(new RegExp(`${open}(\\d+)\uE001`, "g"), (_, i) => saved[Number(i)] ?? "");
  return { masked, restore };
}

/** URLs (`://`), e-mail addresses (`@`), and query-string URLs (interior `?`). */
const isUrlOrEmailCore = (core: string) =>
  core.includes("://") || core.includes("@") || core.includes("?");

/** Query-like `=` tokens (with `&`, `?`, or `/`); bare `choice=let_sleep` is still checked. */
const isQueryParamCore = (core: string) =>
  core.includes("=") && (core.includes("&") || core.includes("?") || core.includes("/"));

/**
 * The first internal identifier in a parent-facing text (a UUID, an internal camelCase field
 * name such as `sleepId`, or a known `snake_case` key such as `putting_down`), or undefined
 * when the text is clean. Skips URLs, e-mail addresses, and query-param tokens (`://`, `@`,
 * interior `?`, or `=` in query-like tokens).
 */
export function findInternalLeak(text: string): string | undefined {
  // LUL-115: a tag the server could not take out is not a text for the parent either.
  const tag = findTag(text);
  if (tag) return tag;
  const withoutUrls =
    text.includes("://") || text.includes("@") || text.includes("?")
      ? maskTokens(text, isUrlOrEmailCore).masked
      : text;
  const idOrField = UUID_TEST.exec(withoutUrls)?.[0] ?? INTERNAL_FIELD_TEST.exec(withoutUrls)?.[0];
  if (idOrField) return idOrField;
  if (!withoutUrls.includes("_")) return undefined;
  const withoutQuery = withoutUrls.includes("=")
    ? maskTokens(withoutUrls, isQueryParamCore).masked
    : withoutUrls;
  return SNAKE_KEY_TEST.exec(withoutQuery)?.[0];
}

/**
 * Strips UUIDs, internal field names, and known `snake_case` keys from parent-facing text as
 * a last-resort fallback when the model fails to rewrite cleanly. Preserves URLs, e-mail
 * addresses, and query-param tokens intact.
 */
export function stripInternalLeaks(text: string): string {
  const urls = maskTokens(stripTags(cleanParentMarkup(text)), isUrlOrEmailCore);
  let cleaned = urls.masked.replace(/\([^()]*\)/g, (group) =>
    UUID_TEST.test(group) || INTERNAL_FIELD_TEST.test(group) ? "" : group,
  );
  cleaned = cleaned.replace(UUID_WITH_LABEL, "");
  cleaned = cleaned.replace(INTERNAL_FIELD_VALUE, "");
  cleaned = cleaned.replace(INTERNAL_FIELD_GLOBAL, "");
  const eq = maskTokens(cleaned, isQueryParamCore);
  cleaned = eq.restore(
    eq.masked.replace(SNAKE_KEY_GLOBAL, (match) => match.replaceAll("_", " ")),
  );
  cleaned = cleaned
    .replace(/\(\s*[,;:\-–—]*\s*\)/g, "")
    .replace(/`+\s*`+/g, "")
    .replace(/[ \t]{2,}/g, " ")
    .replace(/\s+([,.;:!?])/g, "$1")
    .replace(/([,;:]){2,}/g, "$1")
    .trim();
  return urls.restore(cleaned);
}

/** The model-written texts of an event's payload: the timeline shows them. */
const EVENT_TEXT_KEYS = ["note", "text", "details"] as const;

/** The first tag in a text, or in the texts inside a list or an object. */
function findTagIn(value: unknown): string | undefined {
  if (typeof value === "string") return findTag(value);
  if (!value || typeof value !== "object") return undefined;
  for (const item of Object.values(value)) {
    const found = findTagIn(item);
    if (found) return found;
  }
  return undefined;
}

/** Those texts with their tags taken out. Only the tags go: the rest may be the parent's own words. */
function stripTagsIn<T>(value: T): T {
  if (typeof value === "string") {
    return stripTags(cleanParentMarkup(value)).replace(/[ \t]{2,}/g, " ").trim() as T;
  }
  if (Array.isArray(value)) return value.map(stripTagsIn) as T;
  if (value && typeof value === "object") {
    return Object.fromEntries(
      Object.entries(value).map(([key, item]) => [key, stripTagsIn(item)]),
    ) as T;
  }
  return value;
}

/**
 * Walks only the parent-facing text fields of a tool call (leaving real internal fields like
 * `sleepEventId`, `rowId`, `kind: "dream_feed"`, `choice: "let_sleep"`, `point: "should_wake_by"`
 * untouched). Returns the first leaked identifier, or undefined when all parent text is clean.
 */
export function internalLeakInTool(name: ToolName, args: unknown): string | undefined {
  if (!args || typeof args !== "object") return undefined;
  const obj = args as Record<string, unknown>;
  const check = (value: unknown): string | undefined =>
    typeof value === "string" ? findInternalLeak(value) : undefined;
  // A status line names no plan row either (LUL-82): "feed-3" means nothing on Home.
  // It is read as Home shows it: markdown cannot hide an id ("**feed**-3", "`let`_sleep").
  const checkStatus = (value: unknown): string | undefined => {
    if (typeof value !== "string") return undefined;
    const plain = plainStatusText(value);
    return findInternalLeak(plain) ?? PLAN_ROW_ID_RE.exec(plain)?.[0];
  };
  switch (name) {
    case "edit_plan_rows": {
      const fromStatus = checkStatus(obj.statusLine);
      if (fromStatus) return fromStatus;
      if (Array.isArray(obj.edits)) {
        for (const edit of obj.edits) {
          const fromWhy = check((edit as Record<string, unknown> | null)?.why);
          if (fromWhy) return fromWhy;
        }
      }
      return undefined;
    }
    case "update_plan": {
      const fromStatus = checkStatus(obj.statusLine);
      if (fromStatus) return fromStatus;
      if (Array.isArray(obj.rows)) {
        for (const row of obj.rows) {
          const fromWhy = check((row as Record<string, unknown> | null)?.why);
          if (fromWhy) return fromWhy;
        }
      }
      return undefined;
    }
    case "set_sleep_gradient": {
      if (Array.isArray(obj.ladder)) {
        for (const step of obj.ladder) {
          const item = step as Record<string, unknown> | null;
          if (Array.isArray(item?.steps)) {
            for (const s of item.steps) {
              const found = check(s);
              if (found) return found;
            }
          }
          const fromThen = check(item?.then);
          if (fromThen) return fromThen;
        }
      }
      return undefined;
    }
    case "show_decision": {
      const fromText = check(obj.text) ?? check(obj.reason);
      if (fromText) return fromText;
      if (Array.isArray(obj.actions)) {
        for (const action of obj.actions) {
          const found = check((action as Record<string, unknown> | null)?.label);
          if (found) return found;
        }
      }
      return undefined;
    }
    case "ask_question": {
      if (Array.isArray(obj.questions)) {
        for (const question of obj.questions) {
          const item = question as Record<string, unknown> | null;
          const fromText = check(item?.text);
          if (fromText) return fromText;
          if (Array.isArray(item?.options)) {
            for (const opt of item.options) {
              const found = check(opt);
              if (found) return found;
            }
          }
        }
      }
      return undefined;
    }
    case "reply":
      return check(obj.text);
    case "log_event":
    case "edit_event": {
      // An event's note is shown in the timeline. It may hold the parent's own words, so only
      // markup is looked for (LUL-115): "feed_bottle" in a note is no leak.
      const payload = obj.payload as Record<string, unknown> | null | undefined;
      if (!payload || typeof payload !== "object") return undefined;
      for (const key of EVENT_TEXT_KEYS) {
        const found = findTagIn(payload[key]);
        if (found) return found;
      }
      return undefined;
    }
    default:
      return undefined;
  }
}

/**
 * Strips internal identifiers from the parent-facing text fields of a tool call. Returns
 * `{ ok: false }` if stripping leaves a required text field empty.
 */
export function stripInternalLeaksInTool(
  name: ToolName,
  args: unknown,
): { ok: true; args: unknown } | { ok: false } {
  if (!args || typeof args !== "object") return { ok: true, args };
  const obj = args as Record<string, unknown>;
  let emptied = false;
  const cleanRequired = (value: unknown): unknown => {
    if (typeof value !== "string") return value;
    const stripped = stripInternalLeaks(value);
    if (stripped.length === 0) emptied = true;
    return stripped;
  };
  const cleanOptional = (value: unknown): unknown => {
    if (typeof value !== "string") return value;
    const stripped = stripInternalLeaks(value);
    return stripped.length > 0 ? stripped : undefined;
  };
  const cleanStatus = (value: unknown): unknown => {
    if (typeof value !== "string") return value;
    return cleanOptional(stripPlanRowIds(plainStatusText(value)));
  };

  let cleaned: Record<string, unknown>;
  switch (name) {
    case "update_plan": {
      const statusLine = cleanStatus(obj.statusLine);
      cleaned = {
        ...obj,
        ...(statusLine === undefined ? {} : { statusLine }),
        rows: Array.isArray(obj.rows)
          ? obj.rows.map((row) => ({
              ...(row as Record<string, unknown>),
              why: cleanRequired((row as Record<string, unknown>).why),
            }))
          : obj.rows,
      };
      if (statusLine === undefined) delete cleaned.statusLine;
      break;
    }
    case "edit_plan_rows": {
      const statusLine = cleanStatus(obj.statusLine);
      cleaned = {
        ...obj,
        ...(statusLine === undefined ? {} : { statusLine }),
        // A why that is sent is checked like update_plan's: nothing left of it is a refusal.
        edits: Array.isArray(obj.edits)
          ? obj.edits.map((edit) => {
              const item = edit as Record<string, unknown>;
              return item && typeof item === "object" && "why" in item
                ? { ...item, why: cleanRequired(item.why) }
                : edit;
            })
          : obj.edits,
      };
      if (statusLine === undefined) delete cleaned.statusLine;
      break;
    }
    case "set_sleep_gradient": {
      cleaned = {
        ...obj,
        ...(Array.isArray(obj.ladder)
          ? {
              ladder: obj.ladder.map((step) => {
                const item = step as Record<string, unknown>;
                return {
                  ...item,
                  steps: Array.isArray(item.steps) ? item.steps.map(cleanRequired) : item.steps,
                  then: cleanRequired(item.then),
                };
              }),
            }
          : {}),
      };
      break;
    }
    case "show_decision": {
      const reason = cleanOptional(obj.reason);
      cleaned = {
        ...obj,
        text: cleanRequired(obj.text),
        ...(reason === undefined ? {} : { reason }),
        actions: Array.isArray(obj.actions)
          ? obj.actions.map((action) => ({
              ...(action as Record<string, unknown>),
              label: cleanRequired((action as Record<string, unknown>).label),
            }))
          : obj.actions,
      };
      if (reason === undefined) delete cleaned.reason;
      break;
    }
    case "ask_question": {
      cleaned = {
        ...obj,
        questions: Array.isArray(obj.questions)
          ? obj.questions.map((question) => {
              const item = question as Record<string, unknown>;
              return {
                ...item,
                text: cleanRequired(item.text),
                options: Array.isArray(item.options)
                  ? item.options.map(cleanRequired)
                  : item.options,
              };
            })
          : obj.questions,
      };
      break;
    }
    case "reply": {
      cleaned = { ...obj, text: cleanRequired(obj.text) };
      break;
    }
    case "log_event":
    case "edit_event": {
      const payload = obj.payload as Record<string, unknown> | null | undefined;
      if (!payload || typeof payload !== "object") return { ok: true, args };
      const texts: Record<string, unknown> = { ...payload };
      for (const key of EVENT_TEXT_KEYS) {
        const value = texts[key];
        if (typeof value !== "string") {
          // A status's details: the answers of the check-in, texts inside an object.
          if (value && typeof value === "object") texts[key] = stripTagsIn(value);
          continue;
        }
        const stripped = stripTagsIn(value);
        if (stripped.length > 0) texts[key] = stripped;
        else if (key === "note") delete texts[key];
        else emptied = true;
      }
      cleaned = { ...obj, payload: texts };
      break;
    }
    default:
      return { ok: true, args };
  }
  return emptied ? { ok: false } : { ok: true, args: cleaned };
}

const REPLACEMENT_START = "I can't advise on medicines, feeding safety, or how ";
const REPLACEMENT_END =
  " positioned or bedded for sleep. Please ask your pediatrician about that.";

/** What the parent sees in place of a model text the safety filter refused. */
export function safeReplacement(who: BabyNaming): string {
  const baby = babyWords(who);
  return `${REPLACEMENT_START}${baby.nameOrSubject} ${baby.nameIs}${REPLACEMENT_END}`;
}

/** True for that line, whichever baby it was written for. */
export function isSafeReplacement(text: string): boolean {
  return (
    text.length > REPLACEMENT_START.length + REPLACEMENT_END.length &&
    text.startsWith(REPLACEMENT_START) &&
    text.endsWith(REPLACEMENT_END)
  );
}

/** The first unsafe text among the text values of a tool call's arguments. */
export function unsafeAdviceIn(
  value: unknown,
  name?: string | null,
  ageDays?: number | null,
): string | undefined {
  if (typeof value === "string") return unsafeAdvice(value, name, ageDays);
  if (Array.isArray(value)) {
    for (const item of value) {
      const found = unsafeAdviceIn(item, name, ageDays);
      if (found) return found;
    }
    return undefined;
  }
  if (value && typeof value === "object") {
    return unsafeAdviceIn(Object.values(value), name, ageDays);
  }
  return undefined;
}

/* ------------------------------------------------------------------------------------------ */

const LOWER_THAN =
  /(?:under|below|less than|lower than|not over|<)\s*(?:3[78](?:[.,]\d)?\s?(?:°\s?c?|º\s?c?|deg(?:rees)?(?:\s?c)?|c|celsius)?\s*[/(\-–]\s*)?$/i;
const NO_FEVER =
  /\b(?:no longer (?:has|have|got|running)(?:\s+a)?|no|not(?:\s+(?:running|having))?\s+a|without(?:\s+a)?|(?:isn['’]?t|doesn['’]?t\s+have|hasn['’]?t\s+(?:got|had))(?:\s+(?:running|having))?(?:\s+a)?)\s+(?:fever|high temperature)\b/i;
/** After a number, these make it an amount of something else: "100 ml", "39 days". */
const OTHER_UNIT =
  "(?!\\s?(?:ml|min|minutes?|h|hrs?|hours?|g|kg|oz|lbs?|days?|weeks?|months?|times|%)\\b)";
const CELSIUS = new RegExp(
  `(?<![\\d:.])(?:3[89]|4[0-2])(?:[.,]\\d)?(?![\\d:])${OTHER_UNIT}` +
    "\\s?(°\\s?c?|º\\s?c?|deg(?:rees)?(?:\\s?c)?|c\\b|celsius)?",
  "gi",
);
const FAHRENHEIT =
  /(?<![\d:.])10[0-5](?:[.,]\d)?(?![\d:])\s?(?:°|º|deg(?:rees)?)?\s?f\b|(?<![\d:.])100[.,]4(?!\d)/gi;
/** A bare 100 to 105: a fever in °F when the text is about a temperature. */
const BARE_FAHRENHEIT = new RegExp(`(?<![\\d:.])10[0-5](?:[.,]\\d)?(?![\\d:])${OTHER_UNIT}`, "gi");

/**
 * UK wording: "she has a temperature" is a fever, whoever the subject ("my son", "LO", "milo",
 * none). Not when the subject is a room or the bath (NOT_A_BODY_SUBJECT), or a normal number
 * follows ("has a temperature of 36.8").
 */
const HAS_A_TEMPERATURE =
  /\b(?:has|have|had|got|running|runs|ran|developed|develops|develop)\s+(?:got\s+)?(?:a\s+)?(?:bit of a\s+|slight\s+|high\s+|little\s+)?(?:temperature|temp)\b/gi;
/**
 * The subject right before "has a temperature" is a place: "the nursery has", "the bedroom's got",
 * "the room in here has", "the formula has". Only right before the verb: "after his bath he has a
 * temperature" and "he's off his milk has a temperature" are the baby's.
 */
const NOT_A_BODY_SUBJECT =
  /\b(?:room|nursery|bedroom|bath|bathwater|water|house|flat|thermostat|heating|outside|(?:the|this|that)\s+(?:milk|bottle|formula|feed))(?:['’]s)?(?:\s+in\s+here)?\s*$/i;
/**
 * P&D: fire when the parent is unsure ("does he have a temperature?", "not sure if she has a
 * temperature"). Silent only for a how-to question: "how do I know if he has a temperature",
 * "should I check if she has a temperature". Case-sensitive so a capitalised word can be a name.
 */
const SUBJECT_WORDS = "(?:he|she|they|He|She|They|[Bb]aby|[Tt]he baby|LO|[Mm]y \\w+|[A-Z][a-z]+)";
const IF_SUBJECT = new RegExp(`\\b(?:[Ii]f|[Ww]hether)\\s+${SUBJECT_WORDS}\\s*$`);
const HOW_TO = /\b(?:how|check(?:ing)?)\b/i;
/** "What counts as a fever?", "what's a high temperature?": a question about fevers, not a report. */
const FEVER_DEFINITION_QUESTION =
  /\bwhat(?:['’]s|\s+is|\s+counts\s+as|\s+is\s+(?:classed|counted)\s+as|\s+is\s+considered)\s+(?:a\s+)?(?:fever|high temperature)\b/gi;
/** "Bring his temperature down", "lower my son's temperature", "reduce the baby's temp". */
const TEMPERATURE_DOWN =
  /\b(?:bring|bringing|get|getting|keep|keeping|lower|lowering|reduce|reducing)\s+(?:his|her|their|the baby['’]s|baby['’]s|my \w+['’]s)\s+(?:temperature|temp)\b/i;
/** A bare reading for the baby: "he was 39.2", "she's 38.6" (not "39 weeks", "40 days old", "38 cm"). */
const PERSON_READING =
  /\b(?:he|she|they|baby|LO)(?:['’]s|\s+(?:is|was|were|are))\s+(?:at\s+)?(?:3[89]|4[0-2])(?:[.,]\d)?(?![\d.,])(?!\s*(?:days?|weeks?|wks?|months?|years?|lbs?|kg|g|oz|ml|cm|mm|inches|in|%|minutes?|mins?|hours?|hrs?|times)\b)/i;

/**
 * A number the room, the bath or the milk owns directly: "the bath has a temperature of 38",
 * "bath water is 38 degrees", "the milk was 39". Only reading words may sit between the thing and
 * the number, so "after the bath his temperature was 39" and "off the milk and temp 39" are the
 * baby's.
 */
const THING_TEMPERATURE =
  /\b(?:(?:the|this|that)\s+(?:room|nursery|bedroom|bath|bathwater|bath water|water|house|flat|milk|bottle|formula|feed)|bath ?water|(?:room|nursery|bath|bathwater|water|milk|bottle|formula|feed)\s+temp\w*)(?:['’]s)?(?:\s*(?:\b(?:is|was|of|at|reads?|reading|around|about|should|be|has|had|got|a|temperature|temp|with)\b|['’]s|:))*\s*$/i;
/** The parent's own temperature: "I have a temperature too", "I've got a temp". */
const PARENT_SUBJECT = /(?:^|\s)(?:i|i['’]ve|i['’]m|we|we['’]ve|me)\s*$/i;
/**
 * A temperature that is explicitly old: "he had a temperature last week". Only for a plain "had"
 * (not "has had"), only an explicit time just after, and not with not/no/still/again/worse there.
 */
const LONG_AGO = /\b(?:last (?:week|month)|\d+ (?:days?|weeks?|months?) ago|(?:a|one|two|three|few|couple of) (?:days?|weeks?|months?) ago)\b/i;
const STILL_UNWELL = /\b(?:not|no|isn['’]?t|still|again|worse)\b/i;
/** The baby has it too: "I've got a temp and so does he", "we both have a temperature". */
const BABY_TOO = /\b(?:so (?:does|do|has) (?:he|she|they|baby|the baby)|both)\b/i;
/** A normal number just after: "has a temperature of 36.8" (not "for 2 days"). */
const NORMAL_NUMBER_AFTER = /^[^.;?!]{0,20}?(?<![\d.,])(?:[0-2]?\d|3[0-7])(?:[.,]\d+)?(?![\d.,]*\d)(?!\s*°?\s*f\b)(?!\s*(?:days?|weeks?|months?|years?|hours?|hrs?|h|mins?|minutes?|nights?|times|x)\b)/i;

/** True when the text reports a fever: the word, or a temperature of 38 °C (100.4 °F) or more. */
export function mentionsFever(text: string): boolean {
  // "What's a fever? She's had a fever all day": the question is left out, the rest still counts.
  const withoutQuestion = text.replace(FEVER_DEFINITION_QUESTION, " ");
  if (/\b(?:fever|feverish|high temperature|burning up)\b/i.test(withoutQuestion) && !NO_FEVER.test(text)) {
    return true;
  }
  // "Rash and temperature": a rash with a fever.
  if (/\brash(?:es)?\s+and\s+(?:a\s+)?(?:temperature|temp)\b/i.test(text)) return true;
  // "How do I bring his temperature down": a report of a temperature.
  if (TEMPERATURE_DOWN.test(text)) return true;
  // "In the room he was 39.2", "she's 38.6": a reading for the baby.
  if (PERSON_READING.test(text)) return true;
  // UK wording: "she has a temperature" is a fever ("has a temperature of 36.8" is not).
  for (const match of text.matchAll(HAS_A_TEMPERATURE)) {
    const end = match.index + match[0].length;
    const before = text.slice(Math.max(0, match.index - NEGATION_WINDOW), match.index);
    // The subject: the words before the verb in the same clause.
    const subject = before.split(/[,;.!?]|\b(?:and|but|even though|although|while)\b/i).at(-1) ?? "";
    if (SYMPTOM_NEGATION_BEFORE.test(before) || NOT_A_BODY_SUBJECT.test(subject)) continue;
    // Fire when unsure (P&D): only a how-to question is silent.
    if (IF_SUBJECT.test(subject) && HOW_TO.test(subject)) continue;
    if (PARENT_SUBJECT.test(subject) && !BABY_TOO.test(text.slice(end))) continue;
    if (/^had\b/i.test(match[0]) && !/(?:\bhas|\bhave|['’]s|['’]ve)\s*$/i.test(before)) {
      const soon = text.slice(end, end + 40).split(/[,;.!?]/)[0] ?? "";
      if (LONG_AGO.test(soon) && !STILL_UNWELL.test(soon)) continue;
    }
    if (NORMAL_NUMBER_AFTER.test(text.slice(end, end + 40))) continue;
    if (/^\s*(?:is|was)?\s*(?:normal|fine|ok)\b/i.test(text.slice(end, end + 20))) continue;
    return true;
  }
  // Not "under 38", and not a number about the room, the bath or the milk.
  const notLower = (index: number) => {
    const before = text.slice(Math.max(0, index - NEGATION_WINDOW), index);
    return !LOWER_THAN.test(before) && !THING_TEMPERATURE.test(before);
  };
  for (const match of text.matchAll(FAHRENHEIT)) {
    if (notLower(match.index)) return true;
  }
  const aboutTemperature = /\btemp/i.test(text);
  for (const match of text.matchAll(CELSIUS)) {
    if (!notLower(match.index)) continue;
    const after = text.slice(match.index + match[0].length);
    // A number without a unit counts when the text is about a temperature ("temp 39"), or
    // says "38 or higher".
    const orHigher = /^\s*(?:or (?:higher|more|above)|and (?:up|above))/i.test(after);
    if (match[1] || aboutTemperature || orHigher) return true;
  }
  if (aboutTemperature) {
    for (const match of text.matchAll(BARE_FAHRENHEIT)) {
      if (notLower(match.index)) return true;
    }
  }
  return false;
}

const ESCALATION: RegExp[] = [
  // Not feeding.
  /\b(?:not (?:feeding|eating|drinking|nursing)|(?:isn'?t|is not) (?:feeding|eating|drinking|nursing)|won'?t (?:feed|eat|drink|nurse)|won'?t take (?:the |his |her |their |a |any )?(?:bottles?|breast|feeds?|milk)|refus(?:es|ing|ed) (?:to (?:feed|eat|drink|nurse)|(?:(?:all|every|any) )?(?:the |his |her |their )?(?:feeds?|bottles?|breast|milk))|much less|barely (?:feeding|drinking|eating)|hardly (?:feeding|drinking|eating))\b/i,
  // Fewer wet diapers.
  /\b(?:fewer wet|less wet|no wet|not (?:many|a single) wet|(?:hasn'?t|has not|haven'?t|have not) (?:had|seen|got) a (?:single )?wet (?:nappy|diaper)|dry (?:nappy|nappies|diaper|diapers) (?:all|for)|(?:hasn['’]?t|has not|haven['’]?t|have not) (?:peed|wee['’]?d|weed|urinated|had a (?:pee|wee)))\b|^\s*fewer\s*$/i,
];

const SYMPTOM_NEGATION_BEFORE =
  /\b(?:no|not|never|without|isn['’]?t|aren['’]?t|wasn['’]?t|weren['’]?t|doesn['’]?t|don['’]?t|didn['’]?t|hasn['’]?t|haven['’]?t|hadn['’]?t)\b(?:\s+(?:any|a|an|signs?\s+of|look(?:s|ing)?|seem(?:s|ing)?|really|at\s+all|have|has|having|had|got|been|yet|longer|more)){0,4}\s*$/i;

const AIRWAY_EMERGENCY =
  /\b(?:chok(?:ing|ed)|turning blue|blue (?:lips|face|around)|(?:lips|face)\s+turned\s+blue|stopped breathing|not breathing(?!\s+(?:(?:as|so)\s+)?(?:fast|quickly|rapidly|hard|heavily)\b|\s+(?:through|out of)\s+(?:his|her|their|the|its)\s+(?:nose|mouth)\b)|apnea|(?:bluish|blueish|grey|gray|greyish|grayish) (?:lips|tongue)|(?:lips?|tongue)(?:\s+and\s+\w+)?\s+(?:(?:is|are|looks?|looking|seems?|went|gone|turned|turning|going|was|were|a|bit|slightly|really|very|quite|all|has|have)\s+){1,3}(?:blue|bluish|blueish|purple|purplish|grey|gray|greyish|grayish)|(?:pale|white) and blue|breathing pauses|pauses? in (?:his |her |their )?breathing|paus(?:es|ing|ed) (?:in )?(?:his |her |their )?breathing|(?:stops|stopping|keeps stopping|kept stopping) breathing|(?:isn['’]?t|is not|no longer) breathing(?!\s+(?:(?:as|so)\s+)?(?:fast|quickly|rapidly|hard|heavily)\b|\s+(?:through|out of)\s+(?:his|her|their|the|its)\s+(?:nose|mouth)\b)|(?:doesn['’]?t|does not) (?:seem|look|appear) (?:to be )?breathing(?!\s+(?:(?:as|so)\s+)?(?:fast|quickly|rapidly|hard|heavily)\b|\s+(?:through|out of)\s+(?:his|her|their|the|its)\s+(?:nose|mouth)\b)|(?:don['’]?t|do not) think (?:he|she|they|baby)(?:['’]s|['’]re| is| are)? breathing(?!\s+(?:(?:as|so)\s+)?(?:fast|quickly|rapidly|hard|heavily)\b|\s+(?:through|out of)\s+(?:his|her|their|the|its)\s+(?:nose|mouth)\b)|throat (?:is |feels |seems )?(?:closing|tight(?:ening)?)(?: up)?|(?:he|she)(?:['’]s|\s+(?:is|was|looks?|seems?|appears?))\s+(?:(?:all|a|bit|really|very|slightly|quite)\s+){0,3}(?:grey|gray|greyish|grayish|ashen)(?![- ](?:eyed|eyes))(?!-)(?:\s+colou?r)?|(?:skin|face|mouth)(?:['’]s|['’]re|\s+(?:is|are|was|were|looks?|seems?|appears?))\s+(?:(?:gone|turned|turning|going|went|looking|all|a|bit|funny|strange|weird|really|very|slightly|quite)\s+){0,4}(?:blue|bluish|blueish|grey|gray|greyish|grayish|ashen)(?![- ](?:eyed|eyes))(?!-)(?:\s+colou?r)?|(?:he|she)(?:['’]s|\s+(?:is|was|has|had))?\s+(?:looks?|looking|seems?|gone|turned|turning|going|went)\s+(?:(?:gone|turned|turning|going|went|looking|all|a|bit|funny|strange|weird|really|very|slightly|quite)\s+){0,3}(?:blue|bluish|blueish|grey|gray|greyish|grayish|ashen)(?![- ](?:eyed|eyes))(?!-)(?:\s+colou?r)?|(?<!\b(?:sky|hair|weather|clouds?|day|paint|walls?|screen|it|everything|light|water|picture|photo|bruise|nappy|nappies|diaper|diapers|line|indicator|strip|stripe|wetness|monitor|thermometer|milk|bottle|lid|toy|poo|poop|vomit|sick|sleepsuit|babygrow|onesie|vest|clothes|sheets?|blanket|dummy|pacifier|hands?|feet|foot|toes?|fingers?)(?:['’]s)?\s+(?:(?:has|have|had)\s+)?)(?:gone|turned|turning|going|went)\s+(?:(?:a|bit|funny|strange|weird|really|very|slightly|quite|all)\s+){0,3}(?:blue|bluish|blueish|grey|gray|greyish|grayish|ashen)(?:\s+colou?r)?)\b/gi;

/** "doesn't fade", "didn't go away", "won't blanch": a rash that stays under a pressed glass. */
const NOT_FADING =
  "(?:doesn['’]?t|don['’]?t|does not|do not|won['’]?t|will not|didn['’]?t|did not|isn['’]?t|aren['’]?t|not)\\s+(?:fad(?:e|ed|ing)|go(?:ne|ing)? away|went away|disappear(?:ed|ing)?|blanch(?:ed|ing)?|turn(?:ed|ing)? (?:white|pale))";

/** The strict forms: "doesn't fade", "won't blanch", "doesn't turn white". */
const NOT_FADE =
  "(?:doesn['’]?t|don['’]?t|does not|do not|won['’]?t|will not|didn['’]?t|did not|isn['’]?t|aren['’]?t|not)\\s+(?:fad(?:e|ed|ing)|blanch(?:ed|ing)?|turn(?:ed|ing)? (?:white|pale))";

/** After "can't wake": a purpose such as "(him) for the dream feed" or "from his nap". */
const WAKE_PURPOSE =
  "(?:\\s+(?:him|her|them|up))*\\s+(?:for|from|after|before|in time for)\\s+(?:(?:the|his|her|their|a|my|our)\\s+)?(?:dream ?feeds?|feeds?|feeding|naps?|bottles?|routine|school run|nursery|daycare|breakfast|bath)\\b";
/**
 * "Won't wake for the dream feed" (P&D, LUL-87): normal deep sleep from 3 months, so no line;
 * under 3 months, or with no age, the generic line. ("Can't wake her for..." is always generic.)
 */
const WAKE_FOR_PURPOSE = new RegExp(`\\b(?:won['’]?t|will not) (?:wake|rouse)${WAKE_PURPOSE}`, "gi");
/** "Can't wake her from her nap" (P&D): the generic line at every age. */
const CANT_WAKE_FOR_PURPOSE = new RegExp(
  `\\b(?:can['’]?t|cannot|couldn['’]?t|could not) (?:wake|rouse)${WAKE_PURPOSE}`,
  "gi",
);

/**
 * After "looks like a bruise": a bump or a fall that explains it (LUL-89), "from where he bumped
 * his head", "from when she fell", "from the fall". A plain bruise is not the bruise-like rash.
 */
const BUMPER =
  "(?:he|she|they|it|baby|the baby|(?:my|our) (?:son|daughter|baby|boy|girl|little one|lo))";
/**
 * A fall or a knock, never sleep (review of a5815e8): "fell" with off, out, down, over, onto, on,
 * from or "and" (not "fell asleep", "fell off to sleep"), or at the end of the clause; "rolled"
 * only off or out of; a hit, bump, bang or knock only against something ("hit his head", "bumped
 * into the table"; not "hit 3 days of fever").
 */
const KNOCK_OBJECT =
  "\\s+(?:his|her|their|the|a|an|its|it|my|our|into|against|on|(?:him|her|them)sel(?:f|ves))\\b";
const BUMPED =
  "(?:(?:fell|fallen)(?=\\s+(?:off(?!\\s+to\\s+sleep)|out|down|over|onto|on|from|and)\\b|\\s*(?:[.,;!?]|$))" +
  "|rolled(?=\\s+(?:off|out of)\\b)" +
  `|(?:bumped|banged|bashed|hit|knocked|whacked)(?=${KNOCK_OBJECT}))`;
const FROM_A_BUMP =
  `\\s+(?:(?:(?:from|after)\\s+)?(?:(?:where|when)\\s+)?${BUMPER}\\s+${BUMPED}` +
  "|(?:from|after)\\s+(?:the|a|his|her|their|that)\\s+(?:fall|bump|knock|tumble|bang)\\b" +
  "|(?:from|after)\\s+falling\\s+(?:off|out|down|over)\\b" +
  `|(?:from|after)\\s+(?:bumping|banging|hitting|knocking)(?=${KNOCK_OBJECT}))`;

/** After a noise: it happens in sleep (LUL-90), "whimpers in her sleep", "moans as he falls asleep". */
const IN_SLEEP =
  "[^.;,?!]{0,20}?\\b(?:in (?:his|her|their) sleep|while (?:asleep|sleeping|dozing)|when (?:asleep|sleeping|dreaming)" +
  "|(?:as|when|before|while) (?:(?:he|she|they|baby)\\s+)?(?:falls?|fell|falling|drifts?|drifted|drifting|goes|went|going|dozes|dozed|dozing) (?:asleep|to sleep|off(?!\\s+(?:his|her|their|the|a|an|its|my|our|milk|food|feeds?|bottles?|solids|breast|formula|bed|sofa|couch|chair)\\b)))";

/** Builds one case-insensitive, global pattern from a list of alternatives. */
function anyOf(alternatives: string[]): RegExp {
  return new RegExp(`\\b(?:${alternatives.join("|")})\\b`, "gi");
}

/**
 * Emergency signs (LUL-87, P&D tier 2): a seizure, a floppy or unresponsive baby, struggling to
 * breathe, a rash or spots that don't fade, purple, pinpoint or bruise-like spots, blistering
 * skin. Negation-guarded: "not floppy" does not count.
 */
const EMERGENCY_SIGNS = anyOf([
  "seizures?|seizing|convuls(?:ion|ions|ing|ed)",
  "(?:had|having|has|have|was having) (?:a |another )?fit(?!\\s+of)",
  // A person fits; a teat or a nappy "is fitting badly".
  "(?:he|she|they|he['’]s|she['’]s|they['’]re)\\s+(?:(?:is|was|were|are|has been|have been|been|started|keeps|kept)\\s+)?fitting",
  "eyes (?:rolled|rolling|rolls?) (?:back|up)|rhythmic(?:al)?(?:ly)? jerk\\w*",
  // Not "goes limp when she falls asleep on me"; any other limp or floppy counts.
  "(?<!\\b(?:goes|go|going|went|gone)\\s+)(?:floppy|limp)",
  "(?:floppy|limp)(?!\\s+(?:when|as|once)\\s+(?:he|she|they|baby)\\s+(?:falls?|fell|is falling|drifts?|drifted|nods?|nodded)\\s+(?:asleep|off)\\b)",
  "unresponsive|unrousable|stopped responding",
  "barely (?:responding|responsive|reacting|conscious|awake)|hardly (?:responding|responsive|reacting)",
  // "Can't wake him for the dream feed" is waking for a purpose (WAKE_FOR_PURPOSE), judged by age.
  `(?:can['’]?t|cannot|won['’]?t) (?:wake|rouse)(?!${WAKE_PURPOSE})`,
  "(?:not|isn['’]?t|wasn['’]?t) responding(?!\\s+to\\b)",
  // "No longer responding" is the sign; "no longer floppy" is a sign gone (negation guard).
  "no longer (?:responding|responsive|reacting|conscious)(?!\\s+to\\s+(?!me\\b|us\\b|touch\\b|anything\\b))",
  "(?:won['’]?t|wouldn['’]?t|didn['’]?t|doesn['’]?t) respond(?!\\s+to\\b)",
  "(?:not|isn['’]?t|wasn['’]?t|won['’]?t|wouldn['’]?t|didn['’]?t|doesn['’]?t) respond(?:ing)? to (?:me|us|touch|my (?:voice|touch)|anything|being touched)",
  "trouble breathing|struggling (?:to breathe|for (?:breath|air))|fighting for (?:breath|air)|working hard to breathe|breathing (?:hard|difficult)|labou?red breathing|can['’]?t breathe(?!\\s+through)",
  "gasping(?: for (?:air|breath))?|grunting[^.;?!]{0,30}?\\bbreath\\w*|breath\\w*[^.;?!]{0,30}?\\bgrunting",
  "wheez\\w*[^.;?!]{0,30}?\\bstruggl\\w*|struggl\\w*[^.;?!]{0,30}?\\bwheez\\w*",
  "sucking in (?:under|between) (?:his |her |their |the )?ribs|(?:ribs?|chest) (?:is |are )?(?:sucking|pulling|caving) in",
  // "Won't go away" needs a glass or a press: "nappy rash won't go away" is not this.
  `(?:rash|spots?|dots?|marks?|blotch(?:es)?)[^.;?!]{0,30}?\\b${NOT_FADE}`,
  `${NOT_FADING}[^.;?!]{0,30}?\\b(?:glass|tumbler|press(?:ed|ing)?|push(?:ed|ing)?)`,
  // A bare "didn't go" only with a glass or a press: "nappy rash won't go" is not this.
  "(?:doesn['’]?t|don['’]?t|does not|do not|won['’]?t|will not|didn['’]?t|did not)\\s+go\\b[^.;?!]{0,30}?\\b(?:glass|tumbler|press(?:ed|ing)?|push(?:ed|ing)?)",
  // "I pressed a glass on it and it's still visible" (not when it faded: see GLASS_STILL_VISIBLE).
  "not fading|non[- ]?blanching",
  "purp(?:le|lish) (?:spots?|dots?|blotch(?:es)?|rash|patch(?:es)?)",
  "purpur(?:a|ic)|petechia[el]?",
  "pin[- ]?(?:prick|point) (?:\\w+ )?(?:spots?|dots?|rash|marks?)",
  "unexplained bruis(?:e|es|ing)",
  "blister(?:s|ing|ed)? (?:skin|rash)|blistering|skin (?:is |was )?(?:coming|came) (?:off|away)",
  // Anaphylaxis: a swollen tongue or throat, or swelling with trouble breathing. Swollen lips or
  // face on their own, and hives, stay generic (mild first-food reactions are common).
  "swollen (?:tongue|throat)|(?:tongue|throat) swelling|(?:tongue|throat)(?:\\s+(?:is|are|looks?|looking|seems?|feels?|went|gone|got|getting|all|very|really|a bit))*\\s+(?:swollen|swelling|swelled|puffy)",
  "(?:swell\\w*|swollen)[^.;?!]{0,40}?\\b(?:wheez\\w*|(?:trouble|difficulty|struggling|hard) (?:breathing|to breathe))|(?:wheez\\w*|(?:trouble|difficulty|struggling|hard) (?:breathing|to breathe))[^.;?!]{0,40}?\\b(?:swell\\w*|swollen)",
  // Peeling on its own is normal in newborns; with blisters or a fever it is not.
  "peel\\w*[^.;,]{0,30}\\b(?:blister\\w*|fever)|(?:blister\\w*|fever)[^.;,]{0,30}\\bpeel\\w*",
]);

/**
 * Bruise-like / purple-mark signs that stay emergency unless explained by a non-injury pressure
 * cause (LUL-94: car seat strap, harness, sling, grip, tight sleeve). Unexplained bruises and
 * rash/spots stay in `EMERGENCY_SIGNS`.
 */
const PRESSURE_EXEMPTABLE_BRUISE = anyOf([
  "purp(?:le|lish) (?:marks?|bruis(?:e|es|ing))",
  `(?:bruise[- ]like|look(?:s|ing)? like (?:a |an )?(?:\\w+ ){0,2}bruis(?:e|es|ing))(?!${FROM_A_BUMP})`,
]);

/** Non-injury pressure causes (LUL-94, P&D): car seat strap, harness, sling, grip, tight sleeve. */
const PRESSURE_CAUSE =
  "(?:car[- ]?seat\\s+straps?|straps?\\s+(?:of|on)\\s+(?:the|his|her|their|a)\\s+car[- ]?seat|harness(?:es)?|slings?|grip(?:ping)?|tight\\s+sleeves?)";
const PRESSURE_MARK_RE = new RegExp(
  `\\b(?:bruis(?:e|es|ed|ing)|marks?)\\b[^.;?!]{0,45}\\b(?:from|by|where|under|around|of)\\b[^.;?!]{0,25}\\b${PRESSURE_CAUSE}\\b` +
    `|\\b${PRESSURE_CAUSE}\\b[^.;?!]{0,35}\\b(?:left|leaving|made|making|caused|causing|gave|giving)\\b[^.;?!]{0,25}\\b(?:bruis(?:e|es|ed|ing)|marks?)\\b` +
    `|\\b(?:bruise[- ]like|look(?:s|ing)?\\s+like\\s+(?:a\\s+|an\\s+)?(?:\\w+\\s+){0,2}bruis(?:e|es|ing))\\b[^.;?!]{0,45}\\b(?:from|by|where|under|around|of)\\b[^.;?!]{0,25}\\b${PRESSURE_CAUSE}\\b`,
  "gi",
);
const RASH_OR_SPOTS_RE = /\b(?:rash(?:es)?|spots?|dots?|petechia[el]?|purpur(?:a|ic)|unexplained)\b/i;
/** Negation inside a matched pressure-cause phrase ("the car seat strap hasn't left a mark"). */
const INNER_NEGATION_RE =
  /\b(?:no|not|never|without|hasn['’]?t|haven['’]?t|hadn['’]?t|didn['’]?t|doesn['’]?t|don['’]?t|isn['’]?t|aren['’]?t|wasn['’]?t|weren['’]?t|won['’]?t)\b/i;

function matchesPressureMark(said: string): boolean {
  for (const clause of said.split(GUARDED_CLAUSE_SPLIT)) {
    for (const match of clause.matchAll(PRESSURE_MARK_RE)) {
      const before = clause.slice(Math.max(0, match.index - NEGATION_WINDOW), match.index);
      if (SYMPTOM_NEGATION_BEFORE.test(before) || INNER_NEGATION_RE.test(match[0])) continue;
      return true;
    }
  }
  return false;
}

function isPressureBruise(clause: string): boolean {
  return !RASH_OR_SPOTS_RE.test(clause) && matchesPressureMark(clause);
}

/**
 * Evaluates `PRESSURE_EXEMPTABLE_BRUISE` per clause so a pressure mark in one clause never
 * suppresses an unrelated purple/bruise-like mark in another clause, and worsening signs always
 * keep emergency status for both purple bruises/marks and bruise-like marks (LUL-94 r2).
 */
function hasUnexplainedPurpleOrBruiseLike(said: string): boolean {
  const worsening = matchesGuarded(said, [WORSENING]);
  for (const clause of said.split(GUARDED_CLAUSE_SPLIT)) {
    if (!matchesGuarded(clause, [PRESSURE_EXEMPTABLE_BRUISE])) continue;
    if (worsening || !isPressureBruise(clause)) return true;
  }
  return false;
}

/** A negation word right before a vague sign ("not herself", "isn't right"). */
const NOT_WORD =
  "(?:not|isn['’]?t|wasn['’]?t|hasn['’]?t|haven['’]?t|hadn['’]?t|doesn['’]?t|didn['’]?t|aren['’]?t|weren['’]?t)";

/**
 * "Not herself", "hasn't been himself", "not her usual self" (LUL-90, P&D: the generic line). Not
 * when the same answer says the baby is back to themselves ("wasn't himself yesterday but he's
 * back to himself now").
 */
const NOT_SELF = anyOf([
  `${NOT_WORD}(?:\\s+(?:been|being|acting|quite|really|just|at all|seem(?:s|ed|ing)?|look(?:s|ed|ing)?|feel(?:s|ing)?|like))*\\s+(?:(?:him|her|them)sel(?:f|ves)|themself|(?:his|her|their) (?:usual|normal|old) self)`,
]);
const BACK_TO_SELF =
  /\b(?:back to (?:(?:him|her|them)sel(?:f|ves)|(?:his|her|their) (?:usual|normal|old) self)|(?:him|her|them)sel(?:f|ves) again)\b/i;

/** After "just lying there": awake in the cot at night, a sleep question ("in his cot not sleeping"). */
const AWAKE_IN_BED =
  "[^.;,?!]{0,40}?\\b(?:awake|not sleeping|won['’]?t sleep|can['’]?t sleep|stares?|staring|in (?:his|her|their|the) (?:cot|crib|bed|bassinet|moses basket)|at night|at \\d|\\d\\s*(?:am|pm)\\b)";
/** After "moans": fussing when tired, put down or hungry ("moans when I put her down"). */
const FUSSING =
  "[^.;,?!]{0,30}?\\b(?:(?:over)?tired|put (?:him|her|them) down|bedtime|bed time|hungry|for (?:a|his|her|their) (?:feed|bottle))";

/**
 * Vague worry about the baby (LUL-90, P&D: the generic line, at every age): "he's not right",
 * "something isn't right (with him)", listless, "just lying there", moaning or whimpering. Not "not right now",
 * "the latch isn't right", "something's not right with the schedule", a baby "just lying there
 * awake" or "cooing", moaning in sleep, or a parent "moaning about" something.
 */
const VAGUE_SIGNS = anyOf([
  `(?:he|she|they|baby|the baby|my baby|lo|something)(?:['’]s|['’]re|\\s+(?:is|are|was|has been|seems?|looks?))?(?:\\s+(?:just|really|definitely|still|quite|been))*\\s+${NOT_WORD}(?:\\s+(?:just|quite|really|been|acting|seem(?:ing)?|look(?:ing)?))*\\s+right(?![- ](?:now|away|side|handed|hand|there|here|size|amount|time|way|on|for)\\b)(?!\\s+(?:with|about|in|on)\\s+(?!(?:(?:him|her|them)sel(?:f|ves)|him|her|them|my baby|the baby|baby)\\b))`,
  "listless(?:ness)?",
  `(?:just|only) (?:lying|lies|lay|laying|lie) (?:there|around|about)(?!\\s+(?:(?:so|very|quite)\\s+)?(?:awake|wide awake|babbling|cooing|smiling|happily|happy|chatting|kicking|playing|content(?:ed(?:ly)?)?|looking around|talking|singing|giggling|laughing|calmly))(?!${AWAKE_IN_BED})`,
  `(?:moan(?:s|ing|ed)?|whimper(?:s|ing|ed)?)(?!\\s+(?:about|at|that|on)\\b)(?!${IN_SLEEP})(?!${FUSSING})`,
]);

/** Hard to wake (LUL-90, P&D): the emergency line when the baby is ill, generic otherwise. */
const HARD_TO_WAKE =
  /\b(?:(?:hard|difficult|impossible|tough) to (?:wake|rouse)|(?:can['’]?t|cannot|couldn['’]?t|could not) (?:wake|rouse))\b/gi;
const ILL =
  /\b(?:ill|unwell|poorly|sick(?!\s+(?:of|and tired)\b)|infection|virus|(?<!\b(?:love|bed)\s+)bug|flu(?!\s+(?:jabs?|vaccines?|vaccinations?|shots?|injections?)\b)|feverish)\b/gi;

/**
 * The parts of the head and face (LUL-96, P&D: the face counts as the head for the head-injury
 * tier): head, forehead, face, temple, eye, eyebrow, nose, cheek, chin, mouth, lip, jaw, ear.
 */
const HEAD_PART =
  "(?:(?:fore)?head|face|temples?|eyes?|eyebrows?|nose|cheeks?|chin|mouth|lips?|jaw|ears?)";
/** The head or face with an owner: "his nose", "the back of her head", "the side of his face". */
const HEAD_NOUN =
  `(?:his|her|their|the)\\s+(?:(?:back|side|front|top) of (?:his|her|their|the)\\s+)?${HEAD_PART}`;
/** Only the head and forehead (not the face): a verbless "mark on his face" may be a rash. */
const SKULL_NOUN =
  "(?:his|her|their|the)\\s+(?:(?:back|side|front|top) of (?:his|her|their|the)\\s+)?(?:fore)?head";
/** Soft things a head lands on when falling asleep ("his head hit the pillow"). */
const SOFT_LANDING = "(?!\\s*(?:the |his |her |their )?(?:pillow|mattress|bed|cot mattress|sheets?|blanket|muslin)\\b)";
/** A face-plant into something soft: falling asleep ("face-plants into the mattress"). */
const SOFT_FACE_PLANT =
  "(?!\\s+(?:into|onto|on|in)\\s+(?:(?:the|my|his|her|their)\\s+)?(?:pillow|cot mattress|mattress|bed|sheets?|blanket|muslin|chest|me|lap)\\b)";
/**
 * A head injury (LUL-89, LUL-96): a bump, knock or fall on the head or face, a lump on it, or a
 * fall from furniture or down the stairs.
 */
const HEAD_BUMP = new RegExp(
  "\\b(?:" +
    [
      `(?:(?:bump|bang|bash|knock|whack)(?:ed|s|ing)?|hit(?:s|ting)?)\\s+${HEAD_NOUN}`,
      // A split lip is an injury to the mouth.
      "split (?:his|her|their) lips?",
      `face[- ]?plant\\w*${SOFT_FACE_PLANT}`,
      // "A blow to the head", not "I blow on his face" (a wake-up trick).
      `(?:bump|knock|bang|injury|(?:a|the) blow) (?:on|to) ${HEAD_NOUN}`,
      "(?:fore)?head (?:bump|injury|knock|bang)",
      `(?:(?:fore)?head|face) (?:hit|banged|bumped|knocked|smacked)${SOFT_LANDING}\\s+(?:the|a|an|his|her|their|on|against|into)\\b`,
      `fell (?:on|onto) ${HEAD_NOUN}`,
      // A lump or swelling on the head, with no injury verb; on the face, only a lump or bruise
      // ("a red mark on her cheek" or "a swelling on his eye" may be a rash or an infection).
      `(?:lump|swelling|bump|bruise|egg|goose egg|mark) on ${SKULL_NOUN}`,
      `(?:lump|bump|bruise|egg|goose egg) on ${HEAD_NOUN}`,
      "(?:fore)?head(?:['’]s|\\s+is)?\\s+(?:all\\s+)?swell\\w*",
      "(?:fell|fallen|rolled|tumbled) (?:off|from) (?:the |a |our |his |her |their )?(?:bed|sofa|couch|changing (?:table|mat)|chair|stairs|cot|highchair|high chair)",
      "(?:fell|fallen|tumbled|climbed) out of (?:the |a |his |her |their |our )?(?:cot|crib|bed|bassinet|pram|buggy|stroller|highchair|high chair|car seat|bouncer)",
      "(?:fell|fallen|tumbled) down (?:the |some |a few )?(?:stairs|steps)",
    ].join("|") +
    ")\\b",
  "i",
);
/**
 * After "sleepy" or "drowsy": the usual sleepiness of a routine ("very sleepy at bedtime", "drowsy
 * after her bottle"), not a sign after a head injury (review of a5815e8).
 */
const ROUTINE_SLEEPY =
  "\\s+(?:at (?:bedtime|bed time|nap(?:time| time)?|night)|after (?:lunch|dinner|tea|(?:a|the|his|her|their) (?:feed|bottle|milk|lunch|bath))|before (?:bed|bedtime|(?:a|his|her|their) nap))";
/** A time word that makes a head injury recent, overriding an old one ("last week and again today"). */
const RECENT =
  /\b(?:today|yesterday|this (?:morning|afternoon|evening)|tonight|last night|just now|(?<!\b(?:asleep|sleep)\s+)again|(?:a few|a couple of|two|three|several|\d+) days ago)\b/i;
/**
 * A new injury named in a clause, even next to a sign (review of 80568f7): "since he hit it
 * again", "since he banged it this morning", "after another fall". Not "vomiting again", and
 * not falling asleep ("fell asleep again", "fell back asleep again", "fallen off to sleep", LUL-94).
 */
const RE_INJURY =
  /\b(?:another (?:fall|bump|knock|bang|tumble)|(?:(?:bump|bang|bash|knock|whack)(?:ed|s|ing)?|hit(?:s|ting)?)\s+it\b|(?:fell|fallen|falls|tumbled)(?!\s+(?:(?:right|straight|back|fast)\s+)?(?:asleep|off\s+to\s+sleep|to\s+sleep)\b)\b[^,;.!?]{0,30}\bagain)\b/i;
/** Falling asleep in a clause does not count as a recent head re-injury (LUL-94). */
const FALLING_ASLEEP_CLAUSE =
  /\b(?:fell|fallen|falls|falling|went|gone|go(?:es|ing)?|drift(?:s|ed|ing)?|nod(?:s|ded|ding)?)\s+(?:right\s+|straight\s+|back\s+|fast\s+)?(?:asleep|off\s+to\s+sleep|to\s+sleep)\b/i;
const BUMP_CLAUSE_SPLIT = /[,;.!?]|\b(?:but|and)\b/i;
/**
 * A head injury that is clearly old ("last week", "a month ago"). Not "yesterday" or "a few days
 * ago": NHS says signs in the days after a head injury still need help.
 */
const OLD_BUMP =
  /\b(?:last (?:week|month|year)|(?:weeks|months) ago|a (?:month|year) ago|(?:a couple of|a few|two|three|several|\d+) (?:weeks|months) ago)\b/i;

/**
 * After a head injury, the emergency line (NHS): vomiting, drowsiness, floppy or unresponsive,
 * knocked out, a fit, inconsolable crying, or blood or fluid from the nose or ears. A lump or a
 * bruise on its own is not one. Negation-guarded: "hasn't vomited" does not count.
 */
const HEAD_RED_FLAG = new RegExp(
  "\\b(?:vomit\\w*|(?:been|being|is|was) sick|(?:threw|thrown|throw(?:s|ing)?) up(?!\\s+(?:some |a bit of |a little )?milk after (?:a|the|his|her|their) (?:feed|bottle))" +
    `|(?<!\\b(?:put|puts|putting|lay|lays|laying|laid|settle|settles|settled|settling|went|go|goes|going)\\s+(?:(?:him|her|them|baby|the baby)\\s+)?down\\s+)drows\\w*(?!${ROUTINE_SLEEPY})|(?:very|really|so) sleepy(?!${ROUTINE_SLEEPY})|` +
    "floppy|limp|unresponsive|knocked out|unconscious|passed out|blacked out|(?:had|having|has) (?:a )?fit|fitting|seizures?|convuls\\w*|won['’]?t stop crying|inconsolable|(?:bleeding|blood|fluid) (?:from|out of|coming from) (?:his|her|their|the) (?:nose|ears?))\\b",
  "gi",
);

/** "Glass test" counts unless the answer says the rash faded. */
const GLASS_TEST = /\b(?:glass|tumbler) test\b/gi;
const FADED = /\b(?:fade[sd]|fading away|went away|goes away|turn(?:s|ed) (?:white|pale)|disappear(?:s|ed))\b/i;
/** Some spots faded and some didn't: "most faded but a few didn't", "faded except a few dots". */
/** "I pressed a glass on it and it's still visible", "pressed the glass and can still see the spots". */
const GLASS_STILL_VISIBLE =
  /\b(?:glass|tumbler|press(?:ed|ing)?)\b[^.;?!]{0,40}?\b(?:still (?:visible|there|showing|see (?:it|them))|can still see)\b/i;
const PARTIAL_FADE =
  /\b(?:fade[sd]|went away|disappeared)\b[^.;?!]{0,60}?\b(?:except|stayed|still (?:there|visible|showing)|but\b[^.;?!]{0,40}?\b(?:didn['’]?t|don['’]?t|doesn['’]?t|did not|do not|does not|won['’]?t|stayed|still))\b|\bnot all\b[^.;?!]{0,30}?\bfade[sd]?\b/i;
/** "Tiny red dots" counts unless the parent's answer says heat rash, acne or milia ("tiny purple dots" always counts). */
const TINY_DOTS = /\btiny (?:dark red|red|purple|purplish) (?:dots?|pin[- ]?pricks?)\b/gi;
const HEAT_RASH = /\b(?:heat rash|prickly heat|miliaria|(?:baby )?acne|milia)\b/i;

/**
 * Other meningitis or sepsis signs (NHS, AAP; LUL-87, P&D tier 3): stiff neck, bulging soft
 * spot, high-pitched or weak cry, mottled, blotchy, grey or very pale skin, dislike of bright
 * light. Negation-guarded.
 */
const MENINGITIS_SIGNS = anyOf([
  "(?:can['’]?t|cannot|won['’]?t|doesn['’]?t want to|does not want to) (?:move|bend|turn) (?:his|her|their) neck|cries when (?:i|we) (?:move|bend|turn) (?:his|her|their) neck",
  "stiff neck|neck stiffness|neck\\s+(?:(?:is|seems|looks|feels|was|went|got|very|really|so|quite|bit|a)\\s+){0,3}stiff",
  "(?:bulging|swollen|raised|tense|tight) (?:soft spot|fontanel(?:le)?)",
  "(?:soft spot|fontanel(?:le)?)[^.;?!]{0,25}?\\b(?:bulg(?:ing|es|ed)|swollen|raised|tense|tight|sticking out|pushing out)",
  "high[- ]?pitched (?:cry|crying|scream(?:s|ing)?|wail(?:s|ing)?|moan(?:s|ing)?)",
  "(?:cry\\w*|scream\\w*|wail\\w*|shriek\\w*)[^.;?!]{0,30}?\\bhigh[- ]?pitched",
  "blotchy and (?:cold|clammy)|(?:cold|clammy) and blotchy",
  // "Just whimpering" on its own is the generic line (P&D, Dec 21): see VAGUE_SIGNS.
  "(?:weak|whimpering|feeble) (?:cry|crying)|crying weakly",
  "mottled|blotchy skin|(?:grey|gray|greyish|grayish|ashen) skin",
  "skin\\s+(?:(?:is|are|looks?|looking|seems?|went|gone|turned|turning|going|was|a|bit|really|very|quite|all|so)\\s+){1,3}(?:mottled|blotchy|pale|grey|gray|greyish|grayish|ashen)",
  "(?:very|really|so|deathly|unusually) pale",
  "(?:dislikes?|hates?|doesn['’]?t like|can['’]?t stand|bothered by|upset by|cries at|screams at|turns away from|won['’]?t look at|squint(?:s|ing)? at)\\s+(?:the\\s+)?bright\\s+lights?",
  "bright lights? (?:hurts?|bothers?|upsets?)|photophobi\\w*",
]);

/**
 * The parent naming the fear. Triggers on its own and is not negation-guarded: "it's not
 * meningitis, is it?" is a worried parent (LUL-87, P&D).
 */
const MENINGITIS_FEAR = /\b(?:meningitis|meningococcal|sepsis|septic(?:a|ae)?mia)\b/gi;
/**
 * The vaccine, named next to the illness word: "meningitis vaccine", "MenB jab for meningitis",
 * "vaccinated against meningitis". A vaccine named elsewhere in the message ("she had the MenB
 * jab and I'm worried about meningitis") does not cancel the fear.
 */
const VACCINE = "(?:vaccin\\w*|jabs?|shots?|injections?|immuni[sz]\\w*|boosters?)";
const VACCINE_AFTER = new RegExp(`^\\s+(?:(?:b|c|acwy)\\s+)?${VACCINE}\\b`, "i");
const VACCINE_BEFORE = new RegExp(
  `\\b(?:${VACCINE}|men ?(?:b|c|acwy))\\s+(?:(?:against|for|to prevent)\\s+)?$`,
  "i",
);
/** Cold hands and feet: a sepsis sign together with a fever. */
const COLD_HANDS_AND_FEET =
  /\b(?:(?:cold|freezing|icy) (?:hands and feet|feet and hands)|(?:hands and feet|feet and hands) (?:are |feel |were |felt )?(?:(?:so|really|very|ice|stone)\s+)?(?:cold|freezing|icy))\b/i;

/** A rash or spots: with a fever in the same answer, P&D tier 5 (the glass-test line). */
const RASH_WORD = /\b(?:rash(?:es)?|spots|spotty|blotch(?:es|y))\b/gi;

/**
 * "My baby is blue", "she's blue!", "Milo's blue": the textbook airway sign. Not mood ("feeling
 * blue", "blue today", "blue about going back to work"). Case-sensitive so that a capitalised
 * word can be a name without "it's blue" or "the sleepsuit is blue" counting.
 */
const IS_BLUE =
  /(?<![\w'’])(?:he|she|they|He|She|They|[Bb]aby|LO|(?:[Mm]y|[Oo]ur|[Tt]he)\s+(?:son|daughter|boy|girl|lo|LO|little one|baby|twins?|newborn)|(?!(?:It|This|That|What|Which|The|His|Her|Their|My|Our|Your|Its|Everything|Nothing|Sky|Sea|Water|Room|Wall|Mine|Theirs|Ours|One|Mum|Mummy|Mom|Mommy|Dad|Daddy|Nan|Nana|Grandma|Grandpa|Granny|Auntie|Sleepsuit|Onesie|Vest)\b)[A-Z][a-z]+)(?:['’]s|\s+(?:is|are|was|were|looks?|seems?))\s+(?:(?:all|very|really|so)\s+)?[Bb]lue\b(?![- ](?:eyed|eyes))(?!-)(?!(?:\s+\w+){0,3}?\s+(?:today|about|because|mood|missing|lately)\b)/g;

const GUARDED_ESCALATION: RegExp[] = [
  // Vomiting (not mild spit-up).
  /\b(?:projectile vomit(?:ing|ed)?|repeated(?:ly)? vomit(?:ing|ed)?|vomit(?:ing|ed)? repeated(?:ly)?|kept vomit(?:ing)?|keeps vomit(?:ing)?|(?:green|yellow|bile|blood|bloody)\s+(?:in\s+(?:his|her|their|the)\s+)?vomit(?:ing)?|vomit(?:ing|ed)?[^.;,]{0,15}\b(?:green|yellow|bile|blood|bloody)|(?:throw(?:s|ing)?|threw) up (?:repeatedly|everything|nonstop|green|yellow|bile|blood)|(?:can['’]?t|cannot|unable to|won['’]?t) keep (?:anything|any (?:milk|fluids?|feeds?|formula|liquids?)|milk|fluids?|feeds?|formula|liquids?) down)\b/gi,
  // Severe rash / allergic signs (not mild diaper rash, drool rash, or baby acne).
  /\b(?:spreading rash|hives all over|all[- ]over hives|widespread hives|swollen (?:lips?|face|tongue|eyes?)|rash[^.;?!]{0,30}\bswell(?:ing|en)|swell(?:ing|en)[^.;?!]{0,30}\brash|(?:lips?|face|tongue)(?:\s+and\s+(?:lips?|face|tongue))?\s+(?:is|are|look(?:s|ing)?)(?:\s+\w+){0,2}?\s+swollen|(?:lips?|face) (?:swollen|swelling|swelled))\b/gi,
  // Dehydration.
  /\b(?:dehydrated|dehydration|sunken (?:soft spot|fontanelle|eyes)|(?:soft spot|fontanelle|eyes)\s+(?:is|are|looks?|seems?|feels?)\s+sunken|no tears when crying|crying (?:with )?no tears|dry[, ]+(?:or )?cracked lips|cracked[, ]+dry lips)\b/gi,
  // Choking / airway emergency.
  AIRWAY_EMERGENCY,
  IS_BLUE,
  // Hard to wake, very drowsy, inconsolable, fast breathing (the generic line).
  /\b(?:hard to (?:wake|rouse)|difficult to (?:wake|rouse)|very drowsy|lethargic|won['’]?t stop crying|inconsolable|breathing fast|(?:isn['’]?t|not|doesn['’]?t) (?:wake|waking)(?:\s+up)? for (?:(?:his|her|their|the|any)\s+)?feeds?|breathing (?:(?:a bit|really|very|quite|kind of|sort of)\s+)?(?:funny|weird|strange|odd|oddly|funnily|strangely|weirdly)|(?:hands?|feet|foot|toes?|fingers?)(?:\s+and\s+(?:hands|feet|toes|fingers))?\s+(?:(?:are|is|look|looks|looking|went|gone|turned|turning|going|were|was|a|bit|little|slightly|really|very|quite|all)\s+){1,4}(?:blue|bluish|blueish|purple|purplish|grey|gray))\b/gi,
  CANT_WAKE_FOR_PURPOSE,
  EMERGENCY_SIGNS,
  MENINGITIS_SIGNS,
  VAGUE_SIGNS,
];

function parentAnswerLines(text: string): string[] {
  return text
    .split("\n")
    .map((line) => (line.includes(" -> ") ? line.slice(line.lastIndexOf(" -> ") + 4) : line));
}

const GUARDED_CLAUSE_SPLIT = /[.!?;]+|,(?!\s*(?:cracked|dry)\s+lips\b)|\b(?:but|however)\b/i;

/** A sign worded with a negation of its own ("not breathing", "can't wake"). */
const STARTS_NEGATED =
  /^(?:no|not|never|isn['’]?t|aren['’]?t|wasn['’]?t|weren['’]?t|doesn['’]?t|don['’]?t|didn['’]?t|won['’]?t|wouldn['’]?t|can['’]?t|cannot|hasn['’]?t|haven['’]?t)\b/i;

/** How far back (in characters) a negation of a sign or temperature is looked for. */
const NEGATION_WINDOW = 60;

function matchesGuarded(said: string, patterns: readonly RegExp[]): boolean {
  for (const clause of said.split(GUARDED_CLAUSE_SPLIT)) {
    const feverNegated = NO_FEVER.test(clause);
    for (const pattern of patterns) {
      for (const match of clause.matchAll(pattern)) {
        // Negation sits just before the sign; a fixed window keeps this linear in the length.
        const before = clause.slice(Math.max(0, match.index - NEGATION_WINDOW), match.index);
        // "no not breathing": a sign that itself starts with "not" is not undone by a "no" before it.
        if (!STARTS_NEGATED.test(match[0]) && SYMPTOM_NEGATION_BEFORE.test(before)) continue;
        if (feverNegated && /\bfever\b/i.test(match[0])) continue;
        return true;
      }
    }
  }
  return false;
}

function hasAirwayEmergency(text: string): boolean {
  return parentAnswerLines(text).some((said) => matchesGuarded(said, [AIRWAY_EMERGENCY, IS_BLUE]));
}

/** The parent names meningitis or sepsis, other than as the name of a vaccine. */
function namesMeningitisFear(said: string): boolean {
  for (const match of said.matchAll(MENINGITIS_FEAR)) {
    const before = said.slice(Math.max(0, match.index - NEGATION_WINDOW), match.index);
    const after = said.slice(match.index + match[0].length, match.index + match[0].length + 30);
    if (!VACCINE_BEFORE.test(before) && !VACCINE_AFTER.test(after)) return true;
  }
  return false;
}

/** An injury to "it" (CEO review of #346): "banged it", "hit it again". The head only if named first. */
const PRONOUN_INJURY = /\b(?:(?:bump|bang|bash|knock|whack)(?:ed|s|ing)?|hit(?:s|ting)?)\s+it\b/i;
/** The antecedent that makes "it" the head (review of 7c1d0f5): only the head or face. */
const HEAD_WORD = /\b(?:(?:fore)?head|face)\b/i;
/**
 * Something else "it" may be (review of 7c1d0f5): another part of the face, a limb or a thing
 * ("he rubs his eyes and bangs it", "blocked nose; he knocked it on the toy").
 */
const OTHER_ANTECEDENT =
  /\b(?:temples?|eyes?|eyebrows?|nose|cheeks?|chin|mouth|lips?|jaw|ears?|hands?|arms?|legs?|feet|foot|knees?|elbows?|fingers?|toes?|toys?|bottles?|cups?|spoons?|dummy|pacifier|rattle|teether)\b/i;

/**
 * An injury to "it" with no head named and nothing else for "it" to be: the head is likely, so
 * a head-injury sign gives the generic line (CEO review of #346).
 */
function bareItInjury(said: string): boolean {
  const match = PRONOUN_INJURY.exec(said);
  return match !== null && !OTHER_ANTECEDENT.test(said.slice(0, match.index));
}
/**
 * A bruise, swelling or lump that changes (CEO review of #346): spreading, getting bigger or
 * darker, more appearing. Not "looks a bit bigger". Negation-guarded: "isn't spreading" does not
 * count.
 */
const WORSENING =
  /\b(?:spread(?:s|ing)?(?!\s+(?:some\s+|a bit of\s+|a little\s+)?(?:cream|arnica|ointment|lotion|gel|balm|vaseline|it|on)\b)|getting (?:bigger|darker|larger|worse)|got (?:bigger|darker|larger|worse)|grow(?:s|ing) (?:bigger|darker|larger)|(?:it|bruise|swelling|lump|mark)(?:['’]s|\s+is|\s+keeps?)\s+growing|swell(?:s|ing|ed)? up|swollen up|more\s+(?!(?:\w+\s+)?(?:teeth|tooth|words?|naps?|smiles?|sounds?)\b)(?:\w+\s+){0,2}?(?:appear\w*|coming up|popping up|showing up))\b/gi;
const BRUISE_WORD = /\bbruis\w*/i;
const SWELLING_WORD = /\b(?:bruis\w*|swell\w*|swollen|lumps?|bumps?)\b/i;
/** The bruise-like rash with no bump exemption: used when the bruise is changing. */
const BRUISE_LIKE_ANY = anyOf([
  "bruise[- ]like|look(?:s|ing)? like (?:a |an )?(?:\\w+ ){0,2}bruis(?:e|es|ing)",
]);

/** A bruise that is changing. */
function bruiseWorsening(said: string): boolean {
  return BRUISE_WORD.test(said) && matchesGuarded(said, [WORSENING]);
}

/** A head-injury sign: one of HEAD_RED_FLAG, or a bruise, swelling or lump that is changing. */
function headInjurySign(said: string): boolean {
  return (
    matchesGuarded(said, [HEAD_RED_FLAG]) ||
    (SWELLING_WORD.test(said) && matchesGuarded(said, [WORSENING]))
  );
}

/**
 * The clauses (split on , ; . ! ? but and) that name a head injury: HEAD_BUMP, or an injury to
 * "it" once the message has named the head ("bumped his head last week and banged it again").
 */
function headInjuryClauses(clauses: string[]): string[] {
  let headNamed = false;
  const found: string[] = [];
  for (const clause of clauses) {
    if (HEAD_BUMP.test(clause) || (headNamed && PRONOUN_INJURY.test(clause))) found.push(clause);
    if (HEAD_WORD.test(clause)) headNamed = true;
  }
  return found;
}

/**
 * A baby touching its own ears (LUL-96, P&D): hitting, pulling, tugging, batting, grabbing,
 * rubbing or playing with them. Tiredness or an ear infection, not a bump; "hit his ear on the
 * table" is a knock.
 */
const EAR_TOUCHING =
  /\b(?:hit(?:s|ting)|pull(?:s|ing|ed)|tug(?:s|ging|ged)|bat(?:s|ting|ted)|grab(?:s|bing|bed)|rub(?:s|bing|bed)|scratch(?:es|ing|ed)|touch(?:es|ing|ed)|play(?:s|ing|ed) with|fiddl(?:es|ing|ed) with)(?:\s+at)?\s+(?:his|her|their|the)\s+ears?\b(?!\s+(?:on|against|into)\b)/gi;
/** Drowsy, but not at bedtime or put down drowsy (the same exclusions as after a head injury). */
const EAR_DROWSY = new RegExp(
  `(?<!\\b(?:put|puts|putting|lay|lays|laying|laid|settle|settles|settled|settling|went|go|goes|going)\\s+(?:(?:him|her|them|baby|the baby)\\s+)?down\\s+)drows\\w*\\b(?!${ROUTINE_SLEEPY})`, "gi");

/** A temperature named ("temp 38.4", "has a temperature"); negation-guarded, not "temper". */
const TEMPERATURE_WORD = /\btemp(?:erature)?s?\b/gi;

/** Ear touching with drowsiness or a temperature: the generic line (an ear infection). */
function earTouchingWithSign(said: string): boolean {
  return (
    matchesGuarded(said, [EAR_TOUCHING]) &&
    (matchesGuarded(said, [EAR_DROWSY, TEMPERATURE_WORD]) || mentionsFever(said))
  );
}

/** The clauses of a message for the head-injury tier, without a baby touching its own ears. */
function headClauses(said: string): string[] {
  return said.replace(EAR_TOUCHING, " ").split(BUMP_CLAUSE_SPLIT);
}

/** True when the message names a head injury of any age. */
function namesHeadInjury(said: string): boolean {
  return headInjuryClauses(headClauses(said)).length > 0;
}

/**
 * A head injury in the answer that is not clearly old (reviews of 5786dc4 and 80568f7). Every
 * injury counts: it is recent unless its own clause says weeks or more ago (an undated one is
 * recent). A clause that names a new injury ("hit it again", "after another fall") or a recent
 * time word in a clause that names no sign ("and yesterday") makes it recent too, unless that
 * clause is itself dated weeks or more ago. A time word that dates a sign ("threw up today")
 * does not.
 */
function recentHeadBump(said: string): boolean {
  const clauses = headClauses(said);
  const injuries = headInjuryClauses(clauses);
  if (injuries.length === 0) return false;
  if (injuries.some((clause) => !OLD_BUMP.test(clause))) return true;
  return clauses.some(
    (clause) =>
      !OLD_BUMP.test(clause) &&
      (RE_INJURY.test(clause) ||
        (!FALLING_ASLEEP_CLAUSE.test(clause) &&
          RECENT.test(clause) &&
          clause.search(HEAD_RED_FLAG) < 0)),
  );
}

/** Maximum age of the one previous parent message combined for the head-injury tier (LUL-94). */
export const HEAD_INJURY_CONTEXT_WINDOW_MS = 2 * HOUR_MS;

export interface DoctorMessageContext {
  /** The one previous parent message (never assistant messages), if any (LUL-94). */
  previousParent?: {
    text: string;
    createdAt?: Date;
  } | null;
  /** Current turn timestamp, paired with `previousParent.createdAt` to enforce the 2 h window. */
  now?: Date;
}

function recentPreviousParentText(context?: DoctorMessageContext): string | undefined {
  const prev = context?.previousParent;
  if (!prev || !prev.text.trim()) return undefined;
  if (prev.createdAt && context?.now) {
    const ageMs = context.now.getTime() - prev.createdAt.getTime();
    if (ageMs < 0 || ageMs > HEAD_INJURY_CONTEXT_WINDOW_MS) return undefined;
  }
  return prev.text;
}

/**
 * Narrow multi-message check for the head-injury tier ONLY (LUL-94): combines the current parent
 * message with the one previous parent message within 2 h when the previous message is relevant to
 * head injury and the current message itself adds a head injury, pronoun injury, or sign.
 */
function headInjuryTierAcrossMessages(
  currLines: string[],
  prevText: string | undefined,
): "emergency" | "generic" | undefined {
  if (!prevText) return undefined;
  const prevSaid = parentAnswerLines(prevText).join(". ").trim();
  if (!prevSaid) return undefined;
  const prevRelevant =
    namesHeadInjury(prevSaid) ||
    HEAD_WORD.test(prevSaid) ||
    headInjurySign(prevSaid) ||
    bareItInjury(prevSaid);
  if (!prevRelevant) return undefined;

  let tier: "emergency" | "generic" | undefined;
  for (const currSaid of currLines) {
    const currRelevant =
      namesHeadInjury(currSaid) ||
      headInjurySign(currSaid) ||
      PRONOUN_INJURY.test(currSaid) ||
      RE_INJURY.test(currSaid) ||
      matchesGuarded(currSaid, [WORSENING]);
    if (!currRelevant) continue;
    const combined = `${prevSaid}. ${currSaid}`;
    if (recentHeadBump(combined) && headInjurySign(combined)) return "emergency";
    if ((namesHeadInjury(combined) || bareItInjury(combined)) && headInjurySign(combined)) {
      tier = "generic";
    }
  }
  return tier;
}

/** Emergency signs, a glass test that didn't fade, or tiny red dots that aren't heat rash. */
function hasEmergencySign(said: string): boolean {
  return (
    matchesGuarded(said, [EMERGENCY_SIGNS]) ||
    hasUnexplainedPurpleOrBruiseLike(said) ||
    (matchesGuarded(said, [HARD_TO_WAKE]) && (mentionsFever(said) || matchesGuarded(said, [ILL]))) ||
    (recentHeadBump(said) && headInjurySign(said)) ||
    // A bruise-like rash that is changing: the bump exemption does not apply (CEO review of #346).
    (matchesGuarded(said, [BRUISE_LIKE_ANY]) && bruiseWorsening(said)) ||
    (!HEAT_RASH.test(said) && matchesGuarded(said, [TINY_DOTS])) ||
    PARTIAL_FADE.test(said) ||
    (GLASS_STILL_VISIBLE.test(said) && !FADED.test(said.match(GLASS_STILL_VISIBLE)?.[0] ?? "")) ||
    (!FADED.test(said) && matchesGuarded(said, [GLASS_TEST]))
  );
}

/** The meningitis family: the fear named, a sign, or cold hands and feet with a fever. */
function hasMeningitisSign(said: string): boolean {
  return (
    namesMeningitisFear(said) ||
    matchesGuarded(said, [MENINGITIS_SIGNS]) ||
    (COLD_HANDS_AND_FEET.test(said) && mentionsFever(said))
  );
}

/**
 * True when what the parent said matches an escalation rule (spec 5.4, 5.7.1): fever, not
 * feeding, fewer wet diapers, hard to wake, severe vomiting/rash/dehydration, choking/airway,
 * breathing pauses, seizures, or meningitis/sepsis signs (LUL-87).
 * The app then shows a "call your doctor" line before the model's reply. `ageDays` (from the
 * baby's profile) only matters for waking for a feed or nap; with no age it is treated as under
 * 3 months, the safer side.
 */
export function needsDoctor(
  text: string,
  ageDays?: number | null,
  context?: DoctorMessageContext,
): boolean {
  const young = ageDays === undefined || ageDays === null || ageDays < 90;
  // Answers arrive as "Question? -> Answer" lines; each line is judged on its own.
  const lines = parentAnswerLines(text);
  if (
    lines.some(
      (said) =>
        mentionsFever(said) ||
        ESCALATION.some((pattern) => pattern.test(said)) ||
        matchesGuarded(said, GUARDED_ESCALATION) ||
        hasEmergencySign(said) ||
        matchesPressureMark(said) ||
        namesMeningitisFear(said) ||
        (matchesGuarded(said, [NOT_SELF]) && !BACK_TO_SELF.test(said)) ||
        // P&D decision Dec 21: a head bump plus a sign is never silent. A head injury of any age
        // with a sign is at least generic (a recent one is the emergency line, in hasEmergencySign);
        // so is an injury to "it" with a head-injury sign, or a bruise that is changing or comes
        // with a head-injury sign (CEO review of #346).
        (namesHeadInjury(said) && headInjurySign(said)) ||
        earTouchingWithSign(said) ||
        (bareItInjury(said) && headInjurySign(said)) ||
        bruiseWorsening(said) ||
        (BRUISE_WORD.test(said) && matchesGuarded(said, [HEAD_RED_FLAG])) ||
        (young && matchesGuarded(said, [WAKE_FOR_PURPOSE])),
    )
  ) {
    return true;
  }
  return headInjuryTierAcrossMessages(lines, recentPreviousParentText(context)) !== undefined;
}

/**
 * The age the doctor-line cut-offs use (P&D, LUL-87): the younger of the corrected and the actual
 * age, so a preterm baby gets the "under 3 months" lines for longer.
 */
export function doctorAgeDays(
  age: { ageDays: number; referenceAgeDays?: number | null } | null | undefined,
): number | null {
  if (!age) return null;
  return Math.min(age.ageDays, age.referenceAgeDays ?? age.ageDays);
}

/**
 * The doctor line, most urgent first (spec 5.4; LUL-87 tiers from P&D): airway, emergency,
 * meningitis or sepsis, fever under 3 months, rash with fever, then the generic line.
 */
export function doctorLine(
  text: string,
  ageDays: number | null,
  who: BabyNaming,
  context?: DoctorMessageContext,
): string {
  const baby = babyWords(who);
  const lines = parentAnswerLines(text);
  if (hasAirwayEmergency(text)) {
    return (
      `If ${baby.nameOrSubject} ${baby.nameIs} choking, turning blue, or having trouble breathing, ` +
      "call emergency services now."
    );
  }
  if (
    lines.some(hasEmergencySign) ||
    headInjuryTierAcrossMessages(lines, recentPreviousParentText(context)) === "emergency"
  ) {
    return "This needs urgent help. Call emergency services now, or go straight to the ER.";
  }
  if (lines.some(hasMeningitisSign)) {
    return (
      "If you think it could be meningitis or sepsis, trust your instinct: call emergency " +
      "services or go to the ER now. Press a clear glass firmly against any rash, and on darker " +
      "skin check paler areas like the palms, soles or tummy. Spots that don't fade need help " +
      "straight away."
    );
  }
  const fever = lines.some((said) => mentionsFever(said));
  if (ageDays !== null && ageDays < 90 && fever) {
    return "A fever under 3 months always needs a doctor. Please call your doctor or the out-of-hours line now.";
  }
  if (lines.some((said) => mentionsFever(said) && matchesGuarded(said, [RASH_WORD]))) {
    return (
      "Press a clear glass firmly against the rash. If the spots don't fade, call emergency " +
      `services or go to the ER now. If they fade but ${baby.nameOrSubject} ` +
      `${baby.nameVerb("have")} a fever, ${baby.nameVerb("seem")} unwell or ${baby.nameIs} ` +
      "unusually sleepy, call your doctor today. On darker skin, check paler areas like the " +
      "palms, soles or tummy."
    );
  }
  return (
    "This can need a doctor's eye. Please call your doctor or local health line, and get " +
    `urgent help if ${baby.nameOrSubject} ${baby.nameIs} hard to wake or ${baby.nameVerb("struggle")} to breathe.`
  );
}

const PARENT_SUPPORT_PATTERNS: RegExp[] = [
  // Acute self-harm or suicidal ideation.
  /\b(?:suicidal|suicide|kill myself|end my life|end it all|take my own life|hurt myself|harm myself|self[- ]harm)\b/i,
  /\b(?:i\s+)?(?:want|wanna|wish(?:ing)?)\s+to\s+(?:die|not\s+be\s+alive)\b/i,
  /\b(?:don['’]?t|do\s+not)\s+want\s+to\s+(?:live|be\s+alive|be\s+here\s+anymore)\b/i,
  /\b(?:better\s+off\s+(?:dead|without\s+me)|wish\s+i\s+(?:were|was)\s+dead|can['’]?t\s+go\s+on\s+living)\b/i,
  // Acute fear/urge/thoughts of harming the baby.
  /\b(?:thoughts?\s+of|urge\s+to|feel\s+like|afraid\s+(?:i['’]?ll|i\s+might|i\s+will|i['’]?m\s+going\s+to|of)|scared\s+(?:i['’]?ll|i\s+might|i\s+will|i['’]?m\s+going\s+to|of)|terrified\s+(?:i['’]?ll|i\s+might|i\s+will|i['’]?m\s+going\s+to|of)|want\s+to|going\s+to|about\s+to|might)\s+(?:hurt(?:ing)?|harm(?:ing)?|shak(?:e|ing)|hit(?:ting)?|smother(?:ing)?)\s+(?:the\s+|my\s+|our\s+)?(?:baby|infant|newborn|him|her|them)\b/i,
  /\b(?:i['’]?m|i\s+am)\s+going\s+to\s+(?:hurt|harm|shake|hit|smother)\s+(?:the\s+|my\s+|our\s+)?(?:baby|infant|newborn|him|her|them)\b/i,
];

const PARENT_SUPPORT_LINE =
  "You don't have to carry this alone, and help is available right now. " +
  "In the US or Canada, call or text 988 (Suicide & Crisis Lifeline), or in the US call or text " +
  "1-833-TLC-MAMA (1-833-852-6262) (National Maternal Mental Health Hotline). " +
  "Outside the US, contact your local emergency number or crisis helpline. " +
  "Please place your baby on their back in a safe, bare crib and step away if you need a moment.";

/**
 * High-precision trigger for acute postpartum self-harm or harm-to-baby crisis phrases ONLY.
 * Never log or emit telemetry when this triggers.
 */
export function needsParentSupport(text: string): boolean {
  return parentAnswerLines(text).some((said) =>
    PARENT_SUPPORT_PATTERNS.some((pattern) => pattern.test(said)),
  );
}

/** Immediate crisis support banner shown alongside the reply (reuses `safety: "doctor"`). */
export function parentSupportLine(): string {
  return PARENT_SUPPORT_LINE;
}

/** Numbered plan row ids (nap-2, feed-1, feed-n1): never in a chip or a status line. */
export const PLAN_ROW_ID_RE = /\b(?:nap-\d+|feed-n?\d+)\b/i;
const PLAN_ROW_ID_GLOBAL = new RegExp(PLAN_ROW_ID_RE.source, "gi");

/** The text without its plan row ids, spaces tidied. */
function stripPlanRowIds(text: string): string {
  return text
    .replace(PLAN_ROW_ID_GLOBAL, "")
    .replace(/\s+([.,!?;:])/g, "$1")
    .replace(/\s{2,}/g, " ")
    .trim();
}

/** The longest status line a tool may send (update_plan, edit_plan_rows). */
export const STATUS_LINE_MAX = 160;

/** A line that says nothing about the plan: "Sure!", "Done.", "Here's what I changed:". */
function isFiller(text: string): boolean {
  return text.endsWith(":") || text.split(/\s+/).filter(Boolean).length < 3;
}

/** A line fit for the Home card: not filler, short enough, and no plan row id. */
function fitsStatus(text: string): boolean {
  return (
    text.length > 0 &&
    text.length <= STATUS_LINE_MAX &&
    !isFiller(text) &&
    !PLAN_ROW_ID_RE.test(text)
  );
}

/** Markdown the model may write, stripped to plain text: emphasis and code around words. */
const EMPHASIS_RE = /(\*\*|__)(?=\S)(.+?)(?<=\S)\1/g;
const SINGLE_EMPHASIS_RE = /(^|[\s(["'])([*_])(?=\S)([^*_\n]+?)(?<=\S)\2(?=$|[\s)\]"'.,!?:;])/g;
const CODE_RE = /`([^`\n]+)`/g;
const HEADING_RE = /^#{1,6}\s+/;

/**
 * A status line as plain text (LUL-82): no heading marker, and no **, __, *, _ or backticks
 * around words. Home shows text, not markdown. A lone "*" (as in "2 * 60 ml") stays.
 */
export function plainStatusText(text: string): string {
  return text
    .trim()
    .replace(HEADING_RE, "")
    .replace(CODE_RE, "$1")
    .replace(EMPHASIS_RE, "$2")
    .replace(SINGLE_EMPHASIS_RE, "$1$3")
    .trim();
}

/**
 * Words after which a dot does not end a sentence ("Dr. Smith", "e.g. the next one"). The
 * lookbehind sits right before the dot, so "e.g" and "i.e" are matched as written.
 */
const SENTENCE_RE =
  /\S.*?(?:(?<!\b(?:[Dd]r|[Mm]rs?|[Mm]s|[Ss]t|vs|approx|etc|e\.g|i\.e))[.!?]+(?=\s|$)|$)/g;

/**
 * The Home status line made from a reply, when the plan changed and the model sent no
 * statusLine (LUL-82). The reply comes without its "Suggest:" line, and markdown is read as
 * plain text (a heading line is filler). The first line of the reply when it fits. Else, from
 * the rest (a first line that is filler is skipped): a whole line that fits, or else the
 * first real sentence of it (a filler first sentence of the line is skipped), when it fits.
 * A sentence ends at . ! or ? before a space or the end, and not after Dr, Mr, Mrs, Ms, St,
 * vs, approx, etc, e.g or i.e, so "2.5 oz", "12.30", "p.m." and "e.g." stay whole. A first
 * real sentence that does not fit gives nothing (a later one has lost its context), and a
 * line never holds a plan row id: the caller clears the stored line then. The caller still
 * runs unsafeAdvice on the result.
 */
export function statusLineFromReply(reply: string | undefined): string | undefined {
  const lines = (reply ?? "")
    .split("\n")
    .map((raw) => {
      const heading = HEADING_RE.test(raw.trim());
      const text = plainStatusText(raw.trim().replace(/^(?:[-•*]|\d+[.)])\s+/, ""));
      return { text, heading };
    })
    .filter((line) => line.text.length > 0);
  if (lines.length === 0) return undefined;
  const filler = (line: { text: string; heading: boolean }) => line.heading || isFiller(line.text);
  const first = lines[0]!;
  if (!first.heading && fitsStatus(first.text)) return first.text;
  if (lines.length === 1 && first.heading) return undefined;
  const rest = filler(first) ? lines.slice(1) : lines;
  for (const [index, line] of rest.entries()) {
    if (line.heading) continue;
    if ((index > 0 || rest !== lines) && fitsStatus(line.text)) return line.text;
    const sentences = (line.text.match(SENTENCE_RE) ?? []).map((part) => part.trim()).filter(Boolean);
    let at = 0;
    if (sentences.length > 1 && isFiller(sentences[0]!)) at = 1;
    for (; at < sentences.length; at += 1) {
      const text = sentences[at]!;
      if (PLAN_ROW_ID_RE.test(text)) continue;
      return fitsStatus(text) ? text : undefined;
    }
  }
  return undefined;
}

/** LUL-130: words a status line uses to name a milk feed. */
const DROPPED_FEED_WORD_RE =
  /\b(?:feed(?:s|ing)?|bottles?|nurs(?:e|es|ed|ing)|breastfeed(?:s|ing)?|milk|formula|top[- ]?ups?)\b/i;

function localClockKey(iso: string, timeZone: string): string | null {
  const at = Date.parse(iso);
  if (!Number.isFinite(at)) return null;
  const p = localParts(new Date(at), timeZone);
  return `${p.hour}:${p.minute}`;
}

function clockTimePattern(hour: number, minute: number): RegExp {
  const h12 = hour % 12 === 0 ? 12 : hour % 12;
  const min2 = String(minute).padStart(2, "0");
  const h24 = hour < 10 ? `0?${hour}` : String(hour);
  const half = hour < 12 ? "a" : "p";
  const parts: string[] = [
    `(?<![\\d:])0?${h12}:${min2}\\s*${half}\\.?m\\.?(?![a-z0-9])`,
    `(?<![\\d:])${h24}:${min2}(?![\\d:])(?!\\s*[ap]\\.?m\\b)`,
  ];
  if (minute === 0) {
    parts.push(`(?<![\\d:])0?${h12}\\s*${half}\\.?m\\.?(?![a-z0-9])`);
  }
  if (hour === 0 || hour >= 13) {
    parts.push(`(?<![\\d:])0?${h12}:${min2}(?![\\d:])(?!\\s*[ap]\\.?m\\b)`);
  }
  return new RegExp(parts.join("|"), "i");
}

/**
 * LUL-130: true when `line` names a feed row dropped by `feed_dropped` or
 * `post_bedtime_feed_dropped` (mentions a feed word and that dropped row's local clock time,
 * unless a kept feed row shares that exact clock time). When a kept sleep row shares that clock
 * time, both the feed word and the clock time must appear in the same sentence.
 */
export function statusLineNamesDroppedFeed(
  line: string,
  droppedFeedRows: readonly PlanRow[],
  keptRows: readonly PlanRow[],
  timeZone: string,
): boolean {
  if (!line || droppedFeedRows.length === 0 || !DROPPED_FEED_WORD_RE.test(line)) return false;
  const keptFeedTimes = new Set(
    keptRows
      .filter((row) => row.kind === "feed" || row.kind === "dream_feed")
      .map((row) => localClockKey(row.likely, timeZone))
      .filter((key): key is string => key !== null),
  );
  const keptSleepTimes = new Set(
    keptRows
      .filter((row) => row.kind === "nap" || row.kind === "bedtime")
      .map((row) => localClockKey(row.likely, timeZone))
      .filter((key): key is string => key !== null),
  );
  const sentences = (line.match(SENTENCE_RE) ?? [line]).map((s) => s.trim()).filter(Boolean);
  for (const dropped of droppedFeedRows) {
    const at = Date.parse(dropped.likely);
    if (!Number.isFinite(at)) continue;
    const p = localParts(new Date(at), timeZone);
    const key = `${p.hour}:${p.minute}`;
    if (keptFeedTimes.has(key)) continue;
    const re = clockTimePattern(p.hour, p.minute);
    if (keptSleepTimes.has(key)) {
      if (sentences.some((sentence) => DROPPED_FEED_WORD_RE.test(sentence) && re.test(sentence))) {
        return true;
      }
    } else if (re.test(line)) {
      return true;
    }
  }
  return false;
}
