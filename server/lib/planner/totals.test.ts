import { describe, expect, it } from "vitest";

import type { EventRow } from "../serialize";

import { referenceRow } from "./age";
import type { Night } from "./night";
import { computePlanTotals } from "./totals";
import type { PlanRow } from "./types";

const NY = "America/New_York";
const LA = "America/Los_Angeles";

let counter = 0;
function ev(
  type: EventRow["type"],
  startIso: string,
  endIso: string | null = null,
  payload: Record<string, unknown> = {},
  overrides: Partial<EventRow> = {},
): EventRow {
  counter += 1;
  const start = new Date(startIso);
  return {
    id: overrides.id ?? `00000000-0000-4000-8000-${String(counter).padStart(12, "0")}`,
    babyId: "baby-1",
    type,
    startAt: start,
    endAt: endIso ? new Date(endIso) : null,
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
    ...overrides,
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
    earliest: extra.earliest ?? new Date(at - 15 * 60_000).toISOString(),
    likely: new Date(at).toISOString(),
    latest: extra.latest ?? new Date(at + 15 * 60_000).toISOString(),
    ...extra,
  };
}

describe("computePlanTotals", () => {
  describe("Scenario 1: Midnight clipping (calendarDay)", () => {
    it("splits last night's sleep and tonight's planned overnight sleep accurately across local midnight", () => {
      // Dec 8 in America/New_York (UTC-5).
      const now = new Date("2026-12-08T14:00:00-05:00");
      const lastNight = ev("sleep", "2026-12-07T20:00:00-05:00", "2026-12-08T06:15:00-05:00");
      const bedtime = planRow("bedtime", "bedtime", "2026-12-08T20:00:00-05:00", {
        durationMin: 630, // 20:00 -> 06:30 next morning (240 min today + 390 min tomorrow)
      });

      const totals = computePlanTotals({
        events: [lastNight],
        rows: [bedtime],
        now,
        timeZone: NY,
      });

      expect(totals.calendarDay.date).toBe("2026-12-08");
      // Last night 00:00 -> 06:15 = 375 min logged; tonight 20:00 -> 00:00 = 240 min planned.
      expect(totals.calendarDay.sleep.nightMin).toEqual({
        logged: 375,
        planned: 240,
        projected: 615,
      });
      expect(totals.calendarDay.sleep.totalMin).toEqual({
        logged: 375,
        planned: 240,
        projected: 615,
      });

      // Tomorrow's calendar day view sees the 390 min portion (00:00 -> 06:30) if evaluated after midnight.
      const nightOpen: Night = {
        sleepEventId: "night-open-id",
        startedAt: new Date("2026-12-08T20:00:00-05:00").toISOString(),
      };
      const tonightLogged = ev(
        "sleep",
        "2026-12-08T20:00:00-05:00",
        "2026-12-09T06:30:00-05:00",
        {},
        { id: "night-open-id" },
      );
      const nextDayTotals = computePlanTotals({
        events: [tonightLogged],
        rows: [],
        now: new Date("2026-12-09T07:00:00-05:00"),
        timeZone: NY,
        night: { ...nightOpen, endedAt: new Date("2026-12-09T06:30:00-05:00").toISOString() },
      });
      expect(nextDayTotals.calendarDay.date).toBe("2026-12-09");
      expect(nextDayTotals.calendarDay.sleep.nightMin).toEqual({
        logged: 390,
        planned: 0,
        projected: 390,
      });

      // Meanwhile dayAndNight on Dec 8 sees full tonight (630 min) and NOT last night (0 logged).
      expect(totals.dayAndNight.nightSleep).toEqual({
        bedtimeAt: "2026-12-08T20:00:00-05:00",
        expectedWakeAt: "2026-12-09T06:30:00-05:00",
        loggedMin: 0,
        plannedMin: 630,
        projectedMin: 630,
      });
      expect(totals.estimated).toBe(false);
      expect(totals.unknownDurationCount).toBe(0);
      expect(totals.rowsMissingDuration).toEqual([]);
    });
  });

  describe("Scenario 2: DST transitions (America/Los_Angeles)", () => {
    it("computes exact elapsed minutes on spring-forward (23h day) with zero off-by-60m drift", () => {
      // 2026-03-08 is US spring-forward (02:00 PST jumps to 03:00 PDT).
      // Sleep 2026-03-07 20:00 PST (-08:00) -> 2026-03-08 06:30 PDT (-07:00)
      // Midnight on 2026-03-08 is 00:00 PST (08:00Z); 06:30 PDT is 13:30Z -> 330 min (5h30m, NOT 390m).
      const now = new Date("2026-03-08T10:00:00-07:00");
      const springNight = ev("sleep", "2026-03-07T20:00:00-08:00", "2026-03-08T06:30:00-07:00");
      const nap1 = ev("sleep", "2026-03-08T08:30:00-07:00", "2026-03-08T09:45:00-07:00"); // 75 min
      const bedtime = planRow("bedtime", "bedtime", "2026-03-08T19:30:00-07:00", {
        durationMin: 660, // 19:30 PDT -> 06:30 PDT next morning (270 min today)
      });

      const totals = computePlanTotals({
        events: [springNight, nap1],
        rows: [bedtime],
        now,
        timeZone: LA,
      });

      expect(totals.calendarDay.date).toBe("2026-03-08");
      expect(totals.calendarDay.sleep.nightMin).toEqual({
        logged: 330,
        planned: 270,
        projected: 600,
      });
      expect(totals.calendarDay.sleep.naps).toEqual({
        loggedCount: 1,
        plannedCount: 0,
        projectedCount: 1,
        loggedMin: 75,
        plannedMin: 0,
        projectedMin: 75,
      });
      expect(totals.calendarDay.sleep.totalMin).toEqual({
        logged: 405,
        planned: 270,
        projected: 675,
      });
    });

    it("computes exact elapsed minutes on fall-back (25h day) with zero off-by-60m drift", () => {
      // 2026-11-01 is US fall-back (02:00 PDT falls back to 01:00 PST).
      // Sleep 2026-10-31 20:00 PDT (-07:00) -> 2026-11-01 06:30 PST (-08:00)
      // Midnight on 2026-11-01 is 00:00 PDT (07:00Z); 06:30 PST is 14:30Z -> 450 min (7h30m, NOT 390m).
      const now = new Date("2026-11-01T10:00:00-08:00");
      const fallNight = ev("sleep", "2026-10-31T20:00:00-07:00", "2026-11-01T06:30:00-08:00");
      const bedtime = planRow("bedtime", "bedtime", "2026-11-01T19:30:00-08:00", {
        durationMin: 660, // 270 min today before midnight
      });

      const totals = computePlanTotals({
        events: [fallNight],
        rows: [bedtime],
        now,
        timeZone: LA,
      });

      expect(totals.calendarDay.date).toBe("2026-11-01");
      expect(totals.calendarDay.sleep.nightMin).toEqual({
        logged: 450,
        planned: 270,
        projected: 720,
      });
    });

    it("clips planned overnight sleep crossing fall-back DST transition accurately", () => {
      // Planning on 2026-10-31 evening: bedtime 20:00 PDT -> shouldWakeBy 06:30 PST next morning = 690 min total,
      // of which 240 min fall on 2026-10-31 before midnight PDT.
      const now = new Date("2026-10-31T16:00:00-07:00");
      const bedtime = planRow("bedtime", "bedtime", "2026-10-31T20:00:00-07:00", {
        gradient: {
          shouldWakeBy: new Date("2026-11-01T06:30:00-08:00").toISOString(),
          ladder: [],
        },
      });

      const totals = computePlanTotals({
        events: [],
        rows: [bedtime],
        now,
        timeZone: LA,
      });

      expect(totals.calendarDay.sleep.nightMin.planned).toBe(240);
      expect(totals.dayAndNight.nightSleep.plannedMin).toBe(690);
    });
  });

  describe("Scenario 3: In-progress / open nap deduplication", () => {
    it("splits open nap into elapsed logged and remaining planned without double-counting", () => {
      const now = new Date("2026-12-08T13:30:00-05:00");
      const lastNight = ev("sleep", "2026-12-07T19:30:00-05:00", "2026-12-08T07:00:00-05:00");
      const openNap = ev("sleep", "2026-12-08T13:00:00-05:00", null); // started 30m ago
      const napRow = planRow("nap-1", "nap", "2026-12-08T12:55:00-05:00", {
        sleepEventId: openNap.id,
        gradient: {
          canWakeFrom: new Date("2026-12-08T13:45:00-05:00").toISOString(),
          shouldWakeBy: new Date("2026-12-08T14:15:00-05:00").toISOString(), // 45m from now
          ladder: [],
        },
      });

      const totals = computePlanTotals({
        events: [lastNight, openNap],
        rows: [napRow],
        now,
        timeZone: NY,
      });

      const expectedNaps = {
        loggedCount: 1,
        plannedCount: 0,
        projectedCount: 1,
        loggedMin: 30,
        plannedMin: 45,
        projectedMin: 75,
      };
      expect(totals.calendarDay.sleep.naps).toEqual(expectedNaps);
      expect(totals.dayAndNight.naps).toEqual(expectedNaps);
      expect(totals.estimated).toBe(false);
    });

    it("clamps remaining planned minutes to 0 when open nap has already passed shouldWakeBy", () => {
      const now = new Date("2026-12-08T14:30:00-05:00");
      const openNap = ev("sleep", "2026-12-08T13:00:00-05:00", null); // 90m elapsed
      const napRow = planRow("nap-1", "nap", "2026-12-08T13:00:00-05:00", {
        sleepEventId: openNap.id,
        gradient: {
          shouldWakeBy: new Date("2026-12-08T14:15:00-05:00").toISOString(), // 15m ago
          ladder: [],
        },
      });

      const totals = computePlanTotals({
        events: [openNap],
        rows: [napRow],
        now,
        timeZone: NY,
      });

      expect(totals.dayAndNight.naps).toEqual({
        loggedCount: 1,
        plannedCount: 0,
        projectedCount: 1,
        loggedMin: 90,
        plannedMin: 0,
        projectedMin: 90,
      });
    });

    it("never double-counts a planned row already matched to a finished sleepEventId", () => {
      const now = new Date("2026-12-08T11:00:00-05:00");
      const finishedNap = ev("sleep", "2026-12-08T09:00:00-05:00", "2026-12-08T10:00:00-05:00");
      const staleLinkedRow = planRow("nap-1", "nap", "2026-12-08T09:00:00-05:00", {
        sleepEventId: finishedNap.id,
        durationMin: 60,
      });

      const totals = computePlanTotals({
        events: [finishedNap],
        rows: [staleLinkedRow],
        now,
        timeZone: NY,
      });

      expect(totals.dayAndNight.naps).toEqual({
        loggedCount: 1,
        plannedCount: 0,
        projectedCount: 1,
        loggedMin: 60,
        plannedMin: 0,
        projectedMin: 60,
      });
    });
  });

  describe("Scenario 4: Full day + night projection", () => {
    it("computes exact dayAndNight naps, nightSleep, and totalSleepMin from 2 logged naps + 1 planned nap + bedtime", () => {
      const now = new Date("2026-12-08T14:30:00-05:00");
      const lastNight = ev("sleep", "2026-12-07T19:30:00-05:00", "2026-12-08T06:30:00-05:00");
      const nap1 = ev("sleep", "2026-12-08T08:30:00-05:00", "2026-12-08T09:45:00-05:00"); // 75 min
      const nap2 = ev("sleep", "2026-12-08T12:00:00-05:00", "2026-12-08T13:30:00-05:00"); // 90 min
      const nap3 = planRow("nap-3", "nap", "2026-12-08T16:00:00-05:00", { durationMin: 60 });
      const bedtime = planRow("bedtime", "bedtime", "2026-12-08T19:30:00-05:00", {
        durationMin: 660, // 11h -> 06:30 next morning
      });

      const totals = computePlanTotals({
        events: [lastNight, nap1, nap2],
        rows: [nap3, bedtime],
        now,
        timeZone: NY,
      });

      expect(totals.dayAndNight.naps).toEqual({
        loggedCount: 2,
        plannedCount: 1,
        projectedCount: 3,
        loggedMin: 165,
        plannedMin: 60,
        projectedMin: 225,
      });
      expect(totals.dayAndNight.nightSleep).toEqual({
        bedtimeAt: "2026-12-08T19:30:00-05:00",
        expectedWakeAt: "2026-12-09T06:30:00-05:00",
        loggedMin: 0,
        plannedMin: 660,
        projectedMin: 660,
      });
      expect(totals.dayAndNight.totalSleepMin).toEqual({
        logged: 165,
        planned: 720,
        projected: 885,
      });
      expect(totals.estimated).toBe(false);
    });

    it("respects modelTies when classifying evening sleep as nap vs bedtime", () => {
      const now = new Date("2026-12-08T19:00:00-05:00");
      const lastNight = ev("sleep", "2026-12-07T19:30:00-05:00", "2026-12-08T07:00:00-05:00");
      // Late catnap starting at 18:10 (after NIGHT_STARTS_HOUR=18), tied to nap-4 by the model.
      const lateCatnap = ev("sleep", "2026-12-08T18:10:00-05:00", "2026-12-08T18:40:00-05:00");
      const bedtime = planRow("bedtime", "bedtime", "2026-12-08T20:30:00-05:00", {
        durationMin: 630,
      });
      const modelTies = new Map<string, PlanRow["kind"]>([[lateCatnap.id, "nap"]]);

      const totals = computePlanTotals({
        events: [lastNight, lateCatnap],
        rows: [bedtime],
        now,
        timeZone: NY,
        modelTies,
      });

      expect(totals.dayAndNight.naps).toEqual({
        loggedCount: 1,
        plannedCount: 0,
        projectedCount: 1,
        loggedMin: 30,
        plannedMin: 0,
        projectedMin: 30,
      });
      expect(totals.dayAndNight.nightSleep.loggedMin).toBe(0);
      expect(totals.dayAndNight.nightSleep.plannedMin).toBe(630);
    });
  });

  describe("Scenario 5: Feeds, mixed feeding, deleted & past-unstarted exclusions", () => {
    it("sums logged bottle/breast feeds + planned feeds + dream feed while excluding deleted, short failed starts, and stale unstarted rows", () => {
      const now = new Date("2026-12-08T15:00:00-05:00");
      const lastNight = ev("sleep", "2026-12-07T19:30:00-05:00", "2026-12-08T06:30:00-05:00");
      // Failed nap attempt (< 20 min) must be excluded.
      const failedAttempt = ev("sleep", "2026-12-08T08:30:00-05:00", "2026-12-08T08:42:00-05:00");
      // Deleted nap & deleted bottle must be excluded.
      const deletedNap = ev(
        "sleep",
        "2026-12-08T09:00:00-05:00",
        "2026-12-08T10:00:00-05:00",
        {},
        { deletedAt: new Date("2026-12-08T10:05:00-05:00") },
      );
      const deletedBottle = ev(
        "feed_bottle",
        "2026-12-08T09:30:00-05:00",
        null,
        { takenMl: 150 },
        { deletedAt: new Date("2026-12-08T09:35:00-05:00") },
      );
      // Night feed at 02:30 (in calendarDay, BEFORE dayStart 06:30 so excluded from dayAndNight).
      const nightBottle = ev("feed_bottle", "2026-12-08T02:30:00-05:00", null, { takenMl: 100 });
      // Daytime feeds since dayStart (06:30).
      const bottle1 = ev("feed_bottle", "2026-12-08T07:00:00-05:00", null, { takenMl: 120 });
      const breast1 = ev("feed_breast", "2026-12-08T11:00:00-05:00", "2026-12-08T11:25:00-05:00", {
        sides: ["left", "right"],
      }); // 25 min

      const rows: PlanRow[] = [
        // Stale past unstarted nap & feed (latest < now, not dueNow) -> EXCLUDED!
        planRow("nap-stale", "nap", "2026-12-08T13:00:00-05:00", {
          earliest: "2026-12-08T12:45:00-05:00",
          latest: "2026-12-08T13:15:00-05:00",
          durationMin: 60,
        }),
        planRow("feed-stale", "feed", "2026-12-08T13:30:00-05:00", {
          earliest: "2026-12-08T13:15:00-05:00",
          latest: "2026-12-08T13:45:00-05:00",
          method: "bottle",
          volumeMl: { min: 110, max: 140 },
        }),
        // Active overdue dueNow feed (even if latest < now) -> INCLUDED!
        planRow("feed-due", "feed", "2026-12-08T14:30:00-05:00", {
          earliest: "2026-12-08T14:15:00-05:00",
          latest: "2026-12-08T14:45:00-05:00",
          method: "bottle",
          volumeMl: { min: 100, max: 130 },
          dueNow: true,
        }),
        // Upcoming breast feed today.
        planRow("feed-pm", "feed", "2026-12-08T18:30:00-05:00", {
          method: "breast",
        }),
        // Dream feed tonight (22:30 today) with volumeMl and no method.
        planRow("dream-feed", "dream_feed", "2026-12-08T22:30:00-05:00", {
          volumeMl: { min: 90, max: 120 },
        }),
        // Planned overnight feed tomorrow morning at 03:00 (in dayAndNight, NOT in today's calendarDay).
        planRow("feed-n1", "feed", "2026-12-09T03:00:00-05:00", {
          method: "bottle",
          volumeMl: { min: 80, max: 110 },
        }),
      ];

      const totals = computePlanTotals({
        events: [lastNight, failedAttempt, deletedNap, deletedBottle, nightBottle, bottle1, breast1],
        rows,
        now,
        timeZone: NY,
      });

      // Failed attempt & deleted nap & stale planned nap are all excluded.
      expect(totals.calendarDay.sleep.naps).toEqual({
        loggedCount: 0,
        plannedCount: 0,
        projectedCount: 0,
        loggedMin: 0,
        plannedMin: 0,
        projectedMin: 0,
      });

      // calendarDay.feeds: logged = nightBottle(100) + bottle1(120) + breast1(25m) = 3 feeds
      // planned today = feed-due(100-130) + feed-pm(breast) + dream-feed(90-120) = 3 feeds
      expect(totals.calendarDay.feeds).toEqual({
        loggedCount: 3,
        plannedCount: 3,
        projectedCount: 6,
        bottle: {
          loggedCount: 2,
          plannedCount: 2,
          loggedMl: 220,
          plannedMlRange: { min: 190, max: 250 },
          projectedMlRange: { min: 410, max: 470 },
        },
        breast: {
          loggedCount: 1,
          plannedCount: 1,
          loggedMin: 25,
        },
      });

      // dayAndNight.feeds: logged since 06:30 = bottle1(120) + breast1(25m) = 2 feeds
      // planned through tomorrow morning = feed-due(100-130) + feed-pm(breast) + dream-feed(90-120) + feed-n1(80-110) = 4 feeds
      expect(totals.dayAndNight.feeds).toEqual({
        loggedCount: 2,
        plannedCount: 4,
        projectedCount: 6,
        bottle: {
          loggedCount: 1,
          plannedCount: 3,
          loggedMl: 120,
          plannedMlRange: { min: 270, max: 360 },
          projectedMlRange: { min: 390, max: 480 },
        },
        breast: {
          loggedCount: 1,
          plannedCount: 1,
          loggedMin: 25,
        },
      });
    });
  });

  describe("Scenario 6: Missing duration honesty & end-time priority", () => {
    it("marks estimated=true, unknownDurationCount=1, rowsMissingDuration=['nap-2'] without fabricating minutes", () => {
      const now = new Date("2026-12-08T11:00:00-05:00");
      const nap1 = ev("sleep", "2026-12-08T08:30:00-05:00", "2026-12-08T09:30:00-05:00"); // 60m
      const nap2 = planRow("nap-2", "nap", "2026-12-08T13:00:00-05:00"); // no gradient, no durationMin, no hardLimit
      const bedtime = planRow("bedtime", "bedtime", "2026-12-08T19:30:00-05:00", {
        durationMin: 660,
      });

      const totals = computePlanTotals({
        events: [nap1],
        rows: [nap2, bedtime],
        now,
        timeZone: NY,
      });

      expect(totals.estimated).toBe(true);
      expect(totals.unknownDurationCount).toBe(1);
      expect(totals.rowsMissingDuration).toEqual(["nap-2"]);
      // Planned count still reflects nap-2, plannedMin does NOT invent bogus minutes.
      expect(totals.dayAndNight.naps).toEqual({
        loggedCount: 1,
        plannedCount: 1,
        projectedCount: 2,
        loggedMin: 60,
        plannedMin: 0,
        projectedMin: 60,
      });
      expect(totals.dayAndNight.nightSleep.plannedMin).toBe(660);
    });

    it("resolves planned sleep end-time in strict priority: shouldWakeBy > canWakeFrom > durationMin > hardLimit", () => {
      const now = new Date("2026-12-08T08:00:00-05:00");
      const rows: PlanRow[] = [
        // Priority 1: shouldWakeBy (90m) beats canWakeFrom (60m), durationMin (45m), hardLimit (30m).
        planRow("nap-1", "nap", "2026-12-08T09:00:00-05:00", {
          durationMin: 45,
          hardLimit: new Date("2026-12-08T09:30:00-05:00").toISOString(),
          gradient: {
            canWakeFrom: new Date("2026-12-08T10:00:00-05:00").toISOString(),
            shouldWakeBy: new Date("2026-12-08T10:30:00-05:00").toISOString(),
            ladder: [],
          },
        }),
        // Priority 2: canWakeFrom (75m) beats durationMin (45m) and hardLimit (30m).
        planRow("nap-2", "nap", "2026-12-08T12:00:00-05:00", {
          durationMin: 45,
          hardLimit: new Date("2026-12-08T12:30:00-05:00").toISOString(),
          gradient: {
            canWakeFrom: new Date("2026-12-08T13:15:00-05:00").toISOString(),
            ladder: [],
          },
        }),
        // Priority 3: durationMin (50m) beats hardLimit (30m).
        planRow("nap-3", "nap", "2026-12-08T15:00:00-05:00", {
          durationMin: 50,
          hardLimit: new Date("2026-12-08T15:30:00-05:00").toISOString(),
        }),
        // Priority 4: hardLimit (40m) used when nothing higher is set.
        planRow("nap-4", "nap", "2026-12-08T17:00:00-05:00", {
          hardLimit: new Date("2026-12-08T17:40:00-05:00").toISOString(),
        }),
      ];

      const totals = computePlanTotals({ events: [], rows, now, timeZone: NY });

      expect(totals.dayAndNight.naps).toEqual({
        loggedCount: 0,
        plannedCount: 4,
        projectedCount: 4,
        loggedMin: 0,
        plannedMin: 90 + 75 + 50 + 40,
        projectedMin: 255,
      });
      expect(totals.estimated).toBe(false);
      expect(totals.unknownDurationCount).toBe(0);
      expect(totals.rowsMissingDuration).toEqual([]);
    });
  });

  describe("PR #264 regression tests", () => {
    it("1. deduplicates planned feed, dueNow feed, and dream_feed rows already covered by a logged milk feed", () => {
      const now = new Date("2026-12-08T22:25:00-05:00");
      const lastNight = ev("sleep", "2026-12-07T19:30:00-05:00", "2026-12-08T06:30:00-05:00");
      // Logged bottle at 14:10 covers feed-2 (14:00..14:30) and overdue feed-due (13:45..14:15, dueNow).
      const afternoonBottle = ev("feed_bottle", "2026-12-08T14:10:00-05:00", null, { takenMl: 130 });
      // Logged bottle at 22:20 covers dream-feed (22:15..22:45).
      const dreamBottle = ev("feed_bottle", "2026-12-08T22:20:00-05:00", null, { takenMl: 110 });

      const rows: PlanRow[] = [
        planRow("feed-due", "feed", "2026-12-08T14:00:00-05:00", {
          earliest: "2026-12-08T13:45:00-05:00",
          latest: "2026-12-08T14:15:00-05:00",
          method: "bottle",
          volumeMl: { min: 100, max: 130 },
          dueNow: true,
        }),
        planRow("feed-2", "feed", "2026-12-08T14:15:00-05:00", {
          earliest: "2026-12-08T14:00:00-05:00",
          latest: "2026-12-08T14:30:00-05:00",
          method: "bottle",
          volumeMl: { min: 110, max: 140 },
        }),
        planRow("dream-feed", "dream_feed", "2026-12-08T22:30:00-05:00", {
          earliest: "2026-12-08T22:15:00-05:00",
          latest: "2026-12-08T22:45:00-05:00",
          volumeMl: { min: 90, max: 120 },
        }),
        // Future night feed at 03:00 tomorrow is NOT covered and must remain planned.
        planRow("feed-n1", "feed", "2026-12-09T03:00:00-05:00", {
          earliest: "2026-12-09T02:30:00-05:00",
          latest: "2026-12-09T03:30:00-05:00",
          method: "bottle",
          volumeMl: { min: 90, max: 120 },
        }),
      ];

      const totals = computePlanTotals({
        events: [lastNight, afternoonBottle, dreamBottle],
        rows,
        now,
        timeZone: NY,
      });

      // calendarDay: 2 logged bottles (240 ml), 0 planned today (all 3 today rows covered!).
      expect(totals.calendarDay.feeds).toEqual({
        loggedCount: 2,
        plannedCount: 0,
        projectedCount: 2,
        bottle: {
          loggedCount: 2,
          plannedCount: 0,
          loggedMl: 240,
          plannedMlRange: { min: 0, max: 0 },
          projectedMlRange: { min: 240, max: 240 },
        },
        breast: {
          loggedCount: 0,
          plannedCount: 0,
          loggedMin: 0,
        },
      });

      // dayAndNight: 2 logged bottles (240 ml) + only feed-n1 (90-120 ml) planned.
      expect(totals.dayAndNight.feeds).toEqual({
        loggedCount: 2,
        plannedCount: 1,
        projectedCount: 3,
        bottle: {
          loggedCount: 2,
          plannedCount: 1,
          loggedMl: 240,
          plannedMlRange: { min: 90, max: 120 },
          projectedMlRange: { min: 330, max: 360 },
        },
        breast: {
          loggedCount: 0,
          plannedCount: 0,
          loggedMin: 0,
        },
      });
    });

    it("2. preserves remaining nightSleep.plannedMin and expectedWakeAt across multi-segment open nights (awake waking & resumed segment)", () => {
      const sBed1 = ev("sleep", "2026-12-08T20:00:00-05:00", "2026-12-09T01:00:00-05:00"); // 300m
      const openNight: Night = {
        sleepEventId: sBed1.id,
        startedAt: sBed1.startAt.toISOString(),
      };

      // Case A: Awake at 01:15 after s-bed-1 finished; bedtime row still linked to s-bed-1.
      const bedtimeLinkedToFirst = planRow("bedtime", "bedtime", "2026-12-08T20:00:00-05:00", {
        sleepEventId: sBed1.id,
        gradient: {
          shouldWakeBy: new Date("2026-12-09T06:30:00-05:00").toISOString(),
          ladder: [],
        },
      });
      const awakeTotals = computePlanTotals({
        events: [sBed1],
        rows: [bedtimeLinkedToFirst],
        now: new Date("2026-12-09T01:15:00-05:00"),
        timeZone: NY,
        night: openNight,
      });
      expect(awakeTotals.dayAndNight.nightSleep).toEqual({
        bedtimeAt: "2026-12-08T20:00:00-05:00",
        expectedWakeAt: "2026-12-09T06:30:00-05:00",
        loggedMin: 300,
        plannedMin: 315, // 01:15 -> 06:30
        projectedMin: 615,
      });
      expect(awakeTotals.calendarDay.sleep.nightMin).toEqual({
        logged: 60, // 00:00 -> 01:00 on Dec 9
        planned: 315, // 01:15 -> 06:30 on Dec 9
        projected: 375,
      });

      // Case B: Unlinked bedtime row during waking (latest 20:15 < now 01:15).
      const bedtimeUnlinked = planRow("bedtime", "bedtime", "2026-12-08T20:00:00-05:00", {
        durationMin: 630, // 20:00 + 10h30m = 06:30
      });
      const unlinkedTotals = computePlanTotals({
        events: [sBed1],
        rows: [bedtimeUnlinked],
        now: new Date("2026-12-09T01:15:00-05:00"),
        timeZone: NY,
        night: openNight,
      });
      expect(unlinkedTotals.dayAndNight.nightSleep).toEqual({
        bedtimeAt: "2026-12-08T20:00:00-05:00",
        expectedWakeAt: "2026-12-09T06:30:00-05:00",
        loggedMin: 300,
        plannedMin: 315,
        projectedMin: 615,
      });

      // Case C: Resumed night sleep s-bed-2 (01:25 -> open at 01:55), bedtime linked to s-bed-2
      // with durationMin: 630 -> must anchor at night.startedAt (20:00 -> 06:30), NOT 01:25 + 630m!
      const sBed2 = ev("sleep", "2026-12-09T01:25:00-05:00", null); // 30m elapsed at 01:55
      const bedtimeLinkedToSecond = planRow("bedtime", "bedtime", "2026-12-08T20:00:00-05:00", {
        sleepEventId: sBed2.id,
        durationMin: 630,
      });
      const resumedTotals = computePlanTotals({
        events: [sBed1, sBed2],
        rows: [bedtimeLinkedToSecond],
        now: new Date("2026-12-09T01:55:00-05:00"),
        timeZone: NY,
        night: openNight,
      });
      expect(resumedTotals.dayAndNight.nightSleep).toEqual({
        bedtimeAt: "2026-12-08T20:00:00-05:00",
        expectedWakeAt: "2026-12-09T06:30:00-05:00",
        loggedMin: 330, // 300 + 30
        plannedMin: 275, // 01:55 -> 06:30
        projectedMin: 605,
      });
    });

    it("3. retains prior daytime naps, daytime feeds, and evening dream feed in dayAndNight after midnight (>18h past morning wake)", () => {
      // Woke Dec 8 06:30 -> now is Dec 9 01:30 (19h later, so dayState(now).dayStart === null!).
      const now = new Date("2026-12-09T01:30:00-05:00");
      const prevNight = ev("sleep", "2026-12-07T19:30:00-05:00", "2026-12-08T06:30:00-05:00");
      const nap1 = ev("sleep", "2026-12-08T09:00:00-05:00", "2026-12-08T10:15:00-05:00"); // 75m
      const nap2 = ev("sleep", "2026-12-08T13:00:00-05:00", "2026-12-08T14:30:00-05:00"); // 90m
      const dayBottle = ev("feed_bottle", "2026-12-08T11:00:00-05:00", null, { takenMl: 140 });
      const tonightSleep = ev("sleep", "2026-12-08T19:30:00-05:00", null); // 360m elapsed at 01:30
      const dreamFeed = ev("feed_bottle", "2026-12-08T22:30:00-05:00", null, { takenMl: 120 });

      const openNight: Night = {
        sleepEventId: tonightSleep.id,
        startedAt: tonightSleep.startAt.toISOString(),
      };
      const bedtime = planRow("bedtime", "bedtime", "2026-12-08T19:30:00-05:00", {
        sleepEventId: tonightSleep.id,
        durationMin: 660, // 19:30 -> 06:30
      });

      const totals = computePlanTotals({
        events: [prevNight, nap1, nap2, dayBottle, tonightSleep, dreamFeed],
        rows: [bedtime],
        now,
        timeZone: NY,
        night: openNight,
      });

      expect(totals.dayAndNight.naps).toEqual({
        loggedCount: 2,
        plannedCount: 0,
        projectedCount: 2,
        loggedMin: 165,
        plannedMin: 0,
        projectedMin: 165,
      });
      expect(totals.dayAndNight.nightSleep).toEqual({
        bedtimeAt: "2026-12-08T19:30:00-05:00",
        expectedWakeAt: "2026-12-09T06:30:00-05:00",
        loggedMin: 360,
        plannedMin: 300, // 01:30 -> 06:30
        projectedMin: 660,
      });
      expect(totals.dayAndNight.feeds.bottle).toEqual({
        loggedCount: 2,
        plannedCount: 0,
        loggedMl: 260, // dayBottle(140) + dreamFeed(120)
        plannedMlRange: { min: 0, max: 0 },
        projectedMlRange: { min: 260, max: 260 },
      });
    });

    it("4. deduplicates an early unlinked openSleep started before row.earliest (now < earliest)", () => {
      const now = new Date("2026-12-08T13:20:00-05:00");
      const openNap = ev("sleep", "2026-12-08T13:10:00-05:00", null); // 10m elapsed, started before 13:30 earliest
      const nap2 = planRow("nap-2", "nap", "2026-12-08T13:45:00-05:00", {
        earliest: "2026-12-08T13:30:00-05:00",
        latest: "2026-12-08T14:00:00-05:00",
        durationMin: 60, // anchored at openNap.startAt 13:10 -> 14:10 (50m remaining)
      });

      const totals = computePlanTotals({
        events: [openNap],
        rows: [nap2],
        now,
        timeZone: NY,
      });

      expect(totals.dayAndNight.naps).toEqual({
        loggedCount: 1,
        plannedCount: 0,
        projectedCount: 1,
        loggedMin: 10,
        plannedMin: 50,
        projectedMin: 60,
      });
      expect(totals.calendarDay.sleep.naps).toEqual({
        loggedCount: 1,
        plannedCount: 0,
        projectedCount: 1,
        loggedMin: 10,
        plannedMin: 50,
        projectedMin: 60,
      });
    });

    it("5. classifies a finished evening catnap (>= 18:00) as a nap on later turns via nightRuledOut or plannedRow.kind", () => {
      const now = new Date("2026-12-08T19:10:00-05:00");
      const lastNight = ev("sleep", "2026-12-07T19:30:00-05:00", "2026-12-08T06:30:00-05:00");
      const eveningCatnap = ev(
        "sleep",
        "2026-12-08T18:10:00-05:00",
        "2026-12-08T18:40:00-05:00",
        {},
        {
          plannedRow: planRow("nap-4", "nap", "2026-12-08T18:05:00-05:00"),
        },
      );
      const bedtime = planRow("bedtime", "bedtime", "2026-12-08T20:30:00-05:00", {
        durationMin: 630,
      });

      // Case A: via nightRuledOut (even without plannedRow).
      const viaRuledOut = computePlanTotals({
        events: [lastNight, { ...eveningCatnap, plannedRow: null }],
        rows: [bedtime],
        now,
        timeZone: NY,
        nightRuledOut: [eveningCatnap.id],
      });
      expect(viaRuledOut.dayAndNight.naps).toEqual({
        loggedCount: 1,
        plannedCount: 0,
        projectedCount: 1,
        loggedMin: 30,
        plannedMin: 0,
        projectedMin: 30,
      });
      expect(viaRuledOut.dayAndNight.nightSleep).toEqual({
        bedtimeAt: "2026-12-08T20:30:00-05:00",
        expectedWakeAt: "2026-12-09T07:00:00-05:00",
        loggedMin: 0,
        plannedMin: 630,
        projectedMin: 630,
      });

      // Case B: via persisted sleep.plannedRow.kind === "nap" (even without nightRuledOut).
      const viaPlannedRow = computePlanTotals({
        events: [lastNight, eveningCatnap],
        rows: [bedtime],
        now,
        timeZone: NY,
      });
      expect(viaPlannedRow.dayAndNight.naps.loggedCount).toBe(1);
      expect(viaPlannedRow.dayAndNight.naps.loggedMin).toBe(30);
      expect(viaPlannedRow.dayAndNight.nightSleep.loggedMin).toBe(0);
      expect(viaPlannedRow.dayAndNight.nightSleep.bedtimeAt).toBe("2026-12-08T20:30:00-05:00");
    });
  });
});

