/** Time helpers for the planner: the model reads and writes local times with an offset. */

const MINUTE = 60_000;

const partsFormat = new Map<string, Intl.DateTimeFormat>();

function formatter(timeZone: string): Intl.DateTimeFormat {
  let format = partsFormat.get(timeZone);
  if (!format) {
    format = new Intl.DateTimeFormat("en-CA", {
      timeZone,
      hourCycle: "h23",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
      weekday: "long",
    });
    partsFormat.set(timeZone, format);
  }
  return format;
}

export interface LocalParts {
  /** YYYY-MM-DD */
  date: string;
  hour: number;
  minute: number;
  second: number;
  weekday: string;
  /** Minutes east of UTC. */
  offsetMin: number;
}

/** The wall-clock reading of an instant in a time zone. */
export function localParts(instant: Date, timeZone: string): LocalParts {
  const parts: Record<string, string> = {};
  for (const part of formatter(timeZone).formatToParts(instant)) parts[part.type] = part.value;
  const date = `${parts.year}-${parts.month}-${parts.day}`;
  const hour = Number(parts.hour);
  const minute = Number(parts.minute);
  const second = Number(parts.second);
  const asUtc = Date.parse(`${date}T${parts.hour}:${parts.minute}:${parts.second}Z`);
  const offsetMin = Math.round((asUtc - Math.floor(instant.getTime() / 1000) * 1000) / MINUTE);
  return { date, hour, minute, second, weekday: parts.weekday!, offsetMin };
}

const two = (value: number) => String(Math.trunc(Math.abs(value))).padStart(2, "0");

/** "2026-12-08T15:10:00-05:00": what the model sees and is asked to write. */
export function toLocalIso(instant: Date, timeZone: string): string {
  const p = localParts(instant, timeZone);
  const sign = p.offsetMin < 0 ? "-" : "+";
  const offset = `${sign}${two(p.offsetMin / 60)}:${two(p.offsetMin % 60)}`;
  return `${p.date}T${two(p.hour)}:${two(p.minute)}:${two(p.second)}${offset}`;
}

/** "15:10": a clock time for receipts and trigger lines. */
export function clock(instant: Date, timeZone: string): string {
  const p = localParts(instant, timeZone);
  return `${p.hour}:${two(p.minute)}`;
}

/** The local calendar date of an instant, as YYYY-MM-DD. */
export function localDate(instant: Date, timeZone: string): string {
  return localParts(instant, timeZone).date;
}

/** The instant of a local wall-clock time. For a time that occurs twice, the first one. */
export function instantOfLocal(date: string, hour: number, minute: number, timeZone: string): Date {
  const guess = Date.parse(`${date}T${two(hour)}:${two(minute)}:00Z`);
  // Two rounds settle the offset, also across a daylight-saving change.
  let instant = guess;
  for (let round = 0; round < 2; round += 1) {
    instant = guess - localParts(new Date(instant), timeZone).offsetMin * MINUTE;
  }
  return new Date(instant);
}

/** YYYY-MM-DD plus a number of days. */
export function addDays(date: string, days: number): string {
  return new Date(Date.parse(`${date}T00:00:00Z`) + days * 86_400_000).toISOString().slice(0, 10);
}

/** Whole days from one calendar date to another. */
export function daysBetween(from: string, to: string): number {
  return Math.round((Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / 86_400_000);
}

export function minutesBetween(from: Date, to: Date): number {
  return Math.round((to.getTime() - from.getTime()) / MINUTE);
}

export function addMinutes(instant: Date, minutes: number): Date {
  return new Date(instant.getTime() + minutes * MINUTE);
}

/** "1 h 35 min", "45 min". */
export function duration(minutes: number): string {
  const whole = Math.max(0, Math.round(minutes));
  const h = Math.floor(whole / 60);
  const m = whole % 60;
  if (h === 0) return `${m} min`;
  return m === 0 ? `${h} h` : `${h} h ${m} min`;
}

/**
 * "15:10", "07:05": the 24-hour clock a receipt is stored with (LUL-93). Two digits for the
 * hour, so a stored time can be told from an older 12-hour one ("3:10").
 */
export function clock24(instant: Date, timeZone: string): string {
  const p = localParts(instant, timeZone);
  return `${two(p.hour)}:${two(p.minute)}`;
}

/**
 * "3:10": the 12-hour clock of a receipt as a 12-hour app reads it (no AM/PM). Receipts are
 * stored with `clock24`; `receiptInHourCycle` writes this form from it.
 */
export function clock12(instant: Date, timeZone: string): string {
  const p = localParts(instant, timeZone);
  return `${p.hour % 12 === 0 ? 12 : p.hour % 12}:${two(p.minute)}`;
}
