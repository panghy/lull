import { describe, expect, it } from "vitest";

import type { EventRow } from "../serialize";

import { dailySummary, dayState, isNightSleep } from "./summaries";

const TZ = "America/New_York";
/** A New York wall-clock time in December (UTC-5). */
const ny = (date: string, hhmm: string) => new Date(`${date}T${hhmm}:00-05:00`);

let counter = 0;
function ev(
  type: EventRow["type"],
  start: Date,
  end: Date | null = null,
  payload: Record<string, unknown> = {},
): EventRow {
  counter += 1;
  return {
    id: `e${counter}`,
    babyId: "b",
    type,
    startAt: start,
    endAt: end,
    payload,
    source: "tap",
    importJobId: null,
    memberId: null,
    createdAt: start,
    updatedAt: start,
    clientUpdatedAt: null,
    deletedAt: null,
    plannedRow: null,
    rev: counter,
  };
}

const day = [
  ev("sleep", ny("2026-12-06", "19:20"), ny("2026-12-07", "02:10")),
  ev("sleep", ny("2026-12-07", "02:40"), ny("2026-12-07", "06:50")),
  ev("sleep", ny("2026-12-07", "08:20"), ny("2026-12-07", "09:40")),
  ev("sleep", ny("2026-12-07", "11:30"), ny("2026-12-07", "13:00")),
  ev("sleep", ny("2026-12-07", "14:45"), ny("2026-12-07", "15:40")),
  ev("sleep", ny("2026-12-07", "19:30"), ny("2026-12-08", "03:30")),
  ev("sleep", ny("2026-12-08", "04:00"), ny("2026-12-08", "07:00")),
  ev("feed_bottle", ny("2026-12-07", "07:00"), null, { milk: "formula", takenMl: 120 }),
  ev("feed_bottle", ny("2026-12-07", "13:05"), null, { milk: "formula", takenMl: 130.5 }),
  ev("feed_breast", ny("2026-12-07", "16:00"), ny("2026-12-07", "16:20"), { sides: ["left"] }),
  ev("diaper", ny("2026-12-07", "07:10"), null, { kind: "wet" }),
  ev("diaper", ny("2026-12-07", "10:00"), null, { kind: "both" }),
  ev("diaper", ny("2026-12-07", "23:59"), null, { kind: "dirty" }),
  ev("diaper", ny("2026-12-08", "00:01"), null, { kind: "wet" }),
];

describe("the daily summary", () => {
  it("sums day sleep, night sleep, wake windows, feeds and diapers of one local date", () => {
    expect(dailySummary(day, "2026-12-07", TZ)).toEqual({
      date: "2026-12-07",
      daySleepMin: 80 + 90 + 55,
      // The night that starts on the 7th: 19:30-03:30 and 04:00-07:00.
      nightSleepMin: 480 + 180,
      longestStretchMin: 480,
      napCount: 3,
      napLengthsMin: [80, 90, 55],
      // 06:50-08:20, 09:40-11:30, 13:00-14:45, 15:40-19:30
      wakeWindowsMin: [90, 110, 105, 230],
      nightWakings: 1,
      feedCount: 3,
      bottleMl: 250.5,
      diapers: { wet: 2, dirty: 2 },
    });
  });

  it("includes bottleOz and formatted bottleVolume when volumeUnit is oz", () => {
    const summary = dailySummary(day, "2026-12-07", TZ, "oz");
    expect(summary.bottleMl).toBe(250.5);
    expect(summary.bottleOz).toBe(8.5);
    expect(summary.bottleVolume).toBe("8.5 oz");
  });

  it("sums an ounce family's bottles one by one: 6 x 118 ml is 24 oz, not 23.9 (LUL-34 R1)", () => {
    const six = Array.from({ length: 6 }, (_, i) =>
      ev("feed_bottle", ny("2026-12-07", `${String(8 + i).padStart(2, "0")}:00`), null, {
        takenMl: 118,
      }),
    );
    const summary = dailySummary(six, "2026-12-07", TZ, "oz");
    expect(summary.bottleMl).toBe(708);
    expect(summary.bottleOz).toBe(24);
    expect(summary.bottleVolume).toBe("24 oz");
  });

  it("is empty for a day without events", () => {
    expect(dailySummary(day, "2026-12-01", TZ)).toMatchObject({
      daySleepMin: 0,
      napCount: 0,
      wakeWindowsMin: [],
      feedCount: 0,
    });
  });

  it("leaves out deleted events and sleeps still in progress", () => {
    const events = [
      { ...day[2]!, deletedAt: new Date() },
      day[3]!,
      ev("sleep", ny("2026-12-07", "16:30")),
    ];

    expect(dailySummary(events, "2026-12-07", TZ)).toMatchObject({
      napCount: 1,
      napLengthsMin: [90],
    });
  });

  it("uses the family's time zone for the day", () => {
    // 23:30 UTC on the 7th is 18:30 in New York (night of the 7th) and 00:30 on the 8th in Amsterdam.
    const sleep = [ev("sleep", new Date("2026-12-07T23:30:00Z"), new Date("2026-12-08T06:30:00Z"))];

    expect(dailySummary(sleep, "2026-12-07", TZ).nightSleepMin).toBe(420);
    expect(dailySummary(sleep, "2026-12-07", "Europe/Amsterdam").nightSleepMin).toBe(420);
    expect(dailySummary(sleep, "2026-12-08", "Europe/Amsterdam").nightSleepMin).toBe(0);
  });
});

