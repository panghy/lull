import { describe, expect, it } from "vitest";

import type { EventRow } from "../serialize";

import {
  decideNight,
  nightCloseTime,
  opensNightByClock,
  runsIntoTheNight,
  type NightState,
} from "./night";
import { dailySummary, dayState, isNightSleep } from "./summaries";
import type { PlanRow } from "./types";

/** A time on 8 December (or another day), in UTC, which is the family's zone here. */
const t = (hhmm: string, day = 8) => `2026-12-${String(day).padStart(2, "0")}T${hhmm}:00.000Z`;
const ZONE = "UTC";

function sleep(id: string, start: string, end: string | null = null): EventRow {
  return {
    id,
    babyId: "b",
    type: "sleep",
    startAt: new Date(start),
    endAt: end ? new Date(end) : null,
    payload: {},
    source: "tap",
    importJobId: null,
    memberId: null,
    createdAt: new Date(start),
    updatedAt: new Date(start),
    clientUpdatedAt: null,
    deletedAt: null,
    plannedRow: null,
    rev: 1,
  };
}

function planRow(
  id: string,
  kind: PlanRow["kind"],
  likely: string,
  extra: Partial<PlanRow> = {},
): PlanRow {
  const at = Date.parse(likely);
  return {
    id,
    kind,
    earliest: new Date(at - 15 * 60_000).toISOString(),
    likely,
    latest: new Date(at + 15 * 60_000).toISOString(),
    ...extra,
  };
}

/** The evening's plan: a catnap around 17:00 and bedtime around 19:15. */
const EVENING: PlanRow[] = [
  planRow("nap-4", "nap", t("17:00")),
  planRow("bedtime", "bedtime", t("19:15")),
];
const NONE: NightState = { night: null, ruledOut: [] };

function decide(
  input: Omit<Partial<Parameters<typeof decideNight>[0]>, "now"> & {
    sleeps: EventRow[];
    now: string;
  },
) {
  return decideNight({
    before: NONE,
    rowsBefore: EVENING,
    rows: EVENING,
    modelTies: new Map(),
    timeZone: ZONE,
    ...input,
    now: new Date(input.now),
  });
}

describe("the clock rule for the start of the night", () => {
  it("counts an evening sleep from 75 minutes before the planned bedtime", () => {
    expect(opensNightByClock(new Date(t("17:59")), EVENING, ZONE)).toBe(false);
    expect(opensNightByClock(new Date(t("18:00")), EVENING, ZONE)).toBe(true);
    expect(opensNightByClock(new Date(t("19:15")), EVENING, ZONE)).toBe(true);
  });

  it("has no upper limit in the evening: a late bedtime is still the night", () => {
    expect(opensNightByClock(new Date(t("20:45")), EVENING, ZONE)).toBe(true);
    expect(opensNightByClock(new Date(t("23:30")), EVENING, ZONE)).toBe(true);
  });

  it("counts a sleep that starts before 5:00 in the morning, whatever the plan holds", () => {
    expect(opensNightByClock(new Date(t("01:30", 9)), EVENING, ZONE)).toBe(true);
    expect(opensNightByClock(new Date(t("04:59", 9)), null, ZONE)).toBe(true);
    expect(opensNightByClock(new Date(t("05:00", 9)), EVENING, ZONE)).toBe(false);
  });

  it("counts a sleep that starts at 8 PM or later, however late the bedtime row is", () => {
    // The TestFlight 3 report: asleep since 20:00, and a plan made late has bedtime at 23:30.
    const late = [planRow("bedtime", "bedtime", t("23:30"))];
    expect(opensNightByClock(new Date(t("19:59")), late, ZONE)).toBe(false);
    expect(opensNightByClock(new Date(t("20:00")), late, ZONE)).toBe(true);
    expect(opensNightByClock(new Date(t("21:10")), late, ZONE)).toBe(true);
    // 20:00 in New York is 01:00 UTC.
    const lateThere = [planRow("bedtime", "bedtime", t("04:30", 9))];
    expect(opensNightByClock(new Date(t("00:59", 9)), lateThere, "America/New_York")).toBe(false);
    expect(opensNightByClock(new Date(t("01:00", 9)), lateThere, "America/New_York")).toBe(true);
  });

  it("does not count a nap of the next day against last night's bedtime row", () => {
    expect(opensNightByClock(new Date(t("09:30", 9)), EVENING, ZONE)).toBe(false);
    expect(opensNightByClock(new Date(t("13:00", 9)), EVENING, ZONE)).toBe(false);
  });

  it("starts at 6:30 in the evening when the plan has no bedtime row for this evening", () => {
    // Review of #25, S1. An old plan: yesterday's bedtime row says nothing about tonight.
    expect(opensNightByClock(new Date(t("20:45", 9)), EVENING, ZONE)).toBe(true);
    expect(opensNightByClock(new Date(t("18:30", 9)), EVENING, ZONE)).toBe(true);
    expect(opensNightByClock(new Date(t("18:29", 9)), EVENING, ZONE)).toBe(false);
    // A plan made late in the evening holds tomorrow's bedtime only.
    const tomorrow = [
      planRow("nap-1", "nap", t("08:15", 9)),
      planRow("bedtime", "bedtime", t("19:15", 9)),
    ];
    expect(opensNightByClock(new Date(t("20:45")), tomorrow, ZONE)).toBe(true);
    expect(opensNightByClock(new Date(t("17:30")), tomorrow, ZONE)).toBe(false);
  });

  it("keeps to the planned bedtime when the plan has one for this evening", () => {
    // Bedtime planned for 20:30: 18:35 is a late nap, though it is after 6:30.
    const late = [planRow("bedtime", "bedtime", t("20:30"))];

    expect(opensNightByClock(new Date(t("18:35")), late, ZONE)).toBe(false);
    expect(opensNightByClock(new Date(t("19:15")), late, ZONE)).toBe(true);
    // A bedtime planned for after midnight is still this evening's.
    const afterMidnight = [planRow("bedtime", "bedtime", t("00:30", 9))];
    // So 19:00 is a late nap, not a sleep after 6:30 with no bedtime planned.
    expect(opensNightByClock(new Date(t("19:00")), afterMidnight, ZONE)).toBe(false);
    expect(opensNightByClock(new Date(t("23:20")), afterMidnight, ZONE)).toBe(true);
  });

  it("takes this evening by the family's clock", () => {
    // 00:30 UTC on the 9th is 19:30 on the 8th in New York; the row is for that evening.
    const row = [planRow("bedtime", "bedtime", t("00:30", 9))];

    expect(opensNightByClock(new Date(t("23:10")), row, "America/New_York")).toBe(false);
    expect(opensNightByClock(new Date(t("23:15")), row, "America/New_York")).toBe(true);
  });

  it("starts at 6:30 in the evening when the plan has no bedtime row", () => {
    const naps = [planRow("nap-4", "nap", t("17:00"))];

    expect(opensNightByClock(new Date(t("18:29")), naps, ZONE)).toBe(false);
    expect(opensNightByClock(new Date(t("18:30")), naps, ZONE)).toBe(true);
    expect(opensNightByClock(new Date(t("18:30")), null, ZONE)).toBe(true);
  });

  it("reads the clock in the family's time zone", () => {
    // 23:00 UTC is 18:00 in New York: before 6:30 PM there.
    expect(opensNightByClock(new Date(t("23:00")), null, "America/New_York")).toBe(false);
    expect(opensNightByClock(new Date(t("23:30")), null, "America/New_York")).toBe(true);
  });
});

describe("a sleep that is still going when bedtime has come", () => {
  // The baby fell asleep at 17:40, long before the 19:15 bedtime: a late nap by the clock rule.
  const start = new Date(t("17:40"));
  const at = (time: string, day = 8) => new Date(t(time, day));

  it("has become the night once the planned bedtime has come", () => {
    expect(runsIntoTheNight(start, EVENING, at("19:14"), ZONE)).toBe(false);
    expect(runsIntoTheNight(start, EVENING, at("19:15"), ZONE)).toBe(true);
    expect(runsIntoTheNight(start, EVENING, at("22:20"), ZONE)).toBe(true);
    expect(runsIntoTheNight(start, EVENING, at("03:00", 9), ZONE)).toBe(true);
  });

  it("takes the first bedtime after the sleep began, not one before it", () => {
    // Yesterday's bedtime row says nothing: the clock decides, from 8 PM.
    const yesterday = [planRow("bedtime", "bedtime", t("19:15", 7))];
    expect(runsIntoTheNight(start, yesterday, at("19:30"), ZONE)).toBe(false);
    expect(runsIntoTheNight(start, yesterday, at("20:00"), ZONE)).toBe(true);
    // Two bedtime rows after the start: the earlier one.
    const two = [
      planRow("bedtime", "bedtime", t("21:00")),
      planRow("bedtime-2", "bedtime", t("19:30")),
    ];
    expect(runsIntoTheNight(start, two, at("19:30"), ZONE)).toBe(true);
    // A bedtime more than 14 hours after the start is tomorrow's.
    const tomorrow = [planRow("bedtime", "bedtime", t("19:15", 9))];
    expect(runsIntoTheNight(start, tomorrow, at("19:30"), ZONE)).toBe(false);
    expect(runsIntoTheNight(start, tomorrow, at("20:00"), ZONE)).toBe(true);
    // Exactly 14 hours after the start is tomorrow's too; one minute less is tonight's.
    const edge = (time: string) => [planRow("bedtime", "bedtime", t(time, 9))];
    expect(runsIntoTheNight(start, edge("07:40"), at("20:00"), ZONE)).toBe(true);
    expect(runsIntoTheNight(start, edge("07:39"), at("20:00"), ZONE)).toBe(false);
  });

  it("counts a bedtime row at the very start of the sleep", () => {
    const atStart = [planRow("bedtime", "bedtime", t("17:40"))];
    expect(runsIntoTheNight(start, atStart, at("17:41"), ZONE)).toBe(true);
  });

  it("takes 8 PM for the bedtime when the plan has none after the sleep began", () => {
    expect(runsIntoTheNight(start, null, at("19:59"), ZONE)).toBe(false);
    expect(runsIntoTheNight(start, null, at("20:00"), ZONE)).toBe(true);
    expect(runsIntoTheNight(start, [], at("20:00"), ZONE)).toBe(true);
    // It is the 8 PM of the day the sleep began.
    expect(runsIntoTheNight(at("12:10"), null, at("19:59"), ZONE)).toBe(false);
    expect(runsIntoTheNight(at("12:10"), null, at("20:00"), ZONE)).toBe(true);
  });

  it("does not ask the clock again while the sleep goes on: no flip to the day at 5:30", () => {
    // Review of #29, N1 and the app's rule: only a wake-up ends the night, not the hour.
    for (const rows of [null, EVENING]) {
      expect(runsIntoTheNight(start, rows, at("04:59", 9), ZONE)).toBe(true);
      expect(runsIntoTheNight(start, rows, at("05:30", 9), ZONE)).toBe(true);
      expect(runsIntoTheNight(start, rows, at("09:00", 9), ZONE)).toBe(true);
    }
  });

  it("waits for a bedtime that is still ahead, however late: 8 PM says nothing then", () => {
    // Review of #29, S3: bedtime planned for 21:00, a catnap from 19:20.
    const late = [planRow("bedtime", "bedtime", t("21:00"))];
    const catnap = at("19:20");
    expect(runsIntoTheNight(catnap, late, at("20:05"), ZONE)).toBe(false);
    expect(runsIntoTheNight(catnap, late, at("20:59"), ZONE)).toBe(false);
    expect(runsIntoTheNight(catnap, late, at("21:00"), ZONE)).toBe(true);
    // A bedtime after midnight is still this night's.
    const veryLate = [planRow("bedtime", "bedtime", t("00:30", 9))];
    expect(runsIntoTheNight(catnap, veryLate, at("23:00"), ZONE)).toBe(false);
    expect(runsIntoTheNight(catnap, veryLate, at("00:30", 9), ZONE)).toBe(true);
  });

  it("is only for a sleep that began from noon on, and for 24 hours", () => {
    expect(runsIntoTheNight(at("11:59"), EVENING, at("20:30"), ZONE)).toBe(false);
    expect(runsIntoTheNight(at("12:00"), EVENING, at("20:30"), ZONE)).toBe(true);
    // A sleep nobody ended in the log is not the night for ever.
    expect(runsIntoTheNight(start, EVENING, at("17:39", 9), ZONE)).toBe(true);
    expect(runsIntoTheNight(start, EVENING, at("17:40", 9), ZONE)).toBe(false);
    expect(runsIntoTheNight(start, EVENING, at("17:39"), ZONE)).toBe(false);
  });

  it("reads the clock in the family's time zone", () => {
    // 17:40 UTC is 12:40 in New York; 01:00 UTC the next day is 20:00 there.
    expect(runsIntoTheNight(start, null, at("00:59", 9), "America/New_York")).toBe(false);
    expect(runsIntoTheNight(start, null, at("01:00", 9), "America/New_York")).toBe(true);
    // 16:40 UTC is 11:40 in New York: before noon.
    expect(runsIntoTheNight(at("16:40"), null, at("01:00", 9), "America/New_York")).toBe(false);
  });
});

