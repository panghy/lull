import { describe, expect, it } from "vitest";

import { openDecision, type PlanningContext } from "./context";
import {
  bareTimes,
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
    expect(decisionHolds(card({ basis: rowBasis(before, "should_wake_by") }), [nap(SHOULD, "New why.")])).toBe(true);
  });

  it("does not hold once the row's wake time moved, or the row is gone", () => {
    expect(decisionHolds(card({ basis: rowBasis(before, "should_wake_by") }), [moved])).toBe(false);
    expect(decisionHolds(card({ basis: rowBasis(before, "should_wake_by") }), [])).toBe(false);
  });

  it("treats the same instant in another offset as unchanged", () => {
    expect(decisionHolds(card({ basis: rowBasis(before, "should_wake_by") }), [nap("2026-12-08T09:40:00-05:00")])).toBe(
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
    const decision = card({ basis: rowBasis(before, "should_wake_by") });
    expect(openDecision(context([before], decision, "2026-12-08T14:10:00Z"))).toMatchObject({
      id: decision.id,
    });
    expect(openDecision(context([moved], decision, "2026-12-08T14:10:00Z"))).toBeUndefined();
  });

  it("hides a card with no deadline once its point's limit passed, and sends the capped deadline", () => {
    const decision = card({ basis: rowBasis(before, "should_wake_by") });
    expect(openDecision(context([before], decision, "2026-12-08T15:00:00Z"))?.deadline).toBe(MUST);
    expect(openDecision(context([before], decision, MUST))).toBeUndefined();
  });

  it("caps a deadline later than the limit", () => {
    const decision = card({ basis: rowBasis(before, "should_wake_by"), deadline: "2026-12-08T20:00:00.000Z" });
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

describe("LUL-74 review: what a card's basis covers", () => {
  const basis = rowBasis(before, "should_wake_by");

  it("keeps a should-wake card when only the row's likely/latest/canWakeFrom changed", () => {
    const sameWake: PlanRow = {
      ...before,
      likely: "2026-12-08T14:00:00.000Z",
      latest: "2026-12-08T14:20:00.000Z",
      hardLimit: "2026-12-08T14:30:00.000Z",
      sleepEventId: "another-sleep",
      gradient: { ...before.gradient!, canWakeFrom: "2026-12-08T14:20:00.000Z" },
    };
    expect(decisionHolds(card({ basis }), [sameWake])).toBe(true);
  });

  it("withdraws a should-wake card when the must-wake time moved", () => {
    expect(decisionHolds(card({ basis }), [nap(SHOULD, "x", "2026-12-08T16:00:00.000Z")])).toBe(false);
  });

  it("a must-wake card depends on the must-wake time only", () => {
    const mustCard = card({ point: "must_wake_by", basis: rowBasis(before, "must_wake_by") });
    expect(decisionHolds(mustCard, [moved])).toBe(true);
    expect(decisionHolds(mustCard, [nap(SHOULD, "x", "2026-12-08T16:00:00.000Z")])).toBe(false);
  });

  it("a card about a row with no point depends on the row's start times", () => {
    const rowCard = card({ point: undefined, basis: rowBasis(before, undefined) });
    expect(decisionHolds(rowCard, [moved])).toBe(true);
    expect(decisionHolds(rowCard, [{ ...before, likely: "2026-12-08T14:05:00.000Z" }])).toBe(false);
  });
});

describe("LUL-74 review: 12:xx is noon or midnight", () => {
  it.each([
    ["2026-12-09T04:50:00Z", "Dream feed at 12:10", "Dream feed at 12:10 AM"], // 11:50 PM reference
    ["2026-12-09T05:00:00Z", "Feed at 12:00", "Feed at 12:00 AM"], // midnight reference
    ["2026-12-08T16:50:00Z", "Nap at 12:10", "Nap at 12:10 PM"], // 11:50 AM reference
    ["2026-12-08T11:00:00Z", "Nap at 12:00", "Nap at 12:00 PM"], // 6:00 AM: a tie, noon
    ["2026-12-08T11:00:00Z", "Feed at 12:30", "Feed at 12:30 AM"], // 6:00 AM: midnight nearer
  ])("reference %s: %s", (reference, input, expected) => {
    expect(cardTimes(input, TZ, new Date(reference))).toBe(expected);
  });

  it("the legacy check reads a bare 12:10 as either", () => {
    const midnight = { ...before, gradient: { ...before.gradient!, shouldWakeBy: "2026-12-09T05:10:00.000Z" } };
    expect(decisionHolds(card({ text: "Wake by 12:10" }), [midnight], { timeZone: TZ })).toBe(true);
  });
});

describe("LUL-74 review: only real clock times are rewritten", () => {
  const afternoon = new Date("2026-12-08T21:55:00Z");
  it.each([
    ["See https://lull.family/x?t=12:30 now", "See https://lull.family/x?t=12:30 now"],
    ["Ask 4:55 AMANDA", "Ask 4:55 AMANDA"],
    ["id=16:55", "id=16:55"],
    ["Wake by 4:55 a.m.", "Wake by 4:55 a.m."],
    ["(16:55)", "(4:55 PM)"],
    ["16:55.", "4:55 PM."],
    ["9:00-10:00", "9:00 PM-10:00 PM"],
    ["At 16:55, wake him", "At 4:55 PM, wake him"],
  ])("%s", (input, expected) => {
    expect(cardTimes(input, TZ, afternoon)).toBe(expected);
  });
});

describe("LUL-75 cardTimes in the device's hour cycle", () => {
  const afternoon = new Date("2026-12-08T21:55:00Z"); // 4:55 PM in New York
  it.each([
    // input, 12-hour, 24-hour
    ["Wake Arden by 16:55", "Wake Arden by 4:55 PM", "Wake Arden by 16:55"],
    ["Up by 07:25", "Up by 7:25 AM", "Up by 07:25"],
    ["Already 4:55 PM", "Already 4:55 PM", "Already 16:55"],
    ["Already 5:45pm", "Already 5:45pm", "Already 17:45"],
    ["Wake by 4:55 a.m.", "Wake by 4:55 a.m.", "Wake by 04:55."],
    // A dot after AM/PM can end the sentence: it stays.
    ["Bedtime 7:00 PM.", "Bedtime 7:00 PM.", "Bedtime 19:00."],
    ["Bedtime 16:55pm.", "Bedtime 4:55 PM.", "Bedtime 16:55."],
    ["Up at 4:55 a.m. Then a feed.", "Up at 4:55 a.m. Then a feed.", "Up at 04:55. Then a feed."],
    ["Up at 4:55 a.m. then a feed", "Up at 4:55 a.m. then a feed", "Up at 04:55 then a feed"],
    ["Feed at 12:10 AM, nap at 12:05 PM", "Feed at 12:10 AM, nap at 12:05 PM", "Feed at 00:10, nap at 12:05"],
    ["Wake by ~4:30", "Wake by ~4:30 PM", "Wake by ~16:30"],
    ["Wake by ≈16:55", "Wake by ≈4:55 PM", "Wake by ≈16:55"],
    ["Wake by **16:55**", "Wake by **4:55 PM**", "Wake by **16:55**"],
    ["Wake by _16:55_", "Wake by _4:55 PM_", "Wake by _16:55_"],
    ["Wake by «16:55»", "Wake by «4:55 PM»", "Wake by «16:55»"],
    ["Wake by 16:55pm", "Wake by 4:55 PM", "Wake by 16:55"],
    ["Wake by **4:55 PM**", "Wake by **4:55 PM**", "Wake by **16:55**"],
    ["9:00-10:00", "9:00 PM-10:00 PM", "21:00-22:00"],
    ["Ask 4:55 AMANDA", "Ask 4:55 AMANDA", "Ask 4:55 AMANDA"],
    ["Not times: 120:30, 1:30:00, 24:00", "Not times: 120:30, 1:30:00, 24:00", "Not times: 120:30, 1:30:00, 24:00"],
  ])("%s", (input, h12, h23) => {
    expect(cardTimes(input, TZ, afternoon)).toBe(h12);
    expect(cardTimes(input, TZ, afternoon, "h12")).toBe(h12);
    expect(cardTimes(input, TZ, afternoon, "h23")).toBe(h23);
  });

  it.each([
    // No structured time behind the text: a bare 1-12 time with no AM/PM is left as written.
    ["Nap at 4:30", "Nap at 4:30", "Nap at 4:30"],
    ["Nap at ~4:30", "Nap at ~4:30", "Nap at ~4:30"],
    ["Nap at 12:10", "Nap at 12:10", "Nap at 12:10"],
    // Unambiguous times are still rewritten.
    ["Nap at ≈16:55", "Nap at ≈4:55 PM", "Nap at ≈16:55"],
    ["Nap at 4:30 PM", "Nap at 4:30 PM", "Nap at 16:30"],
    ["Nap at 07:25", "Nap at 7:25 AM", "Nap at 07:25"],
  ])("no reference: %s", (input, h12, h23) => {
    expect(cardTimes(input, TZ)).toBe(h12);
    expect(cardTimes(input, TZ, undefined, "h23")).toBe(h23);
  });

  it("liveDecision leaves a bare time as written when the card has no pointAt and no point", () => {
    const noPoint = card({ rowId: undefined, point: undefined, basis: undefined, text: "Feed around 4:00" });
    expect(liveDecision(noPoint, { now: new Date("2026-12-08T14:10:00Z"), timeZone: TZ })?.text).toBe(
      "Feed around 4:00",
    );
  });

  it("liveDecision reads a bare time against the card's pointAt", () => {
    const pointed = card({
      rowId: undefined,
      point: undefined,
      basis: undefined,
      pointAt: "2026-12-08T21:00:00.000Z",
      text: "Feed around 4:00",
    });
    expect(liveDecision(pointed, { now: new Date("2026-12-08T14:10:00Z"), timeZone: TZ })?.text).toBe(
      "Feed around 4:00 PM",
    );
  });
});

describe("LUL-75 review: a range with one shared AM/PM", () => {
  const afternoon = new Date("2026-12-08T21:55:00Z"); // 4:55 PM in New York
  const morning = new Date("2026-12-08T13:00:00Z"); // 8:00 AM in New York
  it.each([
    // input, 12-hour (as written), 24-hour
    ["Nap 10:30-11:00 PM", "Nap 10:30-11:00 PM", "Nap 22:30-23:00"],
    ["Nap 1:30–2:00 PM", "Nap 1:30–2:00 PM", "Nap 13:30–14:00"],
    ["Wake between 4:30 and 5:00 PM", "Wake between 4:30 and 5:00 PM", "Wake between 16:30 and 17:00"],
    // The shared PM would put the start after the end: it stays morning.
    ["Nap 11:30-12:15 PM", "Nap 11:30-12:15 PM", "Nap 11:30-12:15"],
    ["Nap 9:30-1:00 PM", "Nap 9:30-1:00 PM", "Nap 09:30-13:00"],
    // A shared AM; across midnight the start is the evening before.
    ["Nap 9:30-10:15 AM", "Nap 9:30-10:15 AM", "Nap 09:30-10:15"],
    ["Feed 11:30-12:15 AM", "Feed 11:30-12:15 AM", "Feed 23:30-00:15"],
    // Every range word, with or without spaces and marks.
    ["Nap 10:30 - 11:00 PM", "Nap 10:30 - 11:00 PM", "Nap 22:30 - 23:00"],
    ["Nap 10:30—11:00 p.m. today", "Nap 10:30—11:00 p.m. today", "Nap 22:30—23:00 today"],
    ["Nap 4:30 to 5:00 PM", "Nap 4:30 to 5:00 PM", "Nap 16:30 to 17:00"],
    ["Sleep 4:30 until 5:00 PM", "Sleep 4:30 until 5:00 PM", "Sleep 16:30 until 17:00"],
    ["Sleep 4:30 till ~5:00 PM", "Sleep 4:30 till ~5:00 PM", "Sleep 16:30 till ~17:00"],
    ["Nap **4:30-5:00 PM**", "Nap **4:30-5:00 PM**", "Nap **16:30-17:00**"],
    // Not a range: the bare time is not given the other time's AM/PM.
    ["Nap 4:30, bedtime 7:00 PM", "Nap 4:30, bedtime 7:00 PM", "Nap 4:30, bedtime 19:00"],
    ["Nap 4:30 then 7:00 PM", "Nap 4:30 then 7:00 PM", "Nap 4:30 then 19:00"],
    // Hour-only times with an AM/PM are times too; a bare hour starting such a range shares it.
    ["Nap from 9 to 10 PM", "Nap from 9 to 10 PM", "Nap from 21:00 to 22:00"],
  ])("%s", (input, h12, h23) => {
    expect(cardTimes(input, TZ)).toBe(h12);
    expect(cardTimes(input, TZ, undefined, "h23")).toBe(h23);
  });

  it.each([
    // With a card time the bare start follows the shared AM/PM, not the nearer side of noon.
    ["Nap 10:30-11:00 PM", "Nap 10:30-11:00 PM", "Nap 22:30-23:00"],
    ["Nap 1:30–2:00 PM", "Nap 1:30–2:00 PM", "Nap 13:30–14:00"],
    ["Nap 11:30-12:15 PM", "Nap 11:30-12:15 PM", "Nap 11:30-12:15"],
    ["Wake between 4:30 and 5:00 PM", "Wake between 4:30 and 5:00 PM", "Wake between 16:30 and 17:00"],
  ])("with a reference: %s", (input, h12, h23) => {
    for (const reference of [afternoon, morning]) {
      expect(cardTimes(input, TZ, reference)).toBe(h12);
      expect(cardTimes(input, TZ, reference, "h23")).toBe(h23);
    }
  });
});

describe("LUL-75 re-review: hour-only times with an AM/PM", () => {
  const afternoon = new Date("2026-12-08T21:55:00Z"); // 4:55 PM in New York
  const morning = new Date("2026-12-08T13:00:00Z"); // 8:00 AM in New York
  it.each([
    // input, 12-hour (as written), 24-hour
    ["Wake 4:30 to 5 PM", "Wake 4:30 to 5 PM", "Wake 16:30 to 17:00"],
    ["Bedtime around 7 PM", "Bedtime around 7 PM", "Bedtime around 19:00"],
    ["Bedtime by 7pm.", "Bedtime by 7pm.", "Bedtime by 19:00."],
    ["Bedtime ~7 PM", "Bedtime ~7 PM", "Bedtime ~19:00"],
    ["Bedtime 7 p.m. Then sleep", "Bedtime 7 p.m. Then sleep", "Bedtime 19:00. Then sleep"],
    ["2 AM feed", "2 AM feed", "02:00 feed"],
    ["Feed at 12 AM", "Feed at 12 AM", "Feed at 00:00"],
    ["Nap at 12 PM", "Nap at 12 PM", "Nap at 12:00"],
    ["Nap from 11 to 12:30 PM", "Nap from 11 to 12:30 PM", "Nap from 11:00 to 12:30"],
    // "-ish" is still a time.
    ["Around 5 Pm-ish", "Around 5 Pm-ish", "Around 17:00-ish"],
    ["Bedtime 7 PM-ish", "Bedtime 7 PM-ish", "Bedtime 19:00-ish"],
    ["Nap 4:30 PM-ish", "Nap 4:30 PM-ish", "Nap 16:30-ish"],
    ["Nap 4:30 to 5 PM-ish", "Nap 4:30 to 5 PM-ish", "Nap 16:30 to 17:00-ish"],
    // A bare hour starts a range only after "from" / "between", or before a dash with no spaces.
    ["Nap from 9 to 10 PM", "Nap from 9 to 10 PM", "Nap from 21:00 to 22:00"],
    ["Wake between 6 and 7 PM", "Wake between 6 and 7 PM", "Wake between 18:00 and 19:00"],
    ["Keep the 3-5 PM window", "Keep the 3-5 PM window", "Keep the 15:00-17:00 window"],
    ["Naps: 2 - 7 PM bedtime", "Naps: 2 - 7 PM bedtime", "Naps: 2 - 19:00 bedtime"],
    ["Day 2 – 3 PM nap", "Day 2 – 3 PM nap", "Day 2 – 15:00 nap"],
    // Only a spaced dash needs "from" / "between"; "to", "until", "till", "and" and a tight dash do not.
    ["Nap 11 to 12:30 PM", "Nap 11 to 12:30 PM", "Nap 11:00 to 12:30"],
    ["nap 9 to 10 PM", "nap 9 to 10 PM", "nap 21:00 to 22:00"],
    ["Sleep 9 until 10 PM", "Sleep 9 until 10 PM", "Sleep 21:00 until 22:00"],
    ["Nap from 2 - 3 PM", "Nap from 2 - 3 PM", "Nap from 14:00 - 15:00"],
    ["Nap between **2** – **3 PM**", "Nap between **2** – **3 PM**", "Nap between **14:00** – **15:00**"],
    ["Naps: **2** - **7 PM**", "Naps: **2** - **7 PM**", "Naps: **2** - **19:00**"],
    ["Nap **7 PM**", "Nap **7 PM**", "Nap **19:00**"],
    // Not times: left alone.
    ["Five 5 PMs", "Five 5 PMs", "Five 5 PMs"],
    ["At 13 PM", "At 13 PM", "At 13 PM"],
    ["At 0 AM", "At 0 AM", "At 0 AM"],
    ["10 more min, 2 to 3 naps", "10 more min, 2 to 3 naps", "10 more min, 2 to 3 naps"],
    ["v1.5 PM", "v1.5 PM", "v1.5 PM"],
    // Marks around each end of a range.
    ["Nap **10:30**-**11:00 PM**", "Nap **10:30**-**11:00 PM**", "Nap **22:30**-**23:00**"],
    ["Nap **10:30**–**11 PM**", "Nap **10:30**–**11 PM**", "Nap **22:30**–**23:00**"],
    ["Nap «10:30» to «11:00 PM»", "Nap «10:30» to «11:00 PM»", "Nap «22:30» to «23:00»"],
  ])("%s", (input, h12, h23) => {
    expect(cardTimes(input, TZ)).toBe(h12);
    expect(cardTimes(input, TZ, undefined, "h23")).toBe(h23);
    for (const reference of [afternoon, morning]) {
      expect(cardTimes(input, TZ, reference)).toBe(h12);
      expect(cardTimes(input, TZ, reference, "h23")).toBe(h23);
    }
  });
});

describe("LUL-75 regression pin: no reference (no pointAt, no gradient point)", () => {
  it.each([
    // input, 12-hour, 24-hour
    ["Wake by 16:55", "Wake by 4:55 PM", "Wake by 16:55"],
    ["Up by 07:30", "Up by 7:30 AM", "Up by 07:30"],
    ["Feed at 00:15", "Feed at 12:15 AM", "Feed at 00:15"],
    // Could be either side of noon, with nothing to go by: as written.
    ["Wake Milo by 4:00?", "Wake Milo by 4:00?", "Wake Milo by 4:00?"],
  ])("%s", (input, h12, h23) => {
    expect(cardTimes(input, TZ)).toBe(h12);
    expect(cardTimes(input, TZ, undefined)).toBe(h12);
    expect(cardTimes(input, TZ, undefined, "h12")).toBe(h12);
    expect(cardTimes(input, TZ, undefined, "h23")).toBe(h23);
  });
});

describe("LUL-99 bareTimes: clock times cardTimes cannot place (no AM/PM, 1-12)", () => {
  it.each([
    // text, bare times
    ["Wake Milo by 4:00?", 1],
    ["Wake Milo by 4:00 to protect bedtime.", 1],
    ["Nap until ~9:40, bedtime ≈7:00.", 2],
    ["Feed at **12:10**", 1],
    // A range with no AM/PM at all: both ends are bare.
    ["Nap 4:00-4:30", 2],
    ["Nap from 4:00 to 4:30", 2],
    // With AM/PM, in any of the ways cardTimes reads.
    ["Wake Milo by 4:00 PM", 0],
    ["Wake Milo by 4:00pm.", 0],
    ["Wake Milo by 4:00 p.m.", 0],
    ["Wake Milo by 4 PM", 0],
    // A range with one AM/PM: the start takes it (as cardTimes does in 24-hour time).
    ["Nap 4:00-4:30 PM", 0],
    ["Nap from 4:00 to 4:30 PM", 0],
    ["Between 4:30 and 5 PM", 0],
    // 24-hour times say which side of noon they are.
    ["Wake Milo by 16:55", 0],
    ["Up by 07:30", 0],
    ["Feed at 0:30", 0],
    // Not clock times.
    ["Bedtime in 40 min", 0],
    ["Wake Milo by 4", 0],
    ["Took 120 ml, 3 naps today", 0],
    ["See https://lull.family/x?t=12:30 now", 0],
    ["Slept 1:30:00", 0],
    ["99:10", 0],
    ["", 0],
  ])("%s → %i", (text, count) => {
    expect(bareTimes(text)).toBe(count);
  });

  it("is exactly what cardTimes leaves as written with no reference, and places with one", () => {
    const afternoon = new Date("2026-12-08T21:00:00Z"); // 4:00 PM in New York
    for (const text of ["Wake Milo by 4:00?", "Nap 4:00-4:30", "Feed at 12:10"]) {
      expect(bareTimes(cardTimes(text, TZ))).toBeGreaterThan(0);
      expect(bareTimes(cardTimes(text, TZ, afternoon))).toBe(0);
    }
    // A 24-hour time is bare in no cycle; cardTimes rewrites it and nothing is left to count.
    expect(bareTimes(cardTimes("Wake Milo by 16:55", TZ))).toBe(0);
    expect(bareTimes(cardTimes("Wake Milo by 4:55 PM", "UTC", undefined, "h23"))).toBe(0);
  });
});

describe("LUL-128 cardTimes: a bare time before a list line is not a range", () => {
  it.each([
    // input, 12-hour, 24-hour
    ["at 4:15\n- 1:00 PM lunch", "at 4:15\n- 1:00 PM lunch", "at 4:15\n- 13:00 lunch"],
    ["at 4:15\n  - 1:00 PM lunch", "at 4:15\n  - 1:00 PM lunch", "at 4:15\n  - 13:00 lunch"],
    ["at 4:15\n\t- 1:00 PM lunch", "at 4:15\n\t- 1:00 PM lunch", "at 4:15\n\t- 13:00 lunch"],
    ["at 4:15\r\n- 1:00 PM lunch", "at 4:15\r\n- 1:00 PM lunch", "at 4:15\r\n- 13:00 lunch"],
    ["at 4:15\n– 1:00 PM lunch", "at 4:15\n– 1:00 PM lunch", "at 4:15\n– 13:00 lunch"],
    ["at 4:15\n— 1:00 PM lunch", "at 4:15\n— 1:00 PM lunch", "at 4:15\n— 13:00 lunch"],
    ["at 4:15\n• 1:00 PM lunch", "at 4:15\n• 1:00 PM lunch", "at 4:15\n• 13:00 lunch"],
    ["at 4:15\n  • 1:00 PM lunch", "at 4:15\n  • 1:00 PM lunch", "at 4:15\n  • 13:00 lunch"],
    ["at 4:15\n* 1:00 PM lunch", "at 4:15\n* 1:00 PM lunch", "at 4:15\n* 13:00 lunch"],
    ["at 4:15\n  * 1:00 PM lunch", "at 4:15\n  * 1:00 PM lunch", "at 4:15\n  * 13:00 lunch"],
    ["at 4:15\n\t* 1:00 PM lunch", "at 4:15\n\t* 1:00 PM lunch", "at 4:15\n\t* 13:00 lunch"],
    ["at **4:15**\n- 1:00 PM lunch", "at **4:15**\n- 1:00 PM lunch", "at **4:15**\n- 13:00 lunch"],
    ["at 4:15\n- 1 PM lunch", "at 4:15\n- 1 PM lunch", "at 4:15\n- 13:00 lunch"],
    ["from 4\n- 1:00 PM lunch", "from 4\n- 1:00 PM lunch", "from 4\n- 13:00 lunch"],
  ])("list mark after bare time stays bare: %j", (input, h12, h23) => {
    expect(cardTimes(input, TZ, undefined, "h12")).toBe(h12);
    expect(cardTimes(input, TZ, undefined, "h23")).toBe(h23);
  });

  it("bareTimes counts a bare time before a list line as bare", () => {
    expect(bareTimes("at 4:15\n- 1:00 PM lunch")).toBe(1);
    expect(bareTimes("at 4:15\n  - 1:00 PM lunch")).toBe(1);
    expect(bareTimes("at 4:15\n• 1:00 PM lunch")).toBe(1);
    expect(bareTimes("at 4:15\n* 1:00 PM lunch")).toBe(1);
  });

  it.each([
    ["7:00 to\n7:30 PM", "7:00 to\n7:30 PM", "19:00 to\n19:30"],
    ["7:00 until\n7:30 PM", "7:00 until\n7:30 PM", "19:00 until\n19:30"],
    ["7:00 and\n7:30 PM", "7:00 and\n7:30 PM", "19:00 and\n19:30"],
    ["7:00 through\n7:30 PM", "7:00 through\n7:30 PM", "19:00 through\n19:30"],
  ])("real range across a line end joined by a word still shares the half: %j", (input, h12, h23) => {
    expect(cardTimes(input, TZ, undefined, "h12")).toBe(h12);
    expect(cardTimes(input, TZ, undefined, "h23")).toBe(h23);
    expect(bareTimes(input)).toBe(0);
  });

  it.each([
    ["7:00–7:30 PM", "7:00–7:30 PM", "19:00–19:30"],
    ["7:00-7:30 PM", "7:00-7:30 PM", "19:00-19:30"],
    ["7:00 - 7:30 PM", "7:00 - 7:30 PM", "19:00 - 19:30"],
    ["7:00—7:30 PM", "7:00—7:30 PM", "19:00—19:30"],
  ])("inline range is unchanged: %j", (input, h12, h23) => {
    expect(cardTimes(input, TZ, undefined, "h12")).toBe(h12);
    expect(cardTimes(input, TZ, undefined, "h23")).toBe(h23);
    expect(bareTimes(input)).toBe(0);
  });

  it.each([
    ["at 4:15 AM\n- 1:00 PM lunch", "at 4:15 AM\n- 1:00 PM lunch", "at 04:15\n- 13:00 lunch"],
    ["at 4:15 PM\n- 1:00 AM feed", "at 4:15 PM\n- 1:00 AM feed", "at 16:15\n- 01:00 feed"],
    ["at 4:15 PM\n- 1:00 PM lunch", "at 4:15 PM\n- 1:00 PM lunch", "at 16:15\n- 13:00 lunch"],
  ])("a time that already had AM/PM never changes its half: %j", (input, h12, h23) => {
    expect(cardTimes(input, TZ, undefined, "h12")).toBe(h12);
    expect(cardTimes(input, TZ, undefined, "h23")).toBe(h23);
  });
});
