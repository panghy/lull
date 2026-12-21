import { describe, expect, it } from "vitest";

import {
  addDays,
  clock,
  clock12,
  clock24,
  daysBetween,
  duration,
  instantOfLocal,
  localDate,
  localParts,
  toLocalIso,
} from "./time";

describe("local time", () => {
  it("writes an instant as local ISO time with its offset", () => {
    expect(toLocalIso(new Date("2026-12-08T20:10:00Z"), "America/New_York")).toBe(
      "2026-12-08T15:10:00-05:00",
    );
    expect(toLocalIso(new Date("2026-07-08T20:10:30Z"), "Europe/Amsterdam")).toBe(
      "2026-07-08T22:10:30+02:00",
    );
    expect(toLocalIso(new Date("2026-07-08T20:10:30Z"), "Asia/Kolkata")).toBe(
      "2026-07-09T01:40:30+05:30",
    );
    expect(toLocalIso(new Date("2026-12-08T00:00:00Z"), "UTC")).toBe("2026-12-08T00:00:00+00:00");
    // The local ISO text is the same instant.
    expect(
      new Date(toLocalIso(new Date("2026-03-08T07:30:00Z"), "America/New_York")).toISOString(),
    ).toBe("2026-03-08T07:30:00.000Z");
  });

  it("reads the wall clock, also at midnight and across a date line", () => {
    expect(localParts(new Date("2026-12-08T05:00:00Z"), "America/New_York")).toMatchObject({
      date: "2026-12-08",
      hour: 0,
      minute: 0,
      weekday: "Tuesday",
      offsetMin: -300,
    });
    expect(localDate(new Date("2026-12-08T04:59:00Z"), "America/New_York")).toBe("2026-12-07");
    expect(localDate(new Date("2026-12-08T11:30:00Z"), "Pacific/Auckland")).toBe("2026-12-09");
  });

  it("finds the instant of a local time, across daylight saving changes", () => {
    expect(instantOfLocal("2026-12-08", 5, 0, "America/New_York").toISOString()).toBe(
      "2026-12-08T10:00:00.000Z",
    );
    // The day the clocks go forward in New York (2026-03-08): 18:00 is already on summer time.
    expect(instantOfLocal("2026-03-08", 18, 0, "America/New_York").toISOString()).toBe(
      "2026-03-08T22:00:00.000Z",
    );
    expect(instantOfLocal("2026-03-08", 0, 0, "America/New_York").toISOString()).toBe(
      "2026-03-08T05:00:00.000Z",
    );
    // The day they go back in Amsterdam (2026-10-25).
    expect(instantOfLocal("2026-10-25", 18, 0, "Europe/Amsterdam").toISOString()).toBe(
      "2026-10-25T17:00:00.000Z",
    );
  });

  it("formats clocks and durations for people", () => {
    const afternoon = new Date("2026-12-08T20:05:00Z");
    expect(clock(afternoon, "America/New_York")).toBe("15:05");
    expect(clock12(afternoon, "America/New_York")).toBe("3:05");
    expect(clock24(afternoon, "America/New_York")).toBe("15:05");
    expect(clock24(new Date("2026-12-08T12:05:00Z"), "America/New_York")).toBe("07:05");
    expect(clock24(new Date("2026-12-08T05:30:00Z"), "America/New_York")).toBe("00:30");
    expect(clock12(new Date("2026-12-08T05:30:00Z"), "America/New_York")).toBe("12:30");
    expect(clock12(new Date("2026-12-08T17:00:00Z"), "America/New_York")).toBe("12:00");
    expect([duration(32), duration(60), duration(95), duration(0), duration(-5)]).toEqual([
      "32 min",
      "1 h",
      "1 h 35 min",
      "0 min",
      "0 min",
    ]);
  });

  it("does calendar arithmetic", () => {
    expect(addDays("2026-12-31", 1)).toBe("2027-01-01");
    expect(addDays("2026-03-01", -1)).toBe("2026-02-28");
    expect(daysBetween("2026-09-01", "2026-12-08")).toBe(98);
    expect(daysBetween("2026-12-08", "2026-09-01")).toBe(-98);
  });
});
