import { describe, expect, it } from "vitest";

import { clock, INTERRUPTION_LEVEL, KIND_RULES, nudgeCopy, parsePromptId, promptIdOf } from "./kinds";
import {
  hasFeedFromWindowLead,
  matchingPoint,
  planPoints,
  planRows,
  rowForSleep,
  sleepSatisfiesPutDown,
} from "./points";

const t = (time: string) => `2026-12-08T${time}:00.000Z`;
const at = (time: string) => new Date(t(time));

/** A plan as the app's contract shows it (ios/API.md). */
const PLAN = [
  {
    id: "nap-2",
    kind: "nap",
    earliest: t("14:45"),
    likely: t("15:00"),
    latest: t("15:10"),
    hardLimit: t("16:30"),
    why: "After a short morning nap.",
    gradient: {
      cueFrom: t("14:40"),
      idealDown: t("15:00"),
      mustDownBy: t("15:10"),
      canWakeFrom: t("15:45"),
      shouldWakeBy: t("16:15"),
      mustWakeBy: t("16:30"),
      ladder: [{ fromMin: 30, toMin: 45, effort: "real", steps: ["pause"], then: "get up" }],
    },
  },
  {
    id: "bedtime",
    kind: "bedtime",
    earliest: t("18:45"),
    likely: t("19:00"),
    latest: t("19:15"),
    gradient: { mustDownBy: t("19:20") },
  },
  { id: "dream", kind: "dream_feed", earliest: t("22:00"), likely: t("22:30"), latest: t("23:00") },
];

