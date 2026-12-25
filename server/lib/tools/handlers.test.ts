import { describe, expect, it } from "vitest";

import { FEED_REMINDER_WINDOW_MS } from "../live-activities/project";
import { ageReference } from "../planner/age";
import { openDecision, type PlanningContext } from "../planner/context";
import { inspectBounds } from "../planner/guards";
import type { PlanRow } from "../planner/types";

import { toolRuleField } from "../planner/refusal-log";
import { describeEvent, runTool, type TurnDraft } from "./handlers";

const NOW = new Date("2026-12-16T21:00:00.000Z");

const dreamFeed: PlanRow = {
  id: "dream-feed",
  kind: "dream_feed",
  earliest: "2026-12-16T22:15:00.000Z",
  likely: "2026-12-16T22:30:00.000Z",
  latest: "2026-12-16T23:00:00.000Z",
};
const nap: PlanRow = {
  id: "nap-2",
  kind: "nap",
  earliest: "2026-12-16T21:30:00.000Z",
  likely: "2026-12-16T21:45:00.000Z",
  latest: "2026-12-16T22:00:00.000Z",
};

function draft(rows: PlanRow[] = [dreamFeed, nap]): TurnDraft {
  return {
    context: { now: NOW, baby: { pronoun: "she" } },
    rows,
  } as unknown as TurnDraft;
}

const actions = [{ choice: "feeding" }, { choice: "skip" }];
// LUL-64: the card hides one hour after the dream feed is due (likely + 60 min), not latest + 2 h.
const overdueEnd = new Date(Date.parse(dreamFeed.likely) + FEED_REMINDER_WINDOW_MS).toISOString();

describe("show_decision for the dream feed", () => {
  it("sets the deadline to the end of the overdue window when the model omits it", async () => {
    const d = draft();
    const out = await runTool(d, "show_decision", {
      text: "Time for Mia's dream feed",
      actions,
      rowId: "dream-feed",
      point: "dream_feed",
    });
    expect(out.ok).toBe(true);
    expect(d.decision).toMatchObject({ id: "dream-feed:dream_feed", deadline: overdueEnd });
  });

  it("moves a deadline at row.latest out to the end of the overdue window", async () => {
    const d = draft();
    await runTool(d, "show_decision", {
      text: "Time for Mia's dream feed",
      actions,
      rowId: "dream-feed",
      point: "dream_feed",
      deadline: dreamFeed.latest,
    });
    expect(d.decision?.deadline).toBe(overdueEnd);
  });

  it("caps a deadline later than the overdue window", async () => {
    const d = draft();
    await runTool(d, "show_decision", {
      text: "Time for Mia's dream feed",
      actions,
      rowId: "dream-feed",
      point: "dream_feed",
      deadline: "2026-12-17T05:00:00.000Z",
    });
    expect(d.decision?.deadline).toBe(overdueEnd);
  });

  it("12. the deadline is likely + 60 min, and the open decision is gone after it", async () => {
    const d = draft();
    await runTool(d, "show_decision", {
      text: "Time for Mia's dream feed",
      actions,
      rowId: "dream-feed",
      point: "dream_feed",
    });
    expect(d.decision?.deadline).toBe("2026-12-16T23:30:00.000Z");
    const at = (iso: string) =>
      openDecision({ now: new Date(iso), state: { decision: d.decision } } as unknown as PlanningContext);
    expect(at("2026-12-16T23:29:59.000Z")?.id).toBe("dream-feed:dream_feed");
    expect(at("2026-12-16T23:30:00.000Z")).toBeUndefined();
  });

  it("refuses a dream feed card after its reminder ended, naming the end time (ISO without a time zone)", async () => {
    const d = draft();
    (d.context as { now: Date }).now = new Date(Date.parse(dreamFeed.likely) + 61 * 60_000);
    const out = await runTool(d, "show_decision", {
      text: "Time for Mia's dream feed",
      actions,
      rowId: "dream-feed",
      point: "dream_feed",
    });
    expect(out.ok).toBe(false);
    expect(JSON.stringify(out)).toContain(
      "The dream feed reminder for dream-feed ended at 2026-12-16T23:30:00.000Z; don't show it.",
    );
    expect(JSON.stringify(out)).not.toContain("must be in the future");
    expect(d.decision).toBeUndefined();
  });

  it("refuses a dream feed card after its reminder ended, in the turn's local time", async () => {
    const d = draft();
    (d.context as { now: Date; timeZone?: string }).now = new Date(Date.parse(dreamFeed.likely) + 61 * 60_000);
    (d.context as { timeZone?: string }).timeZone = "America/New_York";
    const out = await runTool(d, "show_decision", {
      text: "Time for Mia's dream feed",
      actions,
      rowId: "dream-feed",
      point: "dream_feed",
    });
    expect(out.ok).toBe(false);
    expect(JSON.stringify(out)).toContain("The dream feed reminder for dream-feed ended at 18:30; don't show it.");
    expect(d.decision).toBeUndefined();
  });

  it("uses likely when it is after latest", async () => {
    const odd = { ...dreamFeed, likely: "2026-12-16T23:30:00.000Z" };
    const d = draft([odd]);
    await runTool(d, "show_decision", {
      text: "Time for Mia's dream feed",
      actions,
      rowId: "dream-feed",
      point: "dream_feed",
    });
    expect(d.decision?.deadline).toBe(
      new Date(Date.parse(odd.likely) + FEED_REMINDER_WINDOW_MS).toISOString(),
    );
  });

  it("leaves other decisions' deadlines alone", async () => {
    const d = draft();
    await runTool(d, "show_decision", {
      text: "Wake Mia by 22:00",
      actions: [{ choice: "waking_now" }, { choice: "let_sleep" }],
      rowId: "nap-2",
      point: "should_wake_by",
      deadline: "2026-12-16T22:00:00.000Z",
    });
    expect(d.decision?.deadline).toBe("2026-12-16T22:00:00.000Z");
  });
});