describe("when the night may end", () => {
  const night = { sleepEventId: "s1", startedAt: t("19:05") };

  it("is the morning's can-wake time of the bedtime row", () => {
    const rows = [
      planRow("bedtime", "bedtime", t("19:15"), {
        sleepEventId: "s1",
        gradient: { canWakeFrom: t("06:15", 9), ladder: [] },
      }),
    ];

    expect(nightCloseTime(night, rows, null, ZONE)).toEqual(new Date(t("06:15", 9)));
  });

  it("takes the plan this turn saves before the plan that was in force", () => {
    const before = [
      planRow("bedtime", "bedtime", t("19:15"), {
        gradient: { canWakeFrom: t("06:15", 9), ladder: [] },
      }),
    ];
    const moved = [
      planRow("bedtime", "bedtime", t("19:15"), {
        gradient: { canWakeFrom: t("05:30", 9), ladder: [] },
      }),
    ];

    expect(nightCloseTime(night, moved, before, ZONE)).toEqual(new Date(t("05:30", 9)));
    expect(nightCloseTime(night, [planRow("nap-1", "nap", t("08:30", 9))], before, ZONE)).toEqual(
      new Date(t("06:15", 9)),
    );
  });

  it("takes a can-wake time the model set in this turn before any row", () => {
    // The model moved it, and then replaced the rows with the plan of the new day.
    const before = [
      planRow("bedtime", "bedtime", t("19:15"), {
        gradient: { canWakeFrom: t("06:15", 9), ladder: [] },
      }),
    ];
    const day = [planRow("nap-1", "nap", t("07:15", 9))];

    expect(nightCloseTime(night, day, before, ZONE, [t("05:30", 9)])).toEqual(
      new Date(t("05:30", 9)),
    );
    // A time that is not of this night is not taken.
    expect(nightCloseTime(night, day, before, ZONE, [t("06:00", 10)])).toEqual(
      new Date(t("06:15", 9)),
    );
  });

  it("is 5:00 in the morning when no plan gives a time", () => {
    expect(nightCloseTime(night, EVENING, null, ZONE)).toEqual(new Date(t("05:00", 9)));
    expect(nightCloseTime(night, null, null, ZONE)).toEqual(new Date(t("05:00", 9)));
    // A night that began after midnight ends the same morning.
    expect(
      nightCloseTime({ sleepEventId: "s1", startedAt: t("01:30", 9) }, null, null, ZONE),
    ).toEqual(new Date(t("05:00", 9)));
    expect(nightCloseTime(night, null, null, "America/New_York")).toEqual(new Date(t("10:00", 9)));
  });

  it("does not take the can-wake time of tomorrow night's bedtime row", () => {
    const tomorrow = [
      planRow("bedtime", "bedtime", t("19:15", 9), {
        gradient: { canWakeFrom: t("06:15", 10), ladder: [] },
      }),
    ];

    expect(nightCloseTime(night, tomorrow, null, ZONE)).toEqual(new Date(t("05:00", 9)));
  });
});

