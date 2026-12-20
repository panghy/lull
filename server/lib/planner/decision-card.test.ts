import { describe, expect, it } from "vitest";

import { openDecision, type PlanningContext } from "./context";
import {
  cardTimes,
  deadlineLimit,
  decisionHolds,
  liveDecision,
  pointTimeOf,
  rowBasis,
} from "./decision-card";
import type { DecisionRecord, PlanRow } from "./types";

const TZ = "America/New_York";
// 9:40 AM and 10:30 AM in New York.
const SHOULD = "2026-12-08T14:40:00.000Z";
const MUST = "2026-12-08T15:30:00.000Z";

const nap = (shouldWakeBy: string, why = "Morning nap.", mustWakeBy = MUST): PlanRow => ({
  id: "nap-1",
  kind: "nap",
  earliest: "2026-12-08T13:45:00.000Z",
  likely: "2026-12-08T13:57:00.000Z",
  latest: "2026-12-08T14:15:00.000Z",
  why,
  gradient: { shouldWakeBy, mustWakeBy, ladder: [] },
});
const before = nap(SHOULD);
const moved = nap("2026-12-08T15:30:00.000Z");
const card = (extra: Partial<DecisionRecord> = {}): DecisionRecord => ({
  id: "nap-1:should_wake_by",
  text: "Wake Milo by 9:40",
  actions: [],
  rowId: "nap-1",
  point: "should_wake_by",
  shownAt: "2026-12-08T14:00:00.000Z",
  ...extra,
});

describe("LUL-74 decisionHolds", () => {
  it("holds while the row's times are unchanged, even when its text changes", () => {
    expect(decisionHolds(card({ basis: rowBasis(before) }), [nap(SHOULD, "New why.")])).toBe(true);
  });

  it("does not hold once the row's wake time moved, or the row is gone", () => {
    expect(decisionHolds(card({ basis: rowBasis(before) }), [moved])).toBe(false);
    expect(decisionHolds(card({ basis: rowBasis(before) }), [])).toBe(false);
  });

  it("treats the same instant in another offset as unchanged", () => {
    expect(decisionHolds(card({ basis: rowBasis(before) }), [nap("2026-12-08T09:40:00-05:00")])).toBe(
      true,
    );
  });

  it("compares a card saved before LUL-74 with the previous plan's row", () => {
    expect(decisionHolds(card(), [moved], { previousRows: [before] })).toBe(false);
    expect(decisionHolds(card(), [before], { previousRows: [before] })).toBe(true);
  });

  it("checks a card saved before LUL-74 by the times its text states", () => {
    const opts = { timeZone: TZ };
    expect(decisionHolds(card({ text: "Wake Milo by 9:40 so bedtime stays near 19:00" }), [before], opts)).toBe(true);
    expect(decisionHolds(card({ text: "Wake Milo by 09:40" }), [before], opts)).toBe(true);
    expect(decisionHolds(card({ text: "Wake Milo by 9:40 AM" }), [before], opts)).toBe(true);
    expect(decisionHolds(card({ text: "Wake Milo by 9:40 PM" }), [before], opts)).toBe(false);
    expect(decisionHolds(card({ text: "Wake Milo by 9:40 so bedtime stays near 19:00" }), [moved], opts)).toBe(false);
    expect(decisionHolds(card({ text: "Time to wake Milo." }), [moved], opts)).toBe(true);
  });

  it("always holds for a card about no row", () => {
    expect(decisionHolds(card({ rowId: undefined }), [])).toBe(true);
  });
});