describe("Scenario 7: update_plan and set_sleep_gradient totals integration", () => {
  const TZ = "America/New_York";
  const DAY_NOW = new Date("2026-12-08T13:30:00-05:00");

  function makeEvent(
    id: string,
    type: "sleep" | "feed_bottle" | "feed_breast",
    startIso: string,
    endIso: string | null = null,
    payload: Record<string, unknown> = {},
  ) {
    const start = new Date(startIso);
    return {
      id,
      babyId: "baby-1",
      type,
      startAt: start,
      endAt: endIso ? new Date(endIso) : null,
      payload,
      source: "tap" as const,
      importJobId: null,
      memberId: null,
      createdAt: start,
      updatedAt: start,
      clientUpdatedAt: null,
      deletedAt: null,
      plannedRow: null,
      rev: 1,
    };
  }

  function plannerDraft(events: ReturnType<typeof makeEvent>[], rows: PlanRow[] | null = null): TurnDraft {
    return {
      context: {
        now: DAY_NOW,
        timeZone: TZ,
        baby: { id: "baby-1", pronoun: "she" },
        events,
        day: {
          openSleep: events.find((e) => e.type === "sleep" && e.endAt === null) ?? null,
          lastWakeAt: null,
          dayStart: new Date("2026-12-08T06:30:00-05:00"),
          napsToday: [],
        },
        plan: null,
      },
      rows,
      events: new Map(),
      modelTies: new Map(),
      modelCanWake: [],
      planChanged: false,
      planAttempted: false,
      receipts: [],
      factsSaved: [],
      planMayChange: false,
    } as unknown as TurnDraft;
  }

  it("returns accurate totals in update_plan and rejects durationMin on feed rows", async () => {
    const lastNight = makeEvent(
      "00000000-0000-4000-8000-000000000001",
      "sleep",
      "2026-12-07T19:30:00-05:00",
      "2026-12-08T06:30:00-05:00",
    );
    const nap1 = makeEvent(
      "00000000-0000-4000-8000-000000000002",
      "sleep",
      "2026-12-08T08:30:00-05:00",
      "2026-12-08T09:45:00-05:00",
    );
    const priorBottle1 = makeEvent(
      "00000000-0000-4000-8000-000000000091",
      "feed_bottle",
      "2026-12-05T10:00:00-05:00",
      null,
      { takenMl: 120 },
    );
    const priorBottle2 = makeEvent(
      "00000000-0000-4000-8000-000000000092",
      "feed_bottle",
      "2026-12-06T10:00:00-05:00",
      null,
      { takenMl: 120 },
    );
    const bottle1 = makeEvent(
      "00000000-0000-4000-8000-000000000003",
      "feed_bottle",
      "2026-12-08T07:00:00-05:00",
      null,
      { takenMl: 120 },
    );

    const d = plannerDraft([priorBottle1, priorBottle2, lastNight, nap1, bottle1]);
    const out = await runTool(d, "update_plan", {
      rows: [
        {
          id: "nap-2",
          kind: "nap",
          earliest: "2026-12-08T14:00:00-05:00",
          likely: "2026-12-08T14:15:00-05:00",
          latest: "2026-12-08T14:30:00-05:00",
          durationMin: 75,
          why: "Afternoon nap.",
        },
        {
          id: "feed-2",
          kind: "feed",
          earliest: "2026-12-08T15:30:00-05:00",
          likely: "2026-12-08T15:45:00-05:00",
          latest: "2026-12-08T16:00:00-05:00",
          method: "bottle",
          volumeMl: { min: 110, max: 140 },
          why: "Afternoon bottle.",
        },
        {
          id: "bedtime",
          kind: "bedtime",
          earliest: "2026-12-08T19:15:00-05:00",
          likely: "2026-12-08T19:30:00-05:00",
          latest: "2026-12-08T19:45:00-05:00",
          durationMin: 660,
          why: "Bedtime.",
        },
      ],
    });

    expect(out.ok).toBe(true);
    if (!out.ok) return;
    const result = out.result as any;
    expect(result.saved).toBe(true);
    expect(result.rows).toEqual(["nap-2", "feed-2", "bedtime"]);
    expect(result.totals.calendarDay.date).toBe("2026-12-08");
    expect(result.totals.calendarDay.sleep.naps).toEqual({
      loggedCount: 1,
      plannedCount: 1,
      projectedCount: 2,
      loggedMin: 75,
      plannedMin: 75,
      projectedMin: 150,
    });
    expect(result.totals.calendarDay.sleep.nightMin).toEqual({
      logged: 390,
      planned: 270,
      projected: 660,
    });
    expect(result.totals.dayAndNight.totalSleepMin).toEqual({
      logged: 75,
      planned: 735,
      projected: 810,
    });
    expect(result.totals.dayAndNight.feeds.bottle).toEqual({
      loggedCount: 1,
      plannedCount: 1,
      loggedMl: 120,
      plannedMlRange: { min: 110, max: 140 },
      projectedMlRange: { min: 230, max: 260 },
    });
    expect(result.totals.estimated).toBe(false);

    // Reject durationMin on a feed row.
    const badFeed = await runTool(d, "update_plan", {
      rows: [
        {
          id: "feed-2",
          kind: "feed",
          earliest: "2026-12-08T15:30:00-05:00",
          likely: "2026-12-08T15:45:00-05:00",
          latest: "2026-12-08T16:00:00-05:00",
          durationMin: 30,
          why: "Bad feed duration.",
        },
      ],
    });
    expect(badFeed.ok).toBe(false);
    if (!badFeed.ok) expect(badFeed.error).toContain("durationMin");
  });

  it("returns refreshed totals from set_sleep_gradient when wake-zone bounds or sleepEventId are updated, and omits totals for put-down-only updates", async () => {
    const openNap = makeEvent(
      "00000000-0000-4000-8000-000000000010",
      "sleep",
      "2026-12-08T13:00:00-05:00",
      null,
    );
    const d = plannerDraft(
      [openNap],
      [
        {
          id: "nap-2",
          kind: "nap",
          earliest: "2026-12-08T12:45:00-05:00",
          likely: "2026-12-08T13:00:00-05:00",
          latest: "2026-12-08T13:15:00-05:00",
          sleepEventId: openNap.id,
        },
        {
          id: "bedtime",
          kind: "bedtime",
          earliest: "2026-12-08T19:15:00-05:00",
          likely: "2026-12-08T19:30:00-05:00",
          latest: "2026-12-08T19:45:00-05:00",
          durationMin: 660,
        },
      ],
    );

    // Put-down-only update on bedtime should NOT include totals.
    const putDownOnly = await runTool(d, "set_sleep_gradient", {
      rowId: "bedtime",
      idealDown: "2026-12-08T19:30:00-05:00",
      mustDownBy: "2026-12-08T19:45:00-05:00",
    });
    expect(putDownOnly.ok).toBe(true);
    if (putDownOnly.ok) {
      expect(putDownOnly.result).toEqual({ saved: true });
    }

    // Wake-zone update on open nap-2 returns refreshed totals with exact elapsed + remaining.
    const wakeUpdate = await runTool(d, "set_sleep_gradient", {
      rowId: "nap-2",
      canWakeFrom: "2026-12-08T13:45:00-05:00",
      shouldWakeBy: "2026-12-08T14:15:00-05:00",
    });
    expect(wakeUpdate.ok).toBe(true);
    if (!wakeUpdate.ok) return;
    const result = wakeUpdate.result as any;
    expect(result.saved).toBe(true);
    expect(result.totals.dayAndNight.naps).toEqual({
      loggedCount: 1,
      plannedCount: 0,
      projectedCount: 1,
      loggedMin: 30,
      plannedMin: 45,
      projectedMin: 75,
    });
    expect(result.totals.estimated).toBe(false);
  });

  it("returns refreshed totals from set_sleep_gradient when sleepEventId is updated and propagates nightRuledOut across turns", async () => {
    const openNap = makeEvent(
      "00000000-0000-4000-8000-000000000020",
      "sleep",
      "2026-12-08T13:00:00-05:00",
      null,
    );
    const d = plannerDraft(
      [openNap],
      [
        {
          id: "nap-2",
          kind: "nap",
          earliest: "2026-12-08T12:45:00-05:00",
          likely: "2026-12-08T13:00:00-05:00",
          latest: "2026-12-08T13:15:00-05:00",
          durationMin: 75,
        },
      ],
    );

    const linkUpdate = await runTool(d, "set_sleep_gradient", {
      rowId: "nap-2",
      sleepEventId: openNap.id,
    });
    expect(linkUpdate.ok).toBe(true);
    if (!linkUpdate.ok) return;
    const linkResult = linkUpdate.result as any;
    expect(linkResult.saved).toBe(true);
    expect(linkResult.totals.dayAndNight.naps).toEqual({
      loggedCount: 1,
      plannedCount: 0,
      projectedCount: 1,
      loggedMin: 30,
      plannedMin: 45,
      projectedMin: 75,
    });

    // Cross-turn ruled-out evening catnap stays classified as a nap in update_plan totals.
    const eveningNow = new Date("2026-12-08T19:10:00-05:00");
    const lastNight = makeEvent(
      "00000000-0000-4000-8000-000000000021",
      "sleep",
      "2026-12-07T19:30:00-05:00",
      "2026-12-08T06:30:00-05:00",
    );
    const catnap = makeEvent(
      "00000000-0000-4000-8000-000000000022",
      "sleep",
      "2026-12-08T18:10:00-05:00",
      "2026-12-08T18:40:00-05:00",
    );
    const dEvening = {
      ...plannerDraft([lastNight, catnap]),
      context: {
        now: eveningNow,
        timeZone: TZ,
        baby: { id: "baby-1", pronoun: "she" },
        events: [lastNight, catnap],
        day: {
          openSleep: null,
          lastWakeAt: catnap.endAt,
          dayStart: new Date("2026-12-08T06:30:00-05:00"),
          napsToday: [],
        },
        plan: {
          rows: [],
          night: null,
          nightRuledOut: [catnap.id],
        },
      },
    } as unknown as TurnDraft;

    const eveningPlan = await runTool(dEvening, "update_plan", {
      rows: [
        {
          id: "bedtime",
          kind: "bedtime",
          earliest: "2026-12-08T20:15:00-05:00",
          likely: "2026-12-08T20:30:00-05:00",
          latest: "2026-12-08T20:45:00-05:00",
          durationMin: 630,
          why: "Bedtime after late catnap.",
        },
      ],
    });
    expect(eveningPlan.ok).toBe(true);
    if (!eveningPlan.ok) return;
    const eveningResult = eveningPlan.result as any;
    expect(eveningResult.totals.dayAndNight.naps).toEqual({
      loggedCount: 1,
      plannedCount: 0,
      projectedCount: 1,
      loggedMin: 30,
      plannedMin: 0,
      projectedMin: 30,
    });
    expect(eveningResult.totals.dayAndNight.nightSleep).toEqual({
      bedtimeAt: "2026-12-08T20:30:00-05:00",
      expectedWakeAt: "2026-12-09T07:00:00-05:00",
      loggedMin: 0,
      plannedMin: 630,
      projectedMin: 630,
    });
  });

  it("snaps planned volumeMl to 0.5 oz in oz mode, clamps post-snap 500 ml <= 500 (CISO Edit #4), and formats totals and receipts in oz", async () => {
    const priorOz1 = makeEvent(
      "00000000-0000-4000-8000-000000000093",
      "feed_bottle",
      "2026-12-05T10:00:00-05:00",
      null,
      { takenMl: 118 },
    );
    const priorOz2 = makeEvent(
      "00000000-0000-4000-8000-000000000094",
      "feed_bottle",
      "2026-12-06T10:00:00-05:00",
      null,
      { takenMl: 118 },
    );
    const bottle1 = makeEvent(
      "00000000-0000-4000-8000-000000000031",
      "feed_bottle",
      "2026-12-08T07:00:00-05:00",
      null,
      { takenMl: 118 },
    );
    expect(describeEvent(bottle1, TZ, "ml")).toBe("bottle 118 ml at 07:00");
    expect(describeEvent(bottle1, TZ, "oz")).toBe("bottle 4 oz at 07:00");

    const dOz = {
      ...plannerDraft([priorOz1, priorOz2, bottle1]),
      context: {
        ...plannerDraft([priorOz1, priorOz2, bottle1]).context,
        volumeUnit: "oz",
        family: { volumeUnit: "oz" },
      },
    } as unknown as TurnDraft;

    const out = await runTool(dOz, "update_plan", {
      rows: [
        {
          id: "nap-2",
          kind: "nap",
          earliest: "2026-12-08T14:00:00-05:00",
          likely: "2026-12-08T14:15:00-05:00",
          latest: "2026-12-08T14:30:00-05:00",
          durationMin: 60,
          why: "Afternoon nap.",
        },
        {
          id: "feed-2",
          kind: "feed",
          earliest: "2026-12-08T15:30:00-05:00",
          likely: "2026-12-08T15:45:00-05:00",
          latest: "2026-12-08T16:00:00-05:00",
          method: "bottle",
          volumeMl: { min: 120, max: 135 }, // snaps to 4 oz (118) - 4.5 oz (133)
          why: "About 4 to 4.5 oz after nap.",
        },
        {
          id: "feed-max",
          kind: "feed",
          earliest: "2026-12-08T18:30:00-05:00",
          likely: "2026-12-08T18:45:00-05:00",
          latest: "2026-12-08T19:00:00-05:00",
          method: "bottle",
          volumeMl: { min: 500, max: 500 }, // 500 ml -> 17 oz (503 ml) -> clamped back <= 500
          why: "Upper-bound clamp test.",
        },
      ],
    });
    expect(out.ok).toBe(true);
    if (!out.ok) return;

    const feed2 = dOz.rows?.find((r) => r.id === "feed-2");
    const feedMax = dOz.rows?.find((r) => r.id === "feed-max");
    expect(feed2?.volumeMl).toEqual({ min: 118, max: 133 });
    expect(feedMax?.volumeMl).toEqual({ min: 500, max: 500 });
    expect(feedMax!.volumeMl!.min).toBeGreaterThanOrEqual(0);
    expect(feedMax!.volumeMl!.min).toBeLessThanOrEqual(feedMax!.volumeMl!.max);
    expect(feedMax!.volumeMl!.max).toBeLessThanOrEqual(500);

    const result = out.result as any;
    expect(result.totals.calendarDay.feeds.bottle).toMatchObject({
      loggedMl: 118,
      loggedOz: 4,
      loggedVolume: "4 oz",
      plannedMlRange: { min: 618, max: 633 },
      plannedOzRange: { min: 20.9, max: 21.4 },
      plannedVolume: "20.9–21.4 oz",
      projectedMlRange: { min: 736, max: 751 },
      projectedOzRange: { min: 24.9, max: 25.4 },
      projectedVolume: "24.9–25.4 oz",
    });

    // set_sleep_gradient also returns oz totals when wake zone changes.
    const grad = await runTool(dOz, "set_sleep_gradient", {
      rowId: "nap-2",
      canWakeFrom: "2026-12-08T15:00:00-05:00",
      shouldWakeBy: "2026-12-08T15:30:00-05:00",
    });
    expect(grad.ok).toBe(true);
    if (!grad.ok) return;
    expect((grad.result as any).totals.dayAndNight.feeds.bottle).toMatchObject({
      loggedOz: 4,
      loggedVolume: "4 oz",
    });
  });
});