describe("planPoints", () => {
  it("takes the three gradient points of each sleep row and, when dreamFeedOpen is true, the dream feed, earliest first", () => {
    expect(planPoints(planRows(PLAN), { dreamFeedOpen: true })).toEqual([
      { kind: "must_put_down", at: at("15:10"), rowId: "nap-2" },
      { kind: "should_wake", at: at("16:15"), rowId: "nap-2" },
      { kind: "must_wake", at: at("16:30"), rowId: "nap-2" },
      { kind: "must_put_down", at: at("19:20"), rowId: "bedtime" },
      { kind: "dream_feed", at: at("22:30"), rowId: "dream" },
    ]);
  });

  it("skips dream_feed unless dreamFeedOpen is true", () => {
    const withoutDream = [
      { kind: "must_put_down", at: at("15:10"), rowId: "nap-2" },
      { kind: "should_wake", at: at("16:15"), rowId: "nap-2" },
      { kind: "must_wake", at: at("16:30"), rowId: "nap-2" },
      { kind: "must_put_down", at: at("19:20"), rowId: "bedtime" },
    ];
    expect(planPoints(planRows(PLAN))).toEqual(withoutDream);
    expect(planPoints(planRows(PLAN), { dreamFeedOpen: false })).toEqual(withoutDream);
  });

  it("skips dream_feed when a feed was logged from an hour before its window onward (nearest eligible row)", () => {
    const rows = planRows([
      {
        id: "feed-evening",
        kind: "feed",
        earliest: t("20:00"),
        likely: t("20:30"),
        latest: t("21:00"),
      },
      {
        id: "dream",
        kind: "dream_feed",
        earliest: t("22:00"),
        likely: t("22:30"),
        latest: t("23:00"),
      },
    ]);

    // 61 min before dream feed earliest (20:59) -> dream feed stays.
    expect(planPoints(rows, { dreamFeedOpen: true, feeds: [{ startAt: at("20:59") }] })).toEqual([
      { kind: "dream_feed", at: at("22:30"), rowId: "dream" },
    ]);
    // 21:05 is within 1 h before dream's window, but closer to feed-evening (35 m vs 85 m) -> covers feed-evening only.
    expect(
      planPoints(rows, {
        dreamFeedOpen: true,
        feeds: [{ startAt: at("20:25") }, { startAt: at("21:05") }],
      }),
    ).toEqual([{ kind: "dream_feed", at: at("22:30"), rowId: "dream" }]);
    // 21:40 is closer to dream (50 m vs 70 m) -> covers dream_feed -> skipped.
    expect(planPoints(rows, { dreamFeedOpen: true, feeds: [{ startAt: at("21:40") }] })).toEqual(
      [],
    );
    // Inside or after the dream window -> skipped.
    expect(planPoints(rows, { dreamFeedOpen: true, feeds: [{ startAt: at("22:15") }] })).toEqual(
      [],
    );
    expect(planPoints(rows, { dreamFeedOpen: true, feeds: [{ startAt: at("22:45") }] })).toEqual(
      [],
    );

    // Without an earlier feed row, exactly 1 h before earliest (21:00) covers dream_feed.
    const dreamOnly = planRows([PLAN[2]!]);
    expect(
      planPoints(dreamOnly, { dreamFeedOpen: true, feeds: [{ startAt: at("20:59") }] }),
    ).toEqual([{ kind: "dream_feed", at: at("22:30"), rowId: "dream" }]);
    expect(
      planPoints(dreamOnly, { dreamFeedOpen: true, feeds: [{ startAt: at("21:00") }] }),
    ).toEqual([]);

    // Overdue window-lead check matches any feed at or after earliest - 1 h regardless of earlier rows.
    const dreamRow = rows[1]!;
    expect(hasFeedFromWindowLead(dreamRow, [{ startAt: at("20:59") }])).toBe(false);
    expect(hasFeedFromWindowLead(dreamRow, [{ startAt: at("21:00") }])).toBe(true);
    expect(hasFeedFromWindowLead(dreamRow, [{ startAt: at("21:05") }])).toBe(true);
  });

  it("has no put-down point for a row whose sleep has started", () => {
    // He is asleep, or has slept: "put him down" has nothing to say for this row.
    const [nap, ...rest] = PLAN;
    const rows = planRows([{ ...nap, sleepEventId: "sleep-1" }, ...rest]);

    expect(planPoints(rows, { dreamFeedOpen: true })).toEqual([
      { kind: "should_wake", at: at("16:15"), rowId: "nap-2" },
      { kind: "must_wake", at: at("16:30"), rowId: "nap-2" },
      { kind: "must_put_down", at: at("19:20"), rowId: "bedtime" },
      { kind: "dream_feed", at: at("22:30"), rowId: "dream" },
    ]);
  });

  it("reads the snake_case names of the data model too", () => {
    const rows = planRows([
      {
        id: "nap-1",
        kind: "nap",
        likely: t("09:00"),
        hard_limit: t("10:30"),
        gradient: {
          cue_from: t("08:40"),
          must_down_by: t("09:10"),
          should_wake_by: t("10:15"),
          must_wake_by: t("10:30"),
        },
      },
    ]);

    expect(rows[0]).toMatchObject({ hardLimit: at("10:30"), cueFrom: at("08:40") });
    expect(planPoints(rows).map((point) => [point.kind, point.at])).toEqual([
      ["must_put_down", at("09:10")],
      ["should_wake", at("10:15")],
      ["must_wake", at("10:30")],
    ]);
  });

  it("gives no nudge for a missing point, none for a dream feed's gradient, and none for regular feed rows", () => {
    const rows = planRows([
      { id: "nap-1", kind: "nap", likely: t("09:00"), gradient: { shouldWakeBy: t("10:15") } },
      { id: "nap-2", kind: "nap", likely: t("13:00") },
      { id: "dream", kind: "dream_feed", gradient: { mustWakeBy: t("23:00") } },
      {
        id: "feed-1",
        kind: "feed",
        likely: t("11:30"),
        gradient: { mustDownBy: t("11:30"), shouldWakeBy: t("12:00"), mustWakeBy: t("12:15") },
      },
    ]);

    expect(planPoints(rows)).toEqual([{ kind: "should_wake", at: at("10:15"), rowId: "nap-1" }]);
    expect(rowForSleep(rows, { id: "s1", startAt: at("11:30") })?.id).not.toBe("feed-1");
  });

  it.each([
    ["not a list", { rows: [] }],
    ["null", null],
    ["a list of things that are not rows", [null, "nap", 3, []]],
  ])("reads %s as a plan without points", (_name, value) => {
    expect(planPoints(planRows(value))).toEqual([]);
  });

  it("skips a time that is not an ISO time, and keeps the row's other points", () => {
    const rows = planRows([
      {
        id: "nap-1",
        kind: "nap",
        likely: "soon",
        gradient: {
          mustDownBy: 1796742000,
          shouldWakeBy: "2026-13-45T99:00:00Z",
          mustWakeBy: t("10:30"),
        },
      },
    ]);

    expect(planPoints(rows)).toEqual([{ kind: "must_wake", at: at("10:30"), rowId: "nap-1" }]);
  });

  it("names a row without an id by its place in the plan", () => {
    const rows = planRows([
      { kind: "nap", gradient: { mustWakeBy: t("10:30") } },
      { id: "", kind: "nap" },
    ]);

    expect(rows.map((row) => row.id)).toEqual(["row-0", "row-1"]);
  });
});