describe("LUL-34 R1: ounce totals are summed per bottle", () => {
  it("6 x 118 ml logged reads 24 oz, and planned/projected follow the same rule", () => {
    const now = new Date("2026-12-08T15:00:00-05:00");
    const bottles = Array.from({ length: 6 }, (_, i) =>
      ev("feed_bottle", `2026-12-08T${String(i + 7).padStart(2, "0")}:00:00-05:00`, null, {
        takenMl: 118,
      }),
    );
    const feed = planRow("f1", "feed", "2026-12-08T17:00:00-05:00", {
      method: "bottle",
      volumeMl: { min: 118, max: 148 },
    });
    const totals = computePlanTotals({
      events: bottles,
      rows: [feed],
      now,
      timeZone: NY,
      volumeUnit: "oz",
    });
    const bottle = totals.calendarDay.feeds.bottle;
    expect(bottle.loggedMl).toBe(708);
    expect(bottle.loggedVolume).toBe("24 oz");
    expect(bottle.plannedVolume).toBe("4–5 oz");
    expect(bottle.projectedVolume).toBe("28–29 oz");
    expect(bottle).not.toHaveProperty("loggedOz");
    expect(bottle).not.toHaveProperty("plannedOzRange");
    expect(bottle).not.toHaveProperty("projectedOzRange");
  });
});

