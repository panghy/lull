/**
 * Age first (spec 5.4): the baby's age today and the typical ranges for that age.
 * The ranges live in `age-reference.json`, so they can be read and changed without code.
 */
import { daysBetween } from "../time";

import reference from "./age-reference.json";

export interface AgeReferenceRow {
  fromDays: number;
  toDays: number;
  label: string;
  /** Minutes awake between sleeps: low and high end of the typical range. */
  wakeWindowMin: [number, number];
  napsPerDay: [number, number];
  daySleepHours: [number, number];
  nightSleepHours: [number, number];
  totalSleepHours: [number, number];
  napLengthMin: [number, number];
  /** Typical bedtime range as local "HH:MM". */
  bedtime: [string, string];
  nightFeeds: [number, number];
  notes: string;
}

export const AGE_REFERENCE = reference.rows as unknown as AgeReferenceRow[];
export const MAX_REFERENCE_DAYS = AGE_REFERENCE.at(-1)!.toDays;

/** Under this age a plan without any day sleep is out of bounds (15 months). */
export const DAY_SLEEP_REQUIRED_UNTIL_DAYS = 456;
/** Born more than this many days before the due date: plan by corrected age. */
const CORRECTED_AGE_FROM_DAYS_EARLY = 21;

export interface BabyAge {
  ageDays: number;
  ageWeeks: number;
  /** Set only for a baby born more than 3 weeks early: the age counted from the due date. */
  correctedAgeDays?: number;
  /** The age the reference ranges are read for: the corrected age when there is one. */
  referenceAgeDays: number;
}

/** The age on a local calendar date. */
export function babyAge(birthDate: string, dueDate: string | null, today: string): BabyAge {
  const ageDays = Math.max(0, daysBetween(birthDate, today));
  const age: BabyAge = { ageDays, ageWeeks: Math.floor(ageDays / 7), referenceAgeDays: ageDays };
  if (dueDate && daysBetween(birthDate, dueDate) > CORRECTED_AGE_FROM_DAYS_EARLY) {
    age.correctedAgeDays = Math.max(0, daysBetween(dueDate, today));
    age.referenceAgeDays = age.correctedAgeDays;
  }
  return age;
}

/** The reference row for an age. Past 24 months the last row is used. */
export function referenceRow(ageDays: number): AgeReferenceRow {
  const clamped = Math.min(Math.max(0, Math.floor(ageDays)), MAX_REFERENCE_DAYS);
  return AGE_REFERENCE.find((row) => clamped >= row.fromDays && clamped <= row.toDays)!;
}

/** The row for an age and the rows that begin in the next four weeks: what usually changes soon. */
export function ageReference(ageDays: number): {
  row: AgeReferenceRow;
  next4Weeks: AgeReferenceRow[];
} {
  const row = referenceRow(ageDays);
  const next4Weeks = AGE_REFERENCE.filter(
    (other) => other.fromDays > row.fromDays && other.fromDays <= ageDays + 28,
  );
  return { row, next4Weeks };
}
