import { describe, expect, it } from "vitest";

import type { EventRow } from "../serialize";

import {
  BOTTLE_VOLUME_LOOKBACK_DAYS,
  countRecentBottles,
  estimateBottleVolumeMl,
  formatOz,
  formatOzNumber,
  formatOzRange,
  formatVolume,
  formatVolumeRange,
  hasBottleVolumeHistory,
  loggedBottleMl,
  MAX_PLANNED_VOLUME_ML,
  MIN_BOTTLES_FOR_VOLUME,
  ML_PER_OZ,
  mlToOz,
  normalizePlannedVolumeMl,
  ozToMl,
  sanitizePlannedVolumeMl,
  snapMlToFive,
  snapMlToHalfOz,
  sumMlAsOz,
} from "./volume";

describe("volume conversion & formatting (LUL-34)", () => {
  it("uses exact US fl oz conversion constant", () => {
    expect(ML_PER_OZ).toBe(29.5735);
    expect(MAX_PLANNED_VOLUME_ML).toBe(500);
  });

  it("round-trips every 0.5 oz step from 0 to 34 oz losslessly through integer ml", () => {
    for (let step = 0; step <= 68; step += 1) {
      const oz = step * 0.5;
      const ml = ozToMl(oz);
      expect(Number.isInteger(ml), `${oz} oz -> ${ml} ml`).toBe(true);
      expect(mlToOz(ml), `${oz} oz -> ${ml} ml -> oz`).toBe(oz);
      expect(snapMlToHalfOz(ml), `snapMlToHalfOz(${ml})`).toBe(ml);
    }
  });

  it("rounds display ounces to 0.1 oz and trims trailing .0", () => {
    expect(mlToOz(0)).toBe(0);
    expect(mlToOz(118)).toBe(4);
    expect(mlToOz(120)).toBe(4.1);
    expect(mlToOz(133)).toBe(4.5);
    expect(mlToOz(148)).toBe(5);
    expect(mlToOz(250.5)).toBe(8.5);

    expect(formatOzNumber(0)).toBe("0");
    expect(formatOzNumber(4.0)).toBe("4");
    expect(formatOzNumber(4.5)).toBe("4.5");
    expect(formatOzNumber(4.1)).toBe("4.1");

    expect(formatVolume(0, "oz")).toBe("0 oz");
    expect(formatVolume(118, "oz")).toBe("4 oz");
    expect(formatVolume(133, "oz")).toBe("4.5 oz");
    expect(formatVolume(120, "oz")).toBe("4.1 oz");
    expect(formatVolume(120, "ml")).toBe("120 ml");
    expect(formatVolume(130.5, "ml")).toBe("130.5 ml");
  });

  it("formats volume ranges in ml and oz", () => {
    expect(formatVolumeRange(118, 118, "oz")).toBe("4 oz");
    expect(formatVolumeRange(118, 133, "oz")).toBe("4–4.5 oz");
    expect(formatVolumeRange(110, 140, "ml")).toBe("110–140 ml");
    expect(formatVolumeRange(120, 120, "ml")).toBe("120 ml");
  });

  it("snaps ml to clean 0.5 oz increments in integer ml", () => {
    expect(snapMlToHalfOz(0)).toBe(0);
    expect(snapMlToHalfOz(120)).toBe(118); // 4 oz
    expect(snapMlToHalfOz(135)).toBe(133); // 4.5 oz
    expect(snapMlToHalfOz(148)).toBe(148); // 5 oz
    expect(snapMlToHalfOz(500)).toBe(503); // 17 oz (exceeds 500 ml before clamp)
  });

  it("normalizes planned volumeMl for oz families and clamps post-snap to 0 <= min <= max <= 500 (CISO Edit #4)", () => {
    expect(normalizePlannedVolumeMl({ min: 120, max: 135 }, "ml")).toEqual({ min: 120, max: 135 });
    expect(normalizePlannedVolumeMl({ min: 120, max: 135 }, "oz")).toEqual({ min: 118, max: 133 });
    // 500 ml -> snapMlToHalfOz(500) = 503 ml (17 oz) -> must be clamped back <= 500!
    expect(normalizePlannedVolumeMl({ min: 480, max: 500 }, "oz")).toEqual({ min: 473, max: 500 });
    expect(normalizePlannedVolumeMl({ min: 500, max: 500 }, "oz")).toEqual({ min: 500, max: 500 });
    expect(normalizePlannedVolumeMl({ min: 0, max: 0 }, "oz")).toEqual({ min: 0, max: 0 });
  });

  it("sums bottles per bottle at 0.1 oz, so totals match the bottles shown one by one (LUL-34 R1)", () => {
    expect(sumMlAsOz(Array(6).fill(118))).toBe(24); // 708 ml in one go would read 23.9
    expect(sumMlAsOz(Array(8).fill(89))).toBe(24);
    expect(sumMlAsOz(Array(5).fill(177))).toBe(30);
    expect(sumMlAsOz([120, 120])).toBe(8.2);
    expect(sumMlAsOz([])).toBe(0);
  });

  it("formats ounce totals and ranges", () => {
    expect(formatOz(24)).toBe("24 oz");
    expect(formatOz(4.5)).toBe("4.5 oz");
    expect(formatOzRange(4, 4)).toBe("4 oz");
    expect(formatOzRange(4, 4.5)).toBe("4–4.5 oz");
  });
});

