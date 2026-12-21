import { describe, expect, it } from "vitest";

import type { EventRow } from "../serialize";
import { MAX_PLAN_ROWS } from "../tools/schemas";

import { referenceRow } from "./age";
import { findInternalLeak, inspectBounds, newbornFeedGapProblems, unsafeAdvice } from "./guards";
import {
  carryNewbornFeeds,
  fillNewbornFeeds,
  hungerCueLine,
  medianFeedIntervalMs,
  movedFeedWhy,
  NEWBORN_FEED_WHY,
  NEWBORN_FEEDS_RULE,
  newbornFeedBand,
  newbornFeedGaps,
  newbornFeedPlan,
  newbornFeedsForModel,
  statusLineWithMovedFeeds,
  withHungerCueLine,
  withoutNewTailFeeds,
  type NewbornFeedPlan,
} from "./newborn-feeds";
import { syncOverdueFeeds } from "./plans";
import type { PlanRow } from "./types";

const MIN = 60_000;
const NOW = new Date("2026-12-09T00:00:00.000Z");
/** `minutes` from NOW, as ISO. */
const t = (minutes: number) => new Date(NOW.getTime() + minutes * MIN).toISOString();

const logged = (type: string, minutes: number, extra: Record<string, unknown> = {}): EventRow =>
  ({
    id: `${type}-${minutes}`,
    type,
    startAt: new Date(NOW.getTime() + minutes * MIN),
    endAt: null,
    deletedAt: null,
    payload: {},
    ...extra,
  }) as unknown as EventRow;
const bottles = (...minutes: number[]) => minutes.map((at) => logged("feed_bottle", at));

/** The plan for a baby of `days`, with these feeds logged, at NOW or `nowMin` later. */
const planFor = (
  days: number,
  options: { types?: ("breast" | "formula" | "solids")[]; events?: EventRow[]; nowMin?: number } = {},
): NewbornFeedPlan =>
  newbornFeedPlan({
    referenceAgeDays: days,
    reference: referenceRow(days),
    feedingTypes: options.types ?? ["breast"],
    events: options.events ?? [],
    now: new Date(NOW.getTime() + (options.nowMin ?? 0) * MIN),
  })!;

const sleep = (id: string, kind: "nap" | "bedtime", min: number, extra: Partial<PlanRow> = {}): PlanRow => ({
  id,
  kind,
  earliest: t(min - 10),
  likely: t(min),
  latest: t(min + 15),
  ...extra,
});
const feed = (id: string, min: number, extra: Partial<PlanRow> = {}): PlanRow => ({
  id,
  kind: "feed",
  earliest: t(min - 15),
  likely: t(min),
  latest: t(min + 15),
  why: "The model's own.",
  ...extra,
});
const feeds = (rows: PlanRow[]) => rows.filter((row) => row.kind === "feed");
const minutesFromNow = (rows: PlanRow[]) =>
  feeds(rows).map((row) => (Date.parse(row.likely) - NOW.getTime()) / MIN);
const gaps = (minutes: number[]) => minutes.slice(1).map((at, i) => at - minutes[i]!);

/** Two naps, then the night from 210 min: 8 h at 5 days, to 690. */
const EVENING: PlanRow[] = [sleep("nap-5", "nap", 40), sleep("nap-6", "nap", 130), sleep("bedtime", "bedtime", 210)];

describe("newbornFeedBand", () => {
  it("has the three bands of the spec, up to 56 days", () => {
    expect(newbornFeedBand(0)).toMatchObject({ spacingMin: [120, 180], maxGapDayMin: 180, maxGapNightMin: 180 });
    expect(newbornFeedBand(14)).toMatchObject({ maxGapNightMin: 180 });
    expect(newbornFeedBand(15)).toMatchObject({ spacingMin: [120, 180], maxGapDayMin: 180, maxGapNightMin: 210 });
    expect(newbornFeedBand(28)).toMatchObject({ maxGapNightMin: 210 });
    expect(newbornFeedBand(29)).toMatchObject({ spacingMin: [150, 210], maxGapDayMin: 210, maxGapNightMin: 240 });
    expect(newbornFeedBand(56)).toMatchObject({ maxGapNightMin: 240 });
  });

  it("is null from 57 days and when the age is not known", () => {
    expect(newbornFeedBand(57)).toBeNull();
    expect(newbornFeedBand(183)).toBeNull();
    expect(newbornFeedBand(null)).toBeNull();
    expect(newbornFeedBand(undefined)).toBeNull();
  });
});

