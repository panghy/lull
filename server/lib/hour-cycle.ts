/**
 * LUL-75: the times the model writes (a decision card, the Home status line) follow the app's
 * 12/24-hour setting. The app sends it on each request as `X-Lull-Hour-Cycle: h12 | h23`; an
 * app that sends nothing (older builds) gets 12-hour times, as before.
 *
 * The stored text stays 12-hour ("4:55 PM", see `cardTimes`): one family can have a 12-hour
 * phone and a 24-hour one. The cycle is applied to each response, on its `update` only.
 */
import {
  afterRangeJoiner,
  cardTimes,
  TIME_AFTER,
  TIME_BEFORE,
  type HourCycle,
} from "./planner/decision-card";

export type { HourCycle };

export const LULL_HOUR_CYCLE_HEADER = "x-lull-hour-cycle";

/** The cycle a request asks for: "h23" (or "h24") for 24-hour time; anything else is 12-hour. */
export function hourCycleOf(value: string | null | undefined): HourCycle {
  const cycle = value?.trim().toLowerCase();
  return cycle === "h23" || cycle === "h24" ? "h23" : "h12";
}

/**
 * The cycle a request names, when it names one: "h12", or "h23" (also "h24"). Undefined with no
 * header or any other value, so a device's stored setting (LUL-93) is written from a clear
 * value only and is never cleared by a request that says nothing (older apps, the Watch).
 */
export function hourCycleSent(value: string | null | undefined): HourCycle | undefined {
  const cycle = value?.trim().toLowerCase();
  if (cycle === "h12") return "h12";
  return cycle === "h23" || cycle === "h24" ? "h23" : undefined;
}

/**
 * A 12-hour text in `cycle`. Only times with an AM/PM change ("4:55 PM" → "16:55"); with no
 * reference a bare "4:00" stays as written, as it was stored. The zone is not used without one.
 */
function inCycle(text: string, cycle: HourCycle): string {
  return cycle === "h23" ? cardTimes(text, "UTC", undefined, cycle) : text;
}

interface UpdateTexts {
  statusLine?: string | null;
  decision?: { text: string } | null;
}

/**
 * An `update` (ios/API.md "Update") with its status line and card in `cycle` (h12 when
 * undefined). Not changed in place.
 */
export function updateInHourCycle<T extends UpdateTexts>(update: T, cycle: HourCycle | undefined): T {
  if (cycle !== "h23") return update;
  return {
    ...update,
    ...(typeof update.statusLine === "string" ? { statusLine: inCycle(update.statusLine, cycle) } : {}),
    ...(update.decision && typeof update.decision.text === "string"
      ? { decision: { ...update.decision, text: inCycle(update.decision.text, cycle) } }
      : {}),
  };
}

/** A response body with an `update` (events, sync, chat, answers): that update in `cycle`. */
export function bodyInHourCycle<T extends object>(body: T, cycle: HourCycle | undefined): T {
  const update = (body as { update?: UpdateTexts | null }).update;
  if (cycle !== "h23" || !update) return body;
  return { ...body, update: updateInHourCycle(update, cycle) };
}

/**
 * A stored receipt time, 24-hour with two digits for the hour ("07:05", "14:10"; `clock24`),
 * alone or as the start of a range ("14:10–15:05").
 */
const STORED_TIME =
  /(?<![\d:])([01]\d|2[0-3]):([0-5]\d)(?:–([01]\d|2[0-3]):([0-5]\d))?(?![\d:])/g;

const twelve = (h: string, m: string) => `${Number(h) % 12 === 0 ? 12 : Number(h) % 12}:${m}`;
const half = (h: string) => (Number(h) < 12 ? "AM" : "PM");

/**
 * LUL-93: the text of a chat receipt stored 24-hour ("Logged nap 14:10–15:05") in `cycle`.
 * 24-hour: as stored. 12-hour (the default: what an app that sends no header gets) has AM/PM:
 * "Logged sleep from 2:10 PM"; once for a range in one half of the day ("Logged nap 2:10–3:05
 * PM"), on both ends for one across noon or midnight ("11:40 AM–12:20 PM", "7:30 PM–7:00 AM",
 * and "11:00 PM–1:00 PM" for a sleep that runs overnight into the next afternoon).
 * Each value of an edit is written on its own ("Changed nap 2:10–3:05 PM (was nap 2:10–2:50
 * PM)"). Only for a receipt marked as stored 24-hour (`RECEIPT_CLOCK`): see `rowJson`.
 */
export function receiptInHourCycle(text: string, cycle: HourCycle | undefined): string {
  if (cycle === "h23") return text;
  return text.replace(STORED_TIME, (_match, h: string, m: string, endH?: string, endM?: string) => {
    if (endH === undefined || endM === undefined) return `${twelve(h, m)} ${half(h)}`;
    // One AM/PM reads for both ends only when the end is later on the same half-day's clock.
    // "23:00–13:00" (overnight, to 1 PM) is PM twice, and each end says so.
    const forward = Number(endH) * 60 + Number(endM) > Number(h) * 60 + Number(m);
    const start =
      half(h) === half(endH) && forward ? twelve(h, m) : `${twelve(h, m)} ${half(h)}`;
    return `${start}–${twelve(endH, endM)} ${half(endH)}`;
  });
}