describe("edit_plan_rows (LUL-68)", () => {
  const TZ = "America/New_York";
  const NOW_NY = new Date("2026-12-08T09:00:00-05:00");
  const ny = (hhmm: string) => new Date(`2026-12-08T${hhmm}:00-05:00`).toISOString();
  const rowsOf = (): PlanRow[] => [
    {
      id: "nap-1",
      kind: "nap",
      earliest: ny("08:57"),
      likely: ny("08:57"),
      latest: ny("08:57"),
      why: "Morning nap.",
      sleepEventId: "11111111-1111-4111-8111-111111111111",
      gradient: { canWakeFrom: ny("09:40"), ladder: [] },
    },
    { id: "feed-2", kind: "feed", earliest: ny("09:00"), likely: ny("09:10"), latest: ny("09:20"), why: "Feed.", method: "bottle", volumeMl: { min: 100, max: 130 } },
    { id: "nap-2", kind: "nap", earliest: ny("11:50"), likely: ny("12:15"), latest: ny("12:30"), why: "Midday nap.", gradient: { idealDown: ny("12:15"), ladder: [] } },
    { id: "feed-3", kind: "feed", earliest: ny("14:15"), likely: ny("14:30"), latest: ny("14:45"), why: "Feed." },
  ];
  const priorBottlesForEdit = [3, 4, 5].map((daysAgo) => {
    const start = new Date(`2026-12-0${8 - daysAgo}T10:00:00-05:00`);
    return {
      id: `00000000-0000-4000-8000-00000000030${daysAgo}`,
      babyId: "baby-1",
      type: "feed_bottle" as const,
      startAt: start,
      endAt: null,
      payload: { takenMl: 120 },
      source: "tap" as const,
      importJobId: null,
      memberId: null,
      createdAt: start,
      updatedAt: start,
      clientUpdatedAt: null,
      deletedAt: null,
      plannedRow: null,
      rev: 1,
    };
  });
  const draftWith = (
    rows: PlanRow[] | null,
    extra: {
      purpose?: string;
      correctionPending?: boolean;
      openSleep?: unknown;
      events?: unknown[];
    } = {},
  ): TurnDraft =>
    ({
      context: {
        now: NOW_NY,
        timeZone: TZ,
        volumeUnit: "ml",
        baby: { id: "baby-1" },
        events: extra.events ?? [],
        recentMilkFeeds: priorBottlesForEdit,
        day: { openSleep: extra.openSleep ?? null, lastWakeAt: null, napsToday: [] },
        plan: null,
      },
      purpose: extra.purpose ?? "chat",
      ...(extra.correctionPending ? { correctionPending: true } : {}),
      rows,
      events: new Map(),
      modelTies: new Map(),
      modelCanWake: [],
      planChanged: false,
      planAttempted: false,
    }) as unknown as TurnDraft;

  it("refuses an unknown rowId and lists the rows", async () => {
    const d = draftWith(rowsOf());
    const out = await runTool(d, "edit_plan_rows", { edits: [{ rowId: "feed-9", remove: true }] });
    expect(out).toEqual({
      ok: false,
      error: 'edits.0.rowId: the plan has no row "feed-9". Rows: nap-1, feed-2, nap-2, feed-3.',
    });
    expect(d.planChanged).toBe(false);
  });

  it("refuses when there is no plan yet", async () => {
    const out = await runTool(draftWith(null), "edit_plan_rows", {
      edits: [{ rowId: "feed-2", remove: true }],
    });
    expect(out).toMatchObject({ ok: false, error: expect.stringContaining("update_plan first") });
    // the refusal log names the field (LUL-80): the error starts with it
    expect(out.ok ? undefined : toolRuleField(out.error)).toBe("edits");
  });

  it("moves only the named row, keeps every other row object untouched, and keeps time order", async () => {
    const before = rowsOf();
    const d = draftWith(before);
    const out = await runTool(d, "edit_plan_rows", {
      edits: [{ rowId: "feed-2", earliest: "2026-12-08T09:40:00-05:00", likely: "2026-12-08T09:45:00-05:00", latest: "2026-12-08T10:00:00-05:00" }],
    });
    expect(out).toMatchObject({ ok: true, result: { saved: true, changed: ["feed-2"], removed: [] } });
    expect(d.planChanged).toBe(true);
    expect(d.rows!.map((r) => r.id)).toEqual(["nap-1", "feed-2", "nap-2", "feed-3"]);
    const feed2 = d.rows!.find((r) => r.id === "feed-2")!;
    expect(feed2).toEqual({ ...before[1], earliest: ny("09:40"), likely: ny("09:45"), latest: ny("10:00") });
    for (const id of ["nap-1", "nap-2", "feed-3"]) {
      expect(d.rows!.find((r) => r.id === id)).toBe(before.find((r) => r.id === id));
    }
  });

  it("re-sorts rows when an edit moves a row past another", async () => {
    const d = draftWith(rowsOf());
    await runTool(d, "edit_plan_rows", {
      edits: [{ rowId: "feed-2", earliest: "2026-12-08T12:45:00-05:00", likely: "2026-12-08T13:00:00-05:00", latest: "2026-12-08T13:15:00-05:00" }],
    });
    expect(d.rows!.map((r) => r.id)).toEqual(["nap-1", "nap-2", "feed-2", "feed-3"]);
  });

  it("removes a row with remove: true", async () => {
    const d = draftWith(rowsOf());
    const out = await runTool(d, "edit_plan_rows", { edits: [{ rowId: "feed-2", remove: true }] });
    expect(out).toMatchObject({ ok: true, result: { removed: ["feed-2"], rows: ["nap-1", "nap-2", "feed-3"] } });
    expect(d.rows!.map((r) => r.id)).toEqual(["nap-1", "nap-2", "feed-3"]);
  });

  it("checks the edited row again: time order, volume, and the sleep in progress", async () => {
    const order = await runTool(draftWith(rowsOf()), "edit_plan_rows", {
      edits: [{ rowId: "feed-2", likely: "2026-12-08T08:00:00-05:00" }],
    });
    expect(order).toMatchObject({
      ok: false,
      error: expect.stringContaining("set earliest, likely and latest so that earliest <= likely <= latest"),
    });

    const volume = await runTool(draftWith(rowsOf()), "edit_plan_rows", {
      edits: [{ rowId: "feed-2", volumeMl: { min: 150, max: 100 } }],
    });
    expect(volume).toMatchObject({ ok: false, error: expect.stringContaining("min must not be above max") });

    const sleepVolume = await runTool(draftWith(rowsOf()), "edit_plan_rows", {
      edits: [{ rowId: "nap-2", volumeMl: { min: 10, max: 20 } }],
    });
    expect(sleepVolume).toMatchObject({ ok: false, error: expect.stringContaining("only for feed rows") });

    const started = await runTool(draftWith(rowsOf()), "edit_plan_rows", {
      edits: [{ rowId: "nap-1", likely: "2026-12-08T09:30:00-05:00" }],
    });
    expect(started).toMatchObject({ ok: false, error: expect.stringContaining("set_sleep_gradient") });
  });

  it("refuses an edit with nothing to change, the same row twice, or a remove with times", async () => {
    const empty = await runTool(draftWith(rowsOf()), "edit_plan_rows", { edits: [{ rowId: "feed-2" }] });
    expect(empty).toMatchObject({ ok: false, error: expect.stringContaining("nothing to change") });
    const twice = await runTool(draftWith(rowsOf()), "edit_plan_rows", {
      edits: [{ rowId: "feed-2", remove: true }, { rowId: "feed-2", remove: true }],
    });
    expect(twice).toMatchObject({ ok: false, error: expect.stringContaining("twice") });
    const both = await runTool(draftWith(rowsOf()), "edit_plan_rows", {
      edits: [{ rowId: "feed-2", remove: true, likely: "2026-12-08T09:45:00-05:00" }],
    });
    expect(both).toMatchObject({ ok: false, error: expect.stringContaining("remove") });
  });

  it("LUL-177: allows Step-1 edit_plan_rows on purpose: 'plan' when a plan exists, while still refusing empty plans or removing all rows", async () => {
    const edit = {
      edits: [{ rowId: "feed-2", remove: true }],
      statusLine: "Morning nap in progress; next nap around 12:15 PM.",
    };
    const d = draftWith(rowsOf(), { purpose: "plan" });
    const ok = await runTool(d, "edit_plan_rows", edit);
    expect(ok).toMatchObject({ ok: true, result: { saved: true, removed: ["feed-2"] } });
    expect(d.planChanged).toBe(true);
    expect(d.statusLine).toBe("Morning nap in progress; next nap around 12:15 PM.");
    expect(d.rows!.map((r) => r.id)).toEqual(["nap-1", "nap-2", "feed-3"]);

    // Still refuses when there is no plan yet (null or []) — onboarding / first plan.
    for (const empty of [null, [] as PlanRow[]]) {
      const refused = await runTool(draftWith(empty, { purpose: "plan" }), "edit_plan_rows", edit);
      expect(refused).toMatchObject({ ok: false, error: expect.stringContaining("update_plan first") });
      expect(refused.ok ? undefined : toolRuleField(refused.error)).toBe("edits");
    }

    // Still refuses when edits would remove every row of the plan.
    const oneRow: PlanRow[] = [rowsOf()[1]!];
    const allRemoved = await runTool(draftWith(oneRow, { purpose: "plan" }), "edit_plan_rows", edit);
    expect(allRemoved).toMatchObject({ ok: false, error: expect.stringContaining("remove every row") });
    expect(allRemoved.ok ? undefined : toolRuleField(allRemoved.error)).toBe("edits");

    // Chat turns continue to work as before.
    expect((await runTool(draftWith(rowsOf()), "edit_plan_rows", edit)).ok).toBe(true);
  });

  it("LUL-177: allows removing or editing a row with a stale ended sleepEventId (stripping it on edit), while keeping active and unknown sleepEventIds protected", async () => {
    const staleId = "11111111-1111-4111-8111-111111111111";
    const endedSleep = {
      id: staleId,
      type: "sleep",
      startAt: new Date(ny("08:57")),
      endAt: new Date(ny("09:40")),
      deletedAt: null,
    };
    const activeSleep = {
      id: staleId,
      type: "sleep",
      startAt: new Date(ny("08:57")),
      endAt: null,
      deletedAt: null,
    };
    const deletedEndedSleep = {
      id: staleId,
      type: "sleep",
      startAt: new Date(ny("08:57")),
      endAt: new Date(ny("09:40")),
      deletedAt: new Date(ny("09:45")),
    };

    // Ended sleep: row can be removed.
    const dRemove = draftWith(rowsOf(), { purpose: "plan", events: [endedSleep] });
    const removed = await runTool(dRemove, "edit_plan_rows", {
      edits: [{ rowId: "nap-1", remove: true }],
    });
    expect(removed).toMatchObject({ ok: true, result: { saved: true, removed: ["nap-1"] } });
    expect(dRemove.rows!.map((r) => r.id)).toEqual(["feed-2", "nap-2", "feed-3"]);

    // Ended sleep: row can be edited instead of removed, and its stale sleepEventId is stripped.
    const dEdit = draftWith(rowsOf(), { purpose: "plan", events: [endedSleep] });
    const edited = await runTool(dEdit, "edit_plan_rows", {
      edits: [
        {
          rowId: "nap-1",
          earliest: "2026-12-08T10:15:00-05:00",
          likely: "2026-12-08T10:30:00-05:00",
          latest: "2026-12-08T10:45:00-05:00",
          why: "Re-planned morning nap.",
        },
      ],
    });
    expect(edited).toMatchObject({ ok: true, result: { saved: true, changed: ["nap-1"] } });
    const nap1 = dEdit.rows!.find((r) => r.id === "nap-1")!;
    expect(nap1.likely).toBe(ny("10:30"));
    expect(nap1.why).toBe("Re-planned morning nap.");
    expect(nap1.sleepEventId).toBeUndefined();
    expect("sleepEventId" in nap1).toBe(false);

    // Active open sleep (endAt === null): still protected from both removal and time edits.
    const activeRemove = await runTool(
      draftWith(rowsOf(), { purpose: "plan", events: [activeSleep], openSleep: activeSleep }),
      "edit_plan_rows",
      { edits: [{ rowId: "nap-1", remove: true }] },
    );
    expect(activeRemove).toMatchObject({ ok: false, error: expect.stringContaining("cannot be removed") });
    const activeMove = await runTool(
      draftWith(rowsOf(), { purpose: "plan", events: [activeSleep], openSleep: activeSleep }),
      "edit_plan_rows",
      { edits: [{ rowId: "nap-1", likely: "2026-12-08T09:10:00-05:00" }] },
    );
    expect(activeMove).toMatchObject({ ok: false, error: expect.stringContaining("set_sleep_gradient") });

    // Unknown sleepEventId (events: []) or soft-deleted sleep: remains protected as in-progress.
    for (const events of [[], [deletedEndedSleep]]) {
      const unkRemove = await runTool(draftWith(rowsOf(), { purpose: "plan", events }), "edit_plan_rows", {
        edits: [{ rowId: "nap-1", remove: true }],
      });
      expect(unkRemove).toMatchObject({ ok: false, error: expect.stringContaining("cannot be removed") });
      const unkMove = await runTool(draftWith(rowsOf(), { purpose: "plan", events }), "edit_plan_rows", {
        edits: [{ rowId: "nap-1", likely: "2026-12-08T09:10:00-05:00" }],
      });
      expect(unkMove).toMatchObject({ ok: false, error: expect.stringContaining("set_sleep_gradient") });
    }
  });

  it("ties the sleep in progress first: its row cannot be moved or removed, and loses its put-down zone (review 2)", async () => {
    const openSleep = {
      id: "22222222-2222-4222-8222-222222222222",
      type: "sleep",
      startAt: new Date(ny("12:10")),
      endAt: null,
      deletedAt: null,
    };
    const rows: PlanRow[] = [
      { id: "nap-2", kind: "nap", earliest: ny("12:00"), likely: ny("12:15"), latest: ny("12:30"), why: "Midday nap.", gradient: { cueFrom: ny("11:55"), idealDown: ny("12:15"), mustDownBy: ny("12:30"), canWakeFrom: ny("13:15"), ladder: [] } },
      { id: "feed-3", kind: "feed", earliest: ny("14:15"), likely: ny("14:30"), latest: ny("14:45"), why: "Feed." },
    ];
    const move = await runTool(draftWith(rows, { openSleep }), "edit_plan_rows", {
      edits: [{ rowId: "nap-2", likely: "2026-12-08T12:20:00-05:00" }],
    });
    expect(move).toMatchObject({ ok: false, error: expect.stringContaining("sleep in progress") });
    const remove = await runTool(draftWith(rows, { openSleep }), "edit_plan_rows", {
      edits: [{ rowId: "nap-2", remove: true }],
    });
    expect(remove).toMatchObject({ ok: false, error: expect.stringContaining("cannot be removed") });
    const d = draftWith(rows, { openSleep });
    const feed = await runTool(d, "edit_plan_rows", {
      edits: [{ rowId: "feed-3", earliest: "2026-12-08T14:30:00-05:00", likely: "2026-12-08T14:45:00-05:00", latest: "2026-12-08T15:00:00-05:00" }],
    });
    expect(feed.ok).toBe(true);
    const nap2 = d.rows!.find((r) => r.id === "nap-2")!;
    expect(nap2.sleepEventId).toBe(openSleep.id);
    expect(nap2.gradient).toEqual({ canWakeFrom: ny("13:15"), ladder: [] });
  });

  it("takes a new why and clears dueNow on request, or when a feed moves past now + 30 min (review 4)", async () => {
    const due: PlanRow = { id: "feed-1", kind: "feed", earliest: ny("08:45"), likely: ny("09:00"), latest: ny("09:15"), why: "Due now.", dueNow: true };
    const cleared = draftWith([due, ...rowsOf().slice(2)]);
    expect((await runTool(cleared, "edit_plan_rows", { edits: [{ rowId: "feed-1", dueNow: false, why: "A little later." }] })).ok).toBe(true);
    expect(cleared.rows!.find((r) => r.id === "feed-1")).toEqual({ ...(({ dueNow: _d, ...rest }) => rest)(due), why: "A little later." });

    const moved = draftWith([due, ...rowsOf().slice(2)]);
    const out = await runTool(moved, "edit_plan_rows", {
      edits: [{ rowId: "feed-1", earliest: "2026-12-08T10:00:00-05:00", likely: "2026-12-08T10:15:00-05:00", latest: "2026-12-08T10:30:00-05:00" }],
    });
    expect(out).toMatchObject({ ok: true, result: { note: expect.stringContaining("not marked dueNow") } });
    expect(moved.rows!.find((r) => r.id === "feed-1")!.dueNow).toBeUndefined();

    const sleepDue = await runTool(draftWith(rowsOf()), "edit_plan_rows", { edits: [{ rowId: "nap-2", dueNow: true }] });
    expect(sleepDue).toMatchObject({ ok: false, error: expect.stringContaining("only a feed row") });
  });

  it("returns the plan totals, and says when a sleep moved so far its zones were dropped (review 4)", async () => {
    const d = draftWith(rowsOf());
    const out = await runTool(d, "edit_plan_rows", {
      edits: [{ rowId: "nap-2", earliest: "2026-12-08T15:45:00-05:00", likely: "2026-12-08T16:00:00-05:00", latest: "2026-12-08T16:15:00-05:00" }],
    });
    expect(out).toMatchObject({ ok: true, result: { totals: expect.any(Object) } });
    expect((out as any).result.note).toContain("nap-2 moved more than 3 h");
    expect(d.rows!.find((r) => r.id === "nap-2")!.gradient).toBeUndefined();
  });
});