describe("LUL-142: totals.wakeWindows", () => {
  // 12–14 weeks: wakeWindowMin [75, 100]
  const ref12w = referenceRow(90);
  // 15–18 months: wakeWindowMin [240, 330]; 18–24 months: [300, 360]
  const refToddler = { ...referenceRow(500), wakeWindowMin: [210, 300] as [number, number] };

  it("measures exact 15:02 -> 17:00 (118 min) afternoon stretch after short naps and computes exceedsAgeMaxByMin", () => {
    const now = new Date("2026-12-08T15:05:00-05:00");
    const nap1 = ev("sleep", "2026-12-08T08:30:00-05:00", "2026-12-08T09:05:00-05:00");
    const nap2 = ev("sleep", "2026-12-08T11:00:00-05:00", "2026-12-08T11:32:00-05:00");
    const nap3 = ev("sleep", "2026-12-08T14:30:00-05:00", "2026-12-08T15:02:00-05:00");
    const nap4 = planRow("nap-4", "nap", "2026-12-08T17:00:00-05:00", { durationMin: 30 });
    const bedtime = planRow("bedtime", "bedtime", "2026-12-08T19:00:00-05:00", { durationMin: 660 });

    const totals = computePlanTotals({
      events: [nap1, nap2, nap3],
      rows: [nap4, bedtime],
      now,
      timeZone: NY,
      reference: ref12w,
    });

    expect(totals.wakeWindows).toEqual({
      stretches: [
        { beforeRowId: "nap-4", from: "15:02", to: "17:00", minutes: 118 },
        { beforeRowId: "bedtime", from: "17:30", to: "19:00", minutes: 90, estimated: true },
      ],
      longest: { beforeRowId: "nap-4", from: "15:02", to: "17:00", minutes: 118 },
      ageRangeMin: [75, 100],
      exceedsAgeMaxByMin: 18,
    });
  });

  it("handles exact ageMax (exceedsAgeMaxByMin=0) vs ageMax + 1 (exceedsAgeMaxByMin=1)", () => {
    const now = new Date("2026-12-08T15:05:00-05:00");
    const nap3 = ev("sleep", "2026-12-08T14:30:00-05:00", "2026-12-08T15:00:00-05:00");

    const atMax = computePlanTotals({
      events: [nap3],
      rows: [planRow("nap-4", "nap", "2026-12-08T16:40:00-05:00", { durationMin: 30 })],
      now,
      timeZone: NY,
      reference: ref12w,
    });
    expect(atMax.wakeWindows.longest?.minutes).toBe(100);
    expect(atMax.wakeWindows.exceedsAgeMaxByMin).toBe(0);

    const overByOne = computePlanTotals({
      events: [nap3],
      rows: [planRow("nap-4", "nap", "2026-12-08T16:41:00-05:00", { durationMin: 30 })],
      now,
      timeZone: NY,
      reference: ref12w,
    });
    expect(overByOne.wakeWindows.longest?.minutes).toBe(101);
    expect(overByOne.wakeWindows.exceedsAgeMaxByMin).toBe(1);
  });

  it("measures consecutive planned naps -> bedtime (estimated=true), skips overnight bedtime -> next day and missing durations", () => {
    const now = new Date("2026-12-08T08:00:00-05:00");
    const dayStart = ev("day_start", "2026-12-08T07:00:00-05:00");
    const rows: PlanRow[] = [
      planRow("nap-1", "nap", "2026-12-08T08:30:00-05:00", { durationMin: 60 }), // ends 09:30
      planRow("nap-2", "nap", "2026-12-08T11:30:00-05:00"), // missing duration -> skip stretch to nap-3
      planRow("nap-3", "nap", "2026-12-08T15:00:00-05:00", { durationMin: 45 }), // ends 15:45
      planRow("bedtime", "bedtime", "2026-12-08T19:00:00-05:00", { durationMin: 660 }), // ends 06:00 next day
      planRow("nap-next-day", "nap", "2026-12-09T08:00:00-05:00", { durationMin: 60 }),
    ];

    const totals = computePlanTotals({
      events: [dayStart],
      rows,
      now,
      timeZone: NY,
      reference: ref12w,
    });

    expect(totals.wakeWindows.stretches).toEqual([
      { beforeRowId: "nap-1", from: "7:00", to: "8:30", minutes: 90 },
      { beforeRowId: "nap-2", from: "9:30", to: "11:30", minutes: 120, estimated: true },
      { beforeRowId: "bedtime", from: "15:45", to: "19:00", minutes: 195, estimated: true },
    ]);
    expect(totals.wakeWindows.longest).toEqual({
      beforeRowId: "bedtime",
      from: "15:45",
      to: "19:00",
      minutes: 195,
    });
    expect(totals.wakeWindows.exceedsAgeMaxByMin).toBe(95);
  });

  it("measures from an open nap's expected end (estimated=true) and skips open overnight bedtime sleeps", () => {
    const now = new Date("2026-12-08T13:30:00-05:00");
    const openNap = ev("sleep", "2026-12-08T13:00:00-05:00", null);
    const napRow = planRow("nap-2", "nap", "2026-12-08T13:00:00-05:00", {
      sleepEventId: openNap.id,
      gradient: {
        shouldWakeBy: new Date("2026-12-08T14:15:00-05:00").toISOString(),
        ladder: [],
      },
    });
    const nap3 = planRow("nap-3", "nap", "2026-12-08T16:15:00-05:00", { durationMin: 45 });

    const napTotals = computePlanTotals({
      events: [openNap],
      rows: [napRow, nap3],
      now,
      timeZone: NY,
      reference: ref12w,
    });

    expect(napTotals.wakeWindows.stretches).toEqual([
      { beforeRowId: "nap-3", from: "14:15", to: "16:15", minutes: 120, estimated: true },
    ]);
    expect(napTotals.wakeWindows.exceedsAgeMaxByMin).toBe(20);

    // Open overnight bedtime sleep must NOT emit a wake window to tomorrow's nap.
    const nightNow = new Date("2026-12-08T22:00:00-05:00");
    const openNightSleep = ev("sleep", "2026-12-08T19:30:00-05:00", null);
    const openNight: Night = {
      sleepEventId: openNightSleep.id,
      startedAt: openNightSleep.startAt.toISOString(),
    };
    const bedtimeRow = planRow("bedtime", "bedtime", "2026-12-08T19:30:00-05:00", {
      sleepEventId: openNightSleep.id,
      gradient: {
        canWakeFrom: new Date("2026-12-09T06:00:00-05:00").toISOString(),
        shouldWakeBy: new Date("2026-12-09T06:30:00-05:00").toISOString(),
        ladder: [],
      },
    });
    const tomorrowNap = planRow("nap-1", "nap", "2026-12-09T08:30:00-05:00", { durationMin: 60 });

    const nightTotals = computePlanTotals({
      events: [openNightSleep],
      rows: [bedtimeRow, tomorrowNap],
      now: nightNow,
      timeZone: NY,
      night: openNight,
      reference: ref12w,
    });
    expect(nightTotals.wakeWindows.stretches).toEqual([]);
    expect(nightTotals.wakeWindows.longest).toBeNull();
    expect(nightTotals.wakeWindows.exceedsAgeMaxByMin).toBe(0);
  });

  it("honors nightMorningAt exclusion for night wakings while keeping pre-morning re-settle stretches", () => {
    const now = new Date("2026-12-09T02:10:00-05:00");
    const nightPart1 = ev("sleep", "2026-12-08T19:30:00-05:00", "2026-12-09T02:00:00-05:00");
    const openNight: Night = {
      sleepEventId: nightPart1.id,
      startedAt: nightPart1.startAt.toISOString(),
    };
    const nightMorningAt = new Date("2026-12-09T06:30:00-05:00");
    const morningNap = planRow("nap-1", "nap", "2026-12-09T08:30:00-05:00", { durationMin: 60 });
    const nap2 = planRow("nap-2", "nap", "2026-12-09T11:30:00-05:00", { durationMin: 60 });

    const totals = computePlanTotals({
      events: [nightPart1],
      rows: [morningNap, nap2],
      now,
      timeZone: NY,
      night: openNight,
      nightMorningAt,
      reference: ref12w,
    });

    // 02:00 -> 08:30 is skipped because 08:30 >= nightMorningAt (06:30); planned nap-1 -> nap-2 still checked!
    expect(totals.wakeWindows.stretches).toEqual([
      { beforeRowId: "nap-2", from: "9:30", to: "11:30", minutes: 120, estimated: true },
    ]);
  });

  it("excludes likely unlogged sleeps (> 2x max, >= 24h) and stale wakes (> lookback cap) while still checking planned->planned stretches", () => {
    const now = new Date("2026-12-08T15:00:00-05:00");
    const nap1 = planRow("nap-1", "nap", "2026-12-08T16:00:00-05:00", { durationMin: 45 });
    const bedtime = planRow("bedtime", "bedtime", "2026-12-08T19:00:00-05:00", { durationMin: 660 });

    // > 2x ageMax (201 min ago for max=100)
    const staleOver2x = ev("sleep", "2026-12-08T10:30:00-05:00", "2026-12-08T11:39:00-05:00");
    const over2xTotals = computePlanTotals({
      events: [staleOver2x],
      rows: [nap1, bedtime],
      now,
      timeZone: NY,
      reference: ref12w,
    });
    expect(over2xTotals.wakeWindows.stretches).toEqual([
      { beforeRowId: "bedtime", from: "16:45", to: "19:00", minutes: 135, estimated: true },
    ]);

    // 8 hours ago / yesterday (no reference -> 5h lookback cap; also with reference)
    const eightHoursAgo = ev("sleep", "2026-12-08T05:00:00-05:00", "2026-12-08T07:00:00-05:00");
    const staleTotals = computePlanTotals({
      events: [eightHoursAgo],
      rows: [nap1, bedtime],
      now,
      timeZone: NY,
    });
    expect(staleTotals.wakeWindows.stretches).toEqual([
      { beforeRowId: "bedtime", from: "16:45", to: "19:00", minutes: 135, estimated: true },
    ]);

    // >= 24h ago
    const yesterday = ev("sleep", "2026-12-07T10:00:00-05:00", "2026-12-07T15:00:00-05:00");
    const dayOldTotals = computePlanTotals({
      events: [yesterday],
      rows: [nap1, bedtime],
      now,
      timeZone: NY,
      reference: ref12w,
    });
    expect(dayOldTotals.wakeWindows.stretches).toEqual([
      { beforeRowId: "bedtime", from: "16:45", to: "19:00", minutes: 135, estimated: true },
    ]);
  });

  it("supports toddler / long-wake-window lookback (4 h 50 min ago with ageMax=300 -> lookback 360 min)", () => {
    const now = new Date("2026-12-08T11:50:00-05:00");
    // Woke 4 h 50 min ago (290 min <= 360 min lookback)
    const morningNight = ev("sleep", "2026-12-07T19:30:00-05:00", "2026-12-08T07:00:00-05:00");
    const nap1 = planRow("nap-1", "nap", "2026-12-08T12:30:00-05:00", { durationMin: 90 });

    const totals = computePlanTotals({
      events: [morningNight],
      rows: [nap1],
      now,
      timeZone: NY,
      reference: refToddler,
    });

    expect(totals.wakeWindows.stretches).toEqual([
      { beforeRowId: "nap-1", from: "7:00", to: "12:30", minutes: 330 },
    ]);
    expect(totals.wakeWindows.exceedsAgeMaxByMin).toBe(30);
  });

  it("records alreadyAwakeMin and minutesFromNow when already at or past ageMax", () => {
    const now = new Date("2026-12-08T15:00:00-05:00");
    // Awake 110 min already (ageMax = 100)
    const nap2 = ev("sleep", "2026-12-08T12:10:00-05:00", "2026-12-08T13:10:00-05:00");
    const napSoon = planRow("nap-3", "nap", "2026-12-08T15:10:00-05:00", { durationMin: 45 });

    const totals = computePlanTotals({
      events: [nap2],
      rows: [napSoon],
      now,
      timeZone: NY,
      reference: ref12w,
    });

    expect(totals.wakeWindows.stretches).toEqual([
      {
        beforeRowId: "nap-3",
        from: "13:10",
        to: "15:10",
        minutes: 120,
        alreadyAwakeMin: 110,
        minutesFromNow: 10,
      },
    ]);
  });
});