describe("newbornFeedPlan: the spacing", () => {
  it("is the lower end for breast, mixed and a feeding type not given", () => {
    expect(planFor(5, { types: ["breast"] }).spacingMs).toBe(120 * MIN);
    expect(planFor(5, { types: ["breast", "formula"] }).spacingMs).toBe(120 * MIN);
    expect(planFor(5, { types: [] }).spacingMs).toBe(120 * MIN);
    expect(planFor(40, { types: ["breast"] }).spacingMs).toBe(150 * MIN);
  });

  it("is the upper end for formula only", () => {
    expect(planFor(5, { types: ["formula"] }).spacingMs).toBe(180 * MIN);
    expect(planFor(20, { types: ["formula"] }).spacingMs).toBe(180 * MIN);
    expect(planFor(40, { types: ["formula"] }).spacingMs).toBe(210 * MIN);
    expect(planFor(5, { types: ["formula"] }).basis).toBe("feeding_type");
  });

  it("follows the baby's median interval from three logged feeds, inside the band", () => {
    const own = planFor(20, { events: bottles(-300, -160, -20) });
    expect(own).toMatchObject({ spacingMs: 140 * MIN, basis: "logged_feeds" });
    expect(own.lastFedAt?.toISOString()).toBe(t(-20));
    // Every 5 h: held to 3 h. Every hour: held to 2 h. Formula does not change that.
    expect(planFor(20, { events: bottles(-620, -320, -20) }).spacingMs).toBe(180 * MIN);
    expect(planFor(20, { events: bottles(-140, -80, -20), types: ["formula"] }).spacingMs).toBe(120 * MIN);
    expect(planFor(40, { events: bottles(-620, -320, -20) }).spacingMs).toBe(210 * MIN);
  });

  it("stays with the feeding type for one or two logged feeds", () => {
    const two = planFor(20, { events: bottles(-200, -20), types: ["formula"] });
    expect(two).toMatchObject({ spacingMs: 180 * MIN, basis: "feeding_type" });
    expect(two.lastFedAt?.toISOString()).toBe(t(-20));
  });

  it("is null from 57 days", () => {
    expect(
      newbornFeedPlan({ referenceAgeDays: 57, reference: referenceRow(57), feedingTypes: ["breast"], events: [], now: NOW }),
    ).toBeNull();
  });
});

describe("newbornFeedsForModel: what the model's context says", () => {
  it("gives the spacing, the longest gaps and the rule", () => {
    expect(newbornFeedsForModel(planFor(21, { types: ["formula"] }))).toEqual({
      spacingMin: 180,
      nightSpacingMin: 180,
      spacingFrom: "age and feeding type",
      maxGapDayMin: 180,
      maxGapNightMin: 210,
      rule: NEWBORN_FEEDS_RULE,
    });
    expect(newbornFeedsForModel(planFor(21, { types: ["breast"] }))).toMatchObject({ spacingMin: 120, nightSpacingMin: 180 });
    expect(newbornFeedsForModel(planFor(21, { events: bottles(-300, -160, -20) }))).toMatchObject({
      spacingMin: 140,
      spacingFrom: "the feeds logged in the last 24 h",
    });
    expect(NEWBORN_FEEDS_RULE).toContain('baby.dreamFeed "off" does not remove them');
  });
});

