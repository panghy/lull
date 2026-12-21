/**
 * LUL-75: the times the model writes (a decision card, the Home status line) follow the app's
 * 12/24-hour setting. The app sends it on each request as `X-Lull-Hour-Cycle: h12 | h23`; an
 * app that sends nothing (older builds) gets 12-hour times, as before.
 *
 * The stored text stays 12-hour ("4:55 PM", see `cardTimes`): one family can have a 12-hour
 * phone and a 24-hour one. The cycle is applied to each response, on its `update` only.
 */
import { cardTimes, type HourCycle } from "./planner/decision-card";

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