describe("rowForSleep", () => {
  const rows = planRows(PLAN);
  const sleepAt = (time: string) => ({ id: "sleep-1", startAt: at(time) });

  it("takes the row the planner tied to the sleep event, wherever its window is", () => {
    const tied = planRows([
      { id: "nap-2", kind: "nap", likely: t("15:00"), sleepEventId: "sleep-0" },
      { id: "nap-3", kind: "nap", likely: t("17:30"), sleepEventId: "sleep-1" },
    ]);

    expect(rowForSleep(tied, sleepAt("15:00"))?.id).toBe("nap-3");
    // A row tied to another sleep is never this sleep's row.
    expect(rowForSleep(tied.slice(0, 1), sleepAt("15:00"))).toBeUndefined();
  });

  it("finds the row whose put-down window holds the sleep's start", () => {
    expect(rowForSleep(rows, sleepAt("14:50"))?.id).toBe("nap-2");
    expect(rowForSleep(rows, sleepAt("19:05"))?.id).toBe("bedtime");
  });

  it("allows 2 hours before the first cue and 1 hour after the must-put-down time", () => {
    expect(rowForSleep(rows, sleepAt("12:40"))?.id).toBe("nap-2");
    expect(rowForSleep(rows, sleepAt("12:39"))).toBeUndefined();
    expect(rowForSleep(rows, sleepAt("16:10"))?.id).toBe("nap-2");
    // 16:11 is past the nap's window, and bedtime's opens at 16:45.
    expect(rowForSleep(rows, sleepAt("16:11"))).toBeUndefined();
  });

  it("picks the nearest row when two windows hold the start, and never the dream feed", () => {
    const close = planRows([
      { id: "nap-2", kind: "nap", earliest: t("15:00"), likely: t("15:00"), latest: t("15:00") },
      { id: "nap-3", kind: "nap", earliest: t("17:00"), likely: t("17:00"), latest: t("17:00") },
      {
        id: "dream",
        kind: "dream_feed",
        earliest: t("15:50"),
        likely: t("15:50"),
        latest: t("15:50"),
      },
    ]);

    expect(rowForSleep(close, sleepAt("15:55"))?.id).toBe("nap-2");
    expect(rowForSleep(close, sleepAt("16:05"))?.id).toBe("nap-3");
  });
});

