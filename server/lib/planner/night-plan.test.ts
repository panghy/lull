/**
 * LUL-121: the first plan made while a night is in progress. The night has its own row with
 * the morning wake, and nothing is planned before that morning: no bedtime, no nap.
 */
import { describe, expect, it } from "vitest";

import type { EventRow } from "../serialize";

import { referenceRow } from "./age";
import type { Night } from "./night";
import { morningWakeOf, nightPlanProblems, repairNightPlan, type NightPlanInput } from "./night-plan";
import type { PlanRow } from "./types";

/** A time on 8 December (or another day), in UTC, which is the family's zone here. */
const t = (hhmm: string, day = 8) => `2026-12-${String(day).padStart(2, "0")}T${hhmm}:00.000Z`;
const ZONE = "UTC";
const REFERENCE = { nightSleepHours: [10, 11.5] as [number, number] };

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

function planRow(id: string, kind: PlanRow["kind"], likely: string, extra: Partial<PlanRow> = {}): PlanRow {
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

const NIGHT: Night = { sleepEventId: "s1", startedAt: t("20:00", 7) };
const OPEN = [sleep("s1", t("20:00", 7))];
const WAKE = { canWakeFrom: t("06:00"), shouldWakeBy: t("06:45"), mustWakeBy: t("07:30"), ladder: [] };
const nightRow = (extra: Partial<PlanRow> = {}) =>
  planRow("bedtime", "bedtime", t("20:00", 7), { sleepEventId: "s1", gradient: WAKE, ...extra });
const DAY = [planRow("nap-1", "nap", t("08:30")), planRow("nap-2", "nap", t("11:45"))];

const input = (rows: PlanRow[], extra: Partial<NightPlanInput> = {}): NightPlanInput => ({
  rows,
  night: NIGHT,
  sleeps: OPEN,
  timeZone: ZONE,
  reference: REFERENCE,
  ...extra,
});

describe("nightPlanProblems", () => {
  it("finds nothing in a plan of the night: its row with the morning wake, then the day", () => {
    expect(nightPlanProblems(input([nightRow(), ...DAY]))).toEqual([]);
  });

  it("finds nothing when there is no night, or the night is over", () => {
    const asDay = [planRow("nap-0", "nap", t("03:50")), planRow("bedtime", "bedtime", t("04:45"))];
    expect(nightPlanProblems(input(asDay, { night: null }))).toEqual([]);
    expect(nightPlanProblems(input(asDay, { night: { ...NIGHT, endedAt: t("03:05") } }))).toEqual([]);
  });

  it("names a nap before the morning wake", () => {
    const problems = nightPlanProblems(input([nightRow(), planRow("nap-0", "nap", t("03:50")), ...DAY]));
    expect(problems.map((p) => [p.kind, p.rowId])).toEqual([["sleep_before_morning", "nap-0"]]);
    expect(problems[0]!.detail).toBe(
      "The night is in progress: it began at 20:00 and the morning wake is around 6:45. nap-0 at " +
        "3:50 is before that morning wake. Remove nap-0: no nap is planned in the night.",
    );
  });

  it("names a bedtime that has not started, before the morning wake", () => {
    const problems = nightPlanProblems(
      input([nightRow(), planRow("bedtime-2", "bedtime", t("04:45")), ...DAY]),
    );
    expect(problems.map((p) => [p.kind, p.rowId])).toEqual([["sleep_before_morning", "bedtime-2"]]);
    expect(problems[0]!.detail).toContain(
      "Remove bedtime-2: the night has begun, so no bedtime is planned before the morning wake.",
    );
  });

  it("measures to 5:00 when the night's row has no morning wake yet", () => {
    const bare = nightRow({ gradient: undefined });
    expect(nightPlanProblems(input([bare, planRow("nap-0", "nap", t("04:50"))])).map((p) => p.rowId)).toEqual(["nap-0"]);
    expect(nightPlanProblems(input([bare, planRow("nap-1", "nap", t("05:10"))]))).toEqual([]);
  });

  it("asks for the night's own row when the plan has none", () => {
    const problems = nightPlanProblems(input(DAY));
    expect(problems.map((p) => p.kind)).toEqual(["night_row"]);
    expect(problems[0]!.detail).toBe(
      "The night is in progress: the baby has been asleep since 20:00 (sleep event id s1), but " +
        "the plan has no row for this night. Send a bedtime row with sleepEventId s1, and give it " +
        "canWakeFrom, shouldWakeBy and mustWakeBy for the morning wake with set_sleep_gradient.",
    );
  });

  it("says so for a baby who is awake in the night", () => {
    const awake = input(DAY, { sleeps: [sleep("s1", t("20:00", 7), t("03:05"))] });
    expect(nightPlanProblems(awake)[0]!.detail).toContain(
      "The night is in progress: it began at 20:00 (sleep event id s1) and the baby is awake in the night",
    );
  });

  it("takes a row tied to a later sleep of the same night for the night's row", () => {
    const sleeps = [sleep("s1", t("20:00", 7), t("03:05")), sleep("s2", t("04:27"))];
    const row = nightRow({ sleepEventId: "s2" });
    expect(nightPlanProblems(input([row, ...DAY], { sleeps }))).toEqual([]);
  });

  it("leaves the rows of the day before the night alone", () => {
    const yesterday = planRow("nap-3", "nap", t("15:00", 7));
    expect(nightPlanProblems(input([yesterday, nightRow(), ...DAY]))).toEqual([]);
  });
});

describe("repairNightPlan", () => {
  it("returns the rows themselves when nothing is wrong", () => {
    const rows = [nightRow(), ...DAY];
    const fixed = repairNightPlan(input(rows));
    expect(fixed.rows).toBe(rows);
    expect(fixed.repairs).toEqual([]);
    expect(fixed.lineStale).toBe(false);
  });

  it("drops a nap before the morning wake and keeps the day", () => {
    const fixed = repairNightPlan(input([nightRow(), planRow("nap-0", "nap", t("03:50")), ...DAY]));
    expect(fixed.rows.map((r) => r.id)).toEqual(["bedtime", "nap-1", "nap-2"]);
    expect(fixed.repairs).toEqual(["dropped nap-0"]);
    expect(fixed.lineStale).toBe(true);
  });

  it("makes a bedtime planned for tonight the night in progress", () => {
    const tonight = planRow("bedtime", "bedtime", t("04:45"), {
      why: "Bedtime tonight.",
      gradient: { cueFrom: t("04:30"), idealDown: t("04:45"), mustDownBy: t("05:00"), ladder: [] },
    });
    const fixed = repairNightPlan(input([planRow("nap-0", "nap", t("03:50")), tonight, ...DAY]));

    expect(fixed.rows.map((r) => r.id)).toEqual(["bedtime", "nap-1", "nap-2"]);
    const row = fixed.rows[0]!;
    expect(row).toMatchObject({
      kind: "bedtime",
      sleepEventId: "s1",
      earliest: t("20:00", 7),
      likely: t("20:00", 7),
      latest: t("20:00", 7),
      why: "Down for the night.",
    });
    // The put-down zone is over; the morning is the server's estimate: no wake prompt comes
    // from it (only canWakeFrom).
    expect(row.gradient).toEqual({ canWakeFrom: t("06:00"), ladder: [] });
    expect(fixed.repairs).toEqual(["tied bedtime to the night", "morning wake estimated", "dropped nap-0"]);
    expect(fixed.lineStale).toBe(true);
  });

  it("adds the night's row when the plan holds only the day after it", () => {
    const next = planRow("bedtime", "bedtime", t("19:15"));
    const fixed = repairNightPlan(input([...DAY, next]));

    expect(fixed.rows.map((r) => r.id)).toEqual(["bedtime-night", "nap-1", "nap-2", "bedtime"]);
    expect(fixed.rows[0]).toMatchObject({ kind: "bedtime", sleepEventId: "s1", likely: t("20:00", 7) });
    expect(fixed.rows[0]!.gradient).toEqual({ canWakeFrom: t("06:00"), ladder: [] });
    expect(fixed.rows[3]).toBe(next);
    expect(fixed.repairs).toEqual(["added the night's row", "morning wake estimated"]);
    // The model's line is about the day after the morning: it stands.
    expect(fixed.lineStale).toBe(false);
  });

  it("estimates a morning for a night's row that has none, and keeps the model's own", () => {
    const bare = repairNightPlan(input([nightRow({ gradient: undefined }), ...DAY]));
    expect(bare.rows[0]!.gradient).toEqual({ canWakeFrom: t("06:00"), ladder: [] });
    expect(bare.repairs).toEqual(["morning wake estimated"]);

    const own = { canWakeFrom: t("05:30"), ladder: [] };
    const kept = repairNightPlan(input([nightRow({ gradient: own }), ...DAY]));
    expect(kept.rows[0]!.gradient).toBe(own);
    expect(kept.repairs).toEqual([]);
  });

  it("ties the row to the sleep that began the night for a baby who is awake", () => {
    const sleeps = [sleep("s1", t("20:00", 7), t("03:05"))];
    const fixed = repairNightPlan(input([planRow("nap-0", "nap", t("04:40")), ...DAY], { sleeps }));
    expect(fixed.rows.map((r) => r.id)).toEqual(["bedtime", "nap-1", "nap-2"]);
    expect(fixed.rows[0]).toMatchObject({ sleepEventId: "s1", likely: t("20:00", 7) });
  });

  it("keeps one row for the night when the model tied its sleep to a nap row", () => {
    const asNap = planRow("nap-5", "nap", t("20:00", 7), { sleepEventId: "s1" });
    const fixed = repairNightPlan(input([asNap, ...DAY]));
    expect(fixed.rows.map((r) => [r.id, r.kind, r.sleepEventId])).toEqual([
      ["bedtime", "bedtime", "s1"],
      ["nap-1", "nap", undefined],
      ["nap-2", "nap", undefined],
    ]);
  });

  it("does nothing without an open night", () => {
    const rows = [planRow("nap-0", "nap", t("03:50")), planRow("bedtime", "bedtime", t("04:45"))];
    expect(repairNightPlan(input(rows, { night: null })).rows).toBe(rows);
  });
});

describe("morningWakeOf", () => {
  it("is the shortest usual night of the age, counted from the start of the night", () => {
    expect(morningWakeOf(new Date(t("20:00", 7)), ZONE, REFERENCE)).toEqual({ canWakeFrom: t("06:00") });
    expect(morningWakeOf(new Date(t("21:30", 7)), ZONE, { nightSleepHours: [8, 9.5] })).toEqual({
      canWakeFrom: t("05:30"),
    });
  });

  it("is never before 5:00", () => {
    // Down at 17:30: ten hours later is 3:30, which is not a morning.
    expect(morningWakeOf(new Date(t("17:30", 7)), ZONE, REFERENCE)).toEqual({ canWakeFrom: t("05:00") });
    // A night that began after midnight ends the same morning.
    expect(morningWakeOf(new Date(t("00:30")), ZONE, { nightSleepHours: [4, 6] })).toEqual({
      canWakeFrom: t("05:00"),
    });
  });

  it("sets no time that sends a wake prompt, and uses 10 hours when the age is not known", () => {
    const morning = morningWakeOf(new Date(t("20:00", 7)), ZONE, null);
    expect(morning).toEqual({ canWakeFrom: t("06:00") });
    expect(Object.keys(morning)).toEqual(["canWakeFrom"]);
  });
});

// The review of round 1: with the real reference rows a night that began late got a morning
// far into the day (14 weeks from 23:00: 9:00; from 1:00: 11:00; 2 weeks from 0:30: 8:30).
describe("the server's morning for a night that began late (LUL-121, real reference rows)", () => {
  const AGES = [
    { name: "2 weeks", days: 14 },
    { name: "14 weeks", days: 98 },
  ];
  // [start of the night, day of December]: the morning is always the 8th.
  const STARTS: [string, number][] = [
    ["22:20", 7],
    ["23:00", 7],
    ["00:30", 8],
    ["03:00", 8],
  ];

  for (const age of AGES) {
    for (const [start, day] of STARTS) {
      it(`${age.name}, down at ${start}: the morning is not after 6:00`, () => {
        const reference = referenceRow(age.days);
        expect(morningWakeOf(new Date(t(start, day)), ZONE, reference)).toEqual({ canWakeFrom: t("06:00") });
      });

      it(`${age.name}, down at ${start}: the day's first naps are kept, and only a sleep before 5:00 goes`, () => {
        const reference = referenceRow(age.days);
        const night: Night = { sleepEventId: "s1", startedAt: t(start, day) };
        const rows = [
          planRow("nap-0", "nap", t("04:10")),
          planRow("nap-1", "nap", t("05:30")),
          planRow("nap-2", "nap", t("07:30")),
          planRow("nap-3", "nap", t("08:30")),
        ];
        const fixed = repairNightPlan(input(rows, { night, sleeps: [sleep("s1", t(start, day))], reference }));

        expect(fixed.rows.map((r) => r.id)).toEqual(["bedtime", "nap-1", "nap-2", "nap-3"]);
        expect(fixed.rows[0]!.gradient).toEqual({ canWakeFrom: t("06:00"), ladder: [] });
        expect(fixed.repairs).toEqual(["added the night's row", "morning wake estimated", "dropped nap-0"]);
      });
    }
  }

  it("is still the shortest usual night when that ends between 5:00 and 6:00", () => {
    expect(morningWakeOf(new Date(t("21:30", 7)), ZONE, referenceRow(14))).toEqual({ canWakeFrom: t("05:30") });
    expect(morningWakeOf(new Date(t("17:30", 7)), ZONE, referenceRow(98))).toEqual({ canWakeFrom: t("05:00") });
  });

  it("a morning the model gave is still the cut-off: a nap before it goes", () => {
    const fixed = repairNightPlan(input([nightRow(), planRow("nap-0", "nap", t("05:30")), ...DAY]));
    expect(fixed.rows.map((r) => r.id)).toEqual(["bedtime", "nap-1", "nap-2"]);
  });
});