describe("newbornFeedPlan: the night's spacing", () => {
  it("is the upper end of the band for every feeding type", () => {
    for (const types of [["breast"], ["breast", "formula"], ["formula"], []] as const) {
      expect(planFor(5, { types: [...types] }).nightSpacingMs).toBe(180 * MIN);
      expect(planFor(20, { types: [...types] }).nightSpacingMs).toBe(180 * MIN);
      expect(planFor(40, { types: [...types] }).nightSpacingMs).toBe(210 * MIN);
    }
  });

  it("follows the baby's median from three logged feeds, up to the night's longest gap", () => {
    // 2 h 20: the same by day and at night.
    expect(planFor(20, { events: bottles(-300, -160, -20) })).toMatchObject({
      spacingMs: 140 * MIN,
      nightSpacingMs: 140 * MIN,
    });
    // Every 5 h at 3 weeks: 3 h by day, 3 h 30 at night. At 6 weeks: 3 h 30 and 4 h.
    expect(planFor(20, { events: bottles(-620, -320, -20) })).toMatchObject({
      spacingMs: 180 * MIN,
      nightSpacingMs: 210 * MIN,
    });
    expect(planFor(40, { events: bottles(-620, -320, -20) })).toMatchObject({
      spacingMs: 210 * MIN,
      nightSpacingMs: 240 * MIN,
    });
    // Every hour: held to the band's shortest, also at night.
    expect(planFor(20, { events: bottles(-140, -80, -20) }).nightSpacingMs).toBe(120 * MIN);
  });
});

describe("statusLineWithMovedFeeds and movedFeedWhy", () => {
  const move = { from: new Date("2026-12-09T00:45:00.000Z"), to: new Date("2026-12-09T00:30:00.000Z") };
  const zone = "America/New_York";

  it("replaces the old time where it is written, in the way it is written", () => {
    expect(statusLineWithMovedFeeds("Next bottle around 7:45 PM.", [move], zone)).toBe("Next bottle around 7:30 PM.");
    expect(statusLineWithMovedFeeds("Next bottle around 7:45pm, then bed.", [move], zone)).toBe(
      "Next bottle around 7:30pm, then bed.",
    );
    expect(statusLineWithMovedFeeds("Bottle 19:45, bed 21:00.", [move], zone)).toBe("Bottle 19:30, bed 21:00.");
  });

  it("leaves the line when the old time is not in it verbatim", () => {
    for (const line of ["Wake by 17:45.", "Nap at 7:45 AM.", "Bottle at quarter to eight.", "Nap 17:45 PM."]) {
      expect(statusLineWithMovedFeeds(line, [move], zone)).toBe(line);
    }
    expect(statusLineWithMovedFeeds("Next bottle around 7:45 PM.", [], zone)).toBe("Next bottle around 7:45 PM.");
  });

  it("moves across noon and midnight with the right AM or PM", () => {
    const noon = { from: new Date("2026-12-08T17:10:00.000Z"), to: new Date("2026-12-08T16:50:00.000Z") };
    expect(statusLineWithMovedFeeds("Feed around 12:10 PM.", [noon], zone)).toBe("Feed around 11:50 AM.");
  });

  it("says the band's longest gap by day in the row's reason", () => {
    expect(movedFeedWhy(newbornFeedBand(5)!)).toBe("A little earlier: at this age feeds are no more than 3 hours apart.");
    expect(movedFeedWhy(newbornFeedBand(20)!)).toBe("A little earlier: at this age feeds are no more than 3 hours apart.");
    expect(movedFeedWhy(newbornFeedBand(40)!)).toBe("A little earlier: at this age feeds are no more than 3½ hours apart.");
    expect(unsafeAdvice(movedFeedWhy(newbornFeedBand(40)!), "Milo", 40)).toBeFalsy();
  });
});

describe("medianFeedIntervalMs", () => {
  it("is the median gap, and the mean of the middle two for an even count", () => {
    expect(medianFeedIntervalMs(bottles(-400, -280, -150, -20), NOW)).toBe(130 * MIN);
    expect(medianFeedIntervalMs(bottles(-500, -400, -260, -140, -20), NOW)).toBe(120 * MIN);
  });

  it("counts feeds within 30 min of each other as one, and leaves out deleted and old feeds", () => {
    const events = [
      ...bottles(-300, -290, -160, -20),
      logged("feed_breast", -90, { deletedAt: new Date() }),
      logged("feed_bottle", -30 * 60),
      logged("diaper", -100),
    ];
    expect(medianFeedIntervalMs(events, NOW)).toBe(140 * MIN);
    expect(medianFeedIntervalMs(bottles(-300, -290, -20), NOW)).toBeNull();
  });
});

