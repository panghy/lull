/**
 * Volume unit conversion, formatting, and planned-feed normalization (LUL-34).
 *
 * Canonical storage stays integer ml across events and plans. Display and model-facing
 * summaries/totals convert to US fluid ounces (1 fl oz = 29.5735 ml) when `family.volumeUnit === "oz"`.
 */
import type { VolumeUnit } from "../db/schema";

export const VOLUME_UNITS = ["ml", "oz"] as const satisfies readonly VolumeUnit[];

/** US fluid ounce in millilitres. */
export const ML_PER_OZ = 29.5735;

/** Maximum planned feed volume permitted by the `update_plan` schema and bounds guard (ml). */
export const MAX_PLANNED_VOLUME_ML = 500;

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

/** Snaps a millilitre volume to the nearest 0.5 oz step expressed in integer millilitres. */
export function snapMlToHalfOz(ml: number): number {
  const halfOz = Math.round((ml / ML_PER_OZ) * 2) / 2;
  return ozToMl(halfOz);
}

/**
 * Normalizes a planned feed `volumeMl` range for an `oz` family: snaps both bounds to clean
 * 0.5 oz steps and clamps AFTER snapping to `0 <= min <= max <= 500` (CISO Edit #4: e.g.
 * `500 ml -> 17 oz = 503 ml` is clamped back to `<= 500`).
 */
export function normalizePlannedVolumeMl(
  range: { min: number; max: number },
  unit: VolumeUnit,
): { min: number; max: number } {
  if (unit !== "oz") return range;
  const clamp = (value: number) => Math.max(0, Math.min(MAX_PLANNED_VOLUME_ML, value));
  const max = clamp(snapMlToHalfOz(range.max));
  const min = Math.min(max, clamp(snapMlToHalfOz(range.min)));
  return { min, max };
}