describe("LUL-142: soft tool notes for wakeWindows and feedGaps", () => {
  const TZ = "America/New_York";

  function makeEvent(
    id: string,
    type: "sleep" | "feed_bottle" | "feed_breast",
    startIso: string,
    endIso: string | null = null,
    payload: Record<string, unknown> = {},
  ) {
    const start = new Date(startIso);
    return {
      id,
      babyId: "baby-1",
      type,
      startAt: start,
      endAt: endIso ? new Date(endIso) : null,
      payload,
      source: "tap" as const,
      importJobId: null,
      memberId: null,
      createdAt: start,
      updatedAt: start,
      clientUpdatedAt: null,
      deletedAt: null,
      plannedRow: null,
      rev: 1,
    };
  }

  function makeDraft(options: {
    now: Date;
    events: ReturnType<typeof makeEvent>[];
    rows?: PlanRow[] | null;
    ageDays?: number;
    purpose?: "plan" | "chat";
  }): TurnDraft {
    const ageDays = options.ageDays ?? 90; // 12-14 weeks: wakeWindowMin [75, 100]
    const openSleep = options.events.find((e) => e.type === "sleep" && e.endAt === null) ?? null;
    const lastFinished = options.events
      .filter((e) => e.type === "sleep" && e.endAt !== null)
      .sort((a, b) => a.endAt!.getTime() - b.endAt!.getTime())
      .at(-1);
    return {
      context: {
        now: options.now,
        timeZone: TZ,
        volumeUnit: "ml",
        baby: { id: "baby-1", pronoun: "she" },
        age: { ageDays, ageWeeks: Math.floor(ageDays / 7), referenceAgeDays: ageDays },
        reference: ageReference(ageDays),
        events: options.events,
        day: {
          openSleep,
          lastWakeAt: openSleep ? null : (lastFinished?.endAt ?? null),
          dayStart: new Date("2026-12-08T06:30:00-05:00"),
          napsToday: [],
        },
        plan: null,
      },
      purpose: options.purpose ?? "plan",
      rows: options.rows ?? null,
      events: new Map(),
      modelTies: new Map(),
      modelCanWake: [],
      planChanged: false,
      planAttempted: false,
      receipts: [],
      factsSaved: [],
      planMayChange: false,
    } as unknown as TurnDraft;
  }

  it("emits exact locked wake-window soft note for 15:02 -> 17:00 (118 min) on update_plan and clears after edit_plan_rows", async () => {
    const now = new Date("2026-12-08T15:05:00-05:00");
    const nap3 = makeEvent(
      "00000000-0000-4000-8000-000000000101",
      "sleep",
      "2026-12-08T14:30:00-05:00",
      "2026-12-08T15:02:00-05:00",
    );
    const d = makeDraft({ now, events: [nap3] });

    const up = await runTool(d, "update_plan", {
      rows: [
        {
          id: "nap-4",
          kind: "nap",
          earliest: "2026-12-08T16:45:00-05:00",
          likely: "2026-12-08T17:00:00-05:00",
          latest: "2026-12-08T17:15:00-05:00",
          durationMin: 30,
          why: "Late afternoon catnap.",
        },
        {
          id: "bedtime",
          kind: "bedtime",
          earliest: "2026-12-08T18:45:00-05:00",
          likely: "2026-12-08T19:00:00-05:00",
          latest: "2026-12-08T19:15:00-05:00",
          durationMin: 660,
          why: "Bedtime.",
        },
      ],
    });
    expect(up.ok).toBe(true);
    if (!up.ok) return;
    const res = up.result as any;
    expect(res.totals.wakeWindows.exceedsAgeMaxByMin).toBe(18);
    expect(res.note).toBe(
      "Awake stretch before nap-4 (15:02–17:00) is 118 min, 18 min above the usual 75–100 min range for this age. Short naps shorten the next wake window; tighten with edit_plan_rows unless the parent asked for that time or an anchor sets it.",
    );

    // Hard 2x guard in guards.ts remains untouched (118 <= 200 -> 0 sleepProblems).
    const bounds = inspectBounds({
      rows: d.rows!,
      now,
      ageDays: 90,
      reference: d.context.reference!.row,
      lastWakeAt: nap3.endAt,
      openSleepId: null,
      napsLoggedToday: 3,
      timeZone: TZ,
    });
    expect(bounds.sleepProblems).toEqual([]);

    // Tightening nap-4 to 16:30 (88 min <= 100) via edit_plan_rows clears the note.
    const edited = await runTool(d, "edit_plan_rows", {
      edits: [
        {
          rowId: "nap-4",
          earliest: "2026-12-08T16:15:00-05:00",
          likely: "2026-12-08T16:30:00-05:00",
          latest: "2026-12-08T16:45:00-05:00",
        },
        {
          rowId: "bedtime",
          earliest: "2026-12-08T18:15:00-05:00",
          likely: "2026-12-08T18:30:00-05:00",
          latest: "2026-12-08T18:45:00-05:00",
        },
      ],
    });
    expect(edited.ok).toBe(true);
    if (!edited.ok) return;
    expect((edited.result as any).totals.wakeWindows.exceedsAgeMaxByMin).toBe(0);
    expect((edited.result as any).note).toBeUndefined();
  });

  it("enforces exact ageMax boundary for wake-window soft note (100 min silent, 101 min fires)", async () => {
    const now = new Date("2026-12-08T15:05:00-05:00");
    const nap3 = makeEvent(
      "00000000-0000-4000-8000-000000000102",
      "sleep",
      "2026-12-08T14:30:00-05:00",
      "2026-12-08T15:00:00-05:00",
    );

    const dAtMax = makeDraft({ now, events: [nap3] });
    const resAtMax = await runTool(dAtMax, "update_plan", {
      rows: [
        {
          id: "nap-4",
          kind: "nap",
          earliest: "2026-12-08T16:25:00-05:00",
          likely: "2026-12-08T16:40:00-05:00",
          latest: "2026-12-08T16:55:00-05:00",
          durationMin: 30,
          why: "Afternoon nap.",
        },
      ],
    });
    expect(resAtMax.ok).toBe(true);
    if (!resAtMax.ok) return;
    expect((resAtMax.result as any).note).toBeUndefined();

    const dOver = makeDraft({ now, events: [nap3] });
    const resOver = await runTool(dOver, "update_plan", {
      rows: [
        {
          id: "nap-4",
          kind: "nap",
          earliest: "2026-12-08T16:26:00-05:00",
          likely: "2026-12-08T16:41:00-05:00",
          latest: "2026-12-08T16:56:00-05:00",
          durationMin: 30,
          why: "Afternoon nap.",
        },
      ],
    });
    expect(resOver.ok).toBe(true);
    if (!resOver.ok) return;
    expect((resOver.result as any).note).toContain("101 min, 1 min above the usual 75–100 min range");
  });

  it("updates open nap stretch and soft note when set_sleep_gradient changes shouldWakeBy", async () => {
    const now = new Date("2026-12-08T13:30:00-05:00");
    const openNap = makeEvent(
      "00000000-0000-4000-8000-000000000103",
      "sleep",
      "2026-12-08T13:00:00-05:00",
      null,
    );
    const d = makeDraft({
      now,
      events: [openNap],
      rows: [
        {
          id: "nap-2",
          kind: "nap",
          earliest: "2026-12-08T12:45:00-05:00",
          likely: "2026-12-08T13:00:00-05:00",
          latest: "2026-12-08T13:15:00-05:00",
          sleepEventId: openNap.id,
        },
        {
          id: "nap-3",
          kind: "nap",
          earliest: "2026-12-08T15:45:00-05:00",
          likely: "2026-12-08T16:00:00-05:00",
          latest: "2026-12-08T16:15:00-05:00",
          durationMin: 40,
        },
      ],
    });

    // Short wake by 14:00 -> 14:00 to 16:00 is 120 min (> 100) -> note fires!
    const shortWake = await runTool(d, "set_sleep_gradient", {
      rowId: "nap-2",
      shouldWakeBy: "2026-12-08T14:00:00-05:00",
    });
    expect(shortWake.ok).toBe(true);
    if (!shortWake.ok) return;
    expect((shortWake.result as any).totals.wakeWindows.exceedsAgeMaxByMin).toBe(20);
    expect((shortWake.result as any).note).toBe(
      "Awake stretch before nap-3 (14:00–16:00) is 120 min, 20 min above the usual 75–100 min range for this age. Short naps shorten the next wake window; tighten with edit_plan_rows unless the parent asked for that time or an anchor sets it.",
    );

    // Extending wake by to 14:30 -> 14:30 to 16:00 is 90 min (<= 100) -> note clears!
    const longerWake = await runTool(d, "set_sleep_gradient", {
      rowId: "nap-2",
      shouldWakeBy: "2026-12-08T14:30:00-05:00",
    });
    expect(longerWake.ok).toBe(true);
    if (!longerWake.ok) return;
    expect((longerWake.result as any).totals.wakeWindows.exceedsAgeMaxByMin).toBe(0);
    expect((longerWake.result as any).note).toBeUndefined();
  });

  it("never nags into the past when already past ageMax: silent within 15 min of now, emits exact Already awake note beyond 15 min", async () => {
    const now = new Date("2026-12-08T15:00:00-05:00");
    // Awake 110 min already (ageMax = 100)
    const nap2 = makeEvent(
      "00000000-0000-4000-8000-000000000104",
      "sleep",
      "2026-12-08T12:10:00-05:00",
      "2026-12-08T13:10:00-05:00",
    );

    // Case 1: next nap at now + 10 min -> NO note
    const dSoon = makeDraft({ now, events: [nap2] });
    const resSoon = await runTool(dSoon, "update_plan", {
      rows: [
        {
          id: "nap-3",
          kind: "nap",
          earliest: "2026-12-08T15:00:00-05:00",
          likely: "2026-12-08T15:10:00-05:00",
          latest: "2026-12-08T15:25:00-05:00",
          durationMin: 45,
          why: "Right away.",
        },
        {
          id: "bedtime",
          kind: "bedtime",
          earliest: "2026-12-08T17:10:00-05:00",
          likely: "2026-12-08T17:25:00-05:00",
          latest: "2026-12-08T17:40:00-05:00",
          durationMin: 660,
          why: "Bedtime.",
        },
      ],
    });
    expect(resSoon.ok).toBe(true);
    if (!resSoon.ok) return;
    expect((resSoon.result as any).note).toBeUndefined();

    // Case 1b: next nap at now + 10 min, but later planned->planned stretch exceeds max -> normal note for later stretch!
    const dLaterOver = makeDraft({ now, events: [nap2] });
    const resLaterOver = await runTool(dLaterOver, "update_plan", {
      rows: [
        {
          id: "nap-3",
          kind: "nap",
          earliest: "2026-12-08T15:00:00-05:00",
          likely: "2026-12-08T15:10:00-05:00",
          latest: "2026-12-08T15:25:00-05:00",
          durationMin: 30, // ends 15:40
          why: "Right away.",
        },
        {
          id: "bedtime",
          kind: "bedtime",
          earliest: "2026-12-08T17:25:00-05:00",
          likely: "2026-12-08T17:40:00-05:00", // 120 min after 15:40 (> 100)
          latest: "2026-12-08T17:55:00-05:00",
          durationMin: 660,
          why: "Bedtime.",
        },
      ],
    });
    expect(resLaterOver.ok).toBe(true);
    if (!resLaterOver.ok) return;
    expect((resLaterOver.result as any).note).toBe(
      "Awake stretch before bedtime (15:40–17:40) is 120 min, 20 min above the usual 75–100 min range for this age. Short naps shorten the next wake window; tighten with edit_plan_rows unless the parent asked for that time or an anchor sets it.",
    );

    // Case 2: next nap at now + 40 min -> exact P&D locked "Already awake" note
    const dLate = makeDraft({ now, events: [nap2] });
    const resLate = await runTool(dLate, "update_plan", {
      rows: [
        {
          id: "nap-3",
          kind: "nap",
          earliest: "2026-12-08T15:25:00-05:00",
          likely: "2026-12-08T15:40:00-05:00",
          latest: "2026-12-08T15:55:00-05:00",
          durationMin: 45,
          why: "Afternoon nap.",
        },
      ],
    });
    expect(resLate.ok).toBe(true);
    if (!resLate.ok) return;
    expect((resLate.result as any).note).toBe(
      "Already awake 110 min, past the usual 100-min max for this age. Put nap-3 within 15 min of now with edit_plan_rows unless the parent asked for that time.",
    );
  });

  it("emits exact locked feed-gap soft note for Clement's 90 ml @ 14:49 -> 15:50 (61 min) case and clears via edit_plan_rows", async () => {
    const now = new Date("2026-12-08T15:05:00-05:00");
    const bottle = makeEvent(
      "00000000-0000-4000-8000-000000000105",
      "feed_bottle",
      "2026-12-08T14:49:00-05:00",
      null,
      { takenMl: 90 },
    );
    const d = makeDraft({ now, events: [bottle] });

    const up = await runTool(d, "update_plan", {
      rows: [
        {
          id: "feed-4",
          kind: "feed",
          earliest: "2026-12-08T15:35:00-05:00",
          likely: "2026-12-08T15:50:00-05:00",
          latest: "2026-12-08T16:05:00-05:00",
          method: "bottle",
          volumeMl: { min: 90, max: 120 },
          why: "Afternoon bottle.",
        },
      ],
    });
    expect(up.ok).toBe(true);
    if (!up.ok) return;
    const res = up.result as any;
    expect(res.totals.feedGaps.underMinByMin).toBe(59);
    expect(res.note).toBe(
      "Feed gap before feed-4 (14:49–15:50) is 61 min, 59 min under the usual 120-min minimum for this age after a full feed. Move it later with edit_plan_rows unless the parent asked for that time.",
    );

    // Widening via edit_plan_rows to 17:00 (131 min >= 120) clears the note.
    const edited = await runTool(d, "edit_plan_rows", {
      edits: [
        {
          rowId: "feed-4",
          earliest: "2026-12-08T16:45:00-05:00",
          likely: "2026-12-08T17:00:00-05:00",
          latest: "2026-12-08T17:15:00-05:00",
        },
      ],
    });
    expect(edited.ok).toBe(true);
    if (!edited.ok) return;
    expect((edited.result as any).totals.feedGaps.underMinByMin).toBe(0);
    expect((edited.result as any).note).toBeUndefined();
  });

  it("emits both wake-window and feed-gap soft notes when both fire, and clears each independently", async () => {
    const now = new Date("2026-12-08T15:05:00-05:00");
    const nap3 = makeEvent(
      "00000000-0000-4000-8000-000000000106",
      "sleep",
      "2026-12-08T14:30:00-05:00",
      "2026-12-08T15:02:00-05:00",
    );
    const bottle = makeEvent(
      "00000000-0000-4000-8000-000000000107",
      "feed_bottle",
      "2026-12-08T14:49:00-05:00",
      null,
      { takenMl: 90 },
    );
    const d = makeDraft({ now, events: [nap3, bottle] });

    const up = await runTool(d, "update_plan", {
      rows: [
        {
          id: "feed-4",
          kind: "feed",
          earliest: "2026-12-08T15:35:00-05:00",
          likely: "2026-12-08T15:50:00-05:00",
          latest: "2026-12-08T16:05:00-05:00",
          method: "bottle",
          why: "Bottle.",
        },
        {
          id: "nap-4",
          kind: "nap",
          earliest: "2026-12-08T16:45:00-05:00",
          likely: "2026-12-08T17:00:00-05:00",
          latest: "2026-12-08T17:15:00-05:00",
          durationMin: 30,
          why: "Catnap.",
        },
      ],
    });
    expect(up.ok).toBe(true);
    if (!up.ok) return;
    const note = (up.result as any).note as string;
    expect(note).toContain("Awake stretch before nap-4 (15:02–17:00) is 118 min");
    expect(note).toContain("Feed gap before feed-4 (14:49–15:50) is 61 min");

    // Fix only feed-4 -> feed-gap note clears, wake-window note remains.
    const fixFeed = await runTool(d, "edit_plan_rows", {
      edits: [
        {
          rowId: "feed-4",
          earliest: "2026-12-08T17:20:00-05:00",
          likely: "2026-12-08T17:35:00-05:00",
          latest: "2026-12-08T17:50:00-05:00",
        },
      ],
    });
    expect(fixFeed.ok).toBe(true);
    if (!fixFeed.ok) return;
    expect((fixFeed.result as any).note).toContain("Awake stretch before nap-4");
    expect((fixFeed.result as any).note).not.toContain("Feed gap before");

    // Fix nap-4 -> both notes cleared.
    const fixNap = await runTool(d, "edit_plan_rows", {
      edits: [
        {
          rowId: "nap-4",
          earliest: "2026-12-08T16:15:00-05:00",
          likely: "2026-12-08T16:30:00-05:00",
          latest: "2026-12-08T16:45:00-05:00",
        },
      ],
    });
    expect(fixNap.ok).toBe(true);
    if (!fixNap.ok) return;
    expect((fixNap.result as any).note).toBeUndefined();
  });

  it("uses 90-min feed-gap minimum for newborns (< 28 d) and stays silent for tiny snacks, dream feeds, dueNow, and LUL-117 night-window feeds", async () => {
    const now = new Date("2026-12-08T14:30:00-05:00");
    const bottle = makeEvent(
      "00000000-0000-4000-8000-000000000108",
      "feed_bottle",
      "2026-12-08T14:00:00-05:00",
      null,
      { takenMl: 70 },
    );

    // Newborn (20 d): 89 min -> fires with 90-min minimum; 90 min -> silent
    const dNbUnder = makeDraft({ now, events: [bottle], ageDays: 20 });
    const resNbUnder = await runTool(dNbUnder, "update_plan", {
      rows: [
        {
          id: "feed-2",
          kind: "feed",
          earliest: "2026-12-08T15:15:00-05:00",
          likely: "2026-12-08T15:29:00-05:00",
          latest: "2026-12-08T15:45:00-05:00",
          why: "Newborn bottle.",
        },
      ],
    });
    expect(resNbUnder.ok).toBe(true);
    if (!resNbUnder.ok) return;
    expect((resNbUnder.result as any).note).toBe(
      "Feed gap before feed-2 (14:00–15:29) is 89 min, 1 min under the usual 90-min minimum for this age after a full feed. Move it later with edit_plan_rows unless the parent asked for that time.",
    );

    const dNbOk = makeDraft({ now, events: [bottle], ageDays: 20 });
    const resNbOk = await runTool(dNbOk, "update_plan", {
      rows: [
        {
          id: "feed-2",
          kind: "feed",
          earliest: "2026-12-08T15:15:00-05:00",
          likely: "2026-12-08T15:30:00-05:00",
          latest: "2026-12-08T15:45:00-05:00",
          why: "Newborn bottle.",
        },
      ],
    });
    expect(resNbOk.ok).toBe(true);
    if (!resNbOk.ok) return;
    expect((resNbOk.result as any).note).toBeUndefined();

    // Tiny snack (40 ml) -> silent
    const snack = makeEvent(
      "00000000-0000-4000-8000-000000000109",
      "feed_bottle",
      "2026-12-08T14:20:00-05:00",
      null,
      { takenMl: 40 },
    );
    const dSnack = makeDraft({ now, events: [snack], ageDays: 90 });
    const resSnack = await runTool(dSnack, "update_plan", {
      rows: [
        {
          id: "feed-2",
          kind: "feed",
          earliest: "2026-12-08T15:00:00-05:00",
          likely: "2026-12-08T15:15:00-05:00",
          latest: "2026-12-08T15:30:00-05:00",
          why: "Regular bottle.",
        },
      ],
    });
    expect(resSnack.ok).toBe(true);
    if (!resSnack.ok) return;
    expect((resSnack.result as any).note).toBeUndefined();

    // dream_feed, dueNow, and LUL-117 night-window feed -> silent
    const eveningNow = new Date("2026-12-08T18:50:00-05:00");
    const eveningBottle = makeEvent(
      "00000000-0000-4000-8000-000000000110",
      "feed_bottle",
      "2026-12-08T18:40:00-05:00",
      null,
      { takenMl: 120 },
    );
    const dExcluded = makeDraft({ now: eveningNow, events: [eveningBottle], ageDays: 119 });
    const resExcluded = await runTool(dExcluded, "update_plan", {
      rows: [
        {
          id: "feed-due",
          kind: "feed",
          earliest: "2026-12-08T18:45:00-05:00",
          likely: "2026-12-08T18:55:00-05:00",
          latest: "2026-12-08T19:10:00-05:00",
          dueNow: true,
          why: "Due now.",
        },
        {
          id: "bedtime",
          kind: "bedtime",
          earliest: "2026-12-08T19:00:00-05:00",
          likely: "2026-12-08T19:15:00-05:00",
          latest: "2026-12-08T19:30:00-05:00",
          durationMin: 660,
          why: "Bedtime.",
        },
        {
          id: "feed-post-bed",
          kind: "feed",
          earliest: "2026-12-08T19:45:00-05:00",
          likely: "2026-12-08T20:00:00-05:00",
          latest: "2026-12-08T20:15:00-05:00",
          why: "Inside LUL-117 window.",
        },
        {
          id: "dream-feed",
          kind: "dream_feed",
          earliest: "2026-12-08T20:05:00-05:00",
          likely: "2026-12-08T20:15:00-05:00",
          latest: "2026-12-08T20:30:00-05:00",
          why: "Dream feed.",
        },
      ],
    });
    expect(resExcluded.ok).toBe(true);
    if (!resExcluded.ok) return;
    expect((resExcluded.result as any).note).toBeUndefined();
  });
});

