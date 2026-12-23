/**
 * Volume unit conversion, formatting, and planned-feed normalization (LUL-34).
 *
 * Canonical storage stays integer ml across events and plans. Display and model-facing
 * summaries/totals convert to US fluid ounces (1 fl oz = 29.5735 ml) when `family.volumeUnit === "oz"`.
 */
import type { VolumeUnit } from "../db/schema";
import type { EventRow } from "../serialize";
import type { FeedMethod } from "../tools/schemas";

export const VOLUME_UNITS = ["ml", "oz"] as const satisfies readonly VolumeUnit[];

/** US fluid ounce in millilitres. */
export const ML_PER_OZ = 29.5735;

/** Maximum planned feed volume permitted by the `update_plan` schema and bounds guard (ml). */
export const MAX_PLANNED_VOLUME_ML = 500;

/** Lookback window for logged bottles used to unlock and estimate predicted bottle volumes (LUL-137). */
export const BOTTLE_VOLUME_LOOKBACK_DAYS = 7;
export const BOTTLE_VOLUME_LOOKBACK_MS = BOTTLE_VOLUME_LOOKBACK_DAYS * 24 * 60 * 60 * 1000;
/** Minimum logged bottles in the last 7 days required before emitting `volumeMl` on predicted feeds. */
export const MIN_BOTTLES_FOR_VOLUME = 3;

/** Converts millilitres to US fluid ounces, rounded to the nearest 0.1 oz. */
export function mlToOz(ml: number): number {
  const oz = Math.round((ml / ML_PER_OZ) * 10) / 10;
  return Object.is(oz, -0) ? 0 : oz;
}

/** Converts US fluid ounces to the nearest integer millilitre. */
export function ozToMl(oz: number): number {
  const ml = Math.round(oz * ML_PER_OZ);
  return Object.is(ml, -0) ? 0 : ml;
}

/**
 * Sums bottles in ounces: each bottle is converted (and rounded to 0.1 oz) on its own, then the per-bottle values are added, so
 * the total always equals what the family sees bottle by bottle (6 x 118 ml = 24 oz, not 708 ml = 23.9 oz). LUL-34 R1.
 */
export function sumMlAsOz(mls: number[]): number {
  const total = Math.round(mls.reduce((sum, ml) => sum + mlToOz(ml), 0) * 10) / 10;
  return Object.is(total, -0) ? 0 : total;
}

/** Formats an ounce total ("24 oz", "4.5 oz"). */
export function formatOz(oz: number): string {
  return `${formatOzNumber(oz)} oz`;
}

/** Formats an ounce range ("4 oz", "4–4.5 oz"). */
export function formatOzRange(minOz: number, maxOz: number): string {
  return minOz === maxOz ? formatOz(minOz) : `${formatOzNumber(minOz)}–${formatOzNumber(maxOz)} oz`;
}

/** Formats an already-rounded ounce value, dropping a trailing ".0" (e.g. 4 -> "4", 4.5 -> "4.5"). */
export function formatOzNumber(oz: number): string {
  const normalized = Object.is(oz, -0) ? 0 : oz;
  return normalized.toFixed(1).replace(/\.0$/, "");
}

function formatMlNumber(ml: number): string {
  const rounded = Math.round(ml * 10) / 10;
  const normalized = Object.is(rounded, -0) ? 0 : rounded;
  return String(normalized);
}

/** Formats a millilitre volume in the family's display unit ("4 oz", "4.5 oz", "4.1 oz", or "120 ml"). */
export function formatVolume(ml: number, unit: VolumeUnit): string {
  if (unit === "oz") {
    return `${formatOzNumber(mlToOz(ml))} oz`;
  }
  return `${formatMlNumber(ml)} ml`;
}

/** Formats a min–max millilitre range in the family's display unit ("4 oz", "4–4.5 oz", or "110–140 ml"). */
export function formatVolumeRange(minMl: number, maxMl: number, unit: VolumeUnit): string {
  if (unit === "oz") {
    const minOz = mlToOz(minMl);
    const maxOz = mlToOz(maxMl);
    if (minOz === maxOz) return `${formatOzNumber(minOz)} oz`;
    return `${formatOzNumber(minOz)}–${formatOzNumber(maxOz)} oz`;
  }
  const minText = formatMlNumber(minMl);
  const maxText = formatMlNumber(maxMl);
  return minText === maxText ? `${minText} ml` : `${minText}–${maxText} ml`;
}

/** Snaps a millilitre volume to the nearest 5 ml step (LUL-137). */
export function snapMlToFive(ml: number): number {
  const rounded = Math.round(ml / 5) * 5;
  return Object.is(rounded, -0) ? 0 : rounded;
}

/** Snaps a millilitre volume to the nearest 0.5 oz step expressed in integer millilitres. */
export function snapMlToHalfOz(ml: number): number {
  const halfOz = Math.round((ml / ML_PER_OZ) * 2) / 2;
  return ozToMl(halfOz);
}

