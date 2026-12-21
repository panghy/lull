/**
 * Starting a sleep while the same baby has a sleep in progress (LUL-112).
 *
 * A build that sends `X-Lull-Caps: open-sleep-ask` is refused (`OpenSleepConflict`, a 409),
 * so the app can ask the parent when the baby woke. Every other caller (older builds, widgets
 * and App Intents, the Watch) is accepted, and the server closes the earlier sleep itself:
 * at the new start, but no later than a sleep of that kind usually lasts. Such an end is a
 * guess and is marked `endedBy: "auto"` in the payload, until the parent edits the end.
 *
 * The event store calls this inside its transaction, with the family locked, so two phones
 * that start a sleep at the same moment never leave two open sleeps.
 */
import { babyAge, referenceRow } from "../planner/age";
import { opensNightByClock } from "../planner/night";
import type { PlanRow } from "../planner/types";
import type { EventRow } from "../serialize";
import { localDate } from "../time";

/** Request header: a comma-separated list of what this build of the app can handle. */
export const LULL_CAPS_HEADER = "x-lull-caps";
/** The app shows its own "when did the baby wake?" question for a `409 open_sleep`. */
export const OPEN_SLEEP_ASK_CAP = "open-sleep-ask";

/** The capability tokens of an `X-Lull-Caps` header, lower-cased. Unknown tokens are kept. */
export function capsOf(header: string | null | undefined): Set<string> {
  return new Set(
    (header ?? "")
      .slice(0, 512)
      .split(",")
      .map((token) => token.trim().toLowerCase())
      .filter((token) => token !== ""),
  );
}

/** The payload key the server owns on a sleep, and its only value. */
export const ENDED_BY_KEY = "endedBy";
export const ENDED_BY_AUTO = "auto";

/**
 * Next to the mark: the `updatedAt` the server gave the sleep when it closed it (ISO). While
 * the row's `updatedAt` is still that time, nobody has written the sleep since.
 */
export const ENDED_BY_AT_KEY = "endedByAt";

export const isAutoEnded = (row: Pick<EventRow, "type" | "endAt" | "payload">): boolean =>
  row.type === "sleep" && row.endAt !== null && row.payload[ENDED_BY_KEY] === ENDED_BY_AUTO;

/** The mark and its time, as the server writes them when it closes a sleep. */
export const autoEndedMark = (updatedAt: Date) => ({
  [ENDED_BY_KEY]: ENDED_BY_AUTO,
  [ENDED_BY_AT_KEY]: updatedAt.toISOString(),
});

/** A payload without the server's keys. */
export function withoutEndedBy(payload: Record<string, unknown>): Record<string, unknown> {
  const { [ENDED_BY_KEY]: _mark, [ENDED_BY_AT_KEY]: _at, ...rest } = payload;
  return rest;
}

/**
 * True for a live sleep that the server closed and that nothing has written since: its end
 * is still only the server's guess.
 */
export const untouchedSinceAutoClose = (
  row: Pick<EventRow, "type" | "endAt" | "payload" | "updatedAt" | "deletedAt">,
): boolean =>
  isAutoEnded(row) &&
  row.deletedAt === null &&
  row.payload[ENDED_BY_AT_KEY] === row.updatedAt.toISOString();

/**
 * The payload to store for a write by the app or the model. The mark belongs to the server:
 * a client can neither set it nor keep it. It stays on a sleep the server closed for as long
 * as the end is the one the server set, also when the writer does not send the keys back (an
 * older app does not know them).
 */
export function ownEndedBy(
  next: { type: string; endAt: Date | null; payload: Record<string, unknown> },
  stored: Pick<EventRow, "type" | "endAt" | "payload"> | undefined,
): Record<string, unknown> {
  const keep =
    stored !== undefined &&
    isAutoEnded(stored) &&
    next.type === "sleep" &&
    next.endAt !== null &&
    next.endAt.getTime() === stored.endAt!.getTime();
  if (!keep && !(ENDED_BY_KEY in next.payload) && !(ENDED_BY_AT_KEY in next.payload)) {
    return next.payload;
  }
  const rest = withoutEndedBy(next.payload);
  if (!keep) return rest;
  const at = stored.payload[ENDED_BY_AT_KEY];
  return {
    ...rest,
    [ENDED_BY_KEY]: ENDED_BY_AUTO,
    ...(typeof at === "string" ? { [ENDED_BY_AT_KEY]: at } : {}),
  };
}

/** What the store knows when it judges an open sleep. */
export interface OpenSleepContext {
  timeZone: string;
  birthDate: string | null;
  dueDate: string | null;
  /** The rows of the plan in force. Empty when there is none. */
  planRows: PlanRow[];
}

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
/** Without a birth date: the longest nap and night of the age reference's middle rows. */
const DEFAULT_NAP_TOP_MIN = 120;
const DEFAULT_NIGHT_TOP_MIN = 12 * 60;
/** A wake time in the plan belongs to a sleep only this long after its start. */
const SAME_SLEEP_MS = 18 * HOUR;