describe("LUL-137: volumeMl rounding, breast stripping, and 3-bottles-in-7d gate in update_plan & edit_plan_rows", () => {
  const TZ = "America/New_York";
  const NOW_NY = new Date("2026-12-08T14:00:00-05:00");

  function bottleEvent(id: string, iso: string, payload: Record<string, unknown> = { takenMl: 120 }) {
    const start = new Date(iso);
    return {
      id,
      babyId: "baby-1",
      type: "feed_bottle" as const,
      startAt: start,
      endAt: null,
      payload,
      source: "tap" as const,
      importJobId: null,
      memberId: null,
      createdAt: start,
      updatedAt: start,
      clientUpdatedAt: null,
      deletedAt: null,
      plannedRow: null,
      rev: 1,
    };
  }

  function makeDraft(options: {
    events?: ReturnType<typeof bottleEvent>[];
    recentMilkFeeds?: ReturnType<typeof bottleEvent>[];
    rows?: PlanRow[] | null;
    volumeUnit?: "ml" | "oz";
    purpose?: "plan" | "chat";
  }): TurnDraft {
    const unit = options.volumeUnit ?? "ml";
    return {
      context: {
        now: NOW_NY,
        timeZone: TZ,
        volumeUnit: unit,
        family: { volumeUnit: unit },
        baby: { id: "baby-1", pronoun: "she", feedingTypes: ["pumped"] },
        events: options.events ?? [],
        ...(options.recentMilkFeeds ? { recentMilkFeeds: options.recentMilkFeeds } : {}),
        day: { openSleep: null, lastWakeAt: null, dayStart: null, napsToday: [] },
        plan: null,
      },
      purpose: options.purpose ?? "plan",
      rows: options.rows ?? null,
      events: new Map(),
      modelTies: new Map(),
      modelCanWake: [],
      planChanged: false,
      planAttempted: false,
      receipts: [],
      factsSaved: [],
      planMayChange: false,
    } as unknown as TurnDraft;
  }

  it("strips volumeMl in update_plan when fewer than 3 bottles are logged in the last 7 days", async () => {
    // 2 bottles in last 7 days + 1 bottle 8 days ago -> gate blocks volumeMl
    const d = makeDraft({
      recentMilkFeeds: [
        bottleEvent("00000000-0000-4000-8000-000000000201", "2026-11-30T10:00:00-05:00"),
        bottleEvent("00000000-0000-4000-8000-000000000202", "2026-12-06T10:00:00-05:00"),
        bottleEvent("00000000-0000-4000-8000-000000000203", "2026-12-08T10:00:00-05:00"),
      ],
    });
    const out = await runTool(d, "update_plan", {
      rows: [
        {
          id: "feed-1",
          kind: "feed",
          earliest: "2026-12-08T15:45:00-05:00",
          likely: "2026-12-08T16:00:00-05:00",
          latest: "2026-12-08T16:15:00-05:00",
          method: "bottle",
          volumeMl: { min: 112, max: 128 },
          why: "Afternoon bottle.",
        },
        {
          id: "dream-feed",
          kind: "dream_feed",
          earliest: "2026-12-08T22:15:00-05:00",
          likely: "2026-12-08T22:30:00-05:00",
          latest: "2026-12-08T22:45:00-05:00",
          method: "bottle",
          volumeMl: { min: 100, max: 120 },
          why: "Dream feed.",
        },
      ],
    });
    expect(out.ok).toBe(true);
    expect(d.rows?.find((r) => r.id === "feed-1")?.volumeMl).toBeUndefined();
    expect(d.rows?.find((r) => r.id === "dream-feed")?.volumeMl).toBeUndefined();
  });

  it("rounds ml volumes to nearest 5 ml when >= 3 bottles in 7d and ALWAYS strips volumeMl on method === breast", async () => {
    const threeBottles = [
      bottleEvent("00000000-0000-4000-8000-000000000211", "2026-12-02T10:00:00-05:00"),
      bottleEvent("00000000-0000-4000-8000-000000000212", "2026-12-05T10:00:00-05:00"),
      bottleEvent("00000000-0000-4000-8000-000000000213", "2026-12-08T10:00:00-05:00"),
    ];
    const d = makeDraft({ recentMilkFeeds: threeBottles });
    const out = await runTool(d, "update_plan", {
      rows: [
        {
          id: "feed-1",
          kind: "feed",
          earliest: "2026-12-08T15:45:00-05:00",
          likely: "2026-12-08T16:00:00-05:00",
          latest: "2026-12-08T16:15:00-05:00",
          method: "bottle",
          volumeMl: { min: 112, max: 128 },
          why: "Afternoon bottle.",
        },
        {
          id: "feed-2",
          kind: "feed",
          earliest: "2026-12-08T18:45:00-05:00",
          likely: "2026-12-08T19:00:00-05:00",
          latest: "2026-12-08T19:15:00-05:00",
          method: "breast",
          volumeMl: { min: 110, max: 130 },
          why: "Evening nursing feed.",
        },
      ],
    });
    expect(out.ok).toBe(true);
    expect(d.rows?.find((r) => r.id === "feed-1")?.volumeMl).toEqual({ min: 110, max: 130 });
    expect(d.rows?.find((r) => r.id === "feed-2")?.volumeMl).toBeUndefined();
  });

  it("enforces breast stripping, 3-bottle gate, and nearest-5 ml rounding in edit_plan_rows", async () => {
    const initialRows: PlanRow[] = [
      {
        id: "feed-bottle",
        kind: "feed",
        earliest: "2026-12-08T15:45:00-05:00",
        likely: "2026-12-08T16:00:00-05:00",
        latest: "2026-12-08T16:15:00-05:00",
        method: "bottle",
        why: "Bottle.",
      },
      {
        id: "feed-breast",
        kind: "feed",
        earliest: "2026-12-08T18:45:00-05:00",
        likely: "2026-12-08T19:00:00-05:00",
        latest: "2026-12-08T19:15:00-05:00",
        method: "breast",
        why: "Nursing.",
      },
    ];

    // Under 3 bottles -> edit volumeMl stripped on bottle row too.
    const dUnder = makeDraft({
      purpose: "chat",
      rows: initialRows,
      recentMilkFeeds: [
        bottleEvent("00000000-0000-4000-8000-000000000221", "2026-12-08T10:00:00-05:00"),
      ],
    });
    const outUnder = await runTool(dUnder, "edit_plan_rows", {
      edits: [{ rowId: "feed-bottle", volumeMl: { min: 112, max: 128 } }],
    });
    expect(outUnder.ok).toBe(true);
    expect(dUnder.rows?.find((r) => r.id === "feed-bottle")?.volumeMl).toBeUndefined();

    // >= 3 bottles -> bottle row gets nearest-5 ml rounding, breast row STILL strips volumeMl.
    const dReady = makeDraft({
      purpose: "chat",
      rows: initialRows,
      recentMilkFeeds: [
        bottleEvent("00000000-0000-4000-8000-000000000231", "2026-12-03T10:00:00-05:00"),
        bottleEvent("00000000-0000-4000-8000-000000000232", "2026-12-06T10:00:00-05:00"),
        bottleEvent("00000000-0000-4000-8000-000000000233", "2026-12-08T10:00:00-05:00"),
      ],
    });
    const outReady = await runTool(dReady, "edit_plan_rows", {
      edits: [
        { rowId: "feed-bottle", volumeMl: { min: 113, max: 127 } },
        { rowId: "feed-breast", volumeMl: { min: 110, max: 130 } },
      ],
    });
    expect(outReady.ok).toBe(true);
    expect(dReady.rows?.find((r) => r.id === "feed-bottle")?.volumeMl).toEqual({ min: 115, max: 125 });
    expect(dReady.rows?.find((r) => r.id === "feed-breast")?.volumeMl).toBeUndefined();

    // Time-only edit (no edit.volumeMl) ALSO strips stale row.volumeMl when < 3 bottles in 7d or on breast rows.
    const staleRows: PlanRow[] = [
      {
        ...initialRows[0]!,
        volumeMl: { min: 110, max: 130 },
      },
      {
        ...initialRows[1]!,
        volumeMl: { min: 100, max: 120 },
      },
    ];
    const dStaleUnder = makeDraft({
      purpose: "chat",
      rows: staleRows,
      recentMilkFeeds: [
        bottleEvent("00000000-0000-4000-8000-000000000241", "2026-12-08T10:00:00-05:00"),
      ],
    });
    const outStale = await runTool(dStaleUnder, "edit_plan_rows", {
      edits: [
        { rowId: "feed-bottle", why: "Moved slightly." },
        { rowId: "feed-breast", why: "Nursing later." },
      ],
    });
    expect(outStale.ok).toBe(true);
    expect(dStaleUnder.rows?.find((r) => r.id === "feed-bottle")?.volumeMl).toBeUndefined();
    expect(dStaleUnder.rows?.find((r) => r.id === "feed-breast")?.volumeMl).toBeUndefined();
  });
});
