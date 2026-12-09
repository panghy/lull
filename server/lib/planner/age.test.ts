import { describe, expect, it } from "vitest";

import { AGE_REFERENCE, ageReference, babyAge, referenceRow } from "./age";

describe("the age reference (0 to 24 months)", () => {
  it("covers every day from birth to 24 months, once", () => {
    expect(AGE_REFERENCE[0]!.fromDays).toBe(0);
    expect(AGE_REFERENCE.at(-1)!.toDays).toBe(730);
    for (let i = 1; i < AGE_REFERENCE.length; i += 1) {
      expect(AGE_REFERENCE[i]!.fromDays, AGE_REFERENCE[i]!.label).toBe(
        AGE_REFERENCE[i - 1]!.toDays + 1,
      );
    }
    for (let day = 0; day <= 730; day += 1) {
      const row = referenceRow(day);
      expect(day >= row.fromDays && day <= row.toDays, String(day)).toBe(true);
    }
  });

  it("has ranges that are in order and grow with age", () => {
    for (const row of AGE_REFERENCE) {
      for (const key of [
        "wakeWindowMin",
        "napsPerDay",
        "daySleepHours",
        "nightSleepHours",
        "totalSleepHours",
        "napLengthMin",
        "nightFeeds",
      ] as const) {
        expect(row[key][0], `${row.label} ${key}`).toBeLessThanOrEqual(row[key][1]);
      }
      expect(row.bedtime[0] <= row.bedtime[1], row.label).toBe(true);
      expect(row.notes.length, row.label).toBeGreaterThan(10);
    }
    for (let i = 1; i < AGE_REFERENCE.length; i += 1) {
      const [previous, row] = [AGE_REFERENCE[i - 1]!, AGE_REFERENCE[i]!];
      // Wake windows never get shorter, and naps never get more.
      expect(row.wakeWindowMin[0], row.label).toBeGreaterThanOrEqual(previous.wakeWindowMin[0]);
      expect(row.wakeWindowMin[1], row.label).toBeGreaterThanOrEqual(previous.wakeWindowMin[1]);
      expect(row.napsPerDay[1], row.label).toBeLessThanOrEqual(previous.napsPerDay[1]);
    }
  });

  it("gives a 15-week-old a longer wake window than a 12-week-old", () => {
    const twelve = referenceRow(12 * 7);
    const fifteen = referenceRow(15 * 7);

    expect(twelve.label).toBe("12-14 weeks");
    expect(fifteen.label).toBe("14-16 weeks");
    expect(fifteen.wakeWindowMin[0]).toBeGreaterThan(twelve.wakeWindowMin[0]);
    expect(fifteen.wakeWindowMin[1]).toBeGreaterThan(twelve.wakeWindowMin[1]);
  });

  it("uses the last row past 24 months, and the first for a negative age", () => {
    expect(referenceRow(900).label).toBe("18-24 months");
    expect(referenceRow(-3).label).toBe("0-2 weeks");
  });

  it("names the rows that begin in the next four weeks", () => {
    expect(ageReference(100).next4Weeks.map((row) => row.label)).toEqual(["16-20 weeks"]);
    expect(ageReference(58).next4Weeks.map((row) => row.label)).toEqual([
      "10-12 weeks",
      "12-14 weeks",
    ]);
    expect(ageReference(300).next4Weeks).toEqual([]);
    expect(ageReference(700).next4Weeks).toEqual([]);
  });
});

describe("the baby's age", () => {
  it("counts days and whole weeks from the birth date", () => {
    expect(babyAge("2026-09-01", null, "2026-12-08")).toEqual({
      ageDays: 98,
      ageWeeks: 14,
      referenceAgeDays: 98,
    });
    expect(babyAge("2026-12-08", null, "2026-12-08")).toMatchObject({ ageDays: 0, ageWeeks: 0 });
    // A birth date in the future (a typo) is age 0, not a negative age.
    expect(babyAge("2026-12-20", null, "2026-12-08").ageDays).toBe(0);
  });

  it("uses the corrected age only for a baby born more than three weeks early", () => {
    // 21 days early: not corrected. 22 days early: corrected.
    expect(babyAge("2026-09-01", "2026-09-22", "2026-12-08").correctedAgeDays).toBeUndefined();
    expect(babyAge("2026-09-01", "2026-09-23", "2026-12-08")).toEqual({
      ageDays: 98,
      ageWeeks: 14,
      correctedAgeDays: 76,
      referenceAgeDays: 76,
    });
    // Born after the due date: no correction.
    expect(babyAge("2026-09-01", "2026-08-25", "2026-12-08").referenceAgeDays).toBe(98);
  });
});
