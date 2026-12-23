import { describe, expect, it } from "vitest";

import type { FeedingType } from "../db/schema";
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
  options: { types?: FeedingType[]; events?: EventRow[]; nowMin?: number } = {},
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
  it("is the lower end for breast, pumped, mixed and a feeding type not given", () => {
    expect(planFor(5, { types: ["breast"] }).spacingMs).toBe(120 * MIN);
    expect(planFor(5, { types: ["pumped"] }).spacingMs).toBe(120 * MIN);
    expect(planFor(5, { types: ["breast", "pumped"] }).spacingMs).toBe(120 * MIN);
    expect(planFor(5, { types: ["breast", "formula"] }).spacingMs).toBe(120 * MIN);
    expect(planFor(5, { types: ["pumped", "formula"] }).spacingMs).toBe(120 * MIN);
    expect(planFor(5, { types: [] }).spacingMs).toBe(120 * MIN);
    expect(planFor(40, { types: ["breast"] }).spacingMs).toBe(150 * MIN);
    expect(planFor(40, { types: ["pumped"] }).spacingMs).toBe(150 * MIN);
    expect(planFor(40, { types: ["pumped", "formula"] }).spacingMs).toBe(150 * MIN);
    expect(planFor(40, { types: ["breast", "pumped"] }).spacingMs).toBe(150 * MIN);
  });

  it("is the upper end for formula only", () => {
    expect(planFor(5, { types: ["formula"] }).spacingMs).toBe(180 * MIN);
    expect(planFor(5, { types: ["formula", "solids"] }).spacingMs).toBe(180 * MIN);
    expect(planFor(20, { types: ["formula"] }).spacingMs).toBe(180 * MIN);
    expect(planFor(40, { types: ["formula"] }).spacingMs).toBe(210 * MIN);
    expect(planFor(40, { types: ["formula", "solids"] }).spacingMs).toBe(210 * MIN);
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
    for (const types of [
      ["breast"],
      ["pumped"],
      ["breast", "pumped"],
      ["breast", "formula"],
      ["pumped", "formula"],
      ["formula"],
      ["formula", "solids"],
      [],
    ] as const) {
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

  it("does not plan a feed that came due more than an hour ago: the next one is now", () => {
    // Fed 3 h 10 ago, 2 h spacing: due 70 min ago. The next is not counted from that time,
    // which had no feed (it would be 4 h after the last one): it is now.
    const rows = fillNewbornFeeds([sleep("bedtime", "bedtime", 210)], planFor(5, { events: bottles(-190) }));
    expect(minutesFromNow(rows).slice(0, 2)).toEqual([0, 120]);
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

// The independent review of LUL-114: nine findings, each with its test.
describe("review: a last logged feed that is older than the longest gap", () => {
  const SOME = [sleep("nap-5", "nap", 300)];
  /** A plan made `madeMin` after NOW is in force; `nowMin` is the time of this re-plan. */
  const planAt = (
    days: number,
    types: ("breast" | "formula")[],
    events: EventRow[],
    nowMin = 0,
    madeMin: number | null = null,
  ): NewbornFeedPlan =>
    newbornFeedPlan({
      referenceAgeDays: days,
      reference: referenceRow(days),
      feedingTypes: types,
      events,
      now: new Date(NOW.getTime() + nowMin * MIN),
      planMadeAt: madeMin === null ? null : new Date(NOW.getTime() + madeMin * MIN),
      babyName: "Milo",
      timeZone: "America/New_York",
    })!;
  /** NOW is 7:00 PM in New York. */
  const why = (time: string, hours: string) =>
    `No feed logged since ${time}. If Milo hasn't fed, offer a feed now; newborns need a feed at least every ${hours}.`;
  const at = (nowMin: number) => new Date(NOW.getTime() + nowMin * MIN);
  const alerts = (rows: PlanRow[]) => rows.filter((row) => row.why?.startsWith("No feed logged since"));

  it.each([
    ["5 days, formula, fed 241 min ago", 5, ["formula"], -241, SOME, 180, "2:59 PM", "3 hours"],
    ["40 days, formula, fed 271 min ago", 40, ["formula"], -271, SOME, 210, "2:29 PM", "3½ hours"],
    [
      "5 days, breast, fed 181 min ago, and a nap from now",
      5,
      ["breast"],
      -181,
      [sleep("nap-5", "nap", 5, { gradient: { canWakeFrom: t(95), ladder: [] } })],
      120,
      "3:59 PM",
      "3 hours",
    ],
    ["5 days, breast, fed almost 10 h ago", 5, ["breast"], -590, SOME, 120, "9:10 AM", "3 hours"],
  ] as const)("%s: the next feed is now, shown as due, and the spacing goes on from it", (_name, days, types, fed, rows, spacing, time, hours) => {
    const events = bottles(fed);
    const filled = syncOverdueFeeds(fillNewbornFeeds([...rows], planAt(days, [...types], events)), events, null, NOW);
    expect(minutesFromNow(filled).slice(0, 2)).toEqual([0, spacing]);
    expect(feeds(filled)[0]).toMatchObject({ dueNow: true, dueAt: t(0), why: why(time, hours) });
    expect(alerts(filled)).toHaveLength(1);
  });

  it("a 5-day-old fed 4 h ago: the next feed is now, then 2 h later by day and 3 h later at night", () => {
    const events = bottles(-240);
    const byDay = fillNewbornFeeds([...SOME], planAt(5, ["breast"], events));
    expect(minutesFromNow(byDay).slice(0, 2)).toEqual([0, 120]);
    expect(feeds(byDay)[0]!.why).toBe(why("3:00 PM", "3 hours"));
    // Bedtime was an hour ago: the feed after it is in the night.
    const atNight = fillNewbornFeeds([sleep("bedtime", "bedtime", -60)], planAt(5, ["breast"], events));
    expect(minutesFromNow(atNight).slice(0, 2)).toEqual([0, 180]);
  });

  it("names the longest gap as it applies now: the night's in the night, once the baby is past it", () => {
    // 29-56 days, in the night, fed 4 h 35 ago: past the night's 4 h.
    const night = fillNewbornFeeds([sleep("bedtime", "bedtime", -100)], planAt(40, ["formula"], bottles(-275)));
    expect(feeds(night)[0]!.why).toBe(why("2:25 PM", "4 hours"));
    // 15-28 days, just into the night, fed 3 h 05 ago: past the day's 3 h, not the night's 3 h 30.
    const early = fillNewbornFeeds([sleep("bedtime", "bedtime", -30)], planAt(21, ["breast"], bottles(-185)));
    expect(minutesFromNow(early)[0]).toBe(0);
    expect(feeds(early)[0]!.why).toBe(why("3:55 PM", "3 hours"));
  });

  it("writes \"your baby\" for a baby with no name", () => {
    const plan = newbornFeedPlan({
      referenceAgeDays: 5,
      reference: referenceRow(5),
      feedingTypes: ["breast"],
      events: bottles(-240),
      now: NOW,
      timeZone: "America/New_York",
    })!;
    expect(feeds(fillNewbornFeeds([...SOME], plan))[0]!.why).toBe(
      "No feed logged since 3:00 PM. If your baby hasn't fed, offer a feed now; newborns need a feed at least every 3 hours.",
    );
  });

  it("fed 239 min ago on 3 h: the feed that came due 59 min ago is shown as due, as before", () => {
    const plan = planAt(5, ["formula"], bottles(-239));
    const rows = syncOverdueFeeds(fillNewbornFeeds([...SOME], plan), bottles(-239), null, NOW);
    expect(feeds(rows)[0]).toMatchObject({ dueNow: true, dueAt: t(-59), why: NEWBORN_FEED_WHY });
    expect(minutesFromNow(rows)[1]).toBe(121);
  });

  describe("over re-plans", () => {
    const events = bottles(-241);
    const first = syncOverdueFeeds(fillNewbornFeeds([...SOME], planAt(5, ["formula"], events)), events, null, NOW);

    it("a re-plan 30 min later keeps the same row at the same time: one reminder, not a new one", () => {
      const again = syncOverdueFeeds(fillNewbornFeeds([...SOME], planAt(5, ["formula"], events, 30, 0), first), events, null, at(30));
      expect(feeds(again)[0]).toEqual(feeds(first)[0]);
      expect(feeds(again)[0]).toMatchObject({ dueNow: true, dueAt: t(0), likely: t(0) });
      expect(minutesFromNow(again).slice(0, 2)).toEqual([0, 180]);
      expect(alerts(again)).toHaveLength(1);
    });

    it("once its hour is over it is not said again: the next feed stays 3 h after it", () => {
      const again = syncOverdueFeeds(fillNewbornFeeds([...SOME], planAt(5, ["formula"], events, 30, 0), first), events, null, at(30));
      const later = syncOverdueFeeds(fillNewbornFeeds([...SOME], planAt(5, ["formula"], events, 90, 30), again), events, null, at(90));
      expect(later.filter((row) => row.dueNow)).toEqual([]);
      expect(alerts(later)).toHaveLength(1);
      expect(minutesFromNow(later).slice(0, 2)).toEqual([0, 180]);
    });

    it("logging a feed clears it, and the plan counts from that feed", () => {
      const fed = [...events, logged("feed_bottle", 20)];
      const after = syncOverdueFeeds(fillNewbornFeeds([...SOME], planAt(5, ["formula"], fed, 30, 0), first), fed, null, at(30));
      expect(alerts(after)).toEqual([]);
      expect(after.filter((row) => row.dueNow)).toEqual([]);
      expect(minutesFromNow(after)[0]).toBe(200);
    });

    it("stays the feed that is due when the model then plans its own feed a few minutes on", () => {
      const own = [...SOME, feed("feed-9", 35)];
      const again = syncOverdueFeeds(fillNewbornFeeds(own, planAt(5, ["formula"], events, 25, 0), first), events, null, at(25));
      expect(feeds(again)[0]).toEqual(feeds(first)[0]);
      expect(alerts(again)).toHaveLength(1);
    });

    it("the next planned feed that comes due with still none logged says the same, at its own time", () => {
      // 3 h 05 later: the feed planned 3 h after it is due. One feed is shown as due.
      const later = syncOverdueFeeds(fillNewbornFeeds([...SOME], planAt(5, ["formula"], events, 185, 0), first), events, null, at(185));
      const dueRows = later.filter((row) => row.dueNow);
      expect(dueRows).toHaveLength(1);
      expect(dueRows[0]).toMatchObject({ dueAt: t(180), why: why("2:59 PM", "3 hours") });
      // 4 h 30 later its hour is over too: nothing is due, nothing is said anew, and the next
      // feed is 3 h after it.
      const quiet = syncOverdueFeeds(fillNewbornFeeds([...SOME], planAt(5, ["formula"], events, 270, 185), later), events, null, at(270));
      expect(quiet.filter((row) => row.dueNow)).toEqual([]);
      expect(feeds(quiet).filter((row) => Date.parse(row.likely) > NOW.getTime() + 270 * MIN)[0]!.likely).toBe(t(360));
    });

    it("with no plan in force to keep, a later plan says it from its own now", () => {
      expect(minutesFromNow(fillNewbornFeeds([...SOME], planAt(5, ["formula"], events, 10)))[0]).toBe(10);
    });
  });

  it("a feed the model plans for the next 15 min is that feed; a later one stays, after the feed that is due now", () => {
    const plan = planAt(5, ["formula"], bottles(-241));
    const own = fillNewbornFeeds([...SOME, feed("feed-1", 10)], plan);
    expect(minutesFromNow(own).slice(0, 2)).toEqual([10, 190]);
    expect(alerts(own)).toEqual([]);
    const both = fillNewbornFeeds([...SOME, feed("feed-1", 40)], plan);
    expect(minutesFromNow(both).slice(0, 2)).toEqual([0, 40]);
    expect(feeds(both)[1]).toMatchObject({ id: "feed-1", why: "The model's own.", likely: t(40) });
  });

  it("newbornFeedGaps measures from the last logged feed, however long ago", () => {
    const plan = planAt(5, ["formula"], bottles(-241));
    const filled = fillNewbornFeeds([...SOME], plan);
    expect(newbornFeedGaps(filled, plan).map((gap) => [gap.gapMin, gap.maxMin])).toEqual([[241, 180]]);
    // A feed within the longest gap of the last logged one: nothing to say.
    const fresh = planAt(5, ["formula"], bottles(-100));
    expect(newbornFeedGaps(fillNewbornFeeds([...SOME], fresh), fresh)).toEqual([]);
  });

  describe("a feed keeps its time once planned", () => {
    const nap = sleep("nap-5", "nap", 50, { gradient: { canWakeFrom: t(90), ladder: [] } });
    const bed = sleep("bedtime", "bedtime", 600);
    // Breast, 2 h, fed an hour ago: due at 60, inside the nap from 50 to 90, so on waking at 90.
    const first = fillNewbornFeeds([nap, bed], planAt(5, ["breast"], bottles(-60)));

    it("is planned on waking", () => {
      expect(minutesFromNow(first).slice(0, 2)).toEqual([90, 210]);
    });

    it("stays there when the nap is gone from the plan", () => {
      const again = fillNewbornFeeds([bed], planAt(5, ["breast"], bottles(-60), 20, 0), first);
      expect(minutesFromNow(again).slice(0, 3)).toEqual([90, 210, 330]);
    });

    it("stays there once it has come due, and so does every feed after it", () => {
      const again = fillNewbornFeeds([bed], planAt(5, ["breast"], bottles(-60), 95, 0), first);
      expect(minutesFromNow(again).slice(0, 3)).toEqual([90, 210, 330]);
      expect(feeds(again).slice(0, 3).map((row) => row.id)).toEqual(feeds(first).slice(0, 3).map((row) => row.id));
    });

    it("is planned anew from a feed logged since the plan was made", () => {
      const events = [...bottles(-60), logged("feed_bottle", 30)];
      const again = fillNewbornFeeds([bed], planAt(5, ["breast"], events, 40, 0), first);
      expect(minutesFromNow(again).slice(0, 2)).toEqual([150, 270]);
      // So is one entered late: it started before the plan was made and was logged after it.
      const late = [...bottles(-60), logged("feed_bottle", -5, { createdAt: new Date(NOW.getTime() + 30 * MIN) })];
      expect(minutesFromNow(fillNewbornFeeds([bed], planAt(5, ["breast"], late, 40, 0), first))[0]).toBe(115);
    });
  });
});

describe("review: the shortest spacing next to a feed of the model", () => {
  const breast = (events: EventRow[]) => planFor(5, { events });
  const closest = (rows: PlanRow[]) =>
    Math.min(
      ...gaps(
        rows
          .filter((row) => row.kind === "feed" || row.kind === "dream_feed")
          .map((row) => (Date.parse(row.likely) - NOW.getTime()) / MIN),
      ),
    );

  it("(a) a feed is not planned on waking when that is under 2 h before the model's feed", () => {
    // Fed an hour ago: due at 60, inside a nap from 50 to 90. The model's feed is at 200.
    const nap = sleep("nap-5", "nap", 50, { gradient: { canWakeFrom: t(90), ladder: [] } });
    const rows = fillNewbornFeeds([nap, feed("feed-1", 200)], breast(bottles(-60)));
    expect(minutesFromNow(rows).slice(0, 2)).toEqual([60, 200]);
    expect(closest(rows)).toBeGreaterThanOrEqual(120);
  });

  it("(b) a feed that came due is not added when the model's own feed is under 2 h after it", () => {
    // Fed 2 h 30 ago: due 30 min ago. The model plans a feed in 40 min.
    const rows = fillNewbornFeeds([sleep("nap-5", "nap", 300), feed("feed-1", 40)], breast(bottles(-150)));
    expect(minutesFromNow(rows).slice(0, 2)).toEqual([40, 160]);
    expect(feeds(rows)[0]!.id).toBe("feed-1");
  });

  it("(c) no feed is squeezed in before a dream feed a little past the longest gap: it comes earlier", () => {
    // Fed 10 min ago; the dream feed is 3 h 30 after that. No feed fits 2 h from both.
    const dream: PlanRow = { ...feed("dream-1", 200), kind: "dream_feed" };
    const rows = fillNewbornFeeds([sleep("bedtime", "bedtime", 150), dream], breast(bottles(-10)));
    const milk = rows.filter((row) => row.kind === "feed" || row.kind === "dream_feed");
    expect(milk[0]).toMatchObject({ id: "dream-1", kind: "dream_feed", likely: t(170) });
    expect(closest(rows)).toBeGreaterThanOrEqual(120);
  });
});

describe("review: a feed of the model is brought earlier only as far as needed", () => {
  it("in the night of a 29-56-day-old: 4 h 05 after the feed before comes to 4 h, not 3 h 30", () => {
    // Formula, fed 30 min ago; bedtime in an hour; the model's feed is at 215, in the night.
    const plan = planFor(40, { types: ["formula"], events: bottles(-30) });
    const rows = fillNewbornFeeds([sleep("bedtime", "bedtime", 60), feed("feed-1", 215)], plan);
    expect(feeds(rows)[0]).toMatchObject({
      id: "feed-1",
      likely: t(210),
      why: "A little earlier: at this age feeds are no more than 4 hours apart.",
    });
    expect(movedFeedWhy(plan.band, true)).toBe("A little earlier: at this age feeds are no more than 4 hours apart.");
    expect(movedFeedWhy(plan.band)).toBe("A little earlier: at this age feeds are no more than 3½ hours apart.");
  });
});

describe("review: the row cap and the 24 h", () => {
  it("carried feeds never make a plan of more than 24 rows, and no row of the model is cut", () => {
    const naps = Array.from({ length: 14 }, (_, i) => sleep(`nap-${i + 1}`, "nap", 30 + i * 100));
    const before = fillNewbornFeeds([sleep("bedtime", "bedtime", 1500)], planFor(5));
    expect(feeds(before).length).toBeGreaterThan(10);
    const carried = carryNewbornFeeds(naps, before, planFor(5, { nowMin: 10 }));
    expect(carried).toHaveLength(MAX_PLAN_ROWS);
    expect(carried.filter((row) => row.kind === "nap")).toHaveLength(14);
    // The farthest feeds are the ones left out.
    expect(feeds(carried).map((row) => row.id)).toEqual(feeds(before).slice(0, 10).map((row) => row.id));
    expect(fillNewbornFeeds(carried, planFor(5, { nowMin: 10 }), before)).toHaveLength(MAX_PLAN_ROWS);
  });

  it("never plans a feed more than 24 h from now", () => {
    // 29-56 days, the baby's own 4 h at night: the model's feed at 1215 is in the night, and
    // the next, 4 h later, is past 24 h.
    const plan = planFor(40, { types: ["formula"], events: bottles(-500, -260, -20) });
    expect(plan.nightSpacingMs).toBe(240 * MIN);
    const bed = sleep("bedtime", "bedtime", 1000, { gradient: { shouldWakeBy: t(1600), ladder: [] } });
    const rows = fillNewbornFeeds([bed, feed("feed-9", 1215)], plan);
    expect(Math.max(...minutesFromNow(rows))).toBeLessThanOrEqual(24 * 60);
    expect(minutesFromNow(rows).at(-1)).toBe(1215);
  });
});

describe("review: the status line names a feed's old time, not a nap's", () => {
  const zone = "America/New_York";
  // 7:45 PM to 7:30 PM in New York.
  const move = { from: new Date("2026-12-09T00:45:00.000Z"), to: new Date("2026-12-09T00:30:00.000Z") };
  const napThen: PlanRow[] = [{ id: "nap-3", kind: "nap", earliest: t(30), likely: t(45), latest: t(60) }];
  const napElse: PlanRow[] = [{ id: "nap-3", kind: "nap", earliest: t(-120), likely: t(-105), latest: t(-90) }];

  it.each([
    ["Next nap around 7:45 PM, then a feed around 7:45 PM.", "Next nap 19:45, then a feed 19:45."],
  ])("leaves the line when a nap of the plan is at that same time: %s", (twelve, twentyFour) => {
    expect(statusLineWithMovedFeeds(twelve, [move], zone, napThen)).toBe(twelve);
    expect(statusLineWithMovedFeeds(twentyFour, [move], zone, napThen)).toBe(twentyFour);
  });

  it("rewrites the time in the clause that names the feed, and not the one before it", () => {
    expect(statusLineWithMovedFeeds("Wake by 7:45 PM, then a bottle around 7:45 PM.", [move], zone, napElse)).toBe(
      "Wake by 7:45 PM, then a bottle around 7:30 PM.",
    );
    expect(statusLineWithMovedFeeds("Wake by 19:45, then a bottle at 19:45.", [move], zone, napElse)).toBe(
      "Wake by 19:45, then a bottle at 19:30.",
    );
    expect(statusLineWithMovedFeeds("Bath at 7:45 PM and top-up at 7:45 PM.", [move], zone, napElse)).toBe(
      "Bath at 7:45 PM and top-up at 7:30 PM.",
    );
  });

  it("leaves a time in a clause with no feed word", () => {
    for (const line of ["Bedtime around 7:45 PM.", "Bedtime 19:45.", "Next up 7:45 PM; bottle later."]) {
      expect(statusLineWithMovedFeeds(line, [move], zone, napElse)).toBe(line);
    }
  });

  it.each(["feed", "bottle", "nurse", "nursing", "breastfeed", "top-up"])("knows the feed word %s", (word) => {
    expect(statusLineWithMovedFeeds(`Next ${word} around 7:45 PM.`, [move], zone, napElse)).toBe(
      `Next ${word} around 7:30 PM.`,
    );
    expect(statusLineWithMovedFeeds(`Next ${word} 19:45.`, [move], zone, napElse)).toBe(`Next ${word} 19:30.`);
  });
});

describe("review: what the rule tells the model", () => {
  it("keeps the feed times of the plan in force, and plans from now only with no plan", () => {
    expect(NEWBORN_FEEDS_RULE).not.toContain("from now when none is logged");
    expect(NEWBORN_FEEDS_RULE).toContain(
      "When no feed has been logged since the plan in force was made, keep its feed times",
    );
    expect(NEWBORN_FEEDS_RULE).toContain("Only with no plan in force and no logged feed, plan from now");
  });

  it("says that a feed inside a planned nap is allowed for this baby, over the general rule", () => {
    expect(NEWBORN_FEEDS_RULE).toContain(
      "For this baby a feed may be planned inside a planned nap (wake to feed): this overrides the general rule " +
        "that a feed is never inside a planned nap.",
    );
  });
});

describe("review: found by fuzzing the fixes", () => {
  const made = (days: number, events: EventRow[], nowMin: number, types: ("breast" | "formula")[] = ["breast"]) =>
    newbornFeedPlan({
      referenceAgeDays: days,
      reference: referenceRow(days),
      feedingTypes: types,
      events,
      now: new Date(NOW.getTime() + nowMin * MIN),
      planMadeAt: NOW,
    })!;

  it("a feed that is due is shown even with the model's feed close after it, when that one is far past the longest gap", () => {
    // Fed 2 h 30 ago on 2 h: due 30 min ago. The model's feed in 60 min would make it 3 h 30.
    const rows = fillNewbornFeeds([sleep("nap-5", "nap", 300), feed("feed-1", 60)], planFor(5, { events: bottles(-150) }));
    expect(minutesFromNow(rows).slice(0, 2)).toEqual([-30, 60]);
  });

  it("a feed the model planned for the last hour is the feed that is due: the next is counted from it", () => {
    // Fed 3 h 30 ago on 3 h: due 30 min ago, and the model's own row is at 40 min ago.
    const rows = fillNewbornFeeds(
      [sleep("nap-5", "nap", 300), feed("feed-1", -40)],
      planFor(5, { types: ["formula"], events: bottles(-210) }),
    );
    expect(minutesFromNow(rows).slice(0, 2)).toEqual([-40, 140]);
  });

  it("with nothing logged, a feed of the model that was brought earlier does not slide later with each re-plan", () => {
    const own = [sleep("nap-5", "nap", 300), feed("feed-1", 229)];
    const first = fillNewbornFeeds(own, planFor(5));
    expect(minutesFromNow(first)[0]).toBe(180);
    const again = fillNewbornFeeds(own, made(5, [], 23), first);
    expect(minutesFromNow(again)[0]).toBe(180);
  });

  it("a feed before bedtime is brought to the day's longest gap, not the night's", () => {
    // 15-28 days: 3 h by day, 3 h 30 at night. The model's feeds are at 100 and 292; bedtime is at 300.
    const rows = fillNewbornFeeds(
      [feed("feed-1", 100), feed("feed-2", 292), sleep("bedtime", "bedtime", 300)],
      planFor(21, { events: bottles(-20) }),
    );
    expect(minutesFromNow(rows).slice(0, 2)).toEqual([100, 280]);
  });
});

describe("review: a past feed row that the last logged feed answers", () => {
  it("is not counted from: the next feed is a spacing after the logged feed", () => {
    // Fed 66 min ago; the model's row is at 7 min ago, and its window is within the hour
    // after that feed. It is that feed (syncOverdueFeeds takes the row out), not another.
    const events = bottles(-66);
    const own = feed("feed-1", -7);
    const rows = syncOverdueFeeds(
      fillNewbornFeeds([sleep("nap-5", "nap", 300), own], planFor(10, { types: ["formula"], events })),
      events,
      null,
      NOW,
    );
    expect(minutesFromNow(rows).slice(0, 2)).toEqual([114, 294]);
  });
});

describe("review (live-check s10): a perfect plan of the model and a baby who is overdue", () => {
  // 49 days, formula: 3 h 30 by day, up to 4 h at night. Bedtime at 300, the morning at 900.
  const bed = sleep("bedtime", "bedtime", 300, { gradient: { shouldWakeBy: t(900), ladder: [] } });
  const own = [200, 410, 650, 890, 1100, 1310].map((at, i) => feed(`feed-${i + 1}`, at));
  const model = [...own.slice(0, 1), bed, ...own.slice(1)];
  const modelFeeds = (rows: PlanRow[]) => rows.filter((row) => row.why === "The model's own.");

  it("last fed 4 h 15 ago, a feed is due since 45 min: only that feed is added, and no feed of the model moves", () => {
    const rows = fillNewbornFeeds(model, planFor(49, { types: ["formula"], events: bottles(-255) }));
    expect(modelFeeds(rows)).toEqual(own);
    expect(minutesFromNow(rows)).toEqual([-45, 200, 410, 650, 890, 1100, 1310]);
  });

  it("last fed 4 h 35 ago, nothing is due any more: only the feed at now is added, and no feed of the model moves", () => {
    const rows = fillNewbornFeeds(model, planFor(49, { types: ["formula"], events: bottles(-275) }));
    expect(modelFeeds(rows)).toEqual(own);
    expect(minutesFromNow(rows)).toEqual([0, 200, 410, 650, 890, 1100, 1310]);
  });

  it("a feed of the model more than the longest gap from now does move, and only as far as that gap", () => {
    const late = [feed("feed-1", 230), bed, ...own.slice(1)];
    for (const fed of [-255, -275]) {
      const rows = fillNewbornFeeds(late, planFor(49, { types: ["formula"], events: bottles(fed) }));
      expect(feeds(rows).find((row) => row.id === "feed-1")!.likely).toBe(t(210));
      expect(modelFeeds(rows)).toEqual(own.slice(1));
    }
  });
});

describe("P&D's conditions: the hour after a feed comes due, and the handover at its end", () => {
  // 5 days, formula, 3 h. Fed 100 min before NOW: the next feed is due at 80.
  const events = bottles(-100);
  const SOME = [sleep("nap-5", "nap", 600)];
  const planAt = (nowMin: number, madeMin: number | null) =>
    newbornFeedPlan({
      referenceAgeDays: 5,
      reference: referenceRow(5),
      feedingTypes: ["formula"],
      events,
      now: new Date(NOW.getTime() + nowMin * MIN),
      planMadeAt: madeMin === null ? null : new Date(NOW.getTime() + madeMin * MIN),
      babyName: "Milo",
      timeZone: "America/New_York",
    })!;
  /** The plan saved at `nowMin`, after the plan `previous` made at `madeMin`. */
  const saved = (nowMin: number, madeMin: number | null = null, previous: PlanRow[] | null = null) =>
    syncOverdueFeeds(
      fillNewbornFeeds([...SOME], planAt(nowMin, madeMin), previous),
      events,
      null,
      new Date(NOW.getTime() + nowMin * MIN),
    );
  const shownAsDue = (rows: PlanRow[]) => rows.filter((row) => row.dueNow);
  const isSaid = (row: PlanRow) => row.why?.startsWith("No feed logged since") === true;
  const SAID = "No feed logged since 5:20 PM. If Milo hasn't fed, offer a feed now; newborns need a feed at least every 3 hours.";

  it("condition 1: a feed that came due stays shown as due over every re-plan of its hour, the same row, never dropped", () => {
    let plan = saved(0);
    expect(minutesFromNow(plan)[0]).toBe(80);
    expect(shownAsDue(plan)).toEqual([]);
    const planned = feeds(plan)[0]!;
    let madeAt = 0;
    for (const nowMin of [81, 95, 110, 125, 139]) {
      plan = saved(nowMin, madeAt, plan);
      madeAt = nowMin;
      // One row is shown as due: the planned feed, due since 80, with the usual reason.
      expect(shownAsDue(plan)).toHaveLength(1);
      expect(shownAsDue(plan)[0]).toMatchObject({ id: planned.id, dueNow: true, dueAt: t(80), why: NEWBORN_FEED_WHY });
      // It is shown at the time it was first shown as due (81), not at its planned time in the past.
      expect(shownAsDue(plan)[0]!.likely).toBe(t(81));
      expect(plan.filter(isSaid)).toEqual([]);
      // The feed after it keeps its place, 3 h after the planned time.
      expect(minutesFromNow(plan)[1]).toBe(260);
    }
  });

  it.each([
    ["over re-plans", true],
    ["with each plan made anew", false],
  ])("condition 2: at the one-hour mark exactly one row shows, the due feed before it and the other after (%s)", (_name, chained) => {
    const before = saved(81, 0, saved(0));
    const at59 = chained ? saved(139, 81, before) : saved(139);
    expect(shownAsDue(at59)).toHaveLength(1);
    expect(shownAsDue(at59)[0]).toMatchObject({ dueAt: t(80), why: NEWBORN_FEED_WHY });
    expect(at59.filter(isSaid)).toEqual([]);

    for (const nowMin of [140, 141]) {
      const after = chained ? saved(nowMin, 139, at59) : saved(nowMin);
      // Due + 60 and due + 61: the one row shown as due is "No feed logged since…".
      expect(shownAsDue(after)).toHaveLength(1);
      expect(shownAsDue(after)[0]).toMatchObject({ dueAt: t(nowMin), likely: t(nowMin), why: SAID });
      // The feed that was due is not shown: it is not in the plan any more.
      expect(feeds(after).filter((row) => Date.parse(row.dueAt ?? row.likely) === Date.parse(t(80)))).toEqual([]);
      expect(after.filter(isSaid)).toHaveLength(1);
      // The feed after it: 3 h later. Over re-plans the feed the plan in force already had
      // at 260 keeps its time when that is at least the band's shortest spacing (2 h) after.
      expect(minutesFromNow(after)[1]).toBe(chained && nowMin === 140 ? 260 : nowMin + 180);
    }
  });
});

describe("LUL-137: feedingTypes method, pumped breast-milk spacing, bottle volumes, and mixed patterns", () => {
  const DAY_MIN = 24 * 60;
  const bottleWith = (minutes: number, takenMl: number): EventRow =>
    logged("feed_bottle", minutes, { payload: { takenMl } });
  const breastAt = (minutes: number): EventRow =>
    logged("feed_breast", minutes, { payload: { sides: ["left"] } });

  it("pumped-only newborn gets breast-milk spacing (low) + method: bottle + rounded volumeMl only once >= 3 bottles in 7d", () => {
    const twoBottles = [bottleWith(-4 * DAY_MIN, 112), bottleWith(-60, 118)];
    const planUnder = newbornFeedPlan({
      referenceAgeDays: 5,
      reference: referenceRow(5),
      feedingTypes: ["pumped"],
      events: twoBottles,
      recentMilkFeeds: twoBottles,
      now: NOW,
      volumeUnit: "ml",
    })!;
    expect(planUnder.spacingMs).toBe(120 * MIN);
    const rowsUnder = fillNewbornFeeds(EVENING, planUnder);
    expect(feeds(rowsUnder).length).toBeGreaterThan(0);
    for (const row of feeds(rowsUnder)) {
      expect(row.method).toBe("bottle");
      expect(row.volumeMl).toBeUndefined();
      expect(row.why ?? "").not.toMatch(/breast milk|formula/i);
    }

    const threeBottles = [
      bottleWith(-6 * DAY_MIN, 112),
      bottleWith(-3 * DAY_MIN, 118),
      bottleWith(-60, 123),
    ];
    const planReady = newbornFeedPlan({
      referenceAgeDays: 40,
      reference: referenceRow(40),
      feedingTypes: ["pumped"],
      events: [threeBottles[2]!],
      recentMilkFeeds: threeBottles,
      now: NOW,
      volumeUnit: "ml",
    })!;
    expect(planReady.spacingMs).toBe(150 * MIN);
    const rowsReady = fillNewbornFeeds(EVENING, planReady);
    for (const row of feeds(rowsReady)) {
      expect(row.method).toBe("bottle");
      expect(row.volumeMl).toEqual({ min: 115, max: 120 });
      expect(row.why ?? "").not.toMatch(/breast milk|formula/i);
    }
  });

  it("formula-only newborn gets longer spacing (high) + method: bottle + 0.5 oz snapped volumeMl in oz mode", () => {
    const threeOz = [
      bottleWith(-5 * DAY_MIN, 118),
      bottleWith(-2 * DAY_MIN, 133),
      bottleWith(-60, 148),
    ];
    const plan = newbornFeedPlan({
      referenceAgeDays: 20,
      reference: referenceRow(20),
      feedingTypes: ["formula"],
      events: [threeOz[2]!],
      recentMilkFeeds: threeOz,
      now: NOW,
      volumeUnit: "oz",
    })!;
    expect(plan.spacingMs).toBe(180 * MIN);
    const rows = fillNewbornFeeds(EVENING, plan);
    for (const row of feeds(rows)) {
      expect(row.method).toBe("bottle");
      expect(row.volumeMl).toEqual({ min: 118, max: 148 });
      expect(row.why ?? "").not.toMatch(/breast milk|formula/i);
    }
  });

  it("nursing-only newborn gets breast-milk spacing (low) + method: breast + NO volumeMl even if bottles exist, and strips volumeMl on model breast rows", () => {
    const threeBottles = [bottleWith(-300, 110), bottleWith(-160, 115), bottleWith(-20, 120)];
    const plan = newbornFeedPlan({
      referenceAgeDays: 20,
      reference: referenceRow(20),
      feedingTypes: ["breast"],
      events: threeBottles,
      recentMilkFeeds: threeBottles,
      now: NOW,
      volumeUnit: "ml",
    })!;
    // Logged history median still wins once >= 3 feeds logged in 24 h.
    expect(plan.spacingMs).toBe(140 * MIN);
    expect(plan.basis).toBe("logged_feeds");

    const modelBreastWithBadVol = feed("feed-model", 120, {
      method: "breast",
      volumeMl: { min: 100, max: 120 },
    });
    const rows = fillNewbornFeeds([...EVENING, modelBreastWithBadVol], plan);
    for (const row of feeds(rows)) {
      expect(row.method).toBe("breast");
      expect(row.volumeMl).toBeUndefined();
    }
  });

  it("mixed baby follows logged day/night pattern (nursing by day, bottle at night) and preserves model method", () => {
    // NOW is 2026-12-09T00:00Z = 19:00 America/New_York.
    // EVENING bedtime is at +210 min (22:30 NY) to +690 min (06:30 NY).
    // Log nursing during the day (09:00, 12:00, 15:00 NY = -600, -420, -240 min)
    // and bottles at night (yesterday 23:00, 02:00, 05:00 NY = -1200, -1020, -840 min).
    const history = [
      bottleWith(-1200, 110),
      bottleWith(-1020, 115),
      bottleWith(-840, 120),
      breastAt(-600),
      breastAt(-420),
      breastAt(-240),
    ];
    const plan = newbornFeedPlan({
      referenceAgeDays: 20,
      reference: referenceRow(20),
      feedingTypes: ["breast", "formula"],
      events: history,
      recentMilkFeeds: history,
      now: NOW,
      timeZone: "America/New_York",
      volumeUnit: "ml",
    })!;
    const rows = fillNewbornFeeds(EVENING, plan);
    const dayFeeds = feeds(rows).filter((r) => !r.id.startsWith("feed-n"));
    const nightFeeds = feeds(rows).filter((r) => r.id.startsWith("feed-n"));
    expect(dayFeeds.length).toBeGreaterThan(0);
    expect(nightFeeds.length).toBeGreaterThan(0);
    for (const row of dayFeeds) {
      expect(row.method).toBe("breast");
      expect(row.volumeMl).toBeUndefined();
    }
    for (const row of nightFeeds) {
      expect(row.method).toBe("bottle");
      expect(row.volumeMl).toEqual({ min: 115, max: 120 });
    }
  });

  it("mixed baby with no logged pattern leaves method undefined and preserves model-planned method", () => {
    const plan = newbornFeedPlan({
      referenceAgeDays: 5,
      reference: referenceRow(5),
      feedingTypes: ["breast", "pumped"],
      events: [],
      now: NOW,
    })!;
    const modelRow = feed("feed-model", 120, { method: "bottle" });
    const rows = fillNewbornFeeds([...EVENING, modelRow], plan);
    expect(feeds(rows).find((r) => r.id === "feed-model")?.method).toBe("bottle");
    for (const row of feeds(rows).filter((r) => r.id !== "feed-model")) {
      expect(row.method).toBeUndefined();
      expect(row.volumeMl).toBeUndefined();
    }
  });

  it("recomputes server-synthesized row volumeMl when reusing a previous slot: drops when count falls to 2 and gains when a 3rd bottle unlocks", () => {
    const threeBottles = [
      bottleWith(-6 * DAY_MIN, 112),
      bottleWith(-3 * DAY_MIN, 118),
      bottleWith(-60, 123),
    ];
    const planWith3 = newbornFeedPlan({
      referenceAgeDays: 20,
      reference: referenceRow(20),
      feedingTypes: ["pumped"],
      events: [threeBottles[2]!],
      recentMilkFeeds: threeBottles,
      now: NOW,
      volumeUnit: "ml",
    })!;
    const rowsWith3 = fillNewbornFeeds(EVENING, planWith3);
    const firstSlotId = feeds(rowsWith3)[0]!.id;
    expect(feeds(rowsWith3)[0]).toMatchObject({ method: "bottle", volumeMl: { min: 115, max: 120 } });

    // (a) Count drops to 2 in 7d (e.g., oldest bottle aged out or deleted): reusing the same slot strips stale volumeMl.
    const twoBottles = threeBottles.slice(1);
    const planWith2 = newbornFeedPlan({
      referenceAgeDays: 20,
      reference: referenceRow(20),
      feedingTypes: ["pumped"],
      events: [twoBottles[1]!],
      recentMilkFeeds: twoBottles,
      now: NOW,
      volumeUnit: "ml",
    })!;
    const rowsWith2 = fillNewbornFeeds(EVENING, planWith2, rowsWith3);
    expect(feeds(rowsWith2)[0]!.id).toBe(firstSlotId);
    expect(feeds(rowsWith2)[0]!.method).toBe("bottle");
    expect(feeds(rowsWith2)[0]!.volumeMl).toBeUndefined();

    // (b) A 3rd bottle unlocks (e.g., back-filled 4 days ago, keeping the same slot time): reusing the slot gains volumeMl.
    const rowsUnlocked = fillNewbornFeeds(EVENING, planWith3, rowsWith2);
    expect(feeds(rowsUnlocked)[0]!.id).toBe(firstSlotId);
    expect(feeds(rowsUnlocked)[0]).toMatchObject({
      method: "bottle",
      volumeMl: { min: 115, max: 120 },
    });
  });
});