describe("LUL-142: totals.feedGaps", () => {
  it("catches Clement's exact case: 90 ml bottle at 14:49 -> planned regular bottle at 15:50 (61 min)", () => {
    const now = new Date("2026-12-08T15:05:00-05:00");
    const bottle = ev("feed_bottle", "2026-12-08T14:49:00-05:00", null, { takenMl: 90 });
    const plannedFeed = planRow("feed-4", "feed", "2026-12-08T15:50:00-05:00", {
      method: "bottle",
      volumeMl: { min: 90, max: 120 },
    });

    const totals = computePlanTotals({
      events: [bottle],
      rows: [plannedFeed],
      now,
      timeZone: NY,
      referenceAgeDays: 90,
    });

    expect(totals.feedGaps).toEqual({
      gaps: [
        {
          beforeRowId: "feed-4",
          from: "14:49",
          to: "15:50",
          minutes: 61,
          afterVolumeMl: 90,
        },
      ],
      shortest: {
        beforeRowId: "feed-4",
        from: "14:49",
        to: "15:50",
        minutes: 61,
        afterVolumeMl: 90,
      },
      longest: {
        beforeRowId: "feed-4",
        from: "14:49",
        to: "15:50",
        minutes: 61,
        afterVolumeMl: 90,
      },
      minGapMin: 120,
      underMinByMin: 59,
    });
  });

  it("enforces exact minGapMin boundaries: >= 28 d (119 vs 120) and < 28 d (89 vs 90) and null age (120)", () => {
    const now = new Date("2026-12-08T14:30:00-05:00");
    const bottle = ev("feed_bottle", "2026-12-08T14:00:00-05:00", null, { takenMl: 100 });

    // >= 28 d: 119 min -> underMinByMin 1; 120 min -> 0
    const under120 = computePlanTotals({
      events: [bottle],
      rows: [planRow("feed-2", "feed", "2026-12-08T15:59:00-05:00")],
      now,
      timeZone: NY,
      referenceAgeDays: 28,
    });
    expect(under120.feedGaps.minGapMin).toBe(120);
    expect(under120.feedGaps.underMinByMin).toBe(1);

    const exact120 = computePlanTotals({
      events: [bottle],
      rows: [planRow("feed-2", "feed", "2026-12-08T16:00:00-05:00")],
      now,
      timeZone: NY,
      referenceAgeDays: 28,
    });
    expect(exact120.feedGaps.minGapMin).toBe(120);
    expect(exact120.feedGaps.underMinByMin).toBe(0);

    // null age defaults to 120
    const unknownAge = computePlanTotals({
      events: [bottle],
      rows: [planRow("feed-2", "feed", "2026-12-08T15:59:00-05:00")],
      now,
      timeZone: NY,
    });
    expect(unknownAge.feedGaps.minGapMin).toBe(120);
    expect(unknownAge.feedGaps.underMinByMin).toBe(1);

    // < 28 d (27 days): 89 min -> underMinByMin 1; 90 min -> 0
    const under90 = computePlanTotals({
      events: [bottle],
      rows: [planRow("feed-2", "feed", "2026-12-08T15:29:00-05:00")],
      now,
      timeZone: NY,
      referenceAgeDays: 27,
    });
    expect(under90.feedGaps.minGapMin).toBe(90);
    expect(under90.feedGaps.underMinByMin).toBe(1);

    const exact90 = computePlanTotals({
      events: [bottle],
      rows: [planRow("feed-2", "feed", "2026-12-08T15:30:00-05:00")],
      now,
      timeZone: NY,
      referenceAgeDays: 27,
    });
    expect(exact90.feedGaps.minGapMin).toBe(90);
    expect(exact90.feedGaps.underMinByMin).toBe(0);
  });

  it("ignores tiny < 60 ml bottle snacks: neither triggers a gap nor resets the clock from prior full feed", () => {
    const now = new Date("2026-12-08T15:00:00-05:00");
    const fullBottle = ev("feed_bottle", "2026-12-08T12:30:00-05:00", null, { takenMl: 120 });
    const tinySnack = ev("feed_bottle", "2026-12-08T14:30:00-05:00", null, { takenMl: 40 });
    const nextFeed = planRow("feed-3", "feed", "2026-12-08T15:30:00-05:00");

    // With prior full feed: measures from 12:30 (180 min), NOT from 14:30 (60 min)
    const withPrior = computePlanTotals({
      events: [fullBottle, tinySnack],
      rows: [nextFeed],
      now,
      timeZone: NY,
      referenceAgeDays: 90,
    });
    expect(withPrior.feedGaps.gaps).toEqual([
      { beforeRowId: "feed-3", from: "12:30", to: "15:30", minutes: 180, afterVolumeMl: 120 },
    ]);
    expect(withPrior.feedGaps.underMinByMin).toBe(0);

    // Without prior full feed: NO gap measured from the 40 ml snack!
    const snackOnly = computePlanTotals({
      events: [tinySnack],
      rows: [nextFeed],
      now,
      timeZone: NY,
      referenceAgeDays: 90,
    });
    expect(snackOnly.feedGaps.gaps).toEqual([]);
    expect(snackOnly.feedGaps.shortest).toBeNull();
    expect(snackOnly.feedGaps.underMinByMin).toBe(0);
  });

  it("counts volumeless bottles, offeredMl >= 60 bottles, and feed_breast as full feeds while ignoring non-milk events", () => {
    const now = new Date("2026-12-08T15:00:00-05:00");
    const nextFeed = planRow("feed-2", "feed", "2026-12-08T15:45:00-05:00");

    const volumeless = computePlanTotals({
      events: [ev("feed_bottle", "2026-12-08T14:30:00-05:00", null, { milk: "breast_milk" })],
      rows: [nextFeed],
      now,
      timeZone: NY,
      referenceAgeDays: 90,
    });
    expect(volumeless.feedGaps.gaps).toEqual([
      { beforeRowId: "feed-2", from: "14:30", to: "15:45", minutes: 75 },
    ]);
    expect(volumeless.feedGaps.underMinByMin).toBe(45);

    const emptyPayloadBottle = computePlanTotals({
      events: [ev("feed_bottle", "2026-12-08T14:30:00-05:00", null, {})],
      rows: [nextFeed],
      now,
      timeZone: NY,
      referenceAgeDays: 90,
    });
    expect(emptyPayloadBottle.feedGaps.gaps).toEqual([
      { beforeRowId: "feed-2", from: "14:30", to: "15:45", minutes: 75 },
    ]);

    const offeredOnly = computePlanTotals({
      events: [ev("feed_bottle", "2026-12-08T14:30:00-05:00", null, { offeredMl: 110 })],
      rows: [nextFeed],
      now,
      timeZone: NY,
      referenceAgeDays: 90,
    });
    expect(offeredOnly.feedGaps.gaps).toEqual([
      { beforeRowId: "feed-2", from: "14:30", to: "15:45", minutes: 75, afterVolumeMl: 110 },
    ]);

    const breast = computePlanTotals({
      events: [
        ev("feed_breast", "2026-12-08T14:30:00-05:00", "2026-12-08T14:50:00-05:00"),
        ev("note", "2026-12-08T14:55:00-05:00", null, { text: "had puree solids" }),
      ],
      rows: [nextFeed],
      now,
      timeZone: NY,
      referenceAgeDays: 90,
    });
    expect(breast.feedGaps.gaps).toEqual([
      { beforeRowId: "feed-2", from: "14:30", to: "15:45", minutes: 75 },
    ]);
  });

  it("excludes dream_feed, dueNow, and LUL-117 post-bedtime night-window feeds while checking consecutive planned feeds", () => {
    const now = new Date("2026-12-08T18:45:00-05:00");
    const dinnerBottle = ev("feed_bottle", "2026-12-08T18:30:00-05:00", null, { takenMl: 120 });
    const rows: PlanRow[] = [
      // dueNow -> excluded
      planRow("feed-due", "feed", "2026-12-08T18:50:00-05:00", { dueNow: true }),
      // bedtime at 19:15
      planRow("bedtime", "bedtime", "2026-12-08T19:15:00-05:00", { durationMin: 660 }),
      // LUL-117 post-bedtime window (19:30 < 20:15 < 21:15 / dream feed) -> excluded!
      planRow("feed-post-bed", "feed", "2026-12-08T20:15:00-05:00"),
      // dream_feed -> excluded!
      planRow("dream-feed", "dream_feed", "2026-12-08T22:30:00-05:00", {
        volumeMl: { min: 90, max: 120 },
      }),
      // Consecutive planned regular feeds -> checked with estimated: true!
      planRow("feed-n1", "feed", "2026-12-09T03:00:00-05:00"),
      planRow("feed-n2", "feed", "2026-12-09T04:30:00-05:00"),
    ];

    const totals = computePlanTotals({
      events: [dinnerBottle],
      rows,
      now,
      timeZone: NY,
      referenceAgeDays: 119, // 17 weeks (past newborn bands -> LUL-117 active)
    });

    expect(totals.feedGaps.gaps).toEqual([
      { beforeRowId: "feed-n1", from: "18:30", to: "3:00", minutes: 510, afterVolumeMl: 120 },
      { beforeRowId: "feed-n2", from: "3:00", to: "4:30", minutes: 90, estimated: true },
    ]);
    expect(totals.feedGaps.shortest).toEqual({
      beforeRowId: "feed-n2",
      from: "3:00",
      to: "4:30",
      minutes: 90,
      estimated: true,
    });
    expect(totals.feedGaps.underMinByMin).toBe(30);
  });

  it("ignores stale logged feeds older than 5h lookback while still checking consecutive planned regular feeds", () => {
    const now = new Date("2026-12-08T15:00:00-05:00");
    // 8 hours ago -> ignored by 5h lookback cap
    const morningBottle = ev("feed_bottle", "2026-12-08T07:00:00-05:00", null, { takenMl: 120 });
    const rows: PlanRow[] = [
      planRow("feed-1", "feed", "2026-12-08T15:30:00-05:00"),
      planRow("feed-2", "feed", "2026-12-08T17:00:00-05:00"),
    ];

    const totals = computePlanTotals({
      events: [morningBottle],
      rows,
      now,
      timeZone: NY,
      referenceAgeDays: 90,
    });

    expect(totals.feedGaps.gaps).toEqual([
      { beforeRowId: "feed-2", from: "15:30", to: "17:00", minutes: 90, estimated: true },
    ]);
    expect(totals.feedGaps.underMinByMin).toBe(30);
  });
});

