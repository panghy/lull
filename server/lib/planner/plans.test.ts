import { describe, expect, it } from "vitest";

import type { EventRow } from "../serialize";

import {
  carryGradients,
  endPutDownOfStarted,
  keepPlannedStart,
  ladderStep,
  linkOpenSleep,
  matchPlannedRow,
  mergePlannedRow,
  promptPoints,
  shiftPlan,
  syncOverdueFeeds,
  untieFailedStarts,
} from "./plans";
import type { LadderStep, PlanRow } from "./types";

const t = (hhmm: string, day = 8) => `2026-12-${String(day).padStart(2, "0")}T${hhmm}:00.000Z`;

function row(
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

function ev(
  type: EventRow["type"],
  start: string,
  end: string | null,
  payload: Record<string, unknown> = {},
  id = "e1",
): EventRow {
  return {
    id,
    babyId: "b",
    type,
    startAt: new Date(start),
    endAt: end ? new Date(end) : null,
    payload,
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

const PLAN: PlanRow[] = [
  row("nap-2", "nap", t("12:45"), {
    gradient: {
      idealDown: t("12:40"),
      mustDownBy: t("13:00"),
      canWakeFrom: t("13:45"),
      shouldWakeBy: t("14:15"),
      ladder: [],
    },
  }),
  row("nap-3", "nap", t("15:45")),
  row("bedtime", "bedtime", t("19:15"), { hardLimit: t("19:45") }),
];

describe("the time-shift fallback", () => {
  it("moves a started sleep's row and every later row by the difference to the planned put-down", () => {
    const shifted = shiftPlan(PLAN, ev("sleep", t("12:55"), null));

    expect(shifted.map((r) => r.likely)).toEqual([t("13:00"), t("16:00"), t("19:30")]);
    expect(shifted[0]).toMatchObject({
      sleepEventId: "e1",
      earliest: t("12:45"),
      latest: t("13:15"),
      gradient: { idealDown: t("12:55"), shouldWakeBy: t("14:30") },
    });
    expect(shifted[2]!.hardLimit).toBe(t("20:00"));
    // The plan it was made from is not changed.
    expect(PLAN[0]!.likely).toBe(t("12:45"));
  });

  it("moves rows earlier for an early sleep, and leaves earlier rows alone", () => {
    const shifted = shiftPlan(PLAN, ev("sleep", t("15:25"), null));

    expect(shifted.map((r) => r.likely)).toEqual([t("12:45"), t("15:25"), t("18:55")]);
    expect(shifted[1]!.sleepEventId).toBe("e1");
  });

  it("links the sleep without moving anything when it started on time", () => {
    const shifted = shiftPlan(PLAN, ev("sleep", t("12:40"), null));

    expect(shifted.map((r) => r.likely)).toEqual(PLAN.map((r) => r.likely));
    expect(shifted[0]!.sleepEventId).toBe("e1");
  });

  it("never moves the plan by more than an hour", () => {
    const shifted = shiftPlan(PLAN, ev("sleep", t("13:55"), null));

    expect(shifted.map((r) => r.likely)).toEqual([t("13:45"), t("16:45"), t("20:15")]);
  });

  it("leaves the plan alone for a sleep far from any row", () => {
    expect(shiftPlan(PLAN, ev("sleep", t("10:00"), null))).toEqual(PLAN);
  });

  it("moves the later rows when a sleep ends outside its wake zone", () => {
    const late = shiftPlan(PLAN, ev("sleep", t("12:40"), t("14:35")));
    const early = shiftPlan(PLAN, ev("sleep", t("12:40"), t("13:25")));
    const inside = shiftPlan(PLAN, ev("sleep", t("12:40"), t("14:00")));

    // 20 min past should-wake: later rows move 20 min; the ended nap's row stays.
    expect(late.map((r) => r.likely)).toEqual([t("12:45"), t("16:05"), t("19:35")]);
    // 20 min before can-wake: later rows move 20 min earlier.
    expect(early.map((r) => r.likely)).toEqual([t("12:45"), t("15:25"), t("18:55")]);
    expect(inside).toEqual(PLAN);
  });

  it("moves nothing for a night waking: a bedtime sleep ending before its morning window", () => {
    const night: PlanRow[] = [
      row("bedtime", "bedtime", t("19:00"), {
        gradient: {
          idealDown: t("19:00"),
          canWakeFrom: t("06:30", 9),
          shouldWakeBy: t("06:50", 9),
          ladder: [],
        },
      }),
      row("df", "dream_feed", t("22:30")),
      row("feed-1", "feed", t("02:00", 9)),
    ];
    expect(shiftPlan(night, ev("sleep", t("19:05"), t("22:20")))).toEqual(night);
    // 4:15 am is still before the morning window: still a night waking.
    expect(shiftPlan(night, ev("sleep", t("19:05"), t("04:15", 9)))).toEqual(night);
    // A wake 30 min past should-wake still moves the later rows.
    const late = shiftPlan(night, ev("sleep", t("19:05"), t("07:20", 9)));
    expect(late.map((r) => r.likely)).toEqual([t("19:00"), t("23:00"), t("02:30", 9)]);
  });

  it("does not treat a sleep of under 20 minutes as the row's nap", () => {
    expect(shiftPlan(PLAN, ev("sleep", t("12:40"), t("12:55")))).toEqual(PLAN);
  });

  it("moves nothing for other events, deleted sleeps or no event", () => {
    expect(shiftPlan(PLAN, ev("cue", t("12:55"), null, { kind: "yawning" }))).toEqual(PLAN);
    expect(shiftPlan(PLAN, { ...ev("sleep", t("12:55"), null), deletedAt: new Date() })).toEqual(
      PLAN,
    );
    expect(shiftPlan(PLAN, null)).toEqual(PLAN);
  });
});

describe("linking a sleep to its row", () => {
  it("links the sleep in progress to the nearest free sleep row", () => {
    const linked = linkOpenSleep(PLAN, ev("sleep", t("15:50"), null, {}, "s9"));

    expect(linked.map((r) => r.sleepEventId)).toEqual([undefined, "s9", undefined]);
  });

  it("ends the put-down zone of the row: a sleep that has started needs no put-down prompt", () => {
    const [nap] = linkOpenSleep(PLAN, ev("sleep", t("12:35"), null, {}, "s9"));

    expect(nap).toMatchObject({ id: "nap-2", sleepEventId: "s9", likely: PLAN[0]!.likely });
    expect(nap!.gradient).toEqual({
      canWakeFrom: PLAN[0]!.gradient!.canWakeFrom,
      shouldWakeBy: PLAN[0]!.gradient!.shouldWakeBy,
      ladder: [],
    });
    // The zones of the sleeps that have not started stay.
    expect(linkOpenSleep(PLAN, ev("sleep", t("12:35"), null, {}, "s9")).slice(1)).toEqual(
      PLAN.slice(1),
    );
  });

  it("ends it too when the model linked the row itself and kept the zone", () => {
    const byModel = [{ ...PLAN[0]!, sleepEventId: "s9" }, PLAN[1]!];

    const [nap, next] = linkOpenSleep(byModel, ev("sleep", t("12:35"), null, {}, "s9"));

    expect(nap!.gradient).not.toHaveProperty("idealDown");
    expect(nap!.gradient).not.toHaveProperty("mustDownBy");
    expect(nap!.gradient).toHaveProperty("shouldWakeBy");
    expect(next).toBe(PLAN[1]);
  });

  it("changes nothing when the sleep is linked already, is far from any row, or there is none", () => {
    const { idealDown: _ideal, mustDownBy: _must, ...wakeZone } = PLAN[0]!.gradient!;
    const already = [{ ...PLAN[0]!, sleepEventId: "s9", gradient: wakeZone }, PLAN[1]!];

    expect(linkOpenSleep(already, ev("sleep", t("15:50"), null, {}, "s9"))).toBe(already);
    expect(linkOpenSleep(PLAN, ev("sleep", t("09:00"), null))).toBe(PLAN);
    expect(linkOpenSleep(PLAN, null)).toBe(PLAN);
  });

  it("never links a sleep to a dream feed", () => {
    const rows = [row("dream-feed", "dream_feed", t("22:30"))];

    expect(linkOpenSleep(rows, ev("sleep", t("22:30"), null))).toBe(rows);
  });
});

describe("the put-down zone of a sleep that has started", () => {
  it("goes from every row that is tied to a sleep, whoever tied it", () => {
    const started = [{ ...PLAN[0]!, sleepEventId: "s1" }, PLAN[1]!, PLAN[2]!];

    const rows = endPutDownOfStarted(started);

    expect(rows[0]!.gradient).toEqual({
      canWakeFrom: PLAN[0]!.gradient!.canWakeFrom,
      shouldWakeBy: PLAN[0]!.gradient!.shouldWakeBy,
      ladder: [],
    });
    expect(rows[0]).toMatchObject({ id: "nap-2", sleepEventId: "s1", likely: PLAN[0]!.likely });
    expect(rows.slice(1)).toEqual(PLAN.slice(1));
  });

  it("leaves the zone of a sleep that has not started, next to one that has", () => {
    const bedtime = row("bedtime", "bedtime", t("19:15"), {
      gradient: { idealDown: t("19:05"), mustDownBy: t("19:40"), ladder: [] },
    });

    const rows = endPutDownOfStarted([{ ...PLAN[0]!, sleepEventId: "s1" }, bedtime]);

    expect(rows[0]!.gradient).not.toHaveProperty("mustDownBy");
    expect(rows[1]).toBe(bedtime);
  });

  it("returns the rows themselves when there is nothing to take off", () => {
    const { idealDown: _ideal, mustDownBy: _must, ...wakeZone } = PLAN[0]!.gradient!;
    const done = [{ ...PLAN[0]!, sleepEventId: "s1", gradient: wakeZone }, PLAN[1]!];

    expect(endPutDownOfStarted(PLAN)).toBe(PLAN);
    expect(endPutDownOfStarted(done)).toBe(done);
  });
});

describe("the row of a false start", () => {
  // nap-2 as it is while he sleeps: tied, the put-down zone gone.
  const { idealDown: _ideal, mustDownBy: _must, ...wakeZone } = PLAN[0]!.gradient!;
  const tied: PlanRow = { ...PLAN[0]!, sleepEventId: "s1", gradient: wakeZone };
  const failed = new Map([["s1", new Date(t("12:40"))]]);

  it("goes back to what it was before it was tied", () => {
    const rows = [tied, PLAN[1]!];

    const untied = untieFailedStarts(rows, failed, [[tied, PLAN[1]!], PLAN]);

    expect(untied[0]).toBe(PLAN[0]);
    expect(untied[1]).toBe(PLAN[1]);
  });

  it("takes the newest plan in which the row was free", () => {
    const moved: PlanRow = { ...PLAN[0]!, why: "Moved a little." };

    const untied = untieFailedStarts([tied], failed, [[tied], [moved], PLAN]);

    expect(untied[0]).toBe(moved);
  });

  it("does not take a row of the same name from hours away", () => {
    const yesterday = [row("nap-2", "nap", t("12:45", 7))];
    const morning = [row("nap-2", "nap", t("08:00"))];

    expect(untieFailedStarts([tied], failed, [[tied], yesterday])).toEqual([tied]);
    expect(untieFailedStarts([tied], failed, [[tied], morning])).toEqual([tied]);
  });

  it("leaves a row that was never free, and a row of another kind", () => {
    const rows = [tied];

    expect(untieFailedStarts(rows, failed, [[tied]])).toBe(rows);
    expect(untieFailedStarts(rows, failed, [])).toBe(rows);
    expect(untieFailedStarts(rows, failed, [[{ ...PLAN[0]!, kind: "bedtime" }]])).toBe(rows);
  });

  it("stops at a plan in which the row belonged to another sleep", () => {
    const rows = [tied];
    const earlierSleep = [{ ...PLAN[0]!, sleepEventId: "s0" }];

    expect(untieFailedStarts(rows, failed, [[tied], earlierSleep, PLAN])).toBe(rows);
  });

  it("leaves the rows of sleeps that were no false start", () => {
    const rows = [tied, PLAN[1]!];

    expect(untieFailedStarts(rows, new Map(), [PLAN])).toBe(rows);
    expect(untieFailedStarts(rows, new Map([["other", new Date(t("12:40"))]]), [PLAN])).toBe(rows);
    expect(untieFailedStarts(PLAN, failed, [PLAN])).toBe(PLAN);
  });
});

describe("the start times of the sleep in progress", () => {
  const sleep = (start: string, id = "s1") => ev("sleep", start, null, {}, id);
  const sent = (start: string, extra: Partial<PlanRow> = {}): PlanRow => ({
    id: "nap-2",
    kind: "nap",
    earliest: start,
    likely: start,
    latest: start,
    sleepEventId: "s1",
    ...extra,
  });

  it("keeps the times the row was planned with", () => {
    const kept = keepPlannedStart([sent(t("12:52")), PLAN[1]!], PLAN, sleep(t("12:52")));

    expect(kept.rows[0]).toMatchObject({
      id: "nap-2",
      sleepEventId: "s1",
      earliest: t("12:30"),
      likely: t("12:45"),
      latest: t("13:00"),
    });
    expect(kept.rows[1]).toBe(PLAN[1]);
    expect(kept.changed).toEqual({ rowId: "nap-2", from: "plan" });
  });

  it("drops a hard limit that is before the planned start, and keeps one that is not", () => {
    const early = keepPlannedStart(
      [sent(t("12:20"), { hardLimit: t("12:25") })],
      PLAN,
      sleep(t("12:20")),
    );
    const later = keepPlannedStart(
      [sent(t("12:20"), { hardLimit: t("13:30") })],
      PLAN,
      sleep(t("12:20")),
    );

    expect(early.rows[0]).toMatchObject({ earliest: t("12:30") });
    expect(early.rows[0]).not.toHaveProperty("hardLimit");
    expect(later.rows[0]).toMatchObject({ earliest: t("12:30"), hardLimit: t("13:30") });
  });

  it("keeps them again when the row already belongs to this sleep", () => {
    const before = [{ ...PLAN[0]!, sleepEventId: "s1" }];

    const kept = keepPlannedStart(
      [sent(t("12:52"), { why: "New words." })],
      before,
      sleep(t("12:52")),
    );

    expect(kept.rows[0]).toMatchObject({ likely: t("12:45"), why: "New words." });
  });

  it("uses the time he fell asleep when the sleep had no row", () => {
    const span = sent(t("12:52"), {
      likely: t("13:50"),
      latest: t("14:20"),
      hardLimit: t("14:20"),
    });

    for (const previous of [null, [PLAN[2]!], [{ ...PLAN[0]!, sleepEventId: "another" }]]) {
      const kept = keepPlannedStart([span], previous, sleep(t("12:52")));
      expect(kept.rows[0]).toMatchObject({
        earliest: t("12:52"),
        likely: t("12:52"),
        latest: t("12:52"),
        hardLimit: t("14:20"),
      });
      expect(kept.changed).toEqual({ rowId: "nap-2", from: "start" });
    }
  });

  it("does not take the times of a row that was planned for hours away", () => {
    // The same id the day before: not this sleep's plan.
    const yesterday = [row("nap-2", "nap", t("12:45", 7))];

    const kept = keepPlannedStart([sent(t("12:52"))], yesterday, sleep(t("12:52")));

    expect(kept.rows[0]!.likely).toBe(t("12:52"));
  });

  it("keeps the planned time of the bedtime row, however long before it the sleep began", () => {
    // Re-review of #29, F2. Asleep since 15:40, and the model ties the sleep to the bedtime
    // row at 16:10. The night's rules need the planned bedtime, 19:15.
    const planned = [row("bedtime", "bedtime", t("19:15"))];
    const tiedTo = (start: string): PlanRow => ({
      id: "bedtime",
      kind: "bedtime",
      earliest: start,
      likely: start,
      latest: start,
      sleepEventId: "s1",
    });

    const kept = keepPlannedStart([tiedTo(t("15:40"))], planned, sleep(t("15:40")));

    expect(kept.rows[0]).toMatchObject({
      sleepEventId: "s1",
      earliest: t("19:00"),
      likely: t("19:15"),
      latest: t("19:30"),
    });
    expect(kept.changed).toEqual({ rowId: "bedtime", from: "plan" });
    // Up to 14 hours before it, and not a bedtime that had passed long before the sleep.
    const at = (start: string, day = 8) =>
      keepPlannedStart([tiedTo(t(start, day))], planned, sleep(t(start, day))).rows[0]!.likely;
    expect(at("05:16")).toBe(t("19:15"));
    expect(at("05:15")).toBe(t("05:15"));
    expect(at("22:16")).toBe(t("22:16"));
    expect(at("09:00", 9)).toBe(t("09:00", 9));
    // A nap row has no such rule.
    const nap = keepPlannedStart(
      [sent(t("09:00"))],
      [row("nap-2", "nap", t("12:45"))],
      sleep(t("09:00")),
    );
    expect(nap.rows[0]!.likely).toBe(t("09:00"));
  });

  it("changes nothing when the times are already those, when he is awake, or when no row is his sleep", () => {
    const same = [{ ...PLAN[0]!, sleepEventId: "s1" }];

    expect(keepPlannedStart(same, PLAN, sleep(t("12:52")))).toEqual({ rows: same });
    expect(keepPlannedStart(PLAN, PLAN, null)).toEqual({ rows: PLAN });
    expect(keepPlannedStart(PLAN, PLAN, sleep(t("12:52"), "unlinked"))).toEqual({ rows: PLAN });
  });
});

describe("carrying gradients to a new plan", () => {
  it("keeps the zones of a row with the same id, moved with the row", () => {
    const next = [row("nap-2", "nap", t("12:55")), row("nap-3", "nap", t("15:45"))];

    const carried = carryGradients(next, PLAN);

    expect(carried[0]!.gradient).toMatchObject({
      idealDown: t("12:50"),
      mustDownBy: t("13:10"),
      shouldWakeBy: t("14:25"),
    });
    expect(carried[1]!.gradient).toBeUndefined();
  });

  it("keeps the zones of the same sleep in progress as they are", () => {
    const before = [{ ...PLAN[0]!, sleepEventId: "s1" }];
    const next = [row("nap-2", "nap", t("12:52"), { sleepEventId: "s1" })];

    expect(carryGradients(next, before)[0]!.gradient).toEqual(PLAN[0]!.gradient);
  });

  it("moves the zones with a row that starts in the new plan", () => {
    const next = [row("nap-2", "nap", t("12:52"), { sleepEventId: "s1" })];

    // The wake zone moves with the row. The put-down zone is over: it is not carried.
    expect(carryGradients(next, PLAN)[0]!.gradient).toEqual({
      canWakeFrom: t("13:52"),
      shouldWakeBy: t("14:22"),
      ladder: [],
    });
  });

  it("carries nothing from a row that belonged to another sleep", () => {
    // Last night's bedtime row, with its ladder, and tonight's row with the same id.
    const lastNight = [
      row("bedtime", "bedtime", t("19:15", 7), {
        sleepEventId: "last-night",
        gradient: { stirPoints: [t("19:55", 7)], ladder: [] },
      }),
    ];

    expect(
      carryGradients([row("bedtime", "bedtime", t("19:15"))], lastNight)[0]!.gradient,
    ).toBeUndefined();
    // A new attempt after a false start is another sleep too.
    const attempt = [row("bedtime", "bedtime", t("19:50", 7), { sleepEventId: "second-try" })];
    expect(carryGradients(attempt, lastNight)[0]!.gradient).toBeUndefined();
  });

  it("carries nothing to a row that moved by more than three hours", () => {
    const yesterday = [
      row("nap-4", "nap", t("17:00", 7), { gradient: { mustDownBy: t("17:15", 7), ladder: [] } }),
    ];

    expect(
      carryGradients([row("nap-4", "nap", t("17:00"))], yesterday)[0]!.gradient,
    ).toBeUndefined();
    const sameDay = carryGradients([row("nap-4", "nap", t("19:59", 7))], yesterday)[0]!;
    expect(sameDay.gradient).toEqual({ mustDownBy: t("20:14", 7), ladder: [] });
  });

  it("keeps a gradient the new plan brings itself, and a different kind does not inherit", () => {
    const own = { shouldWakeBy: t("14:00"), ladder: [] };
    const next = [
      row("nap-2", "nap", t("12:55"), { gradient: own }),
      row("nap-3", "bedtime", t("15:45")),
    ];

    const carried = carryGradients(next, [
      ...PLAN,
      row("nap-3", "nap", t("15:45"), { gradient: own }),
    ]);

    expect(carried[0]!.gradient).toBe(own);
    expect(carried[1]!.gradient).toBeUndefined();
    expect(carryGradients(next, null)).toBe(next);
  });
});

describe("the stir ladder", () => {
  const ladder: LadderStep[] = [
    { fromMin: 0, toMin: 50, effort: "real", steps: ["Pause"], then: "Get him up." },
    { fromMin: 50, toMin: 85, effort: "light", steps: ["Pacifier"], then: "Accept it." },
    { fromMin: 85, effort: "none", steps: [], then: "Get him up. Full nap." },
  ];

  it.each([
    [0, "real"],
    [35, "real"],
    [49, "real"],
    [50, "light"],
    [84, "light"],
    [85, "none"],
    [95, "none"],
    [300, "none"],
  ])("at %i min the step is %s", (minutes, effort) => {
    expect(ladderStep(ladder, minutes)?.effort).toBe(effort);
  });

  it("has no step outside the ladder, and the later step wins where two overlap", () => {
    expect(
      ladderStep([{ fromMin: 30, toMin: 45, effort: "real", steps: [], then: "" }], 10),
    ).toBeUndefined();
    expect(ladderStep([], 10)).toBeUndefined();
    const overlap: LadderStep[] = [
      { fromMin: 0, toMin: 60, effort: "real", steps: [], then: "" },
      { fromMin: 40, toMin: 90, effort: "light", steps: [], then: "" },
    ];
    expect(ladderStep(overlap, 45)?.effort).toBe("light");
  });
});

describe("prompt points", () => {
  const now = new Date(t("15:00"));
  const asleep = row("nap-3", "nap", t("14:00"), {
    sleepEventId: "s1",
    gradient: {
      mustDownBy: t("14:10"),
      canWakeFrom: t("15:15"),
      shouldWakeBy: t("16:00"),
      mustWakeBy: t("16:20"),
      ladder: [],
    },
  });
  const next = row("nap-4", "nap", t("17:45"), {
    gradient: {
      idealDown: t("17:40"),
      mustDownBy: t("18:00"),
      shouldWakeBy: t("18:30"),
      ladder: [],
    },
  });
  const feed = row("dream-feed", "dream_feed", t("22:30"));
  const input = {
    rows: [asleep, next, feed],
    now,
    openSleepId: "s1",
    decisions: [] as EventRow[],
    history: [],
  };
  const decision = (
    choice: string,
    at: string,
    extra: Record<string, unknown> = { sleepId: "s1" },
    id = at,
  ) => ev("decision", at, null, { choice, ...extra }, id);
  const ids = (points: ReturnType<typeof promptPoints>) =>
    points.map((p) => `${p.decisionId}@${p.at.toISOString().slice(11, 16)}`);

  it("lists the wake points of the sleep in progress, the put-down point of the next sleep and the dream feed", () => {
    const points = promptPoints(input);

    expect(ids(points)).toEqual([
      "nap-3:should_wake_by@16:00",
      "nap-3:must_wake_by@16:20",
      "nap-4:must_down_by@18:00",
      "dream-feed:dream_feed@22:30",
    ]);
    expect(points[0]).toEqual({
      decisionId: "nap-3:should_wake_by",
      rowId: "nap-3",
      rowKind: "nap",
      point: "should_wake_by",
      at: new Date(t("16:00")),
      sleepEventId: "s1",
    });
    expect(points[2]!.sleepEventId).toBeNull();
  });

  it("leaves out points in the past", () => {
    expect(ids(promptPoints({ ...input, now: new Date(t("16:10")) }))).toEqual([
      "nap-3:must_wake_by@16:20",
      "nap-4:must_down_by@18:00",
      "dream-feed:dream_feed@22:30",
    ]);
  });

  it("has no wake prompts for a row whose sleep has ended", () => {
    expect(ids(promptPoints({ ...input, openSleepId: null }))).toEqual([
      "nap-4:must_down_by@18:00",
      "dream-feed:dream_feed@22:30",
    ]);
  });

  it("after 'let him sleep' keeps one must-wake reminder for that sleep only", () => {
    const points = promptPoints({ ...input, decisions: [decision("let_sleep", t("15:00"))] });

    expect(ids(points)).toEqual([
      "nap-3:must_wake_by@16:20",
      "nap-4:must_down_by@18:00",
      "dream-feed:dream_feed@22:30",
    ]);
  });

  it("matches a decision by the prompt id when it carries no sleep id", () => {
    const points = promptPoints({
      ...input,
      decisions: [decision("let_sleep", t("15:00"), { promptId: "nap-3:should_wake_by" })],
    });

    expect(ids(points).filter((id) => id.startsWith("nap-3"))).toEqual([
      "nap-3:must_wake_by@16:20",
    ]);
  });

  it("gives no second reminder once the first one's time has passed, however the plan moves", () => {
    const moved = { ...asleep, gradient: { ...asleep.gradient!, mustWakeBy: t("17:00") } };
    const history = [{ rows: [asleep], createdAt: new Date(t("15:01")) }];
    const base = {
      ...input,
      rows: [moved],
      decisions: [decision("let_sleep", t("15:00"))],
      history,
    };

    // 16:10: the reminder at 16:20 has not fired yet, so the moved one stands.
    expect(ids(promptPoints({ ...base, now: new Date(t("16:10")) }))).toEqual([
      "nap-3:must_wake_by@17:00",
    ]);
    // 16:25: it has fired. Nothing more for this sleep.
    expect(promptPoints({ ...base, now: new Date(t("16:25")) })).toEqual([]);
  });

  it("gives nothing after a second 'let him sleep'", () => {
    const decisions = [decision("let_sleep", t("15:00")), decision("let_sleep", t("15:05"))];

    expect(ids(promptPoints({ ...input, rows: [asleep], decisions }))).toEqual([]);
  });

  it("ignores decisions about another sleep, and deleted ones", () => {
    const other = decision("let_sleep", t("15:00"), { sleepId: "another" });
    const deleted = { ...decision("let_sleep", t("15:01")), deletedAt: new Date() };

    expect(ids(promptPoints({ ...input, rows: [asleep], decisions: [other, deleted] }))).toEqual([
      "nap-3:should_wake_by@16:00",
      "nap-3:must_wake_by@16:20",
    ]);
  });

  it("after 'skip' drops the must-put-down prompt for that row immediately while leaving other rows untouched", () => {
    const bedtime = row("bedtime", "bedtime", t("19:30"), {
      gradient: { idealDown: t("19:20"), mustDownBy: t("19:45"), ladder: [] },
    });
    const awake = { ...input, rows: [next, bedtime], openSleepId: null };
    const skipped = [decision("skip", t("14:50"), { promptId: "nap-4:must_down_by" })];

    expect(ids(promptPoints({ ...awake, decisions: skipped }))).toEqual([
      "bedtime:must_down_by@19:45",
    ]);
    // Even with a prior snooze, skip silences the row completely.
    expect(
      ids(
        promptPoints({
          ...awake,
          decisions: [
            decision("ten_more", t("14:45"), { promptId: "nap-4:must_down_by" }),
            ...skipped,
          ],
        }),
      ),
    ).toEqual(["bedtime:must_down_by@19:45"]);
    // Deleting the skip decision (Undo) restores nap-4's prompt.
    const undone = [{ ...skipped[0]!, deletedAt: new Date(t("14:51")) }];
    expect(ids(promptPoints({ ...awake, decisions: undone }))).toEqual([
      "nap-4:must_down_by@18:00",
      "bedtime:must_down_by@19:45",
    ]);
  });

  it("after 'not tired' allows one more must-put-down prompt, then none", () => {
    const awake = { ...input, rows: [next], openSleepId: null };
    const once = [decision("not_tired", t("14:50"), { promptId: "nap-4:must_down_by" })];
    const later = { ...next, gradient: { ...next.gradient!, mustDownBy: t("18:20") } };

    expect(ids(promptPoints({ ...awake, decisions: once }))).toEqual(["nap-4:must_down_by@18:00"]);
    // The one more prompt (18:00) has fired; a re-plan that moves the point does not bring another.
    expect(
      promptPoints({
        ...awake,
        rows: [later],
        now: new Date(t("18:05")),
        decisions: once,
        history: [{ rows: [next], createdAt: new Date(t("14:51")) }],
      }),
    ).toEqual([]);
    expect(
      promptPoints({
        ...awake,
        decisions: [...once, decision("not_tired", t("14:55"), { promptId: "nap-4:must_down_by" })],
      }),
    ).toEqual([]);
  });

  it("brings a snoozed prompt back once, ten minutes after the answer", () => {
    const at1600 = { ...input, rows: [asleep], now: new Date(t("16:00")) };
    const snooze = decision("ten_more", t("16:00"), {
      sleepId: "s1",
      promptId: "nap-3:should_wake_by",
    });
    const again = decision(
      "ten_more",
      t("16:10"),
      { sleepId: "s1", promptId: "nap-3:should_wake_by" },
      "second",
    );

    expect(ids(promptPoints({ ...at1600, decisions: [snooze] }))).toEqual([
      "nap-3:should_wake_by@16:10",
      "nap-3:must_wake_by@16:20",
    ]);
    expect(
      ids(promptPoints({ ...at1600, now: new Date(t("16:10")), decisions: [snooze, again] })),
    ).toEqual(["nap-3:must_wake_by@16:20"]);
  });

  it("drops the dream feed prompt once it is given or skipped, and snoozes it once", () => {
    const night = { ...input, rows: [feed], openSleepId: null, now: new Date(t("22:30")) };
    const about = { promptId: "dream-feed:dream_feed" };

    expect(promptPoints({ ...night, decisions: [decision("skip", t("22:30"), about)] })).toEqual(
      [],
    );
    expect(promptPoints({ ...night, decisions: [decision("feeding", t("22:30"), about)] })).toEqual(
      [],
    );
    expect(
      ids(promptPoints({ ...night, decisions: [decision("ten_more", t("22:30"), about)] })),
    ).toEqual(["dream-feed:dream_feed@22:40"]);
  });

  it("has no prompts for a sleep row without a gradient", () => {
    expect(promptPoints({ ...input, rows: [row("nap-9", "nap", t("17:00"))] })).toEqual([]);
  });
});

describe("syncOverdueFeeds", () => {
  const feed1 = row("feed-1", "feed", t("12:00"), {
    method: "bottle",
    volumeMl: { min: 110, max: 130 },
    why: "Usual 3-hour feed.",
  });
  const feed2 = row("feed-2", "feed", t("15:00"), {
    method: "bottle",
    volumeMl: { min: 110, max: 130 },
    why: "Afternoon bottle.",
  });
  const nap2 = row("nap-2", "nap", t("13:00"));

  it("promotes a past-due feed to dueNow at now once, and returns the same rows on subsequent calls a minute apart (no churn)", () => {
    const earlierFeed = ev("feed_bottle", t("09:00"), null, { takenMl: 120 }, "f0");
    const at1235 = syncOverdueFeeds([feed1, nap2, feed2], [earlierFeed], null, new Date(t("12:35")));
    expect(at1235.find((r) => r.id === "feed-1")).toMatchObject({
      earliest: t("11:45"),
      likely: t("12:35"),
      latest: t("12:35"),
      dueNow: true,
    });
    expect(at1235.find((r) => r.id === "feed-2")?.dueNow).toBeUndefined();

    // A minute later: already dueNow -> exact same reference, no new plan save.
    const at1236 = syncOverdueFeeds(at1235, [earlierFeed], null, new Date(t("12:36")));
    expect(at1236).toBe(at1235);
  });

  it("clears the overdue feed once a bottle or breast feed is logged, ignoring deleted feeds", () => {
    const earlierFeed = ev("feed_bottle", t("09:00"), null, { takenMl: 120 }, "f0");
    const overdue = syncOverdueFeeds([feed1, feed2], [earlierFeed], null, new Date(t("12:35")));

    // A deleted feed does not clear it.
    const deletedFeed: EventRow = {
      ...ev("feed_bottle", t("12:40"), null, { takenMl: 120 }, "f-del"),
      deletedAt: new Date(t("12:41")),
    };
    const stillDue = syncOverdueFeeds(overdue, [earlierFeed, deletedFeed], null, new Date(t("12:42")));
    expect(stillDue.find((r) => r.id === "feed-1")?.dueNow).toBe(true);

    // A live feed (bottle or ongoing breast feed) clears the overdue row while keeping future feeds.
    const logged = ev("feed_breast", t("12:45"), null, { sides: ["left"] }, "f1");
    const cleared = syncOverdueFeeds(stillDue, [earlierFeed, logged], null, new Date(t("12:46")));
    expect(cleared.map((r) => r.id)).toEqual(["feed-2"]);
  });

  it("pauses dueNow while asleep and re-promotes after waking if no feed was logged", () => {
    const earlierFeed = ev("feed_bottle", t("09:00"), null, { takenMl: 120 }, "f0");
    const openSleep = ev("sleep", t("12:30"), null, { location: "crib" }, "s1");

    const overdue = syncOverdueFeeds([feed1, feed2], [earlierFeed], null, new Date(t("12:25")));
    expect(overdue.find((r) => r.id === "feed-1")?.dueNow).toBe(true);

    const asleep = syncOverdueFeeds(overdue, [earlierFeed, openSleep], openSleep, new Date(t("12:40")));
    expect(asleep.find((r) => r.id === "feed-1")?.dueNow).toBeUndefined();

    // Woke at 12:50, inside the hour (due 12:00, so until 13:00): re-promoted, still anchored at 12:00.
    const woke = syncOverdueFeeds(asleep, [earlierFeed], null, new Date(t("12:50")));
    expect(woke.find((r) => r.id === "feed-1")).toMatchObject({
      likely: t("12:50"),
      dueNow: true,
      dueAt: t("12:00"),
    });
    // LUL-64: waking after the hour (13:20) does not re-promote it.
    const late = syncOverdueFeeds(asleep, [earlierFeed], null, new Date(t("13:20")));
    expect(late.find((r) => r.id === "feed-1")?.dueNow).toBeUndefined();
  });

  it("keeps at most one overdue feed (the latest) and stops reviving feeds older than 6 hours", () => {
    const bothOverdue = syncOverdueFeeds([feed1, feed2], [], null, new Date(t("15:15")));
    expect(bothOverdue.filter((r) => r.dueNow)).toHaveLength(1);
    expect(bothOverdue.find((r) => r.dueNow)?.id).toBe("feed-2");

    const stale = syncOverdueFeeds([feed1], [], null, new Date(t("19:00")));
    expect(stale.find((r) => r.id === "feed-1")?.dueNow).toBeUndefined();
  });

  it("never marks a dream_feed as dueNow (before it, during night sleep, or after it) and strips stale dueNow on dream_feed", () => {
    const bedtime = row("bedtime", "bedtime", t("19:30"), { sleepEventId: "night-1" });
    const dreamFeed = row("dream-feed", "dream_feed", t("22:30"), {
      method: "bottle",
      volumeMl: { min: 110, max: 130 },
      why: "Usual dream feed.",
    });
    const nightFeed = row("feed-n1", "feed", t("02:30", 9), {
      method: "bottle",
      volumeMl: { min: 100, max: 120 },
      why: "Typical night feed.",
    });
    const openNight = ev("sleep", t("19:30"), null, { location: "crib" }, "night-1");
    const rows = [bedtime, dreamFeed, nightFeed];

    // Before the dream feed (while awake before bedtime): untouched, no dueNow.
    const beforeBed = syncOverdueFeeds(rows, [], null, new Date(t("19:00")));
    expect(beforeBed).toBe(rows);
    expect(beforeBed.find((r) => r.id === "dream-feed")?.dueNow).toBeUndefined();

    // Past the dream feed time while asleep during night sleep: untouched, no dueNow.
    const duringNight = syncOverdueFeeds(rows, [openNight], openNight, new Date(t("22:45")));
    expect(duringNight).toBe(rows);
    expect(duringNight.find((r) => r.id === "dream-feed")?.dueNow).toBeUndefined();

    // Even if awake past the dream feed time, dream_feed is not promoted to dueNow.
    const awakeAfter = syncOverdueFeeds(rows, [], null, new Date(t("22:45")));
    expect(awakeAfter).toBe(rows);
    expect(awakeAfter.find((r) => r.id === "dream-feed")?.dueNow).toBeUndefined();

    // If a dream_feed row somehow carries dueNow: true (even with no regular feed rows), strip it.
    const withStaleDueNow = [bedtime, { ...dreamFeed, dueNow: true }];
    const cleaned = syncOverdueFeeds(withStaleDueNow, [openNight], openNight, new Date(t("22:45")));
    expect(cleaned.find((r) => r.id === "dream-feed")?.dueNow).toBeUndefined();
  });
});

describe("sleep plannedRow snapshots", () => {
  it("matches the nearest unlinked sleep row within 90 min and ignores dream feeds or linked rows", () => {
    const planRows: PlanRow[] = [
      row("nap-1", "nap", t("09:30"), { sleepEventId: "already-used" }),
      row("nap-2", "nap", t("12:30"), {
        why: "2 h 15 min wake window.",
        gradient: {
          cueFrom: t("12:10"),
          idealDown: t("12:30"),
          mustDownBy: t("12:45"),
          ladder: [],
        },
      }),
      row("dream-feed", "dream_feed", t("22:30")),
    ];

    expect(matchPlannedRow(planRows, new Date(t("12:35")))).toEqual({
      id: "nap-2",
      kind: "nap",
      earliest: t("12:15"),
      likely: t("12:30"),
      latest: t("12:45"),
      why: "2 h 15 min wake window.",
      gradient: {
        cueFrom: t("12:10"),
        idealDown: t("12:30"),
        mustDownBy: t("12:45"),
        ladder: [],
      },
    });
    // Already claimed row is skipped.
    expect(matchPlannedRow(planRows, new Date(t("09:35")))).toBeUndefined();
    // Dream feed is skipped.
    expect(matchPlannedRow(planRows, new Date(t("22:30")))).toBeUndefined();
    // More than 90 min away is skipped.
    expect(matchPlannedRow(planRows, new Date(t("14:30")))).toBeUndefined();
  });

  it("merges wake-zone gradient into an existing pre-sleep plannedRow without losing put-down zone or why", () => {
    const preSleep: PlanRow = {
      id: "nap-2",
      kind: "nap",
      earliest: t("12:15"),
      likely: t("12:30"),
      latest: t("12:45"),
      why: "2 h 15 min wake window.",
      gradient: {
        cueFrom: t("12:10"),
        idealDown: t("12:30"),
        mustDownBy: t("12:45"),
        ladder: [],
      },
    };
    const afterStart: PlanRow = {
      id: "nap-2",
      kind: "nap",
      earliest: t("12:15"),
      likely: t("12:30"),
      latest: t("12:45"),
      why: "Nap in progress.",
      sleepEventId: "s-1",
      gradient: {
        canWakeFrom: t("13:15"),
        shouldWakeBy: t("13:45"),
        mustWakeBy: t("14:00"),
        ladder: [],
      },
    };

    const merged = mergePlannedRow(preSleep, afterStart);
    expect(merged).toEqual({
      id: "nap-2",
      kind: "nap",
      earliest: t("12:15"),
      likely: t("12:30"),
      latest: t("12:45"),
      why: "2 h 15 min wake window.",
      gradient: {
        cueFrom: t("12:10"),
        idealDown: t("12:30"),
        mustDownBy: t("12:45"),
        canWakeFrom: t("13:15"),
        shouldWakeBy: t("13:45"),
        mustWakeBy: t("14:00"),
        ladder: [],
      },
    });
    expect("sleepEventId" in merged).toBe(false);
  });
});