describe("the night, decided at the end of a turn", () => {
  it("opens when the model ties the sleep to the bedtime row", () => {
    // 17:40 is before the clock rule would call it the night.
    const state = decide({
      sleeps: [sleep("s1", t("17:40"))],
      modelTies: new Map([["s1", "bedtime"]]),
      now: t("17:41"),
    });

    expect(state).toEqual({
      night: { sleepEventId: "s1", startedAt: t("17:40") },
      ruledOut: [],
    });
  });

  it("does not open when the model ties the sleep to a nap row, and remembers that", () => {
    // 18:40 is inside the clock rule: the model says it is a late nap all the same.
    const first = decide({
      sleeps: [sleep("s1", t("18:40"))],
      modelTies: new Map([["s1", "nap"]]),
      now: t("18:41"),
    });
    expect(first).toEqual({ night: null, ruledOut: ["s1"] });

    // A later turn in which the model says nothing about it: still not the night.
    const later = decide({ before: first, sleeps: [sleep("s1", t("18:40"))], now: t("18:55") });
    expect(later).toEqual({ night: null, ruledOut: ["s1"] });
  });

  it("follows the clock rule when the model says nothing", () => {
    expect(decide({ sleeps: [sleep("s1", t("17:40"))], now: t("17:41") }).night).toBeNull();
    expect(decide({ sleeps: [sleep("s1", t("18:10"))], now: t("18:11") }).night).toEqual({
      sleepEventId: "s1",
      startedAt: t("18:10"),
    });
  });

  it("opens with a sleep that was already going when bedtime came", () => {
    // Asleep since 17:40, bedtime planned for 19:15, and the model says nothing.
    const sleeps = [sleep("s1", t("17:40"))];

    expect(decide({ sleeps, now: t("18:30") }).night).toBeNull();
    expect(decide({ sleeps, now: t("22:20") }).night).toEqual({
      sleepEventId: "s1",
      startedAt: t("17:40"),
    });
  });

  it("opens with it though the model called it a nap when it began", () => {
    // What was a late nap at 17:40 is the night when it is still going at 22:20.
    const before = { night: null, ruledOut: ["s1"] };

    const state = decide({ before, sleeps: [sleep("s1", t("17:40"))], now: t("22:20") });

    expect(state).toEqual({ night: { sleepEventId: "s1", startedAt: t("17:40") }, ruledOut: [] });
  });

  it("opens with it whatever row the model ties it to: past bedtime it is the night", () => {
    // Review of #29, S2. The model keeps the nap row of the sleep in progress.
    const state = decide({
      sleeps: [sleep("s1", t("17:40"))],
      modelTies: new Map([["s1", "nap"]]),
      now: t("22:20"),
    });

    expect(state).toEqual({ night: { sleepEventId: "s1", startedAt: t("17:40") }, ruledOut: [] });
  });

  it("does not flip: the night stays open when a later turn keeps the nap row", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("17:40") }, ruledOut: [] };

    const state = decide({
      before: open,
      sleeps: [sleep("s1", t("17:40"))],
      modelTies: new Map([["s1", "nap"]]),
      now: t("20:10"),
    });

    expect(state).toBe(open);
  });

  it("stays open in the morning while the sleep goes on, whatever row the model sends", () => {
    // 5:30 and 8:00 the next morning, still asleep: the hour does not end the night.
    const open = { night: { sleepEventId: "s1", startedAt: t("17:40") }, ruledOut: [] };
    const sleeps = [sleep("s1", t("17:40"))];
    const tied = new Map<string, PlanRow["kind"]>([["s1", "nap"]]);

    for (const now of [t("05:30", 9), t("08:00", 9)]) {
      expect(decide({ before: open, sleeps, modelTies: tied, now })).toBe(open);
      expect(decide({ before: open, sleeps, modelTies: tied, rows: [], rowsBefore: [], now })).toBe(
        open,
      );
    }
  });

  it("is still a nap when the model keeps the nap row and moves the bedtime later", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("17:40") }, ruledOut: [] };
    const later = [planRow("nap-4", "nap", t("17:40")), planRow("bedtime", "bedtime", t("20:30"))];
    const sleeps = [sleep("s1", t("17:40"))];

    // 19:40: the bedtime of the plan this turn saves has not come.
    const asNap = decide({
      before: open,
      sleeps,
      rows: later,
      modelTies: new Map([["s1", "nap"]]),
      now: t("19:40"),
    });
    expect(asNap).toEqual({ night: null, ruledOut: ["s1"] });

    // Nothing changes until that bedtime comes; then the sleep is the night after all.
    const quiet = { before: asNap, sleeps, rows: later, rowsBefore: later };
    expect(decide({ ...quiet, now: t("20:29") })).toBe(asNap);
    expect(decide({ ...quiet, now: t("20:30") })).toEqual({
      night: { sleepEventId: "s1", startedAt: t("17:40") },
      ruledOut: [],
    });
  });

  it("opens when the model ties a sleep from before 16:00 to the bedtime row, once bedtime has come", () => {
    // Review of #29, S1: the tie to the bedtime row must not keep the night closed.
    const sleeps = [sleep("s1", t("15:40"))];
    const tied = new Map<string, PlanRow["kind"]>([["s1", "bedtime"]]);

    // 16:10: a nap of the afternoon the model tied to the wrong row. Bedtime is far.
    expect(decide({ sleeps, modelTies: tied, now: t("16:10") }).night).toBeNull();
    // 19:30: bedtime has come.
    expect(decide({ sleeps, modelTies: tied, now: t("19:30") }).night).toEqual({
      sleepEventId: "s1",
      startedAt: t("15:40"),
    });
  });

  it("opens by the clock rule though the model ties the sleep to the bedtime row", () => {
    // Bedtime is planned very early, for 16:30: 15:45 is inside the 75 minutes.
    const early = [planRow("bedtime", "bedtime", t("16:30"))];

    const state = decide({
      sleeps: [sleep("s1", t("15:45"))],
      rows: early,
      rowsBefore: early,
      modelTies: new Map([["s1", "bedtime"]]),
      now: t("15:46"),
    });

    expect(state.night).toEqual({ sleepEventId: "s1", startedAt: t("15:45") });
  });

  it("does not open with a sleep of under 20 minutes, whatever the hour", () => {
    // The model called the 19:05 sleep a catnap and left the bedtime at 19:15.
    const before = { night: null, ruledOut: ["s1"] };
    const sleeps = [sleep("s1", t("19:05"))];

    expect(decide({ before, sleeps, now: t("19:24") })).toBe(before);
    expect(decide({ before, sleeps, now: t("19:25") }).night).toEqual({
      sleepEventId: "s1",
      startedAt: t("19:05"),
    });
  });

  it("opens with a sleep from 8 PM though the bedtime row is still ahead, unless it is tied to a nap row", () => {
    // Asleep since 20:00, bedtime row at 23:30, and it is 22:20.
    const late = [planRow("bedtime", "bedtime", t("23:30"))];
    const sleeps = [sleep("s1", t("20:00"))];
    const quiet = { rows: late, rowsBefore: late, sleeps, now: t("22:20") };

    expect(decide(quiet).night).toEqual({ sleepEventId: "s1", startedAt: t("20:00") });
    expect(decide({ ...quiet, modelTies: new Map([["s1", "nap"]]) })).toEqual({
      night: null,
      ruledOut: ["s1"],
    });
  });

  describe("a sleep in progress that the plan ties to a nap row", () => {
    // Re-review of #29, F3. Bedtime (19:15) has passed, the baby is put down at 20:10 and the
    // model calls it a nap, to be woken by 20:50.
    const sleeps = [sleep("s1", t("20:10"))];
    const tied = new Map<string, PlanRow["kind"]>([["s1", "nap"]]);
    const nap = (wake: Partial<PlanRow> = {}) => [
      planRow("bedtime", "bedtime", t("19:15")),
      planRow("nap-5", "nap", t("20:10"), { sleepEventId: "s1", ...wake }),
    ];
    const byWakeTime = nap({ gradient: { ladder: [], shouldWakeBy: t("20:50") } });

    it("is that nap until the nap's wake time, and the night when it goes on after it", () => {
      const first = decide({ sleeps, rows: byWakeTime, modelTies: tied, now: t("20:11") });
      expect(first).toEqual({ night: null, ruledOut: ["s1"] });

      const quiet = { before: first, sleeps, rows: byWakeTime, rowsBefore: byWakeTime };
      // 20:31: twenty minutes asleep and past bedtime, but still inside the nap.
      expect(decide({ ...quiet, now: t("20:31") })).toBe(first);
      expect(decide({ ...quiet, now: t("20:49") })).toBe(first);
      expect(decide({ ...quiet, now: t("20:50") })).toEqual({
        night: { sleepEventId: "s1", startedAt: t("20:10") },
        ruledOut: [],
      });
    });

    it("takes 65 minutes after the row's likely when the row has no wake zone", () => {
      const before = { night: null, ruledOut: ["s1"] };
      const quiet = { before, sleeps, rows: nap(), rowsBefore: nap() };

      expect(decide({ ...quiet, now: t("21:14") })).toBe(before);
      expect(decide({ ...quiet, now: t("21:15") }).night).not.toBeNull();
    });

    it("does not close an open night when the model sets a new wake time for the nap row", () => {
      // The night is open and the nap's old wake time has passed: sending the row again
      // with the zones it had changes nothing.
      const open = { night: { sleepEventId: "s1", startedAt: t("20:10") }, ruledOut: [] };

      expect(
        decide({ before: open, sleeps, rows: byWakeTime, modelTies: tied, now: t("21:10") }),
      ).toBe(open);
    });

    it("is the model's call again when it gives the nap a later wake time", () => {
      const open = { night: { sleepEventId: "s1", startedAt: t("20:10") }, ruledOut: [] };
      const longer = nap({ gradient: { ladder: [], shouldWakeBy: t("21:30") } });

      const state = decide({
        before: open,
        sleeps,
        rows: longer,
        modelTies: tied,
        now: t("21:10"),
      });

      expect(state).toEqual({ night: null, ruledOut: ["s1"] });
    });

    it("does not hold for a sleep the plan ties to the bedtime row", () => {
      // The server tied the 17:40 sleep to the bedtime row itself: at bedtime it is the night.
      const linked = [planRow("bedtime", "bedtime", t("19:15"), { sleepEventId: "s1" })];
      const before = { night: null, ruledOut: ["s1"] };

      const state = decide({
        before,
        sleeps: [sleep("s1", t("17:40"))],
        rows: linked,
        rowsBefore: linked,
        now: t("19:15"),
      });

      expect(state.night).toEqual({ sleepEventId: "s1", startedAt: t("17:40") });
    });
  });

  describe("a wake-up that is never logged", () => {
    // Re-review of #29, F5. The app stops showing the night 18 hours after it began.
    const open = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };
    const sleeps = [sleep("s1", t("19:05"))];
    const closed = { ...open.night, endedAt: t("05:00", 9) };

    it("closes the night 18 hours after it began, at the close time", () => {
      expect(decide({ before: open, sleeps, now: t("13:04", 9) })).toBe(open);
      expect(decide({ before: open, sleeps, now: t("13:05", 9) }).night).toEqual(closed);
    });

    it("takes the bedtime row's can-wake time for the end", () => {
      const rows = [
        planRow("bedtime", "bedtime", t("19:15"), {
          gradient: { ladder: [], canWakeFrom: t("06:15", 9) },
        }),
      ];

      const state = decide({ before: open, sleeps, rows, rowsBefore: rows, now: t("13:05", 9) });

      expect(state.night).toEqual({ ...open.night, endedAt: t("06:15", 9) });
    });

    it("stays closed while that sleep is still open in the log", () => {
      const state = { night: closed, ruledOut: [] };

      expect(decide({ before: state, sleeps, now: t("13:06", 9) })).toBe(state);
      expect(decide({ before: state, sleeps, now: t("18:00", 9) })).toBe(state);
      // Nor does the model's tie to the bedtime row open it again.
      expect(
        decide({
          before: state,
          sleeps,
          modelTies: new Map([["s1", "bedtime"]]),
          now: t("13:10", 9),
        }),
      ).toBe(state);
    });

    it("takes the real wake-up when the parent logs it afterwards", () => {
      const state = { night: closed, ruledOut: [] };

      const logged = decide({
        before: state,
        sleeps: [sleep("s1", t("19:05"), t("06:40", 9))],
        now: t("14:00", 9),
      });

      expect(logged.night).toEqual({ ...open.night, endedAt: t("06:40", 9) });
    });

    it("closes it too when a later sleep of the night is the one left open", () => {
      const later = [sleep("s1", t("19:05"), t("01:00", 9)), sleep("s2", t("01:20", 9))];

      expect(decide({ before: open, sleeps: later, now: t("13:05", 9) }).night).toEqual(closed);
      const state = { night: closed, ruledOut: [] };
      expect(decide({ before: state, sleeps: later, now: t("13:06", 9) })).toBe(state);
    });

    it("still opens the next night with a new sleep", () => {
      const state = { night: closed, ruledOut: [] };
      // The old sleep was never ended in the log; the baby is put down again at 19:10.
      const next = [...sleeps, sleep("s2", t("19:10", 9))];

      expect(decide({ before: state, sleeps: next, now: t("19:11", 9) }).night).toEqual({
        sleepEventId: "s2",
        startedAt: t("19:10", 9),
      });
    });
  });

  it("takes the bedtime of the plan before when the plan this turn saves has none", () => {
    // The model's new plan has no bedtime row at all. Bedtime was planned for 19:15.
    const sleeps = [sleep("s1", t("17:40"))];
    const withoutBedtime = [planRow("nap-4", "nap", t("17:00"))];

    const state = decide({ sleeps, rows: withoutBedtime, rowsBefore: EVENING, now: t("19:30") });

    expect(state.night).toEqual({ sleepEventId: "s1", startedAt: t("17:40") });
    // With no bedtime row in either plan, 8 PM stands in.
    expect(
      decide({ sleeps, rows: withoutBedtime, rowsBefore: withoutBedtime, now: t("19:30") }).night,
    ).toBeNull();
  });

  it("waits for a late bedtime that is still ahead", () => {
    // Review of #29, S3: bedtime planned for 21:00, a catnap from 19:20.
    const late = [planRow("bedtime", "bedtime", t("21:00"))];
    const sleeps = [sleep("s1", t("19:20"))];
    const quiet = { rows: late, rowsBefore: late, sleeps };

    expect(decide({ ...quiet, now: t("20:05") }).night).toBeNull();
    expect(decide({ ...quiet, now: t("21:00") }).night).toEqual({
      sleepEventId: "s1",
      startedAt: t("19:20"),
    });
  });

  it("does not open with a sleep that ended before bedtime came", () => {
    expect(
      decide({ sleeps: [sleep("s1", t("17:40"), t("18:50"))], now: t("22:20") }).night,
    ).toBeNull();
  });

  describe("a sleep that has ended, and nobody looked while it was going", () => {
    // Review of #29, B1: no pull and no event between the start of the sleep and its end.
    const night = { sleepEventId: "s1", startedAt: t("17:40") };

    it("was the night when it was still going at bedtime: the morning wake-up ends it", () => {
      const state = decide({
        sleeps: [sleep("s1", t("17:40"), t("06:10", 9))],
        now: t("06:12", 9),
      });

      expect(state.night).toEqual({ ...night, endedAt: t("06:10", 9) });
    });

    it("was the night too when it ended in the night: the day ring does not come back at 3:00", () => {
      // Re-review of #29, F1. Asleep 17:40, up at 3:00, and nobody opened the app in between.
      const state = decide({
        sleeps: [sleep("s1", t("17:40"), t("03:00", 9))],
        now: t("03:05", 9),
      });

      expect(state.night).toEqual(night);
      // Also when it was judged a late nap by its start, at 17:40.
      const judged = { night: null, ruledOut: ["s1"] };
      expect(
        decide({
          before: judged,
          sleeps: [sleep("s1", t("17:40"), t("03:00", 9))],
          now: t("03:05", 9),
        }),
      ).toEqual({ night, ruledOut: [] });
    });

    it("was going at bedtime when it ended at that minute, not a minute before", () => {
      const ended = (end: string) =>
        decide({ sleeps: [sleep("s1", t("17:40"), t(end))], now: t("19:30") }).night;

      expect(ended("19:14")).toBeNull();
      expect(ended("19:15")).toEqual(night);
      // Without a bedtime row: 8 PM.
      const none = (end: string) =>
        decide({
          rows: [],
          rowsBefore: [],
          sleeps: [sleep("s1", t("17:40"), t(end))],
          now: t("20:30"),
        }).night;
      expect(none("19:59")).toBeNull();
      expect(none("20:00")).toEqual(night);
    });

    it("leaves the night open after a wake-up in the night, when the clock rule holds", () => {
      const state = decide({
        sleeps: [sleep("s1", t("18:40"), t("03:00", 9))],
        now: t("03:05", 9),
      });

      expect(state.night).toEqual({ sleepEventId: "s1", startedAt: t("18:40") });
    });

    it("goes by the plan that was in force while the baby slept", () => {
      // The model plans the new day in the turn of the wake-up: tonight's bedtime says nothing.
      const today = [
        planRow("nap-1", "nap", t("08:30", 9)),
        planRow("bedtime", "bedtime", t("19:15", 9)),
      ];

      const state = decide({
        sleeps: [sleep("s1", t("17:40"), t("06:10", 9))],
        rows: today,
        now: t("06:12", 9),
      });

      expect(state.night).toEqual({ ...night, endedAt: t("06:10", 9) });
    });

    it("holds for the clock rule too: an evening sleep logged after the fact", () => {
      const state = decide({ sleeps: [sleep("s1", t("18:40"), t("19:30"))], now: t("19:35") });

      expect(state.night).toEqual({ sleepEventId: "s1", startedAt: t("18:40") });
    });

    it("is no night for a sleep of under 20 minutes, a nap of the day, or a late nap", () => {
      const none = (start: string, end: string, now: string) =>
        expect(decide({ sleeps: [sleep("s1", t(start), t(end))], now: t(now) })).toBe(NONE);

      none("19:20", "19:39", "19:45");
      none("13:00", "14:30", "14:35");
      none("17:40", "18:50", "19:30");
      // 20 minutes are enough.
      expect(
        decide({ sleeps: [sleep("s1", t("19:20"), t("19:40"))], now: t("19:45") }).night,
      ).not.toBeNull();
    });

    it("is only the last sleep, and not one that is more than a day old", () => {
      const evening = sleep("s1", t("18:40"), t("19:30"));

      // A later sleep was the nap of the next morning.
      const next = sleep("s2", t("09:00", 9), t("09:40", 9));
      expect(decide({ sleeps: [evening, next], now: t("09:45", 9) })).toBe(NONE);
      expect(decide({ sleeps: [evening], now: t("18:40", 9) }).night).not.toBeNull();
      expect(decide({ sleeps: [evening], now: t("18:41", 9) })).toBe(NONE);
    });

    it("does not bring back a night that is closed", () => {
      const closed = {
        night: { sleepEventId: "s1", startedAt: t("18:40"), endedAt: t("06:10", 9) },
        ruledOut: [],
      };
      const sleeps = [
        sleep("s1", t("18:40"), t("01:00", 9)),
        sleep("s2", t("01:20", 9), t("06:10", 9)),
      ];

      expect(decide({ before: closed, sleeps, now: t("06:30", 9) })).toBe(closed);
    });

    it("opens a new night after a closed one", () => {
      const closed = {
        night: { sleepEventId: "s0", startedAt: t("19:00", 7), endedAt: t("06:10") },
        ruledOut: [],
      };
      const sleeps = [sleep("s0", t("19:00", 7), t("06:10")), sleep("s1", t("18:40"), t("19:30"))];

      const state = decide({ before: closed, sleeps, now: t("19:35") });

      expect(state.night).toEqual({ sleepEventId: "s1", startedAt: t("18:40") });
    });

    describe("that the plan ties to a nap row", () => {
      // The model called the 18:40 sleep a catnap, to be woken by 19:20. Bedtime stays 19:15.
      const before = { night: null, ruledOut: ["s1"] };
      const catnap = (wake: Partial<PlanRow> = {}) => [
        planRow("nap-5", "nap", t("18:40"), { sleepEventId: "s1", ...wake }),
        planRow("bedtime", "bedtime", t("19:15")),
      ];
      const byWakeTime = catnap({ gradient: { ladder: [], shouldWakeBy: t("19:20") } });
      const ended = (rows: PlanRow[], end: string, day = 8) =>
        decide({
          before,
          rows,
          rowsBefore: rows,
          sleeps: [sleep("s1", t("18:40"), t(end, day))],
          now: t(end, day),
        });

      it("stays that nap when it ended by the nap's wake time, though bedtime had come", () => {
        expect(ended(byWakeTime, "19:20")).toBe(before);
      });

      it("was the night when it went on past the nap's wake time", () => {
        expect(ended(byWakeTime, "19:21").night).toEqual({
          sleepEventId: "s1",
          startedAt: t("18:40"),
        });
        expect(ended(byWakeTime, "03:00", 9)).toEqual({
          night: { sleepEventId: "s1", startedAt: t("18:40") },
          ruledOut: [],
        });
      });

      it("takes mustWakeBy when the row has no shouldWakeBy, and 65 minutes without a wake zone", () => {
        const must = catnap({ gradient: { ladder: [], mustWakeBy: t("19:30") } });
        expect(ended(must, "19:30")).toBe(before);
        expect(ended(must, "19:31").night).not.toBeNull();
        // Both: shouldWakeBy counts.
        const both = catnap({
          gradient: { ladder: [], shouldWakeBy: t("19:20"), mustWakeBy: t("19:40") },
        });
        expect(ended(both, "19:21").night).not.toBeNull();
        // No wake zone: the row's likely plus 65 minutes, 19:45.
        expect(ended(catnap(), "19:45")).toBe(before);
        expect(ended(catnap(), "19:46").night).not.toBeNull();
      });

      it("does not take the wake time of the nap row of another sleep", () => {
        const other = [
          planRow("nap-5", "nap", t("18:40"), {
            sleepEventId: "s0",
            gradient: { ladder: [], shouldWakeBy: t("19:20") },
          }),
          planRow("bedtime", "bedtime", t("19:15")),
        ];

        expect(ended(other, "19:20").night).not.toBeNull();
      });

      it("stays a nap when the model moved the bedtime later, also in the turn of the wake-up", () => {
        // Up at 19:30, past the nap's wake time. The model answers with a bedtime at 20:30.
        const later = [
          planRow("nap-5", "nap", t("18:40"), { sleepEventId: "s1" }),
          planRow("bedtime", "bedtime", t("20:30")),
        ];

        const state = decide({
          before,
          rows: later,
          rowsBefore: byWakeTime,
          sleeps: [sleep("s1", t("18:40"), t("19:50"))],
          modelTies: new Map([["s1", "nap"]]),
          now: t("19:50"),
        });

        expect(state).toBe(before);
      });
    });

    it("was the night though the model called it a nap when it began, if it lasted", () => {
      // The model called the 17:40 sleep a late nap when it began.
      const before = { night: null, ruledOut: ["s1"] };
      const through = (end: string, now: string) =>
        decide({ before, sleeps: [sleep("s1", t("17:40"), t(end, 9))], now: t(now, 9) });

      expect(through("06:10", "06:12")).toEqual({
        night: { ...night, endedAt: t("06:10", 9) },
        ruledOut: [],
        closedBy: "wake",
      });
      // Up at 4:59 and still up at 5:02: the night ended with that wake-up.
      expect(through("04:59", "05:02").night).toEqual({ ...night, endedAt: t("04:59", 9) });
      expect(through("04:59", "04:59").night).toEqual(night);
    });

    it("needs no bedtime row for that, and no limit of 14 hours", () => {
      // 17:40 to 08:10 the next morning, with a plan that has no bedtime row at all.
      const state = decide({
        rows: [],
        rowsBefore: [],
        sleeps: [sleep("s1", t("17:40"), t("08:10", 9))],
        now: t("08:12", 9),
      });

      expect(state.night).toEqual({ ...night, endedAt: t("08:10", 9) });
      // A sleep from before noon is not an evening's sleep.
      expect(decide({ sleeps: [sleep("s1", t("11:50"), t("05:10", 9))], now: t("05:12", 9) })).toBe(
        NONE,
      );
    });

    it("closes such a night at the bedtime row's can-wake time", () => {
      const rows = [
        planRow("bedtime", "bedtime", t("19:15"), {
          gradient: { ladder: [], canWakeFrom: t("06:30", 9) },
        }),
      ];
      const through = (end: string, now: string) =>
        decide({
          rows,
          rowsBefore: rows,
          sleeps: [sleep("s1", t("17:40"), t(end, 9))],
          now: t(now, 9),
        }).night;

      expect(through("06:10", "06:12")).toEqual(night);
      expect(through("06:30", "06:31")).toEqual({ ...night, endedAt: t("06:30", 9) });
    });
  });

  it("judges a sleep by its start once, with the plan as it was when the sleep began", () => {
    // 17:40 is a late nap against the 19:15 bedtime. That is remembered with the plan.
    const sleeps = [sleep("s1", t("17:40"))];
    const judged = decide({ sleeps, now: t("17:41") });
    expect(judged).toEqual({ night: null, ruledOut: ["s1"] });

    // The model was down, and the fallback has moved the bedtime row to 18:15 and tied it to
    // the sleep. Against that row 17:40 would be inside the 75 minutes.
    const shifted = [planRow("bedtime", "bedtime", t("18:15"), { sleepEventId: "s1" })];
    const later = { before: judged, sleeps, rows: shifted, rowsBefore: shifted };
    expect(decide({ ...later, now: t("17:45") })).toBe(judged);
    expect(decide({ ...later, now: t("18:14") })).toBe(judged);
  });

  it("takes a bedtime row that lies before the sleep and is not tied to it", () => {
    // Bedtime was planned early, for 17:30, and the baby fell asleep at 18:00: the night,
    // though 18:00 is before the 6:30 of a plan without a bedtime row.
    const early = [planRow("bedtime", "bedtime", t("17:30"))];
    const sleeps = [sleep("s1", t("18:00"))];

    expect(decide({ rows: early, rowsBefore: early, sleeps, now: t("18:01") }).night).toEqual({
      sleepEventId: "s1",
      startedAt: t("18:00"),
    });
    // Also when it is tied to another sleep, a false start of that evening.
    const tied = [planRow("bedtime", "bedtime", t("17:30"), { sleepEventId: "s0" })];
    expect(decide({ rows: tied, rowsBefore: tied, sleeps, now: t("18:01") }).night).not.toBeNull();
  });

  it("does not take a bedtime row that was moved onto the sleep for the planned bedtime", () => {
    // A nap at 13:00 that the model ties to the bedtime row: the row gets the start of the
    // sleep as its time. It is the first plan, so there is no plan before it.
    const moved = [planRow("bedtime", "bedtime", t("13:00"), { sleepEventId: "s1" })];
    const sleeps = [sleep("s1", t("13:00"))];
    const first = decide({
      sleeps,
      rows: moved,
      rowsBefore: null,
      modelTies: new Map([["s1", "bedtime"]]),
      now: t("13:01"),
    });
    expect(first.night).toBeNull();

    // Nor has "bedtime come" for it twenty minutes later, or by the clock rule at any time.
    const quiet = { before: NONE, sleeps, rows: moved, rowsBefore: moved };
    expect(decide({ ...quiet, now: t("13:30") }).night).toBeNull();
    expect(decide({ ...quiet, now: t("19:59") }).night).toBeNull();
    expect(decide({ ...quiet, now: t("20:00") }).night).not.toBeNull();
  });

  it("uses the bedtime of the plan that was in force when the sleep began", () => {
    // The time-shift has moved the bedtime row to the start of the sleep.
    const shifted = [planRow("bedtime", "bedtime", t("17:40"), { sleepEventId: "s1" })];

    const state = decide({ sleeps: [sleep("s1", t("17:40"))], rows: shifted, now: t("17:41") });

    expect(state.night).toBeNull();
  });

  it("remembers every sleep the model called a nap, whatever the order of its rows", () => {
    // Review of #25, S2. The model ties the 18:50 sleep to a nap row, and lists the row of
    // the afternoon nap after it.
    const sleeps = [sleep("n3", t("15:10"), t("16:30")), sleep("s1", t("18:50"))];
    const state = decide({
      sleeps,
      modelTies: new Map([
        ["s1", "nap"],
        ["n3", "nap"],
      ]),
      now: t("18:51"),
    });
    expect(state.night).toBeNull();
    expect([...state.ruledOut].sort()).toEqual(["n3", "s1"]);

    // And it stays so in a later turn in which the model says nothing.
    expect(decide({ before: state, sleeps, now: t("19:05") })).toBe(state);
  });

  it("forgets a sleep it ruled out once that sleep is a day old or gone", () => {
    const before = { night: null, ruledOut: ["old", "gone", "n3"] };
    const sleeps = [
      sleep("old", t("12:00", 7), t("13:00", 7)),
      sleep("n3", t("15:10"), t("16:30")),
      sleep("x", t("17:00"), t("17:30")),
    ];

    expect(decide({ before, sleeps, now: t("17:40") }).ruledOut).toEqual(["n3"]);
  });

  it("lets the model change its mind in both directions", () => {
    const asNap = decide({
      sleeps: [sleep("s1", t("18:40"))],
      modelTies: new Map([["s1", "nap"]]),
      now: t("18:41"),
    });
    const asNight = decide({
      before: asNap,
      sleeps: [sleep("s1", t("18:40"))],
      modelTies: new Map([["s1", "bedtime"]]),
      now: t("19:30"),
    });
    expect(asNight).toEqual({
      night: { sleepEventId: "s1", startedAt: t("18:40") },
      ruledOut: [],
    });

    // Back to a nap: the model moves the bedtime later with it.
    const napAgain = decide({
      before: asNight,
      sleeps: [sleep("s1", t("18:40"))],
      rows: [planRow("bedtime", "bedtime", t("20:30"))],
      modelTies: new Map([["s1", "nap"]]),
      now: t("19:40"),
    });
    expect(napAgain).toEqual({ night: null, ruledOut: ["s1"] });
  });

  it("does not take a sleep in the middle of the day for the night, whatever row it is tied to", () => {
    const state = decide({
      sleeps: [sleep("s1", t("13:00"))],
      modelTies: new Map([["s1", "bedtime"]]),
      now: t("13:01"),
    });

    expect(state.night).toBeNull();
  });

  it("stays open through a night feed and the sleep after it", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };

    const awake = decide({
      before: open,
      sleeps: [sleep("s1", t("19:05"), t("01:00", 9))],
      now: t("01:00", 9),
    });
    expect(awake).toEqual(open);

    const asleepAgain = decide({
      before: awake,
      sleeps: [sleep("s1", t("19:05"), t("01:00", 9)), sleep("s2", t("01:30", 9))],
      now: t("01:30", 9),
    });
    // The night is still the one that began at 19:05.
    expect(asleepAgain).toEqual(open);
  });

  it("stays open when the model calls a later sleep of the night a nap", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };

    const state = decide({
      before: open,
      sleeps: [sleep("s1", t("19:05"), t("01:00", 9)), sleep("s2", t("01:30", 9))],
      modelTies: new Map([["s2", "nap"]]),
      now: t("01:31", 9),
    });

    expect(state).toEqual({ night: open.night, ruledOut: ["s2"] });
  });

  it("stays open after the close time while the baby is asleep again", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };

    // A feed at 1:00, asleep again at 1:30 and still asleep at 6:30.
    const state = decide({
      before: open,
      sleeps: [sleep("s1", t("19:05"), t("01:00", 9)), sleep("s2", t("01:30", 9))],
      now: t("06:30", 9),
    });

    expect(state).toBe(open);
  });

  it("closes when the last sleep of the night ends at or after the close time", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };
    const twoSleeps = (end: string) => [
      sleep("s1", t("19:05"), t("01:00", 9)),
      sleep("s2", t("01:30", 9), end),
    ];

    expect(
      decide({ before: open, sleeps: twoSleeps(t("04:59", 9)), now: t("04:59", 9) }).night,
    ).toEqual(open.night);
    expect(
      decide({ before: open, sleeps: twoSleeps(t("05:00", 9)), now: t("05:00", 9) }).night,
    ).toEqual({ ...open.night, endedAt: t("05:00", 9) });
    expect(
      decide({ before: open, sleeps: twoSleeps(t("06:40", 9)), now: t("06:41", 9) }).night,
    ).toEqual({ ...open.night, endedAt: t("06:40", 9) });
  });

  it("closes at the model's can-wake time, not at 5:00, when the plan has one", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };
    const rows = [
      planRow("bedtime", "bedtime", t("19:15"), {
        sleepEventId: "s1",
        gradient: { canWakeFrom: t("06:15", 9), ladder: [] },
      }),
    ];
    const woke = (end: string) =>
      decide({
        before: open,
        rows,
        rowsBefore: rows,
        sleeps: [sleep("s1", t("19:05"), end)],
        now: end,
      }).night;

    expect(woke(t("05:40", 9))).toEqual(open.night);
    expect(woke(t("06:15", 9))).toEqual({ ...open.night, endedAt: t("06:15", 9) });
  });

  it("closes once the close time has passed and the baby is still up", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };
    const sleeps = [sleep("s1", t("19:05"), t("04:40", 9))];

    expect(decide({ before: open, sleeps, now: t("04:55", 9) }).night).toEqual(open.night);
    // Up since 4:40 and still up at 5:10: the day has begun, from the time of the wake-up.
    expect(decide({ before: open, sleeps, now: t("05:10", 9) }).night).toEqual({
      ...open.night,
      endedAt: t("04:40", 9),
    });
  });

  it("stays open while the baby sleeps in, however late", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };

    expect(
      decide({ before: open, sleeps: [sleep("s1", t("19:05"))], now: t("08:30", 9) }).night,
    ).toEqual(open.night);
  });

  it("is no night when its first sleep was a false start of under 20 minutes", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };

    expect(
      decide({ before: open, sleeps: [sleep("s1", t("19:05"), t("19:15"))], now: t("19:15") }),
    ).toEqual(NONE);
    // Twenty minutes is a sleep: the night stays, and waits for the next sleep.
    expect(
      decide({ before: open, sleeps: [sleep("s1", t("19:05"), t("19:25"))], now: t("19:25") })
        .night,
    ).toEqual(open.night);
  });

  it("starts again with the next sleep after a false start", () => {
    const state = decide({
      before: { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] },
      sleeps: [sleep("s1", t("19:05"), t("19:15")), sleep("s2", t("19:40"))],
      now: t("19:40"),
    });

    expect(state.night).toEqual({ sleepEventId: "s2", startedAt: t("19:40") });
  });

  it("is no night when its first sleep was deleted", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };
    // As the turn that deleted it has it: the event with its mark.
    const deleted = { ...sleep("s1", t("19:05")), deletedAt: new Date(t("19:20")) };

    expect(decide({ before: open, sleeps: [], now: t("19:20") })).toEqual(NONE);
    expect(decide({ before: open, sleeps: [deleted], now: t("19:20") })).toEqual(NONE);
    // And a deleted sleep opens no night.
    expect(decide({ sleeps: [deleted], now: t("19:20") })).toBe(NONE);
  });

  it("ends as no night when the model ties its first sleep to a nap row", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("18:40") }, ruledOut: [] };
    // A catnap of 40 minutes that ended five minutes past the planned bedtime.
    const rows = [
      planRow("nap-5", "nap", t("18:40"), { sleepEventId: "s1" }),
      planRow("bedtime", "bedtime", t("19:15")),
    ];

    const state = decide({
      before: open,
      rows,
      sleeps: [sleep("s1", t("18:40"), t("19:20"))],
      modelTies: new Map([["s1", "nap"]]),
      now: t("19:20"),
    });

    expect(state).toEqual({ night: null, ruledOut: ["s1"] });
  });

  it("follows the start time of the first sleep when the parent corrects it", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };

    expect(
      decide({ before: open, sleeps: [sleep("s1", t("18:55"))], now: t("19:30") }).night,
    ).toEqual({ sleepEventId: "s1", startedAt: t("18:55") });
  });

  it("opens the night again when the wake-up that ended it is undone", () => {
    // Review of #25, O1. Logged awake at 5:30 by mistake; the model has planned the new day.
    const closed = {
      night: { sleepEventId: "s1", startedAt: t("19:05"), endedAt: t("05:30", 9) },
      ruledOut: [],
    };
    const day = [
      planRow("nap-1", "nap", t("07:15", 9)),
      planRow("bedtime", "bedtime", t("19:15", 9)),
    ];

    const state = decide({
      before: closed,
      rows: day,
      rowsBefore: day,
      sleeps: [sleep("s1", t("19:05"))],
      now: t("05:40", 9),
    });

    expect(state.night).toEqual({ sleepEventId: "s1", startedAt: t("19:05") });
  });

  it("opens it again with its first sleep when a later sleep of the night goes on", () => {
    const closed = {
      night: { sleepEventId: "s1", startedAt: t("19:05"), endedAt: t("05:30", 9) },
      ruledOut: [],
    };

    const state = decide({
      before: closed,
      sleeps: [sleep("s1", t("19:05"), t("01:00", 9)), sleep("s2", t("01:30", 9))],
      now: t("05:40", 9),
    });

    expect(state.night).toEqual({ sleepEventId: "s1", startedAt: t("19:05") });
  });

  it("corrects the end of a closed night when the parent edits that wake-up", () => {
    // Review of #25, O3.
    const closed = {
      night: { sleepEventId: "s1", startedAt: t("19:05"), endedAt: t("06:40", 9) },
      ruledOut: [],
    };
    const sleeps = (end: string) => [
      sleep("s1", t("19:05"), t("01:00", 9)),
      sleep("s2", t("01:30", 9), end),
      sleep("n1", t("09:00", 9), t("10:00", 9)),
    ];

    expect(
      decide({ before: closed, sleeps: sleeps(t("06:10", 9)), now: t("10:30", 9) }).night,
    ).toEqual({ sleepEventId: "s1", startedAt: t("19:05"), endedAt: t("06:10", 9) });
    // A nap of the day after is not the night's last sleep.
    expect(decide({ before: closed, sleeps: sleeps(t("06:40", 9)), now: t("10:30", 9) })).toBe(
      closed,
    );
  });

  it("keeps last night, closed, through the day, and replaces it the next evening", () => {
    const closed = {
      night: { sleepEventId: "s1", startedAt: t("19:05"), endedAt: t("06:40", 9) },
      ruledOut: [],
    };
    const lastNight = sleep("s1", t("19:05"), t("06:40", 9));
    const tomorrow = [planRow("bedtime", "bedtime", t("19:15", 9))];

    // A nap of the day changes nothing.
    expect(
      decide({
        before: closed,
        rows: tomorrow,
        rowsBefore: tomorrow,
        sleeps: [lastNight, sleep("n1", t("09:30", 9))],
        now: t("09:31", 9),
      }),
    ).toEqual({ ...closed, ruledOut: ["n1"] });
    // The next evening's sleep opens a new night.
    expect(
      decide({
        before: closed,
        rows: tomorrow,
        rowsBefore: tomorrow,
        sleeps: [lastNight, sleep("s9", t("19:20", 9))],
        now: t("19:21", 9),
      }).night,
    ).toEqual({ sleepEventId: "s9", startedAt: t("19:20", 9) });
  });

  it("returns the state it was given when nothing changes", () => {
    const open = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };

    expect(decide({ before: open, sleeps: [sleep("s1", t("19:05"))], now: t("23:00") })).toBe(open);
    // A nap of the day is judged once: after that nothing changes for it either.
    const nap = [sleep("n1", t("13:00"))];
    const judged = decide({ sleeps: nap, now: t("13:01") });
    expect(judged).toEqual({ night: null, ruledOut: ["n1"] });
    expect(decide({ before: judged, sleeps: nap, now: t("13:40") })).toBe(judged);
    expect(decide({ sleeps: [], now: t("13:01") })).toBe(NONE);
  });

  describe("day_start event (Up for the day)", () => {
    const dayStartEv = (id: string, at: string): EventRow => ({
      ...sleep(id, at, null),
      type: "day_start" as EventRow["type"],
    });

    it("closes an open night at day_start.startAt even before canWakeFrom or 5:00", () => {
      const open = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };
      const rows = [
        planRow("bedtime", "bedtime", t("19:15"), {
          sleepEventId: "s1",
          gradient: { canWakeFrom: t("06:15", 9), ladder: [] },
        }),
      ];

      // Sleep ended at 04:45 together with day_start at 04:45 -> closes at 04:45.
      const closedWithSleep = decide({
        before: open,
        rows,
        rowsBefore: rows,
        sleeps: [sleep("s1", t("19:05"), t("04:45", 9))],
        dayStarts: [dayStartEv("ds1", t("04:45", 9))],
        now: t("04:45", 9),
      });
      expect(closedWithSleep.night).toEqual({ ...open.night, endedAt: t("04:45", 9) });

      // Awake since 04:40, parent taps Up for the day at 05:15 -> closes at 05:15 and stays 05:15.
      const closedWhileAwake = decide({
        before: open,
        rows,
        rowsBefore: rows,
        sleeps: [sleep("s1", t("19:05"), t("04:40", 9))],
        dayStarts: [dayStartEv("ds2", t("05:15", 9))],
        now: t("05:15", 9),
      });
      expect(closedWhileAwake.night).toEqual({ ...open.night, endedAt: t("05:15", 9) });

      // On the next pull, sleep1's earlier endAt (04:40) does NOT overwrite day_start's 05:15.
      const kept = decide({
        before: closedWhileAwake,
        rows,
        rowsBefore: rows,
        sleeps: [sleep("s1", t("19:05"), t("04:40", 9))],
        dayStarts: [dayStartEv("ds2", t("05:15", 9))],
        now: t("05:20", 9),
      });
      expect(kept).toBe(closedWhileAwake);
    });

    it("follows edits to day_start.startAt and re-opens the night if day_start is deleted before closeAt", () => {
      const closed = {
        night: { sleepEventId: "s1", startedAt: t("19:05"), endedAt: t("05:15", 9) },
        ruledOut: [],
      };
      const rows = [
        planRow("bedtime", "bedtime", t("19:15"), {
          sleepEventId: "s1",
          gradient: { canWakeFrom: t("06:15", 9), ladder: [] },
        }),
      ];

      // Edited to 05:00 -> endedAt follows.
      const edited = decide({
        before: closed,
        rows,
        rowsBefore: rows,
        sleeps: [sleep("s1", t("19:05"), t("04:40", 9))],
        dayStarts: [dayStartEv("ds1", t("05:00", 9))],
        now: t("05:20", 9),
      });
      expect(edited.night).toEqual({ sleepEventId: "s1", startedAt: t("19:05"), endedAt: t("05:00", 9) });

      // Deleted before canWakeFrom (06:15) -> night re-opens.
      const undone = decide({
        before: edited,
        rows,
        rowsBefore: rows,
        sleeps: [sleep("s1", t("19:05"), t("04:40", 9))],
        dayStarts: [],
        now: t("05:22", 9),
      });
      expect(undone.night).toEqual({ sleepEventId: "s1", startedAt: t("19:05") });
    });

    it("does not re-open the night for an early nap starting before 5:00 after day_start", () => {
      const closed = {
        night: { sleepEventId: "s1", startedAt: t("19:05"), endedAt: t("04:00", 9) },
        ruledOut: [],
      };
      const sleeps = [sleep("s1", t("19:05"), t("04:00", 9)), sleep("n1", t("04:50", 9))];
      const dayStarts = [dayStartEv("ds1", t("04:00", 9))];

      const state = decide({
        before: closed,
        rows: [planRow("nap-1", "nap", t("04:50", 9)), planRow("bedtime", "bedtime", t("18:30", 9))],
        rowsBefore: [
          planRow("nap-1", "nap", t("04:50", 9)),
          planRow("bedtime", "bedtime", t("18:30", 9)),
        ],
        sleeps,
        dayStarts,
        now: t("04:55", 9),
      });
      expect(state.night).toEqual(closed.night);
    });
  });

  describe("closedBy tracking and reopen guard", () => {
    const dayStartEv = (id: string, at: string): EventRow => ({
      ...sleep(id, at, null),
      type: "day_start" as EventRow["type"],
    });
    const open: NightState = { night: { sleepEventId: "s1", startedAt: t("19:05") }, ruledOut: [] };

    it("records closedBy as day_start, wake, or clock and clears it on open/reopen", () => {
      const bedtimeAt6 = [
        planRow("bedtime", "bedtime", t("19:15"), {
          sleepEventId: "s1",
          gradient: { canWakeFrom: t("06:00", 9), ladder: [] },
        }),
      ];

      // 1. Explicit day_start -> closedBy: "day_start"
      const byDayStart = decide({
        before: open,
        rows: bedtimeAt6,
        rowsBefore: bedtimeAt6,
        sleeps: [sleep("s1", t("19:05"), t("04:45", 9))],
        dayStarts: [dayStartEv("ds1", t("04:45", 9))],
        now: t("04:45", 9),
      });
      expect(byDayStart.closedBy).toBe("day_start");

      // Deleting day_start before closeAt reopens and clears closedBy.
      const reopened = decide({
        before: byDayStart,
        rows: bedtimeAt6,
        rowsBefore: bedtimeAt6,
        sleeps: [sleep("s1", t("19:05"), t("04:45", 9))],
        dayStarts: [],
        now: t("04:50", 9),
      });
      expect(reopened.night).toEqual(open.night);
      expect(reopened.closedBy).toBeUndefined();

      // 2. Wake-up at or after closeAt -> closedBy: "wake"
      const byWake = decide({
        before: open,
        rows: bedtimeAt6,
        rowsBefore: bedtimeAt6,
        sleeps: [sleep("s1", t("19:05"), t("06:10", 9))],
        now: t("06:10", 9),
      });
      expect(byWake.night).toEqual({ ...open.night, endedAt: t("06:10", 9) });
      expect(byWake.closedBy).toBe("wake");

      // 3. Night waking staying awake past closeAt -> closedBy: "clock"
      const byWindowClock = decide({
        before: open,
        rows: bedtimeAt6,
        rowsBefore: bedtimeAt6,
        sleeps: [sleep("s1", t("19:05"), t("04:40", 9))],
        now: t("06:05", 9),
      });
      expect(byWindowClock.night).toEqual({ ...open.night, endedAt: t("04:40", 9) });
      expect(byWindowClock.closedBy).toBe("clock");

      // 4. 18-hour unlogged wake-up timeout -> closedBy: "clock"
      const byTimeoutClock = decide({
        before: open,
        rows: bedtimeAt6,
        rowsBefore: bedtimeAt6,
        sleeps: [sleep("s1", t("19:05"))],
        now: t("13:05", 9),
      });
      expect(byTimeoutClock.night).toEqual({ ...open.night, endedAt: t("06:00", 9) });
      expect(byTimeoutClock.closedBy).toBe("clock");

      // Opening the next night clears closedBy.
      const nextNight = decide({
        before: byWake,
        sleeps: [sleep("s1", t("19:05"), t("06:10", 9)), sleep("s2", t("19:20", 9))],
        now: t("19:21", 9),
      });
      expect(nextNight.night).toEqual({ sleepEventId: "s2", startedAt: t("19:20", 9) });
      expect(nextNight.closedBy).toBeUndefined();
    });

    it("does not reopen a clock-closed or wake-closed night when a later turn moves closeAt past now", () => {
      const movedCloseAt = [
        planRow("bedtime", "bedtime", t("19:15"), {
          sleepEventId: "s1",
          gradient: { canWakeFrom: t("06:00", 9), ladder: [] },
        }),
      ];

      // Closed by clock at 05:10 (default 05:00 window) after a 04:40 waking.
      const sleepsEarly = [sleep("s1", t("19:05"), t("04:40", 9))];
      const closedByClock = decide({
        before: open,
        sleeps: sleepsEarly,
        now: t("05:10", 9),
      });
      expect(closedByClock.night).toEqual({ ...open.night, endedAt: t("04:40", 9) });
      expect(closedByClock.closedBy).toBe("clock");

      // Later turn at 05:15 moves canWakeFrom to 06:00 (past now) -> must stay closed!
      const afterClockShift = decide({
        before: closedByClock,
        rows: movedCloseAt,
        rowsBefore: [],
        modelCanWake: [t("06:00", 9)],
        sleeps: sleepsEarly,
        now: t("05:15", 9),
      });
      expect(afterClockShift.night).toEqual(closedByClock.night);
      expect(afterClockShift.closedBy).toBe("clock");

      // Closed by wake at 05:10 (default 05:00 window).
      const sleepsWake = [sleep("s1", t("19:05"), t("05:10", 9))];
      const closedByWake = decide({
        before: open,
        sleeps: sleepsWake,
        now: t("05:10", 9),
      });
      expect(closedByWake.night).toEqual({ ...open.night, endedAt: t("05:10", 9) });
      expect(closedByWake.closedBy).toBe("wake");

      // Later turn at 05:15 moves canWakeFrom to 06:00 (past now and past 05:10) -> must stay closed!
      const afterWakeShift = decide({
        before: closedByWake,
        rows: movedCloseAt,
        rowsBefore: [],
        modelCanWake: [t("06:00", 9)],
        sleeps: sleepsWake,
        now: t("05:15", 9),
      });
      expect(afterWakeShift.night).toEqual(closedByWake.night);
      expect(afterWakeShift.closedBy).toBe("wake");

      // Legacy closed state (no closedBy stored) also does not reopen on a closeAt shift.
      const legacyClosed: NightState = {
        night: { sleepEventId: "s1", startedAt: t("19:05"), endedAt: t("04:40", 9) },
        ruledOut: [],
      };
      const afterLegacyShift = decide({
        before: legacyClosed,
        rows: movedCloseAt,
        rowsBefore: [],
        modelCanWake: [t("06:00", 9)],
        sleeps: sleepsEarly,
        now: t("05:15", 9),
      });
      expect(afterLegacyShift.night).toEqual(legacyClosed.night);
    });

    it("clears day_start ownership when day_start is deleted after closeAt so a later closeAt shift cannot reopen it", () => {
      const sleeps = [sleep("s1", t("19:05"), t("04:45", 9))];
      const bedtimeAt6 = [
        planRow("bedtime", "bedtime", t("19:15"), {
          sleepEventId: "s1",
          gradient: { canWakeFrom: t("06:00", 9), ladder: [] },
        }),
      ];
      const closedByDs = decide({
        before: open,
        rows: bedtimeAt6,
        rowsBefore: bedtimeAt6,
        sleeps,
        dayStarts: [dayStartEv("ds1", t("04:45", 9))],
        now: t("04:45", 9),
      });
      expect(closedByDs.closedBy).toBe("day_start");

      // Parent deletes day_start at 06:10 (past closeAt 06:00): stays closed, no longer closedBy day_start.
      const afterDelete = decide({
        before: closedByDs,
        rows: bedtimeAt6,
        rowsBefore: bedtimeAt6,
        sleeps,
        dayStarts: [],
        now: t("06:10", 9),
      });
      expect(afterDelete.night).toEqual({ ...open.night, endedAt: t("04:45", 9) });
      expect(afterDelete.closedBy).toBe("clock");

      // A later turn at 06:15 moving canWakeFrom to 06:30 cannot reopen it.
      const bedtimeAt630 = [
        planRow("bedtime", "bedtime", t("19:15"), {
          sleepEventId: "s1",
          gradient: { canWakeFrom: t("06:30", 9), ladder: [] },
        }),
      ];
      const afterShift = decide({
        before: afterDelete,
        rows: bedtimeAt630,
        rowsBefore: bedtimeAt6,
        modelCanWake: [t("06:30", 9)],
        sleeps,
        dayStarts: [],
        now: t("06:15", 9),
      });
      expect(afterShift.night).toEqual(afterDelete.night);
    });
  });
});