/**
 * The mark on a stored receipt whose times are 24-hour (`content.clock`, LUL-93). A receipt
 * saved before has none: its times are 12-hour with no AM/PM ("Logged dirty diaper at 10:50"),
 * nothing says which half of the day they are, and it is sent as written.
 */
export const RECEIPT_CLOCK = "h24";

/** Stands in for the ":" of a number that is not a clock time while a reply is rewritten. */
const NOT_A_TIME = "\uE000";
/** A length of time written like a clock: "2:30 h", "13:30 hours", "16:05 min". */
const DURATION = /(?<![\d:])(\d{1,2}):([0-5]\d)(?=\s?(?:h|hrs?|hours?|mins?|minutes?)\b)/gi;
/** "0:45" with no AM/PM: a length of time far more often than a quarter to one at night. */
const ZERO_HOUR = /(?<![\d:])0:([0-5]\d)(?![\d:])(?!\s?[ap]\.?m\.?(?![a-z]))/gi;

/**
 * A bare 1-12 "h:mm" that may start a range whose end is written 24-hour: "7:00" in "7:00 to
 * 19:30", "7:30–19:30", "between 6:30 and 18:45", "5:45 - 07:00". Range joining uses
 * `afterRangeJoiner` (shared with `cardTimes`, LUL-128): a dash, `•`, or `*` starting a line is a
 * list mark, never a range joiner, while a range word may cross a line end.
 */
const BARE_CLOCK = new RegExp(`${TIME_BEFORE}([1-9]|1[0-2]):([0-5]\\d)${TIME_AFTER}`, "g");

/**
 * The 24-hour end of a range right after `afterRangeJoiner`: an hour of 13 to 23, or one with a
 * leading zero and no AM/PM ("07:00", "00:15"), followed by a time boundary.
 */
const END_OF_24_HOUR_RANGE = new RegExp(
  String.raw`^(?:(?:1[3-9]|2[0-3]):[0-5]\d|0\d:[0-5]\d(?!\s?[AaPp]\.?[Mm]\.?(?![A-Za-z])))${TIME_AFTER}`,
);

/**
 * LUL-120: the text of a chat reply the model wrote, with its times in `cycle`, in the style of
 * a card (`cardTimes`, LUL-75): "22:49" is "10:49 PM" in h12, "3:45 AM" is "03:45" in h23. One
 * reply had both. Only a time that says which half of the day it is changes: a bare "4:15"
 * stays as written (LUL-99), and so does a length of time ("2:30 h", "0:45"), a score, and a
 * time inside a link or inline code (`at 22:49`). A fenced code block is not known as one: its
 * times are rewritten like the text around it. No `cycle` (a turn that no app request asked
 * for): as written.
 *
 * In a reply only (a card is not read this way): the bare start of a range whose end is written
 * 24-hour is 24-hour too. "Awake from 7:00 to 19:30." is "7:00 AM to 7:30 PM" in h12 and "07:00
 * to 19:30" in h23. A bare start of a range that ends with an AM/PM shares it, as on a card
 * ("9:30 to 11:00 AM", LUL-99).
 *
 * A reply is saved as the model wrote it (`runTurn`) and rewritten for each reader (`rowJson`),
 * and for the stream of the app that asked. Neither rewritten form is one to save: the 24-hour
 * one loses the AM/PM of "11:00 AM" ("11:00" is a bare time when read back), and the 12-hour
 * one of "7:00 to 19:30" was "7:00 to 7:30 PM", which reads back as an evening range.
 */
export function replyInHourCycle(text: string, cycle: HourCycle | undefined): string {
  if (cycle === undefined) return text;
  const marked = text.includes(NOT_A_TIME);
  const masked = marked
    ? text
    : text.replace(DURATION, `$1${NOT_A_TIME}$2`).replace(ZERO_HOUR, `0${NOT_A_TIME}$1`);
  // Before `cardTimes`, which would leave such a start bare: here it gets the form that says
  // which half of the day it is. "12:15" before a 24-hour end is noon, and is "12:15" in h23.
  const ranged = masked.replace(BARE_CLOCK, (match: string, h: string, m: string, offset: number) => {
    const tail = afterRangeJoiner(masked.slice(offset + match.length));
    if (tail === undefined || !END_OF_24_HOUR_RANGE.test(tail)) return match;
    return cycle === "h23" ? `${h.padStart(2, "0")}:${m}` : `${h}:${m} ${h === "12" ? "PM" : "AM"}`;
  });
  const rewritten = cardTimes(ranged, "UTC", undefined, cycle);
  return marked ? rewritten : rewritten.replaceAll(NOT_A_TIME, ":");
}