/**
 * Normalizes a planned feed `volumeMl` range: snaps both bounds to clean 5 ml steps for `ml`
 * families (LUL-137) or 0.5 oz steps for `oz` families (LUL-34), and clamps AFTER snapping to
 * `0 <= min <= max <= 500` (CISO Edit #4: e.g. `500 ml -> 17 oz = 503 ml` is clamped back to `<= 500`).
 */
export function normalizePlannedVolumeMl(
  range: { min: number; max: number },
  unit: VolumeUnit,
): { min: number; max: number } {
  const clamp = (value: number) => Math.max(0, Math.min(MAX_PLANNED_VOLUME_ML, value));
  const snap = unit === "oz" ? snapMlToHalfOz : snapMlToFive;
  const max = clamp(snap(range.max));
  const min = Math.min(max, clamp(snap(range.min)));
  return { min, max };
}

/**
 * Extracts a positive bottle amount in ml from a non-deleted `feed_bottle` event.
 * Prefers `takenMl` when present; falls back to `offeredMl` only when `takenMl` is absent.
 * Refused bottles (`followUp === "none"` or `takenMl <= 0`) return null.
 */
export function loggedBottleMl(
  ev: Pick<EventRow, "type" | "deletedAt" | "payload">,
): number | null {
  if (ev.deletedAt !== null || ev.type !== "feed_bottle") return null;
  if (ev.payload.followUp === "none") return null;
  const { takenMl, offeredMl } = ev.payload;
  if (typeof takenMl === "number" && Number.isFinite(takenMl)) {
    return takenMl > 0 ? takenMl : null;
  }
  if (typeof offeredMl === "number" && Number.isFinite(offeredMl)) {
    return offeredMl > 0 ? offeredMl : null;
  }
  return null;
}

/**
 * Counts non-deleted `feed_bottle` events in `[now - 7d, now]` with a positive logged volume
 * (`loggedBottleMl(ev) !== null`). Shares one source of truth with `estimateBottleVolumeMl` for
 * the 3-bottles-in-7-days gate (LUL-137).
 */
export function countRecentBottles(events: readonly EventRow[], now: Date): number {
  const nowMs = now.getTime();
  const sinceMs = nowMs - BOTTLE_VOLUME_LOOKBACK_MS;
  let count = 0;
  for (const ev of events) {
    const at = ev.startAt.getTime();
    if (at < sinceMs || at > nowMs) continue;
    if (loggedBottleMl(ev) === null) continue;
    count += 1;
  }
  return count;
}

/** True when at least 3 bottles have been logged in the last 7 days (`[now - 7d, now]`). */
export function hasBottleVolumeHistory(events: readonly EventRow[], now: Date): boolean {
  return countRecentBottles(events, now) >= MIN_BOTTLES_FOR_VOLUME;
}

function quantile(sorted: readonly number[], p: number): number {
  const pos = (sorted.length - 1) * p;
  const lo = Math.floor(pos);
  const hi = Math.ceil(pos);
  if (lo === hi) return sorted[lo]!;
  return sorted[lo]! + (sorted[hi]! - sorted[lo]!) * (pos - lo);
}

/**
 * Estimates a baby's expected bottle volume range from logged `feed_bottle` events in
 * `[now - 7d, now]`, using the interquartile range (`p25..p75`) rounded to the family's step
 * (nearest 5 ml or 0.5 oz) and clamped to `0..500 ml`. Returns undefined until at least 3
 * positive-volume bottles are logged in the last 7 days (LUL-137).
 */
export function estimateBottleVolumeMl(
  events: readonly EventRow[],
  now: Date,
  unit: VolumeUnit = "ml",
): { min: number; max: number } | undefined {
  const nowMs = now.getTime();
  const sinceMs = nowMs - BOTTLE_VOLUME_LOOKBACK_MS;
  const volumes: number[] = [];
  for (const ev of events) {
    const at = ev.startAt.getTime();
    if (at < sinceMs || at > nowMs) continue;
    const ml = loggedBottleMl(ev);
    if (ml !== null) volumes.push(ml);
  }
  if (volumes.length < MIN_BOTTLES_FOR_VOLUME) return undefined;
  volumes.sort((a, b) => a - b);
  const normalized = normalizePlannedVolumeMl(
    { min: quantile(volumes, 0.25), max: quantile(volumes, 0.75) },
    unit,
  );
  return normalized.max > 0 ? normalized : undefined;
}

/**
 * Applies LUL-137 planned volume rules for a feed row:
 * - Nursing rows (`method === "breast"`) are ALWAYS time-only (volumeMl stripped).
 * - Predicted feeds carry no volumeMl until >= 3 bottles are logged in the last 7 days.
 * - Otherwise rounds ml to nearest 5 ml (or 0.5 oz for oz families) and clamps 0..500.
 */
export function sanitizePlannedVolumeMl(options: {
  method?: FeedMethod;
  volumeMl?: { min: number; max: number };
  unit: VolumeUnit;
  hasBottleHistory: boolean;
}): { min: number; max: number } | undefined {
  if (!options.volumeMl) return undefined;
  if (options.method === "breast") return undefined;
  if (!options.hasBottleHistory) return undefined;
  return normalizePlannedVolumeMl(options.volumeMl, options.unit);
}