describe("matchingPoint", () => {
  const points = planPoints(planRows(PLAN), { dreamFeedOpen: true });

  it("finds the same kind on the same row, wherever the planner moved it", () => {
    expect(
      matchingPoint(points, { kind: "must_wake", rowId: "nap-2", fireAt: at("15:30") }),
    ).toEqual({ kind: "must_wake", at: at("16:30"), rowId: "nap-2" });
  });

  it("falls back to the nearest point of the kind when the row has a new id", () => {
    expect(
      matchingPoint(points, { kind: "must_put_down", rowId: "old-id", fireAt: at("18:50") }),
    ).toMatchObject({ rowId: "bedtime" });
    expect(
      matchingPoint(points, { kind: "must_put_down", rowId: null, fireAt: at("15:00") }),
    ).toMatchObject({
      rowId: "nap-2",
    });
  });

  it("finds nothing when the kind is gone or more than 3 hours away", () => {
    expect(
      matchingPoint(points, { kind: "should_wake", rowId: "bedtime", fireAt: at("19:20") }),
    ).toBeUndefined();
    expect(
      matchingPoint(points, { kind: "must_wake", rowId: "nap-2", fireAt: at("12:00") }),
    ).toBeUndefined();
    expect(
      matchingPoint([], { kind: "must_wake", rowId: "nap-2", fireAt: at("16:30") }),
    ).toBeUndefined();
  });
});

describe("prompt ids", () => {
  it("names the row and the planner's point, and reads back", () => {
    expect(promptIdOf("nap-2", "should_wake")).toBe("nap-2:should_wake_by");
    expect(promptIdOf("nap-2", "must_put_down")).toBe("nap-2:must_down_by");
    expect(promptIdOf("nap-2", "must_wake")).toBe("nap-2:must_wake_by");
    expect(promptIdOf("dream-feed", "dream_feed")).toBe("dream-feed:dream_feed");
    expect(parsePromptId("nap-2:should_wake_by")).toEqual({ rowId: "nap-2", kind: "should_wake" });
    expect(parsePromptId("a:b:must_down_by")).toEqual({ rowId: "a:b", kind: "must_put_down" });
  });

  it.each([undefined, 7, "", "nap-2", ":must_wake_by", "nap-2:can_wake_from", "decision-card-1"])(
    "does not read %j as one of ours",
    (value) => {
      expect(parsePromptId(value)).toBeUndefined();
    },
  );
});