describe("LUL-124: post-pre-5:00-waking night sleep in computePlanTotals", () => {
  const now = new Date("2026-12-08T09:00:00-05:00");

  it("counts 04:50 -> 05:05 (15 min) and 04:50 -> 05:20 (30 min) as nightMin rather than naps", () => {
    const s1 = ev("sleep", "2026-12-07T20:00:00-05:00", "2026-12-08T04:50:00-05:00");
    const s2_15m = ev("sleep", "2026-12-08T05:05:00-05:00", "2026-12-08T07:00:00-05:00");
    const t15 = computePlanTotals({ events: [s1, s2_15m], rows: [], now, timeZone: NY });
    // 00:00-04:50 (290 min) + 05:05-07:00 (115 min) = 405 min night; 0 naps
    expect(t15.calendarDay.sleep.nightMin.logged).toBe(290 + 115);
    expect(t15.calendarDay.sleep.naps.loggedCount).toBe(0);
    expect(t15.calendarDay.sleep.naps.loggedMin).toBe(0);
    expect(t15.dayAndNight.naps.loggedCount).toBe(0);

    const s2_30m = ev("sleep", "2026-12-08T05:20:00-05:00", "2026-12-08T06:45:00-05:00");
    const t30 = computePlanTotals({ events: [s1, s2_30m], rows: [], now, timeZone: NY });
    expect(t30.calendarDay.sleep.nightMin.logged).toBe(290 + 85);
    expect(t30.calendarDay.sleep.naps.loggedCount).toBe(0);
    expect(t30.dayAndNight.naps.loggedCount).toBe(0);
  });

  it("counts 04:50 -> 05:25 (35 min), 05:10 -> 05:15, deleted waking, and day_start-broken sleep as naps", () => {
    const s1 = ev("sleep", "2026-12-07T20:00:00-05:00", "2026-12-08T04:50:00-05:00");
    const s2_35m = ev("sleep", "2026-12-08T05:25:00-05:00", "2026-12-08T06:45:00-05:00");
    const t35 = computePlanTotals({ events: [s1, s2_35m], rows: [], now, timeZone: NY });
    expect(t35.calendarDay.sleep.nightMin.logged).toBe(290);
    expect(t35.calendarDay.sleep.naps.loggedCount).toBe(1);
    expect(t35.calendarDay.sleep.naps.loggedMin).toBe(80);

    const s1Late = ev("sleep", "2026-12-07T20:00:00-05:00", "2026-12-08T05:10:00-05:00");
    const s2AfterLate = ev("sleep", "2026-12-08T05:15:00-05:00", "2026-12-08T06:30:00-05:00");
    const tLate = computePlanTotals({ events: [s1Late, s2AfterLate], rows: [], now, timeZone: NY });
    expect(tLate.calendarDay.sleep.nightMin.logged).toBe(310);
    expect(tLate.calendarDay.sleep.naps.loggedCount).toBe(1);
    expect(tLate.calendarDay.sleep.naps.loggedMin).toBe(75);

    const s1Deleted = ev(
      "sleep",
      "2026-12-07T20:00:00-05:00",
      "2026-12-08T04:50:00-05:00",
      {},
      { deletedAt: new Date("2026-12-08T04:52:00-05:00") },
    );
    const s2 = ev("sleep", "2026-12-08T05:05:00-05:00", "2026-12-08T07:00:00-05:00");
    const tDel = computePlanTotals({ events: [s1Deleted, s2], rows: [], now, timeZone: NY });
    expect(tDel.calendarDay.sleep.nightMin.logged).toBe(0);
    expect(tDel.calendarDay.sleep.naps.loggedCount).toBe(1);
    expect(tDel.calendarDay.sleep.naps.loggedMin).toBe(115);

    const ds = ev("day_start", "2026-12-08T04:55:00-05:00");
    const tDs = computePlanTotals({ events: [s1, ds, s2], rows: [], now, timeZone: NY });
    expect(tDs.calendarDay.sleep.nightMin.logged).toBe(290);
    expect(tDs.calendarDay.sleep.naps.loggedCount).toBe(1);
    expect(tDs.calendarDay.sleep.naps.loggedMin).toBe(115);
  });
});