describe("fillNewbornFeeds", () => {
  it("plans a feed every spacing from now for 24 h when none is logged", () => {
    const plan = planFor(5);
    const rows = fillNewbornFeeds(EVENING, plan);
    const at = minutesFromNow(rows);
    // 2 h by day; in the night (210 to 690) 3 h; 2 h again from the morning.
    expect(at.slice(0, 7)).toEqual([120, 300, 480, 660, 780, 900, 1020]);
    expect(24 * 60 - at.at(-1)!).toBeLessThanOrEqual(180);
    expect(at.at(-1)!).toBeLessThanOrEqual(24 * 60);
    expect(rows.filter((row) => row.kind !== "feed")).toEqual(EVENING);
    expect(rows.map((row) => Date.parse(row.likely))).toEqual(
      rows.map((row) => Date.parse(row.likely)).sort((a, b) => a - b),
    );
    expect(new Set(rows.map((row) => row.id)).size).toBe(rows.length);
    for (const row of feeds(rows)) {
      expect(Date.parse(row.earliest)).toBeLessThanOrEqual(Date.parse(row.likely));
      expect(Date.parse(row.latest) - Date.parse(row.earliest)).toBe(60 * MIN);
      expect(row).toMatchObject({ why: NEWBORN_FEED_WHY, confidence: "low" });
      expect(row.dueNow).toBeUndefined();
    }
  });

  it("names the feeds of the night feed-n1, feed-n2 and the day's feed-1, feed-2", () => {
    const rows = fillNewbornFeeds(EVENING, planFor(5));
    expect(feeds(rows).map((row) => row.id).slice(0, 5)).toEqual(["feed-1", "feed-n1", "feed-n2", "feed-n3", "feed-2"]);
  });

  it("leaves no gap for the bounds check, passes the other checks, and adds nothing when run again", () => {
    const plan = planFor(5);
    const rows = fillNewbornFeeds(EVENING, plan);
    expect(newbornFeedGaps(rows, plan)).toEqual([]);
    const report = inspectBounds({
      rows,
      now: NOW,
      ageDays: 5,
      reference: referenceRow(5),
      lastWakeAt: null,
      openSleepId: null,
      napsLoggedToday: 1,
    });
    expect(report.feedProblems).toEqual([]);
    expect(fillNewbornFeeds(rows, plan)).toBe(rows);
  });

  it("plans from the last logged feed", () => {
    const rows = fillNewbornFeeds(EVENING, planFor(5, { events: bottles(-50) }));
    expect(minutesFromNow(rows).slice(0, 3)).toEqual([70, 190, 370]);
  });

  it("keeps the feeds the model planned, and fills the gap between two", () => {
    const model = [feed("feed-1", 100, { method: "bottle" }), feed("feed-n1", 400)];
    const rows = fillNewbornFeeds([...EVENING, ...model], planFor(20, { events: bottles(-40) }));
    expect(rows.filter((row) => row.why === "The model's own.")).toEqual(model);
    // 100 to 400 is 5 h, the later feed in the night (longest gap 3 h 30): one feed between,
    // a night's spacing (3 h) after the first.
    expect(minutesFromNow(rows).slice(0, 3)).toEqual([100, 280, 400]);
  });

  it("brings a feed of the model earlier when it is a little past the longest gap", () => {
    // 29-56 days, formula: 3 h 30 by day. Fed 30 min ago; the model's bottle is 3 h 45 after.
    const own = feed("feed-1", 195, { method: "bottle", volumeMl: { min: 100, max: 120 } });
    const rows = fillNewbornFeeds([sleep("nap-4", "nap", 45), own], planFor(49, { types: ["formula"], events: bottles(-30) }));
    // One feed there, not two a few minutes apart: the model's, at 3 h 30, with its amount.
    expect(minutesFromNow(rows).slice(0, 2)).toEqual([180, 390]);
    expect(feeds(rows)[0]).toMatchObject({
      id: "feed-1",
      why: "A little earlier: at this age feeds are no more than 3½ hours apart.",
      method: "bottle",
      volumeMl: { min: 100, max: 120 },
      earliest: t(165),
      latest: t(195),
    });
    // A feed that is far past it stays where it is, and feeds are planned before it.
    const far = fillNewbornFeeds([feed("feed-1", 500)], planFor(49, { types: ["formula"], events: bottles(-30) }));
    expect(minutesFromNow(far).slice(0, 3)).toEqual([180, 350, 500]);
  });

  it("allows the night's longer gap only before a feed in the night", () => {
    // 15-28 days: 3 h by day, 3 h 30 at night. The night is 210 to 690.
    const plan = planFor(20, { events: bottles(-10) });
    const night = [feed("feed-1", 170), feed("feed-n1", 380), feed("feed-n2", 590)];
    expect(minutesFromNow(fillNewbornFeeds([...EVENING, ...night], plan)).slice(0, 3)).toEqual([170, 380, 590]);
    const day = [feed("feed-1", 170), feed("feed-2", 380)];
    // By day 3 h 30 is too long, and too short for a feed between: the later feed comes to 3 h.
    expect(minutesFromNow(fillNewbornFeeds([sleep("nap-5", "nap", 40), ...day], plan)).slice(0, 2)).toEqual([
      170, 350,
    ]);
  });

  it("counts a feed that is due from when it came due, and a dream feed as a feed", () => {
    const due = feed("feed-1", -5, { dueNow: true, dueAt: t(-20) });
    expect(minutesFromNow(fillNewbornFeeds([due, ...EVENING], planFor(5))).slice(0, 2)).toEqual([-5, 100]);
    const dream: PlanRow = { id: "dream-feed", kind: "dream_feed", earliest: t(230), likely: t(240), latest: t(250) };
    const rows = fillNewbornFeeds([...EVENING, dream], planFor(5));
    // After the dream feed at 240, in the night: 3 h later.
    expect(minutesFromNow(rows).slice(0, 2)).toEqual([120, 420]);
  });

  it("plans a feed on waking in place of inside a nap, when the longest gap allows it", () => {
    // Due at 120, inside a nap from 100 that can end from 150: 2 h 30 after now, within 3 h.
    const nap = sleep("nap-5", "nap", 100, { gradient: { canWakeFrom: t(150), ladder: [] } });
    expect(minutesFromNow(fillNewbornFeeds([nap], planFor(5)))[0]).toBe(150);
  });

  it("plans a feed before a nap when after it would be past the longest gap", () => {
    // Formula, 3 h: due at 180, inside a nap from 150 to 200. After it is 3 h 20: too long.
    const nap = sleep("nap-5", "nap", 150, { gradient: { canWakeFrom: t(200), ladder: [] } });
    expect(minutesFromNow(fillNewbornFeeds([nap], planFor(5, { types: ["formula"] })))[0]).toBe(150);
  });

  it("feeding wins: the feed is planned inside a nap that would push it past the longest gap", () => {
    // Breast, 2 h: due at 120, inside a nap from 90 to 200. On waking is 3 h 20, before is 1 h 30.
    const nap = sleep("nap-5", "nap", 90, { gradient: { canWakeFrom: t(200), ladder: [] } });
    const plan = planFor(5);
    const rows = fillNewbornFeeds([nap], plan);
    expect(minutesFromNow(rows)[0]).toBe(120);
    // The bounds check lets a newborn's feed inside a nap stand, and refuses an older baby's.
    const check = (ageDays: number) =>
      inspectBounds({
        rows,
        now: NOW,
        ageDays,
        reference: referenceRow(ageDays),
        lastWakeAt: null,
        openSleepId: null,
        napsLoggedToday: 1,
      }).feedProblems.length;
    expect(check(5)).toBe(0);
    expect(check(56)).toBe(0);
    expect(check(57)).toBeGreaterThan(0);
  });

  it("plans a feed that came due in the last hour at its time, so it is shown as due", () => {
    // Fed 2 h 20 ago, 2 h spacing: due 20 min ago.
    const plan = planFor(5, { events: bottles(-140) });
    const rows = fillNewbornFeeds(EVENING, plan);
    expect(minutesFromNow(rows).slice(0, 3)).toEqual([-20, 100, 280]);
    const synced = syncOverdueFeeds(rows, bottles(-140), null, NOW);
    expect(feeds(synced)[0]).toMatchObject({ dueNow: true, dueAt: t(-20), likely: NOW.toISOString() });
    // The next plan keeps that row as it is, and the feeds after it where they were.
    const again = fillNewbornFeeds(EVENING, plan, synced);
    expect(feeds(again)[0]).toBe(feeds(synced)[0]);
    expect(feeds(again).map((row) => [row.id, row.likely])).toEqual(feeds(synced).map((row) => [row.id, row.likely]));
  });

  it("does not plan a feed that came due more than an hour ago: the next one is planned", () => {
    // Fed 3 h 10 ago, 2 h spacing: due 70 min ago, then in 50 min.
    const rows = fillNewbornFeeds([sleep("bedtime", "bedtime", 210)], planFor(5, { events: bottles(-190) }));
    expect(minutesFromNow(rows).slice(0, 2)).toEqual([50, 170]);
  });

  it("keeps the ids of the plan before for the same times", () => {
    const plan = planFor(5, { events: bottles(-50) });
    const first = fillNewbornFeeds(EVENING, plan);
    const later = planFor(5, { events: bottles(-50), nowMin: 30 });
    const second = fillNewbornFeeds(EVENING, later, first);
    expect(feeds(second).slice(0, feeds(first).length)).toEqual(feeds(first));
  });

  it("never makes a plan of more rows than a plan may have", () => {
    const many = Array.from({ length: MAX_PLAN_ROWS - 2 }, (_, i) => sleep(`nap-${i + 1}`, "nap", 30 + i * 50));
    expect(fillNewbornFeeds(many, planFor(5)).length).toBe(MAX_PLAN_ROWS);
  });

  it("writes a line the server's own checks let through", () => {
    for (const line of [NEWBORN_FEED_WHY, hungerCueLine("he"), hungerCueLine(null)]) {
      expect(unsafeAdvice(line, "Milo", 5)).toBeFalsy();
      expect(findInternalLeak(line)).toBeFalsy();
    }
  });
});