/** The plan row of a sleep: the row tied to it now, else the row it was planned as. */
function rowOf(sleep: EventRow, rows: PlanRow[]): PlanRow | undefined {
  return (
    rows.find(
      (row) => (row.kind === "nap" || row.kind === "bedtime") && row.sleepEventId === sleep.id,
    ) ?? ((sleep.plannedRow as PlanRow | null) ?? undefined)
  );
}

/**
 * Whether a sleep is the night, judged by how it started: the kind of its plan row, else the
 * clock rule for its start. Not by how long it has gone on: a nap from 2:10 PM that nobody
 * ended is still that nap at 8:30 PM, and must be closed as a nap.
 */
export function startedAsNight(sleep: EventRow, context: OpenSleepContext): boolean {
  const row = rowOf(sleep, context.planRows);
  if (row) return row.kind === "bedtime";
  return opensNightByClock(sleep.startAt, context.planRows, context.timeZone);
}

function wakeOf(row: PlanRow, start: Date): number | undefined {
  const gradient = row.gradient;
  const zone = gradient?.shouldWakeBy ?? gradient?.canWakeFrom ?? gradient?.mustWakeBy;
  const time = zone
    ? Date.parse(zone)
    : row.durationMin !== undefined
      ? start.getTime() + row.durationMin * MINUTE
      : Number.NaN;
  const after = time - start.getTime();
  return after > 0 && after <= SAME_SLEEP_MS ? time : undefined;
}

/**
 * When the plan expects a sleep to end: the wake zone of its row (should-wake, else can-wake,
 * else must-wake), else its planned length. For a night without a row of its own, the wake
 * zone of a bedtime row of the same night. Undefined when the plan says nothing.
 */
export function expectedWakeAt(sleep: EventRow, context: OpenSleepContext): Date | undefined {
  const own = rowOf(sleep, context.planRows);
  const ownWake = own ? wakeOf(own, sleep.startAt) : undefined;
  if (ownWake !== undefined) return new Date(ownWake);
  if (!startedAsNight(sleep, context)) return undefined;
  const others = context.planRows
    .filter((row) => row.kind === "bedtime" && row !== own)
    .map((row) =>
      row.gradient ? wakeOf({ ...row, durationMin: undefined }, sleep.startAt) : undefined,
    )
    .filter((time): time is number => time !== undefined)
    .sort((a, b) => a - b);
  return others.length > 0 ? new Date(others[0]!) : undefined;
}

/** The longest a sleep of this kind usually lasts at the baby's age, in minutes. */
function topLengthMin(sleep: EventRow, night: boolean, context: OpenSleepContext): number {
  if (!context.birthDate) return night ? DEFAULT_NIGHT_TOP_MIN : DEFAULT_NAP_TOP_MIN;
  const age = babyAge(
    context.birthDate,
    context.dueDate,
    localDate(sleep.startAt, context.timeZone),
  );
  const row = referenceRow(age.referenceAgeDays);
  return night ? row.nightSleepHours[1] * 60 : row.napLengthMin[1];
}

/**
 * The end the server gives an open sleep when a new sleep starts at `newStart`: the new
 * start, but no later than the top of the age's nap length for a nap, or the planned morning
 * wake for a night (without one in the plan: the top of the age's night length). Never before
 * the sleep's own start.
 */
export function autoCloseEnd(sleep: EventRow, newStart: Date, context: OpenSleepContext): Date {
  const start = sleep.startAt.getTime();
  const night = startedAsNight(sleep, context);
  const limit = night
    ? (expectedWakeAt(sleep, context)?.getTime() ??
      start + topLengthMin(sleep, true, context) * MINUTE)
    : start + topLengthMin(sleep, false, context) * MINUTE;
  return new Date(Math.max(start, Math.min(newStart.getTime(), limit)));
}

/** The `openSleep` object of a `409 open_sleep` (see ios/API.md). */
export interface OpenSleepInfo {
  id: string;
  start: string;
  isNight: boolean;
  expectedWakeAt: string | null;
  startedBy: { memberId: string; name: string | null } | null;
}

export function openSleepInfo(
  sleep: EventRow,
  context: OpenSleepContext,
  starterName: string | null,
): OpenSleepInfo {
  return {
    id: sleep.id,
    start: sleep.startAt.toISOString(),
    isNight: startedAsNight(sleep, context),
    expectedWakeAt: expectedWakeAt(sleep, context)?.toISOString() ?? null,
    startedBy: sleep.memberId ? { memberId: sleep.memberId, name: starterName } : null,
  };
}

/**
 * A new sleep was refused because one is in progress. The 409 has the server's usual error
 * shape, `{ "error": { code: "open_sleep", message } }`, with `openSleep` next to it
 * (LUL-112), so the app's generic error decoder reads it.
 */
export class OpenSleepConflict extends Error {
  constructor(readonly openSleep: OpenSleepInfo) {
    super("A sleep is already in progress. End it before starting a new one.");
    this.name = "OpenSleepConflict";
  }

  body(): { error: { code: "open_sleep"; message: string }; openSleep: OpenSleepInfo } {
    return { error: { code: "open_sleep", message: this.message }, openSleep: this.openSleep };
  }
}