describe("LUL-74 deadlineLimit", () => {
  it("is the must-wake time for a should-wake card, when later than the point + 30 min", () => {
    expect(deadlineLimit(before, "should_wake_by")?.toISOString()).toBe(MUST);
  });

  it("is the point + 30 min otherwise", () => {
    expect(deadlineLimit(nap(SHOULD, "x", "2026-12-08T14:50:00.000Z"), "should_wake_by")?.toISOString()).toBe(
      "2026-12-08T15:10:00.000Z",
    );
    expect(deadlineLimit(before, "must_wake_by")?.toISOString()).toBe("2026-12-08T16:00:00.000Z");
  });

  it("is undefined for a dream feed or a row without the point", () => {
    expect(deadlineLimit(before, "dream_feed")).toBeUndefined();
    expect(deadlineLimit(before, "must_down_by")).toBeUndefined();
    expect(pointTimeOf(before, "should_wake_by")).toBe(SHOULD);
  });
});

describe("LUL-74 liveDecision / openDecision", () => {
  const context = (rows: PlanRow[], decision: DecisionRecord, now: string) =>
    ({ now: new Date(now), timeZone: TZ, state: { decision }, plan: { rows } }) as unknown as PlanningContext;

  it("hides a card whose row moved in the plan in force", () => {
    const decision = card({ basis: rowBasis(before) });
    expect(openDecision(context([before], decision, "2026-12-08T14:10:00Z"))).toMatchObject({
      id: decision.id,
    });
    expect(openDecision(context([moved], decision, "2026-12-08T14:10:00Z"))).toBeUndefined();
  });

  it("hides a card with no deadline once its point's limit passed, and sends the capped deadline", () => {
    const decision = card({ basis: rowBasis(before) });
    expect(openDecision(context([before], decision, "2026-12-08T15:00:00Z"))?.deadline).toBe(MUST);
    expect(openDecision(context([before], decision, MUST))).toBeUndefined();
  });

  it("caps a deadline later than the limit", () => {
    const decision = card({ basis: rowBasis(before), deadline: "2026-12-08T20:00:00.000Z" });
    expect(liveDecision(decision, { now: new Date("2026-12-08T14:10:00Z"), rows: [before] })?.deadline).toBe(MUST);
  });

  it("hides a stored legacy card (no basis, no pointAt) once a newer plan moved its row", () => {
    const legacy = card({ text: "Wake Milo by 09:40" });
    expect(openDecision(context([moved], legacy, "2026-12-08T14:20:00Z"))).toBeUndefined();
    expect(openDecision(context([before], legacy, "2026-12-08T14:05:00Z"))?.text).toBe("Wake Milo by 9:40 AM");
  });
});

describe("LUL-74 cardTimes", () => {
  const afternoon = new Date("2026-12-08T21:55:00Z"); // 4:55 PM in New York
  it.each([
    ["Wake Arden by 16:55 so bedtime stays near 18:35", "Wake Arden by 4:55 PM so bedtime stays near 6:35 PM"],
    ["Dream feed at 00:30", "Dream feed at 12:30 AM"],
    ["Nap at 12:05", "Nap at 12:05 PM"],
    ["Up by 08:05", "Up by 8:05 AM"],
    ["Wake him by 4:00 to protect bedtime.", "Wake him by 4:00 PM to protect bedtime."],
    ["Already 4:55 PM and 5:45pm", "Already 4:55 PM and 5:45pm"],
    ["10 more min, 120 ml, 1 h 30 min, 3.5 oz", "10 more min, 120 ml, 1 h 30 min, 3.5 oz"],
    ["Not times: 120:30, 1:30:00, 3.14:15, 24:00", "Not times: 120:30, 1:30:00, 3.14:15, 24:00"],
  ])("%s", (input, expected) => {
    expect(cardTimes(input, TZ, afternoon)).toBe(expected);
  });

  it("reads a time that could be either side of noon as the one nearer the card's time", () => {
    expect(cardTimes("Wake him by 9:40", TZ, new Date(SHOULD))).toBe("Wake him by 9:40 AM");
    expect(cardTimes("Wake him by 9:40", TZ, new Date("2026-12-09T02:00:00Z"))).toBe("Wake him by 9:40 PM");
  });
});