describe("newbornFeedGaps and the bounds check", () => {
  it("finds no gap in a plan with a feed every 2 h to the morning", () => {
    const own = [120, 240, 360, 480, 600].map((at, i) => feed(`feed-${i + 1}`, at));
    expect(newbornFeedGaps([...EVENING, ...own], planFor(5))).toEqual([]);
  });

  it("finds a plan with no feed at all: one gap from now to the morning", () => {
    const found = newbornFeedGaps(EVENING, planFor(5));
    expect(found).toHaveLength(1);
    expect(found[0]).toMatchObject({ toEnd: true, gapMin: 690, maxMin: 180 });
    expect(found[0]!.from.toISOString()).toBe(NOW.toISOString());
  });

  it("finds a 5 h night gap at 3 weeks and says it to the model in local times", () => {
    const own = [feed("feed-1", 120), feed("feed-n1", 270), feed("feed-n2", 570)];
    const plan = planFor(21);
    const found = newbornFeedGaps([...EVENING, ...own], plan);
    expect(found).toEqual([
      { from: new Date(t(270)), to: new Date(t(570)), toEnd: false, night: true, gapMin: 300, maxMin: 210 },
    ]);
    const problems = newbornFeedGapProblems([...EVENING, ...own], plan, "America/New_York");
    expect(problems).toHaveLength(1);
    expect(problems[0]!.kind).toBe("feed_gap");
    expect(problems[0]!.detail).toContain("between 23:30 and 4:30: 5 h");
    expect(problems[0]!.detail).toContain("3 h 30 min at night");
    expect(problems[0]!.rowId).toBeUndefined();
  });

  it("holds a day gap to the day's longest gap, and counts from the last logged feed", () => {
    const plan = planFor(21, { events: bottles(-100) });
    const found = newbornFeedGaps([sleep("nap-5", "nap", 40), sleep("nap-6", "nap", 400), feed("feed-1", 90), feed("feed-2", 290)], plan);
    expect(found.map((gap) => [gap.gapMin, gap.maxMin, gap.night])).toEqual([
      [190, 180, false],
      [200, 180, false],
    ]);
  });

  it("is not asked of a plan with no rows, or of an older baby", () => {
    expect(newbornFeedGaps([], planFor(5))).toEqual([]);
    expect(newbornFeedBand(63)).toBeNull();
  });
});

