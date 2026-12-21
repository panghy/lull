/**
 * LUL-121: a plan made while a night is in progress, before any plan was in force (the first
 * plan of an onboarding in the night). Such a plan is a plan of the night:
 *
 * 1. the night has its own row: a bedtime row tied to a sleep of this night, with the morning
 *    wake in its wake zone (canWakeFrom, shouldWakeBy, mustWakeBy);
 * 2. nothing is planned before that morning wake: no bedtime that has not started, no nap.
 *
 * The model is told the night is open ("night" in its context) and is asked once to fix a plan
 * that breaks a rule (`nightPlanProblems`, with the bounds check). What is still wrong when the
 * plan is saved the server puts right itself (`repairNightPlan`): the plan is not flagged, and
 * the parent never reads "Bedtime tonight" at 3 AM.
 *
 * Pure functions: the turn decides when they apply (turn.ts).
 */
import type { EventRow } from "../serialize";
import { addDays, clock, instantOfLocal, localParts } from "../time";

import type { AgeReferenceRow } from "./age";
import type { BoundsProblem } from "./guards";
import { NIGHT_CLOSES_AT_HOUR, type Night } from "./night";
import { withoutPutDownZone } from "./plans";
import type { Gradient, PlanRow } from "./types";

const HOUR = 3_600_000;
/** The shortest usual night used when the baby's age is not known, in hours. */
const DEFAULT_NIGHT_HOURS = 10;
/** The latest morning the server guesses for a night, as a local hour. */
const MORNING_GUESS_LATEST_HOUR = 6;
/** What the parent reads on the row of a night the server tied or added. */
export const NIGHT_ROW_WHY = "Down for the night.";

export interface NightPlanInput {
  rows: PlanRow[];
  /** The night as this turn decides it (night.ts). The rules apply only while it is open. */
  night: Night | null;
  /** The baby's sleeps as the turn has left them. */
  sleeps: EventRow[];
  timeZone: string;
  /** The reference row of the baby's age, for the length of a night. */
  reference: Pick<AgeReferenceRow, "nightSleepHours"> | null;
}

const isSleepRow = (row: PlanRow) => row.kind === "nap" || row.kind === "bedtime";
const byLikely = (a: PlanRow, b: PlanRow) => Date.parse(a.likely) - Date.parse(b.likely);
const hasMorning = (gradient: Gradient | undefined) =>
  gradient?.canWakeFrom !== undefined ||
  gradient?.shouldWakeBy !== undefined ||
  gradient?.mustWakeBy !== undefined;

/** The first 5:00 in the morning, local time, after the start of a night. */
function firstMorning(start: Date, timeZone: string): number {
  const local = localParts(start, timeZone);
  const date = local.hour < NIGHT_CLOSES_AT_HOUR ? local.date : addDays(local.date, 1);
  return instantOfLocal(date, NIGHT_CLOSES_AT_HOUR, 0, timeZone).getTime();
}

/**
 * The server's own morning for a night that began at `start`, used only when the model gave
 * none: the earliest wake-up that is a morning, which is the shortest usual night of the age
 * counted from the start of the night, never before 5:00 (the clock's end of the night) and
 * never after 6:00 of that morning. The 6:00 limit is for a night that began late (23:00, or
 * 1:00 after a long evening): the shortest usual night would put its morning at 9:00 or 11:00,
 * and until then a wake-up would not end the night (night.ts) and a newborn's feeds would keep
 * their night spacing (newborn-feeds.ts).
 *
 * Only `canWakeFrom`, on purpose. `shouldWakeBy` and `mustWakeBy` of a sleep in progress send
 * "wake him" prompts (plans.ts, `promptPoints`), and a guess of the server must not wake a
 * baby. `canWakeFrom` sends none: it says from when a wake-up is the morning.
 */