describe("LUL-137 planned bottle volume rounding, 3-in-7d gate, and estimation", () => {
  const NOW = new Date("2026-12-16T12:00:00.000Z");
  const HOUR = 3_600_000;
  const DAY = 24 * HOUR;

  const ev = (
    type: EventRow["type"],
    offsetMs: number,
    payload: Record<string, unknown> = {},
    deletedAt: Date | null = null,
  ): EventRow =>
    ({
      id: `${type}-${offsetMs}`,
      type,
      startAt: new Date(NOW.getTime() + offsetMs),
      endAt: null,
      deletedAt,
      payload,
    }) as unknown as EventRow;

  it("rounds planned ml volumes to nearest 5 ml and clamps to 0 <= min <= max <= 500", () => {
    expect(snapMlToFive(0)).toBe(0);
    expect(snapMlToFive(112)).toBe(110);
    expect(snapMlToFive(113)).toBe(115);
    expect(snapMlToFive(130.5)).toBe(130);
    expect(snapMlToFive(127.5)).toBe(130);

    expect(normalizePlannedVolumeMl({ min: 112, max: 128 }, "ml")).toEqual({ min: 110, max: 130 });
    expect(normalizePlannedVolumeMl({ min: 90, max: 130.5 }, "ml")).toEqual({ min: 90, max: 130 });
    expect(normalizePlannedVolumeMl({ min: 113, max: 117 }, "ml")).toEqual({ min: 115, max: 115 });
    expect(normalizePlannedVolumeMl({ min: 498, max: 500 }, "ml")).toEqual({ min: 500, max: 500 });
    expect(normalizePlannedVolumeMl({ min: -5, max: 515 }, "ml")).toEqual({ min: 0, max: 500 });
    // oz families keep 0.5 oz snapping + post-snap clamp.
    expect(normalizePlannedVolumeMl({ min: 120, max: 135 }, "oz")).toEqual({ min: 118, max: 133 });
    expect(normalizePlannedVolumeMl({ min: 480, max: 500 }, "oz")).toEqual({ min: 473, max: 500 });
  });

  it("enforces the 3-bottles-in-last-7-days gate over [now - 7d, now]", () => {
    expect(BOTTLE_VOLUME_LOOKBACK_DAYS).toBe(7);
    expect(MIN_BOTTLES_FOR_VOLUME).toBe(3);

    // 2 bottles in window + 1 older than 7 days + 1 deleted + 1 future + 1 refused + 1 breast -> count 2
    const events = [
      ev("feed_bottle", -7 * DAY - 1, { takenMl: 120 }),
      ev("feed_bottle", -6 * DAY, { takenMl: 110 }),
      ev("feed_bottle", -2 * HOUR, { takenMl: 125 }),
      ev("feed_bottle", -1 * HOUR, { takenMl: 120 }, new Date()),
      ev("feed_bottle", 1000, { takenMl: 120 }),
      ev("feed_bottle", -3 * HOUR, { offeredMl: 120, takenMl: 0, followUp: "none" }),
      ev("feed_breast", -4 * HOUR, { sides: ["left"] }),
    ];
    expect(countRecentBottles(events, NOW)).toBe(2);
    expect(hasBottleVolumeHistory(events, NOW)).toBe(false);

    // Adding a 3rd bottle right at the exact [now - 7d] boundary unlocks bottle volumes.
    const unlocked = [...events, ev("feed_bottle", -7 * DAY, { takenMl: 115 })];
    expect(countRecentBottles(unlocked, NOW)).toBe(3);
    expect(hasBottleVolumeHistory(unlocked, NOW)).toBe(true);

    // Volumeless ({}) and offeredMl: 0 bottles do not count toward the 3-bottle gate (single source of truth with loggedBottleMl).
    const withZeroOrEmpty = [
      ev("feed_bottle", -6 * DAY, { takenMl: 110 }),
      ev("feed_bottle", -2 * HOUR, { takenMl: 125 }),
      ev("feed_bottle", -3 * HOUR, {}),
      ev("feed_bottle", -4 * HOUR, { milk: "formula" }),
      ev("feed_bottle", -5 * HOUR, { offeredMl: 0 }),
    ];
    expect(countRecentBottles(withZeroOrEmpty, NOW)).toBe(2);
    expect(hasBottleVolumeHistory(withZeroOrEmpty, NOW)).toBe(false);
    expect(estimateBottleVolumeMl(withZeroOrEmpty, NOW, "ml")).toBeUndefined();
  });

  it("estimates rounded bottle volume ranges from >= 3 bottles in 7d and returns undefined with < 3", () => {
    expect(loggedBottleMl(ev("feed_bottle", -HOUR, { offeredMl: 120, takenMl: 95 }))).toBe(95);
    expect(loggedBottleMl(ev("feed_bottle", -HOUR, { offeredMl: 120 }))).toBe(120);
    expect(loggedBottleMl(ev("feed_bottle", -HOUR, { offeredMl: 120, takenMl: 0 }))).toBeNull();
    expect(loggedBottleMl(ev("feed_breast", -HOUR, { sides: ["left"] }))).toBeNull();

    const two = [
      ev("feed_bottle", -5 * DAY, { takenMl: 112 }),
      ev("feed_bottle", -2 * DAY, { takenMl: 118 }),
    ];
    expect(estimateBottleVolumeMl(two, NOW, "ml")).toBeUndefined();

    // 3 bottles spanning 6 days: [112, 118, 123] -> IQR [115, 120.5] -> rounded nearest 5 ml: {115, 120}
    const threeMl = [...two, ev("feed_bottle", -1 * HOUR, { takenMl: 123 })];
    expect(estimateBottleVolumeMl(threeMl, NOW, "ml")).toEqual({ min: 115, max: 120 });

    // 3 bottles in oz mode: 4 oz (118), 4.5 oz (133), 5 oz (148) -> snapped to 0.5 oz steps
    const threeOz = [
      ev("feed_bottle", -4 * DAY, { takenMl: 118 }),
      ev("feed_bottle", -2 * DAY, { takenMl: 133 }),
      ev("feed_bottle", -1 * HOUR, { offeredMl: 148 }),
    ];
    expect(estimateBottleVolumeMl(threeOz, NOW, "oz")).toEqual({ min: 118, max: 148 });
  });

  it("sanitizePlannedVolumeMl strips volumeMl on breast rows and when bottle history < 3", () => {
    expect(
      sanitizePlannedVolumeMl({
        method: "breast",
        volumeMl: { min: 110, max: 130 },
        unit: "ml",
        hasBottleHistory: true,
      }),
    ).toBeUndefined();
    expect(
      sanitizePlannedVolumeMl({
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
        unit: "ml",
        hasBottleHistory: false,
      }),
    ).toBeUndefined();
    expect(
      sanitizePlannedVolumeMl({
        method: "bottle",
        volumeMl: { min: 112, max: 128 },
        unit: "ml",
        hasBottleHistory: true,
      }),
    ).toEqual({ min: 110, max: 130 });
    expect(
      sanitizePlannedVolumeMl({
        method: "bottle",
        volumeMl: { min: 120, max: 135 },
        unit: "oz",
        hasBottleHistory: true,
      }),
    ).toEqual({ min: 118, max: 133 });
  });
});