describe("carryNewbornFeeds", () => {
  const first = fillNewbornFeeds(EVENING, planFor(5));
  const later = planFor(5, { nowMin: 40 });

  it("keeps the feeds of the plan before when the model sends none and no feed is logged", () => {
    const carried = carryNewbornFeeds(EVENING, first, later);
    expect(feeds(carried)).toEqual(feeds(first));
    const filled = fillNewbornFeeds(carried, later, first);
    expect(feeds(filled).slice(0, feeds(first).length)).toEqual(feeds(first));
  });

  it("carries nothing with no plan before, a feed of the model, or a logged feed", () => {
    expect(carryNewbornFeeds(EVENING, null, later)).toBe(EVENING);
    const own = [...EVENING, feed("feed-1", 200)];
    expect(carryNewbornFeeds(own, first, later)).toBe(own);
    expect(carryNewbornFeeds(EVENING, first, planFor(5, { nowMin: 40, events: bottles(20) }))).toBe(EVENING);
  });

  it("does not carry a feed of more than 3 h ago, but one that is due now", () => {
    const old = [feed("feed-1", -200), feed("feed-2", -30, { dueNow: true }), feed("feed-3", 120)];
    expect(feeds(carryNewbornFeeds(EVENING, old, planFor(5))).map((row) => row.id)).toEqual(["feed-2", "feed-3"]);
  });
});