export function morningWakeOf(
  start: Date,
  timeZone: string,
  reference: Pick<AgeReferenceRow, "nightSleepHours"> | null,
): { canWakeFrom: string } {
  const shortest = reference?.nightSleepHours[0] ?? DEFAULT_NIGHT_HOURS;
  const fiveOClock = firstMorning(start, timeZone);
  const canWakeFrom = Math.min(
    Math.max(fiveOClock, start.getTime() + shortest * HOUR),
    fiveOClock + (MORNING_GUESS_LATEST_HOUR - NIGHT_CLOSES_AT_HOUR) * HOUR,
  );
  return { canWakeFrom: new Date(canWakeFrom).toISOString() };
}

interface NightInProgress {
  startedAt: Date;
  /** The sleeps of this night: the one that began it and every sleep after it. */
  sleepIds: Set<string>;
  /** The sleep the night's row is tied to: the one in progress, else the one that began it. */
  anchor: { id: string; startAt: Date };
  asleep: boolean;
  /** The bedtime row tied to a sleep of this night, if the plan has one. */
  row: PlanRow | undefined;
  /** Before this time nothing is planned: the night row's morning wake, else 5:00. */
  morning: number;
}

function nightInProgress(input: NightPlanInput): NightInProgress | null {
  const { night } = input;
  if (!night || night.endedAt !== undefined) return null;
  const startedAt = new Date(night.startedAt);
  const ofNight = input.sleeps.filter(
    (sleep) =>
      sleep.deletedAt === null &&
      (sleep.id === night.sleepEventId || sleep.startAt.getTime() >= startedAt.getTime()),
  );
  const sleepIds = new Set([night.sleepEventId, ...ofNight.map((sleep) => sleep.id)]);
  const open = ofNight.filter((sleep) => sleep.endAt === null).at(-1);
  const row = input.rows.find(
    (candidate) =>
      candidate.kind === "bedtime" &&
      candidate.sleepEventId !== undefined &&
      sleepIds.has(candidate.sleepEventId),
  );
  const wake = row?.gradient?.shouldWakeBy ?? row?.gradient?.canWakeFrom ?? row?.gradient?.mustWakeBy;
  return {
    startedAt,
    sleepIds,
    anchor: open ? { id: open.id, startAt: open.startAt } : { id: night.sleepEventId, startAt: startedAt },
    asleep: open !== undefined,
    row,
    morning: wake ? Date.parse(wake) : firstMorning(startedAt, input.timeZone),
  };
}

/**
 * The sleep rows planned inside the night, from its start to its morning, other than the
 * night's own row: a sleep that has not started, or a second row for a sleep of this night
 * (a nap row the model tied the night's sleep to).
 */
function beforeMorning(rows: PlanRow[], night: NightInProgress, morning: number): PlanRow[] {
  return rows.filter(
    (row) =>
      isSleepRow(row) &&
      row !== night.row &&
      (row.sleepEventId === undefined || night.sleepIds.has(row.sleepEventId)) &&
      Date.parse(row.likely) >= night.startedAt.getTime() &&
      Date.parse(row.likely) < morning,
  );
}

/**
 * What a plan made in the night gets wrong, in the words the model is told (never the
 * parent): a missing row for the night, and sleeps planned before the morning wake.
 */
export function nightPlanProblems(input: NightPlanInput): BoundsProblem[] {
  const night = nightInProgress(input);
  if (!night) return [];
  const local = (at: number | Date) => clock(at instanceof Date ? at : new Date(at), input.timeZone);
  const problems: BoundsProblem[] = [];
  if (!night.row) {
    const state = night.asleep
      ? `the baby has been asleep since ${local(night.anchor.startAt)} (sleep event id ${night.anchor.id}), but`
      : `it began at ${local(night.startedAt)} (sleep event id ${night.anchor.id}) and the baby is awake in the night, but`;
    problems.push({
      kind: "night_row",
      detail:
        `The night is in progress: ${state} the plan has no row for this night. Send a bedtime ` +
        `row with sleepEventId ${night.anchor.id}, and give it canWakeFrom, shouldWakeBy and ` +
        "mustWakeBy for the morning wake with set_sleep_gradient.",
    });
  }
  for (const row of beforeMorning(input.rows, night, night.morning)) {
    problems.push({
      kind: "sleep_before_morning",
      rowId: row.id,
      detail:
        `The night is in progress: it began at ${local(night.startedAt)} and the morning wake is ` +
        `around ${local(night.morning)}. ${row.id} at ${local(Date.parse(row.likely))} is before ` +
        `that morning wake. Remove ${row.id}: ` +
        (row.kind === "nap"
          ? "no nap is planned in the night."
          : "the night has begun, so no bedtime is planned before the morning wake."),
    });
  }
  return problems;
}

