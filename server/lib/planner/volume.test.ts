import { describe, expect, it } from "vitest";

import {
  formatOzNumber,
  formatVolume,
  formatVolumeRange,
  MAX_PLANNED_VOLUME_ML,
  ML_PER_OZ,
  mlToOz,
  normalizePlannedVolumeMl,
  ozToMl,
  snapMlToHalfOz,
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
});