/**
 * LUL-121: a waking around 5:00 with no plan (so no can-wake time: the night closes with a
 * wake-up at or after 5:00). These pin what the rules do. The app offers "Awake in the night"
 * only until 4:59 because of (a).
 */
describe("around 5:00 with no plan (LUL-121)", () => {
  const noPlan = { rows: null, rowsBefore: null };
  const first = (end: string) => sleep("s1", t("20:00", 7), t(end));

  it("(a) woke 5:10, back down 5:40: the 5:10 wake closes the night, and the 5:40 sleep is a nap", () => {
    // 5:15, awake: the wake-up came after 5:00, so it was the morning's.
    const awake = decide({ ...noPlan, sleeps: [first("05:10")], now: t("05:15") });
    expect(awake).toEqual({
      night: { sleepEventId: "s1", startedAt: t("20:00", 7), endedAt: t("05:10") },
      ruledOut: [],
      closedBy: "wake",
    });

    // 5:40: a sleep that starts at 5:00 or later is not night sleep by either clock rule.
    const sleeps = [first("05:10"), sleep("s2", t("05:40"))];
    const down = decide({ ...noPlan, before: awake, sleeps, now: t("05:45") });
    expect(down.night).toEqual(awake.night);
    expect(down.ruledOut).toEqual(["s2"]);
    expect(isNightSleep(new Date(t("05:40")), ZONE)).toBe(false);
    expect(opensNightByClock(new Date(t("05:40")), null, ZONE)).toBe(false);
    const day = dayState(sleeps, new Date(t("05:45")), ZONE, down.night);
    expect(day.dayStart?.toISOString()).toBe(t("05:10"));
    expect(day.napsToday.map((nap) => nap.id)).toEqual(["s2"]);
  });

  it("(b) woke 4:50, back down 5:05: the night stays open and takes the 5:05 sleep", () => {
    // 4:55, awake: no wake-up at or after 5:00 yet, so the night is open.
    const awake = decide({ ...noPlan, sleeps: [first("04:50")], now: t("04:55") });
    expect(awake.night).toEqual({ sleepEventId: "s1", startedAt: t("20:00", 7) });

    // 5:10, asleep again: an open night is not asked again by the start of a later sleep.
    const sleeps = [first("04:50"), sleep("s2", t("05:05"))];
    const down = decide({ ...noPlan, before: awake, sleeps, now: t("05:10") });
    expect(down).toBe(awake);
    expect(down.ruledOut).toEqual([]);

    // 7:00, up: the night ends with that wake-up, and the day starts from it.
    const up = [first("04:50"), sleep("s2", t("05:05"), t("07:00"))];
    const morning = decide({ ...noPlan, before: down, sleeps: up, now: t("07:05") });
    expect(morning.night).toEqual({ sleepEventId: "s1", startedAt: t("20:00", 7), endedAt: t("07:00") });
    expect(dayState(up, new Date(t("07:05")), ZONE, morning.night).dayStart?.toISOString()).toBe(t("07:00"));
  });

  it("(b) LUL-124: summaries and dayState count the 5:05 sleep (<= 30 min after 4:50 waking) as night sleep", () => {
    const awake = decide({ ...noPlan, sleeps: [first("04:50")], now: t("04:55") });
    const sleeps = [first("04:50"), sleep("s2", t("05:05"))];
    // Standalone start time at 05:05 without context is still daytime.
    expect(isNightSleep(new Date(t("05:05")), ZONE)).toBe(false);
    // With the 04:50 night waking in the event stream, dayState does NOT count 05:05 as a nap.
    expect(dayState(sleeps, new Date(t("05:10")), ZONE, awake.night).napsToday).toEqual([]);
    // After the 7:00 wake the daily summaries count 05:05-07:00 as night sleep of the 7th, not a nap of the 8th.
    const up = [first("04:50"), sleep("s2", t("05:05"), t("07:00"))];
    expect(dailySummary(up, "2026-12-07", ZONE)).toMatchObject({
      nightSleepMin: 530 + 115,
      nightWakings: 1,
    });
    expect(dailySummary(up, "2026-12-08", ZONE)).toMatchObject({ napCount: 0, daySleepMin: 0 });
  });

  it("(b) LUL-124: even with nobody looking between 4:50 and 5:05, the 5:05 sleep continues the night", () => {
    // No read and no plan at 4:55: the first look finds a sleep in progress since 5:05 (15 min after 4:50 waking).
    const sleeps = [first("04:50"), sleep("s2", t("05:05"))];
    const late = decide({ ...noPlan, sleeps, now: t("05:10") });
    expect(late.night).toEqual({ sleepEventId: "s1", startedAt: t("20:00", 7) });
    expect(late.ruledOut).toEqual([]);

    // When s2 ends at 07:00, the night closes at 07:00 (not next day's 05:00!).
    const finished = decide({
      ...noPlan,
      before: late,
      sleeps: [first("04:50"), sleep("s2", t("05:05"), t("07:00"))],
      now: t("07:05"),
    });
    expect(finished.night).toEqual({
      sleepEventId: "s1",
      startedAt: t("20:00", 7),
      endedAt: t("07:00"),
    });
    expect(finished.closedBy).toBe("wake");
  });
});

