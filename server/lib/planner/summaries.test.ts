import { describe, expect, it } from "vitest";

import type { EventRow } from "../serialize";

import { dailySummary, dayState, isNightSleep } from "./summaries";
import { describeEvent } from "../tools/handlers";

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

  it("includes formatted bottleVolume (without duplicate bottleOz) when volumeUnit is oz", () => {
    const summary = dailySummary(day, "2026-12-07", TZ, "oz");
    expect(summary.bottleMl).toBe(250.5);
    expect(summary.bottleVolume).toBe("8.5 oz");
    expect(summary).not.toHaveProperty("bottleOz");
  });

  it("sums an ounce family's bottles one by one: 6 x 118 ml is 24 oz, not 23.9 (LUL-34 R1)", () => {
    const six = Array.from({ length: 6 }, (_, i) =>
      ev("feed_bottle", ny("2026-12-07", `${String(8 + i).padStart(2, "0")}:00`), null, {
        takenMl: 118,
      }),
    );
    const summary = dailySummary(six, "2026-12-07", TZ, "oz");
    expect(summary.bottleMl).toBe(708);
    expect(summary.bottleVolume).toBe("24 oz");
    expect(summary).not.toHaveProperty("bottleOz");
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

describe("LUL-124: sleep within 30 min of pre-5:00 night waking (shared parity fixtures)", () => {
  const s1 = (end: string, deleted = false): EventRow => ({
    ...ev("sleep", ny("2026-12-07", "20:00"), ny("2026-12-08", end)),
    ...(deleted ? { deletedAt: ny("2026-12-08", "04:52") } : {}),
  });

  it.each([
    {
      label: "04:50 -> 05:05 (15 min gap) = night",
      events: () => [s1("04:50"), ev("sleep", ny("2026-12-08", "05:05"), ny("2026-12-08", "07:00"))],
      expectNight: true,
      expectedNightMin: 530 + 115,
      expectedNightWakings: 1,
      expectedDayNapCount: 0,
      expectedDaySleepMin: 0,
    },
    {
      label: "04:50 -> 05:20 (30 min gap, inclusive) = night",
      events: () => [s1("04:50"), ev("sleep", ny("2026-12-08", "05:20"), ny("2026-12-08", "06:45"))],
      expectNight: true,
      expectedNightMin: 530 + 85,
      expectedNightWakings: 1,
      expectedDayNapCount: 0,
      expectedDaySleepMin: 0,
    },
    {
      label: "04:50 -> 05:25 (35 min gap) = nap",
      events: () => [s1("04:50"), ev("sleep", ny("2026-12-08", "05:25"), ny("2026-12-08", "06:45"))],
      expectNight: false,
      expectedNightMin: 530,
      expectedNightWakings: 0,
      expectedDayNapCount: 1,
      expectedDaySleepMin: 80,
    },
    {
      label: "05:00 -> 05:15 (waking at 05:00 >= 05:00) = nap",
      events: () => [s1("05:00"), ev("sleep", ny("2026-12-08", "05:15"), ny("2026-12-08", "06:30"))],
      expectNight: false,
      expectedNightMin: 540,
      expectedNightWakings: 0,
      expectedDayNapCount: 1,
      expectedDaySleepMin: 75,
    },
    {
      label: "05:10 -> 05:15 (5 min gap, waking >= 05:00) = nap",
      events: () => [s1("05:10"), ev("sleep", ny("2026-12-08", "05:15"), ny("2026-12-08", "06:30"))],
      expectNight: false,
      expectedNightMin: 550,
      expectedNightWakings: 0,
      expectedDayNapCount: 1,
      expectedDaySleepMin: 75,
    },
    {
      label: "deleted 04:50 waking -> 05:05 = nap",
      events: () => [
        s1("04:50", true),
        ev("sleep", ny("2026-12-08", "05:05"), ny("2026-12-08", "07:00")),
      ],
      expectNight: false,
      expectedNightMin: 0,
      expectedNightWakings: 0,
      expectedDayNapCount: 1,
      expectedDaySleepMin: 115,
    },
    {
      label: "day_start at 04:55 between 04:50 waking and 05:05 sleep = nap",
      events: () => [
        s1("04:50"),
        ev("day_start", ny("2026-12-08", "04:55")),
        ev("sleep", ny("2026-12-08", "05:05"), ny("2026-12-08", "07:00")),
      ],
      expectNight: false,
      expectedNightMin: 530,
      expectedNightWakings: 0,
      expectedDayNapCount: 1,
      expectedDaySleepMin: 115,
    },
  ])("$label", (c) => {
    const events = c.events();
    const d7 = dailySummary(events, "2026-12-07", TZ);
    const d8 = dailySummary(events, "2026-12-08", TZ);
    expect(d7.nightSleepMin).toBe(c.expectedNightMin);
    expect(d7.nightWakings).toBe(c.expectedNightWakings);
    expect(d8.napCount).toBe(c.expectedDayNapCount);
    expect(d8.daySleepMin).toBe(c.expectedDaySleepMin);

    // Check dayState after morning wake (08:00): post-waking night sleep is NOT in napsToday
    const state = dayState(events, ny("2026-12-08", "08:00"), TZ);
    expect(state.napsToday).toHaveLength(c.expectedDayNapCount);
    if (c.expectNight) {
      expect(state.dayStart).toEqual(events.at(-1)!.endAt);
    }
  });

  it("opens the first morning wake window from the end of the post-waking night sleep and does not chain past 05:00", () => {
    const events = [
      s1("04:50"),
      ev("sleep", ny("2026-12-08", "05:05"), ny("2026-12-08", "07:00")),
      ev("sleep", ny("2026-12-08", "09:00"), ny("2026-12-08", "10:00")),
    ];
    const d8 = dailySummary(events, "2026-12-08", TZ);
    expect(d8.napCount).toBe(1);
    expect(d8.daySleepMin).toBe(60);
    // First wake window is 07:00 -> 09:00 = 120 min (not 04:50 -> 09:00 = 250 min)
    expect(d8.wakeWindowsMin).toEqual([120]);

    // No chaining: 05:05-05:25 is night, 05:40-06:30 (15 min after 05:25 >= 05:00) is a nap
    const chain = [
      s1("04:50"),
      ev("sleep", ny("2026-12-08", "05:05"), ny("2026-12-08", "05:25")),
      ev("sleep", ny("2026-12-08", "05:40"), ny("2026-12-08", "06:30")),
    ];
    expect(dailySummary(chain, "2026-12-07", TZ)).toMatchObject({
      nightSleepMin: 530 + 20,
      nightWakings: 1,
    });
    expect(dailySummary(chain, "2026-12-08", TZ)).toMatchObject({
      napCount: 1,
      daySleepMin: 50,
    });
  });

  it("handles exact 30m01s gap as a nap and second pre-5:00 waking (04:35-04:50 -> 05:05) as night", () => {
    const overBy1s = [
      s1("04:50"),
      ev("sleep", new Date(ny("2026-12-08", "05:20").getTime() + 1000), ny("2026-12-08", "06:30")),
    ];
    expect(dailySummary(overBy1s, "2026-12-08", TZ).napCount).toBe(1);

    const secondWaking = [
      s1("04:30"),
      ev("sleep", ny("2026-12-08", "04:35"), ny("2026-12-08", "04:50")),
      ev("sleep", ny("2026-12-08", "05:05"), ny("2026-12-08", "07:00")),
    ];
    expect(dailySummary(secondWaking, "2026-12-07", TZ)).toMatchObject({
      nightSleepMin: 510 + 15 + 115,
      nightWakings: 2,
    });
    expect(dailySummary(secondWaking, "2026-12-08", TZ)).toMatchObject({
      napCount: 0,
      daySleepMin: 0,
    });
  });

  it("wires isNightSleep and describeEvent with neighboring events consistently", () => {
    const waking = s1("04:50");
    const post15 = ev("sleep", ny("2026-12-08", "05:05"), ny("2026-12-08", "07:00"));
    const post30 = ev("sleep", ny("2026-12-08", "05:20"), ny("2026-12-08", "06:45"));
    const post35 = ev("sleep", ny("2026-12-08", "05:25"), ny("2026-12-08", "06:45"));
    const ds = ev("day_start", ny("2026-12-08", "04:55"));

    expect(isNightSleep(post15.startAt, TZ, [waking, post15], post15.id)).toBe(true);
    expect(isNightSleep(post30.startAt, TZ, [waking, post30], post30.id)).toBe(true);
    expect(isNightSleep(post35.startAt, TZ, [waking, post35], post35.id)).toBe(false);
    expect(isNightSleep(post15.startAt, TZ, [waking, ds, post15], post15.id)).toBe(false);
    expect(isNightSleep(post15.startAt, TZ, [s1("04:50", true), post15], post15.id)).toBe(false);

    expect(describeEvent(post15, TZ, "ml", [waking, post15])).toBe("night sleep 05:05–07:00");
    expect(describeEvent(post35, TZ, "ml", [waking, post35])).toBe("nap 05:25–06:45");
  });
});

describe("LUL-186: moving the wake-up from the Home timeline's Woke up card", () => {
  // "Up for the day" from asleep writes the night sleep's end and a day_start at the same minute.
  const pair = (wake: string, dayStartAt: string = wake) => [
    ev("sleep", ny("2026-12-07", "19:30"), ny("2026-12-08", wake)),
    ev("day_start" as EventRow["type"], ny("2026-12-08", dayStartAt), ny("2026-12-08", dayStartAt)),
  ];
  const now = ny("2026-12-08", "10:00");

  it("moves dayState().dayStart earlier when both the day_start and the night sleep's end move earlier", () => {
    expect(dayState(pair("06:50"), now, TZ).dayStart).toEqual(ny("2026-12-08", "06:50"));
    expect(dayState(pair("06:40"), now, TZ).dayStart).toEqual(ny("2026-12-08", "06:40"));
  });

  it("keeps dayState().dayStart when only the day_start moves earlier and the night sleep still ends later (why the card moves both)", () => {
    // the day start is the latest of the day_start and the night sleep's end, so the later 06:50 end still wins
    const onlyDayStart = pair("06:50", "06:40");
    expect(dayState(onlyDayStart, now, TZ).dayStart).toEqual(ny("2026-12-08", "06:50"));
  });
});