describe("the words of a nudge", () => {
  it("writes a 12-hour clock with AM/PM, in the family's zone (the default: LUL-93)", () => {
    expect(clock(at("16:00"), "UTC")).toBe("4:00 PM");
    expect(clock(at("00:05"), "UTC")).toBe("12:05 AM");
    expect(clock(at("12:30"), "UTC")).toBe("12:30 PM");
    expect(clock(at("07:05"), "UTC", "h12")).toBe("7:05 AM");
    expect(clock(at("16:00"), "Europe/Amsterdam")).toBe("5:00 PM");
    expect(clock(at("16:00"), "Asia/Kolkata")).toBe("9:30 PM");
  });

  it("writes a 24-hour clock for h23, two digits for the hour, like the app (LUL-93)", () => {
    expect(clock(at("16:00"), "UTC", "h23")).toBe("16:00");
    expect(clock(at("00:05"), "UTC", "h23")).toBe("00:05");
    expect(clock(at("07:05"), "UTC", "h23")).toBe("07:05");
    expect(clock(at("12:30"), "UTC", "h23")).toBe("12:30");
    expect(clock(at("16:00"), "Europe/Amsterdam", "h23")).toBe("17:00");
    expect(clock(at("22:45"), "Asia/Kolkata", "h23")).toBe("04:15");
  });

  it("the should-wake title follows the hour cycle; the other kinds have no time (LUL-93)", () => {
    const milo = { name: "Milo", pronoun: "he" } as const;
    const title = (hourCycle?: "h12" | "h23", alertPrefix?: string) =>
      nudgeCopy("should_wake", at("16:00"), "UTC", milo, { hourCycle, alertPrefix }).title;

    expect(title()).toBe("Wake Milo by 4:00 PM");
    expect(title("h12")).toBe("Wake Milo by 4:00 PM");
    expect(title("h23")).toBe("Wake Milo by 16:00");
    expect(title("h23", "Milo")).toBe("Milo: Wake him by 16:00");
    expect(title("h12", "Milo")).toBe("Milo: Wake him by 4:00 PM");
    for (const kind of ["must_put_down", "must_wake", "dream_feed"] as const) {
      expect(nudgeCopy(kind, at("16:00"), "UTC", milo, { hourCycle: "h23" })).toEqual(
        nudgeCopy(kind, at("16:00"), "UTC", milo),
      );
    }
  });

  it("leads with the baby's name", () => {
    const milo = { name: "Milo", pronoun: "he" } as const;

    expect(nudgeCopy("must_put_down", at("15:10"), "UTC", milo)).toEqual({
      title: "Put Milo down now",
      body: "Milo is past the ideal window.",
    });
    expect(nudgeCopy("should_wake", at("16:15"), "UTC", milo)).toEqual({
      title: "Wake Milo by 4:15 PM",
      body: "This protects the next nap and bedtime.",
    });
    expect(nudgeCopy("must_wake", at("16:30"), "UTC", milo)).toEqual({
      title: "Wake Milo now",
      body: "Lights up, sleep sack off, diaper, talk.",
    });
    expect(nudgeCopy("dream_feed", at("22:30"), "UTC", milo)).toEqual({
      title: "Dream feed window",
      body: "Time for the dream feed?",
    });
  });

  it("says the same for a named baby whatever the pronoun, with the verb for one person", () => {
    for (const pronoun of ["he", "she", "they", null] as const) {
      expect(nudgeCopy("must_put_down", at("15:10"), "UTC", { name: "Sam", pronoun })).toEqual({
        title: "Put Sam down now",
        body: "Sam is past the ideal window.",
      });
    }
  });

  it("falls back to him for a boy without a name", () => {
    const boy = { name: null, pronoun: "he" } as const;

    expect(nudgeCopy("must_put_down", at("15:10"), "UTC", boy)).toEqual({
      title: "Put him down now",
      body: "He is past the ideal window.",
    });
    expect(nudgeCopy("should_wake", at("16:15"), "UTC", boy).title).toBe("Wake him by 4:15 PM");
    expect(nudgeCopy("must_wake", at("16:30"), "UTC", boy).title).toBe("Wake him now");
  });

  it("falls back to her for a girl without a name", () => {
    const girl = { name: null, pronoun: "she" } as const;

    expect(nudgeCopy("must_put_down", at("15:10"), "UTC", girl)).toEqual({
      title: "Put her down now",
      body: "She is past the ideal window.",
    });
    expect(nudgeCopy("should_wake", at("16:15"), "UTC", girl).title).toBe("Wake her by 4:15 PM");
    expect(nudgeCopy("must_wake", at("16:30"), "UTC", girl).title).toBe("Wake her now");
  });

  it("falls back to them, with the verb to match, for they and for a pronoun not chosen", () => {
    for (const pronoun of ["they", null] as const) {
      const baby = { name: null, pronoun };
      expect(nudgeCopy("must_put_down", at("15:10"), "UTC", baby)).toEqual({
        title: "Put them down now",
        body: "They are past the ideal window.",
      });
      expect(nudgeCopy("should_wake", at("16:15"), "UTC", baby).title).toBe("Wake them by 4:15 PM");
      expect(nudgeCopy("must_wake", at("16:30"), "UTC", baby).title).toBe("Wake them now");
    }
  });

  it("uses the pronoun for a name too long for an alert, so the time is not cut off", () => {
    const long = { name: "Maximilian-Alexander Jr", pronoun: "he" } as const;
    const fits = { name: "Maximilian-Alexander", pronoun: "he" } as const;

    expect(nudgeCopy("should_wake", at("16:15"), "UTC", long).title).toBe("Wake him by 4:15 PM");
    expect(nudgeCopy("must_put_down", at("15:10"), "UTC", long).body).toBe(
      "He is past the ideal window.",
    );
    expect(nudgeCopy("should_wake", at("16:15"), "UTC", fits).title).toBe(
      "Wake Maximilian-Alexander by 4:15 PM",
    );
  });

  it("prefixes titles with the baby label when alertPrefix is set for multi-baby families", () => {
    const mia = { name: "Mia", pronoun: "she" } as const;
    expect(nudgeCopy("must_put_down", at("15:10"), "UTC", mia, { alertPrefix: "Mia" })).toEqual({
      title: "Mia: Put her down now",
      body: "Mia is past the ideal window.",
    });
    expect(nudgeCopy("should_wake", at("16:15"), "UTC", mia, { alertPrefix: "Mia" })).toEqual({
      title: "Mia: Wake her by 4:15 PM",
      body: "This protects the next nap and bedtime.",
    });
    expect(nudgeCopy("must_wake", at("16:30"), "UTC", mia, { alertPrefix: "Mia" })).toEqual({
      title: "Mia: Wake her now",
      body: "Lights up, sleep sack off, diaper, talk.",
    });
    expect(nudgeCopy("dream_feed", at("22:30"), "UTC", mia, { alertPrefix: "Mia" })).toEqual({
      title: "Mia: Dream feed",
      body: "Time for the dream feed?",
    });

    const unnamed = { name: null, pronoun: null } as const;
    expect(nudgeCopy("should_wake", at("16:15"), "UTC", unnamed, { alertPrefix: "Baby 2" })).toEqual(
      {
        title: "Baby 2: Wake them by 4:15 PM",
        body: "This protects the next nap and bedtime.",
      },
    );
    expect(nudgeCopy("dream_feed", at("22:30"), "UTC", unnamed, { alertPrefix: "Baby" })).toEqual({
      title: "Baby: Dream feed",
      body: "Time for the dream feed?",
    });
  });

  it("counts the 20 characters as a reader sees them, like the app", () => {
    const faces = "👶🏽".repeat(6);

    expect(nudgeCopy("must_wake", at("16:30"), "UTC", { name: faces, pronoun: "she" }).title).toBe(
      `Wake ${faces} now`,
    );
  });

  it("never says he, him or his unless the pronoun is he", () => {
    for (const name of ["Mila", null]) {
      for (const pronoun of ["she", "they", null] as const) {
        for (const kind of ["must_put_down", "should_wake", "must_wake", "dream_feed"] as const) {
          const copy = nudgeCopy(kind, at("15:10"), "UTC", { name, pronoun });
          expect(`${copy.title} ${copy.body}`).not.toMatch(/\b(?:he|him|his)\b/i);
        }
      }
    }
  });
});