describe("LUL-124: sleep within 30 min of pre-5:00 night waking counts as night", () => {
  const noPlan = { rows: null, rowsBefore: null };
  const paidPlan = {
    rows: [planRow("bedtime", "bedtime", t("19:30", 7))],
    rowsBefore: [planRow("bedtime", "bedtime", t("19:30", 7))],
  };
  const night1 = (end: string, overrides: Partial<EventRow> = {}) => ({
    ...sleep("s1", t("20:00", 7), t(end)),
    ...overrides,
  });
  const dayStartEv = (id: string, at: string): EventRow => ({
    id,
    babyId: "b",
    type: "day_start",
    startAt: new Date(at),
    endAt: null,
    payload: {},
    source: "tap",
    importJobId: null,
    memberId: null,
    createdAt: new Date(at),
    updatedAt: new Date(at),
    clientUpdatedAt: null,
    deletedAt: null,
    plannedRow: null,
    rev: 1,
  });

  it("treats 04:50 -> 05:05 (15 min) and 04:50 -> 05:20 (30 min inclusive) as night on both free and paid tiers", () => {
    for (const tier of [noPlan, paidPlan]) {
      for (const nextStart of ["05:05", "05:20"]) {
        // Nobody looked between 04:50 and nextStart
        const openDecided = decide({
          ...tier,
          sleeps: [night1("04:50"), sleep("s2", t(nextStart))],
          now: t("05:22"),
        });
        expect(openDecided.night).toEqual({ sleepEventId: "s1", startedAt: t("20:00", 7) });
        expect(openDecided.ruledOut).toEqual([]);

        // Polled at 05:02 while awake (clock closed night at 04:50), then baby fell back asleep at nextStart
        const closedAt502 = decide({
          ...tier,
          before: { night: { sleepEventId: "s1", startedAt: t("20:00", 7) }, ruledOut: [] },
          sleeps: [night1("04:50")],
          now: t("05:02"),
        });
        expect(closedAt502.night?.endedAt).toBe(t("04:50"));
        expect(closedAt502.closedBy).toBe("clock");

        const reopened = decide({
          ...tier,
          before: closedAt502,
          sleeps: [night1("04:50"), sleep("s2", t(nextStart))],
          now: t("05:22"),
        });
        expect(reopened.night).toEqual({ sleepEventId: "s1", startedAt: t("20:00", 7) });
        expect(reopened.closedBy).toBeUndefined();

        // Finished 05:05/05:20 -> 07:00 closes cleanly at 07:00
        const closedMorning = decide({
          ...tier,
          before: reopened,
          sleeps: [night1("04:50"), sleep("s2", t(nextStart), t("07:00"))],
          now: t("07:05"),
        });
        expect(closedMorning.night).toEqual({
          sleepEventId: "s1",
          startedAt: t("20:00", 7),
          endedAt: t("07:00"),
        });
        expect(closedMorning.closedBy).toBe("wake");
      }
    }
  });

  it("treats 04:50 -> 05:25 (35 min gap) as a nap and closes an unpolled open night at 04:50", () => {
    for (const tier of [noPlan, paidPlan]) {
      // Nobody looked at all
      const cold = decide({
        ...tier,
        sleeps: [night1("04:50"), sleep("s2", t("05:25"))],
        now: t("05:30"),
      });
      expect(cold.night).toBeNull();
      expect(cold.ruledOut).toEqual(["s2"]);

      // Open night at 04:55, then nobody looked until 05:30 while baby started nap at 05:25
      const openAt455 = decide({ ...tier, sleeps: [night1("04:50")], now: t("04:55") });
      expect(openAt455.night?.endedAt).toBeUndefined();
      const afterNapStart = decide({
        ...tier,
        before: openAt455,
        sleeps: [night1("04:50"), sleep("s2", t("05:25"))],
        now: t("05:30"),
      });
      expect(afterNapStart.night).toEqual({
        sleepEventId: "s1",
        startedAt: t("20:00", 7),
        endedAt: t("04:50"),
      });
      expect(afterNapStart.closedBy).toBe("clock");
    }
  });

  it("treats waking at 05:00 or 05:10 (>= 05:00) followed by 05:15 sleep as a nap", () => {
    for (const wakeEnd of ["05:00", "05:10"]) {
      const openAt455 = { night: { sleepEventId: "s1", startedAt: t("20:00", 7) }, ruledOut: [] };
      const cold = decide({
        ...noPlan,
        sleeps: [night1(wakeEnd), sleep("s2", t("05:15"))],
        now: t("05:20"),
      });
      expect(cold.night).toBeNull();
      expect(cold.ruledOut).toEqual(["s2"]);

      const fromOpen = decide({
        ...noPlan,
        before: openAt455,
        sleeps: [night1(wakeEnd), sleep("s2", t("05:15"))],
        now: t("05:20"),
      });
      expect(fromOpen.night).toEqual({
        sleepEventId: "s1",
        startedAt: t("20:00", 7),
        endedAt: t(wakeEnd),
      });
      expect(fromOpen.closedBy).toBe("wake");
    }
  });

  it("ignores a deleted pre-5:00 night waking so 05:05 is a nap", () => {
    const deleted = night1("04:50", { deletedAt: new Date(t("04:52")) });
    const res = decide({
      ...noPlan,
      sleeps: [deleted, sleep("s2", t("05:05"))],
      now: t("05:10"),
    });
    expect(res.night).toBeNull();
    expect(res.ruledOut).toEqual(["s2"]);
  });

  it("respects day_start between 04:50 waking and 05:05 sleep so 05:05 is a nap", () => {
    const ds = dayStartEv("ds1", t("04:55"));
    const cold = decide({
      ...noPlan,
      sleeps: [night1("04:50"), sleep("s2", t("05:05"))],
      dayStarts: [ds],
      now: t("05:10"),
    });
    expect(cold.night).toBeNull();
    expect(cold.ruledOut).toEqual(["s2"]);

    const closedByDs = decide({
      ...noPlan,
      before: { night: { sleepEventId: "s1", startedAt: t("20:00", 7) }, ruledOut: [] },
      sleeps: [night1("04:50"), sleep("s2", t("05:05"))],
      dayStarts: [ds],
      now: t("05:10"),
    });
    expect(closedByDs.night).toEqual({
      sleepEventId: "s1",
      startedAt: t("20:00", 7),
      endedAt: t("04:55"),
    });
    expect(closedByDs.closedBy).toBe("day_start");
  });

  it("does not chain another sleep after a post-waking sleep that ended >= 05:00", () => {
    const sleeps = [
      night1("04:50"),
      sleep("s2", t("05:05"), t("05:25")),
      sleep("s3", t("05:40")),
    ];
    const openAt510 = decide({ ...noPlan, sleeps: sleeps.slice(0, 2), now: t("05:26") });
    expect(openAt510.night).toEqual({
      sleepEventId: "s1",
      startedAt: t("20:00", 7),
      endedAt: t("05:25"),
    });
    const afterS3 = decide({ ...noPlan, before: openAt510, sleeps, now: t("05:45") });
    expect(afterS3.night).toEqual(openAt510.night);
    expect(afterS3.ruledOut).toEqual(["s3"]);
  });

  it("regression (MUST #1): a <20 min failed attempt after midnight does not block the next real night sleep from opening the night", () => {
    // s1 = 00:30-00:40 (10 min failed start) -> s2 = 00:55 (15 min later)
    const fail1 = sleep("s1", t("00:30", 8), t("00:40", 8));
    // Open s2 (clock rule)
    const openClock = decide({
      ...noPlan,
      sleeps: [fail1, sleep("s2", t("00:55", 8))],
      now: t("01:05", 8),
    });
    expect(openClock.night).toEqual({ sleepEventId: "s2", startedAt: t("00:55", 8) });

    // Open s2 (model bedtime tie)
    const openTied = decide({
      ...paidPlan,
      sleeps: [fail1, sleep("s2", t("00:55", 8))],
      modelTies: new Map([["s2", "bedtime"]]),
      now: t("01:05", 8),
    });
    expect(openTied.night).toEqual({ sleepEventId: "s2", startedAt: t("00:55", 8) });

    // Finished s2 (00:55-07:00)
    const finished = decide({
      ...noPlan,
      sleeps: [fail1, sleep("s2", t("00:55", 8), t("07:00", 8))],
      now: t("07:05", 8),
    });
    expect(finished.night).toEqual({
      sleepEventId: "s2",
      startedAt: t("00:55", 8),
      endedAt: t("07:00", 8),
    });
    expect(finished.closedBy).toBe("wake");

    // s1 = 04:30-04:40 (10 min failed start) -> s2 = 04:55 (open & finished)
    const fail430 = sleep("s1", t("04:30", 8), t("04:40", 8));
    const open455 = decide({
      ...noPlan,
      sleeps: [fail430, sleep("s2", t("04:55", 8))],
      now: t("05:00", 8),
    });
    expect(open455.night).toEqual({ sleepEventId: "s2", startedAt: t("04:55", 8) });

    const fin455 = decide({
      ...noPlan,
      sleeps: [fail430, sleep("s2", t("04:55", 8), t("07:00", 8))],
      now: t("07:05", 8),
    });
    expect(fin455.night).toEqual({
      sleepEventId: "s2",
      startedAt: t("04:55", 8),
      endedAt: t("07:00", 8),
    });
  });

  it("regression (SHOULD #1): anchorForPredecessor skips ruled-out evening catnaps and anchors to the real night sleep", () => {
    const catnap = sleep("catnap", t("18:40", 7), t("19:15", 7));
    const realNight = night1("04:50");
    const postWake = sleep("s2", t("05:05", 8));

    // catnap already in before.ruledOut
    const withPriorRuledOut = decide({
      ...noPlan,
      before: { night: null, ruledOut: ["catnap"] },
      sleeps: [catnap, realNight, postWake],
      now: t("05:10", 8),
    });
    expect(withPriorRuledOut.night).toEqual({ sleepEventId: "s1", startedAt: t("20:00", 7) });

    // catnap ruled out in this turn via modelTies
    const withModelNapTie = decide({
      ...paidPlan,
      sleeps: [catnap, realNight, postWake],
      modelTies: new Map([["catnap", "nap"]]),
      now: t("05:10", 8),
    });
    expect(withModelNapTie.night).toEqual({ sleepEventId: "s1", startedAt: t("20:00", 7) });
  });
});
