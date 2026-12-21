/**
 * LUL-99: the count of model-written texts that still hold a bare clock time ("Wake Milo by
 * 4:00?") once the server has read them (`cardTimes`). The model is told to write AM/PM, or to
 * name the card's row and point; a bare time that is left can be given no AM/PM and is not
 * written in 24-hour time (LUL-75). One log line per card or status line a turn saved with one:
 *
 *   planner bare time { metric: "planner.bare_time", kind: "card" | "status" }
 *
 * It holds a count only: never the text, a family, a baby or a turn. Per day: count the lines
 * with `planner.bare_time` in the runtime logs, by `kind`.
 */
import { bareTimes, cardTimes } from "./decision-card";

export const BARE_TIME_METRIC = "planner.bare_time";

export interface BareTimeLine {
  metric: typeof BARE_TIME_METRIC;
  kind: "card" | "status";
}

/**
 * The lines for the texts a turn saved: `card` is the card's stored text (already read against
 * its point), `statusLine` the line as stored (it is read with no reference when it is sent).
 */
export function bareTimeLines(
  saved: { card?: string; statusLine?: string },
  timeZone: string | undefined,
): BareTimeLine[] {
  const read = (text: string) => (timeZone ? cardTimes(text, timeZone) : text);
  const lines: BareTimeLine[] = [];
  if (saved.card !== undefined && bareTimes(read(saved.card)) > 0) {
    lines.push({ metric: BARE_TIME_METRIC, kind: "card" });
  }
  if (saved.statusLine !== undefined && bareTimes(read(saved.statusLine)) > 0) {
    lines.push({ metric: BARE_TIME_METRIC, kind: "status" });
  }
  return lines;
}

/** Writes the lines to the runtime log. */
export function logBareTimes(
  saved: { card?: string; statusLine?: string },
  timeZone: string | undefined,
): void {
  for (const line of bareTimeLines(saved, timeZone)) console.info("planner bare time", line);
}