describe("INTERRUPTION_LEVEL and sleepSatisfiesPutDown", () => {
  it("maps act nudges (must_put_down, must_wake) to time-sensitive and attention nudges to active", () => {
    expect(INTERRUPTION_LEVEL[KIND_RULES.must_put_down.level]).toBe("time-sensitive");
    expect(INTERRUPTION_LEVEL[KIND_RULES.must_wake.level]).toBe("time-sensitive");
    expect(INTERRUPTION_LEVEL[KIND_RULES.should_wake.level]).toBe("active");
    expect(INTERRUPTION_LEVEL[KIND_RULES.dream_feed.level]).toBe("active");
    expect(INTERRUPTION_LEVEL.info).toBe("passive");
  });

  it("does not let a pre-bedtime catnap ending before mustDownBy satisfy bedtime", () => {
    const rows = planRows([
      {
        id: "bedtime",
        kind: "bedtime",
        earliest: t("18:45"),
        likely: t("19:00"),
        gradient: { cueFrom: t("18:40"), mustDownBy: t("19:20") },
      },
    ]);
    const bedtime = rows[0]!;

    // 25-min catnap 18:45–19:10 started after the 18:40 cue, but ended before 19:20 mustDownBy.
    expect(
      sleepSatisfiesPutDown(rows, bedtime, [
        { id: "catnap", startAt: at("18:45"), endAt: at("19:10") },
      ]),
    ).toBe(false);

    // Still open at 19:20 -> satisfies bedtime.
    expect(
      sleepSatisfiesPutDown(rows, bedtime, [{ id: "bed-sleep", startAt: at("18:55"), endAt: null }]),
    ).toBe(true);

    // Real sleep (>= 20 min) that ran across 19:20 -> satisfies bedtime.
    expect(
      sleepSatisfiesPutDown(rows, bedtime, [
        { id: "bed-sleep", startAt: at("18:55"), endAt: at("19:20") },
      ]),
    ).toBe(true);

    // False start (< 20 min) even straddling 19:20 -> does not satisfy bedtime.
    expect(
      sleepSatisfiesPutDown(rows, bedtime, [
        { id: "false-start", startAt: at("19:10"), endAt: at("19:25") },
      ]),
    ).toBe(false);
  });

  it("does not let a late earlier nap tied to another row satisfy the next nap", () => {
    const rows = planRows([
      {
        id: "nap-1",
        kind: "nap",
        likely: t("10:30"),
        sleepEventId: "late-nap-1",
        gradient: { cueFrom: t("10:15"), mustDownBy: t("10:45") },
      },
      {
        id: "nap-2",
        kind: "nap",
        earliest: t("12:40"),
        likely: t("12:45"),
        gradient: { cueFrom: t("12:30"), mustDownBy: t("13:00") },
      },
    ]);
    const nap2 = rows[1]!;

    // Late nap-1 started after nap-2's 12:30 cue and even ran past 13:00, but belongs to nap-1.
    expect(
      sleepSatisfiesPutDown(rows, nap2, [
        { id: "late-nap-1", startAt: at("12:35"), endAt: at("13:05") },
      ]),
    ).toBe(false);

    // Untied sleep closer to an untied earlier row also belongs to that earlier row, not nap-2.
    const untied = planRows([
      { id: "nap-1", kind: "nap", likely: t("11:30"), gradient: { mustDownBy: t("11:45") } },
      {
        id: "nap-2",
        kind: "nap",
        likely: t("13:00"),
        gradient: { cueFrom: t("12:30"), mustDownBy: t("13:15") },
      },
    ]);
    expect(
      sleepSatisfiesPutDown(untied, untied[1]!, [
        { id: "nap-1-sleep", startAt: at("12:00"), endAt: at("13:20") },
      ]),
    ).toBe(false);

    // Nap-2's own real sleep running across 13:00 satisfies nap-2.
    expect(
      sleepSatisfiesPutDown(rows, nap2, [
        { id: "nap-2-sleep", startAt: at("12:40"), endAt: at("13:10") },
      ]),
    ).toBe(true);

    // Nap-2's own real nap (>= 20 min) started at or after cueFrom (12:30) and ended before
    // mustDownBy (13:00) also satisfies nap-2, so a failed re-plan cannot fire "Put him down now".
    expect(
      sleepSatisfiesPutDown(rows, nap2, [
        { id: "nap-2-in-window", startAt: at("12:32"), endAt: at("12:55") },
      ]),
    ).toBe(true);

    // A short false start (< 20 min) inside nap-2's window does not satisfy nap-2.
    expect(
      sleepSatisfiesPutDown(rows, nap2, [
        { id: "nap-2-false-start", startAt: at("12:35"), endAt: at("12:50") },
      ]),
    ).toBe(false);

    // An earlier nap before cueFrom (even if not in rows) that ended before mustDownBy does not satisfy nap-2.
    const nap2Only = rows.slice(1);
    expect(
      sleepSatisfiesPutDown(nap2Only, nap2, [
        { id: "earlier-nap", startAt: at("11:00"), endAt: at("12:00") },
      ]),
    ).toBe(false);
  });
});