describe("the status line", () => {
  it("says the hunger-cue line with the baby's pronoun", () => {
    expect(hungerCueLine("he")).toBe("Feed whenever he shows hunger cues; these times are a guide.");
    expect(hungerCueLine("she")).toBe("Feed whenever she shows hunger cues; these times are a guide.");
    expect(hungerCueLine("they")).toBe("Feed whenever they show hunger cues; these times are a guide.");
    expect(hungerCueLine(null)).toBe("Feed whenever they show hunger cues; these times are a guide.");
  });

  it("adds it to the model's line, once, and stands alone when the two do not fit in 160", () => {
    expect(withHungerCueLine("Next nap around 7:40 PM.", "he")).toBe(
      "Next nap around 7:40 PM. Feed whenever he shows hunger cues; these times are a guide.",
    );
    expect(withHungerCueLine(undefined, "he")).toBe(hungerCueLine("he"));
    expect(withHungerCueLine(hungerCueLine("he"), "he")).toBe(hungerCueLine("he"));
    expect(withHungerCueLine("x".repeat(120), "he")).toBe(hungerCueLine("he"));
  });

  it("does not count the feeds added at the end of the 24 h as a change of the plan", () => {
    const first = fillNewbornFeeds(EVENING, planFor(5));
    const later = planFor(5, { nowMin: 100 });
    const second = fillNewbornFeeds(carryNewbornFeeds(EVENING, first, later), later, first);
    expect(feeds(second).length).toBe(feeds(first).length + 1);
    expect(withoutNewTailFeeds(second, first)).toEqual(first);
    expect(withoutNewTailFeeds(second, null)).toBe(second);
  });
});