export interface NightPlanRepair {
  /** `input.rows` itself when nothing was wrong. */
  rows: PlanRow[];
  /** What was done, for the log. */
  repairs: string[];
  /** A row the model's line may name was removed or became the night: the line is not shown. */
  lineStale: boolean;
}

/**
 * Puts a plan of the night right, without the model:
 *
 * 1. No row for the night: a bedtime the model planned inside the night ("bedtime tonight")
 *    becomes the night in progress, tied to its sleep and with the time that sleep began.
 *    Without one, a row is added.
 * 2. The night's row has no morning wake: the server's estimate of the earliest morning
 *    (`morningWakeOf`). A morning the model gave is kept as it is.
 * 3. A nap or a bedtime that has not started, before that morning wake: removed. A morning
 *    the server estimated here is no cut-off for that: then only what is planned before 5:00
 *    is removed, so a guess never takes a real nap of the day out of the plan.
 */
export function repairNightPlan(input: NightPlanInput): NightPlanRepair {
  const night = nightInProgress(input);
  if (!night) return { rows: input.rows, repairs: [], lineStale: false };
  const repairs: string[] = [];
  let lineStale = false;
  let rows = input.rows;
  let nightRow = night.row;
  const start = night.anchor.startAt.toISOString();

  if (!nightRow) {
    const tonight = beforeMorning(rows, night, night.morning)
      .filter((row) => row.kind === "bedtime")
      .sort(byLikely)[0];
    if (tonight) {
      const { hardLimit: _hardLimit, ...kept } = tonight;
      nightRow = {
        ...kept,
        earliest: start,
        likely: start,
        latest: start,
        why: NIGHT_ROW_WHY,
        sleepEventId: night.anchor.id,
        ...(tonight.gradient ? { gradient: withoutPutDownZone(tonight.gradient) } : {}),
      };
      rows = rows.map((row) => (row === tonight ? nightRow! : row));
      repairs.push(`tied ${tonight.id} to the night`);
      lineStale = true;
    } else {
      const taken = new Set(rows.map((row) => row.id));
      let id = taken.has("bedtime") ? "bedtime-night" : "bedtime";
      for (let n = 2; taken.has(id); n += 1) id = `bedtime-night-${n}`;
      nightRow = {
        id,
        kind: "bedtime",
        earliest: start,
        likely: start,
        latest: start,
        why: NIGHT_ROW_WHY,
        sleepEventId: night.anchor.id,
      };
      rows = [...rows, nightRow];
      repairs.push("added the night's row");
    }
  }

  let estimatedMorning = false;
  if (!hasMorning(nightRow.gradient)) {
    estimatedMorning = true;
    const estimated: PlanRow = {
      ...nightRow,
      gradient: {
        ...(nightRow.gradient ?? { ladder: [] }),
        ...morningWakeOf(night.startedAt, input.timeZone, input.reference),
      },
    };
    rows = rows.map((row) => (row === nightRow ? estimated : row));
    nightRow = estimated;
    repairs.push("morning wake estimated");
  }

  const gradient = nightRow.gradient!;
  const morning = estimatedMorning
    ? firstMorning(night.startedAt, input.timeZone)
    : Date.parse((gradient.shouldWakeBy ?? gradient.canWakeFrom ?? gradient.mustWakeBy)!);
  const early = beforeMorning(rows, { ...night, row: nightRow }, morning);
  if (early.length > 0) {
    rows = rows.filter((row) => !early.includes(row));
    repairs.push(`dropped ${early.map((row) => row.id).join(", ")}`);
    lineStale = true;
  }

  if (repairs.length === 0) return { rows: input.rows, repairs, lineStale: false };
  return { rows: [...rows].sort(byLikely), repairs, lineStale };
}