describe("night or day", () => {
  it.each([
    ["18:00", true],
    ["23:30", true],
    ["04:59", true],
    ["05:00", false],
    ["12:00", false],
    ["17:59", false],
  ])("a sleep that starts at %s: night %s", (hhmm, night) => {
    expect(isNightSleep(ny("2026-12-07", hhmm), TZ)).toBe(night);
  });
});

describe("the state of the day", () => {
  it("knows he is awake, since when, the morning wake-up and today's naps", () => {
    const now = ny("2026-12-08", "11:00");
    const events = [...day, ev("sleep", ny("2026-12-08", "08:30"), ny("2026-12-08", "09:45"))];

    const state = dayState(events, now, TZ);

    expect(state.openSleep).toBeNull();
    expect(state.lastWakeAt).toEqual(ny("2026-12-08", "09:45"));
    expect(state.dayStart).toEqual(ny("2026-12-08", "07:00"));
    expect(state.napsToday).toHaveLength(1);
  });

  it("knows the sleep in progress, and counts it as a nap of today", () => {
    const open = ev("sleep", ny("2026-12-08", "08:30"));

    const state = dayState([...day, open], ny("2026-12-08", "09:00"), TZ);

    expect(state.openSleep).toBe(open);
    expect(state.lastWakeAt).toBeNull();
    expect(state.napsToday).toEqual([open]);
  });

  it("has no morning during the night, and ignores events in the future", () => {
    // 02:00: yesterday's wake-up (06:50) is more than 18 hours ago, and is not "this morning".
    const state = dayState(day.slice(0, 5), ny("2026-12-08", "02:00"), TZ);

    expect(state.openSleep).toBeNull();
    expect(state.dayStart).toBeNull();
    expect(
      dayState([ev("sleep", ny("2026-12-08", "09:00"))], ny("2026-12-08", "08:00"), TZ).openSleep,
    ).toBeNull();
  });

  it("O5: a false start of a few minutes does not restart the time awake", () => {
    const events = [
      ...day,
      ev("sleep", ny("2026-12-08", "08:30"), ny("2026-12-08", "09:45")),
      ev("sleep", ny("2026-12-08", "11:20"), ny("2026-12-08", "11:28")),
    ];

    const state = dayState(events, ny("2026-12-08", "11:40"), TZ);

    expect(state.lastWakeAt).toEqual(ny("2026-12-08", "09:45"));
    // With nothing but the short sleep in the log, that one is all there is to go by.
    const only = [ev("sleep", ny("2026-12-08", "11:20"), ny("2026-12-08", "11:28"))];
    expect(dayState(only, ny("2026-12-08", "11:40"), TZ).lastWakeAt).toEqual(
      ny("2026-12-08", "11:28"),
    );
  });

  it("is empty for an empty log", () => {
    expect(dayState([], ny("2026-12-08", "08:00"), TZ)).toEqual({
      openSleep: null,
      lastWakeAt: null,
      dayStart: null,
      napsToday: [],
    });
  });

  it("uses an explicit day_start before 5:00 as dayStart and counts early naps after it", () => {
    const nightSleep = ev("sleep", ny("2026-12-07", "19:30"), ny("2026-12-08", "04:15"));
    const ds = ev("day_start" as EventRow["type"], ny("2026-12-08", "04:15"));
    const earlyNap = ev("sleep", ny("2026-12-08", "04:55"), ny("2026-12-08", "05:40"));

    const state = dayState([nightSleep, ds, earlyNap], ny("2026-12-08", "06:00"), TZ);
    expect(state.dayStart).toEqual(ny("2026-12-08", "04:15"));
    expect(state.napsToday).toEqual([earlyNap]);
  });

  it("uses a closed night's endedAt when a night waking ran past the morning window, and ignores night wakings while the night is open", () => {
    const nightSleep = ev("sleep", ny("2026-12-07", "19:30"), ny("2026-12-08", "05:20"));
    const openNight = { sleepEventId: nightSleep.id, startedAt: nightSleep.startAt.toISOString() };
    // Night is still open (e.g. canWakeFrom = 06:00): 05:20 wake-up is not dayStart yet.
    expect(dayState([nightSleep], ny("2026-12-08", "05:30"), TZ, openNight).dayStart).toBeNull();

    // Night waking at 04:40 ran past the 06:00 morning window -> night closed with endedAt = 04:40.
    const earlyWaking = ev("sleep", ny("2026-12-07", "19:30"), ny("2026-12-08", "04:40"));
    const closedNight = {
      sleepEventId: earlyWaking.id,
      startedAt: earlyWaking.startAt.toISOString(),
      endedAt: ny("2026-12-08", "04:40").toISOString(),
    };
    expect(dayState([earlyWaking], ny("2026-12-08", "06:05"), TZ, closedNight).dayStart).toEqual(
      ny("2026-12-08", "04:40"),
    );
  });
});
