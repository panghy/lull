import { describe, expect, it } from "vitest";

import {
  FEED_PREP_PUSH_CAPABILITY,
  feedPrepCopy,
  INTERRUPTION_LEVEL,
  KIND_RULES,
  NUDGE_KINDS,
  parsePromptId,
  promptIdOf,
  spacedRange,
} from "./kinds";
import {
  feedPrepCollapseId,
  feedPrepKey,
  feedPrepPoints,
  isBottlePrepRow,
  isFeedPrepSkipped,
  planRows,
} from "./points";
import { mayFire, type SubjectHistory } from "./policy";

const t = (clock: string) => `2026-12-08T${clock}:00.000Z`;
const at = (clock: string) => new Date(t(clock));

const history = (partial: Partial<SubjectHistory> = {}): SubjectHistory => ({
  sent: [],
  decisions: [],
  ...partial,
});

describe("feed_prep kind rules, capability, and prompt ids", () => {
  it("registers feed_prep as attention/active, PREPARE_BOTTLE, replanFirst false", () => {
    expect(FEED_PREP_PUSH_CAPABILITY).toBe("feed_prep_push@1");
    expect(NUDGE_KINDS).toContain("feed_prep");
    expect(KIND_RULES.feed_prep).toEqual({
      point: "feed_prep",
      level: "attention",
      category: "PREPARE_BOTTLE",
      group: "feed_prep",
      replanFirst: false,
      asleep: undefined,
    });
    expect(INTERRUPTION_LEVEL[KIND_RULES.feed_prep.level]).toBe("active");
    expect(promptIdOf("feed-1", "feed_prep")).toBe("feed-1:feed_prep");
    expect(parsePromptId("feed-1:feed_prep")).toEqual({ rowId: "feed-1", kind: "feed_prep" });
  });
});

describe("spacedRange and feedPrepCopy (iOS PrepareReminders + RingText parity)", () => {
  it("formats spacedRange with en-dash and shared AM/PM collapse in 12h and padded 24h", () => {
    expect(spacedRange(at("14:25"), at("14:55"), "UTC", "h12")).toBe("2:25 – 2:55 PM");
    expect(spacedRange(at("10:45"), at("11:10"), "UTC", "h12")).toBe("10:45 – 11:10 AM");
    expect(spacedRange(at("11:00"), at("12:30"), "UTC", "h12")).toBe("11:00 AM – 12:30 PM");
    expect(spacedRange(at("23:45"), at("00:15"), "UTC", "h12")).toBe("11:45 PM – 12:15 AM");
    expect(spacedRange(at("14:25"), at("14:55"), "Europe/Amsterdam", "h12")).toBe(
      "3:25 – 3:55 PM",
    );
    expect(spacedRange(at("14:25"), at("14:55"), "UTC", "h23")).toBe("14:25 – 14:55");
    expect(spacedRange(at("07:05"), at("07:35"), "UTC", "h23")).toBe("07:05 – 07:35");
    expect(spacedRange(at("00:05"), at("00:35"), "UTC", "h23")).toBe("00:05 – 00:35");
  });

  it("writes title, subtitle, and body matching PrepareReminders across ml/oz, 12h/24h, multi-baby, and pronouns", () => {
    const [bottleRow] = planRows([
      {
        id: "feed-1",
        kind: "feed",
        method: "bottle",
        earliest: t("14:25"),
        likely: t("14:40"),
        latest: t("14:55"),
        volumeMl: { min: 110, max: 130 },
      },
    ]);

    expect(
      feedPrepCopy(bottleRow!, "UTC", "ml", { name: "Theo", pronoun: "he" }, { hasBottleHistory: true }),
    ).toEqual({
      title: "Prepare about 120 ml",
      subtitle: "Lull · window 2:25 – 2:55 PM",
      body: "Theo's feed at 2:40 PM",
    });

    expect(
      feedPrepCopy(
        bottleRow!,
        "UTC",
        "oz",
        { name: "Mia", pronoun: "she" },
        { alertPrefix: "Mia", hourCycle: "h12", hasBottleHistory: true },
      ),
    ).toEqual({
      title: "Mia: Prepare about 4 oz",
      subtitle: "Lull · window 2:25 – 2:55 PM",
      body: "Mia's feed at 2:40 PM",
    });

    expect(
      feedPrepCopy(
        bottleRow!,
        "UTC",
        "ml",
        { name: "Theo", pronoun: "he" },
        { hourCycle: "h23", hasBottleHistory: true },
      ),
    ).toEqual({
      title: "Prepare about 120 ml",
      subtitle: "Lull · window 14:25 – 14:55",
      body: "Theo's feed at 14:40",
    });

    // Without bottle history (< 3 bottles in 7d), falls back to "Prepare a bottle".
    expect(
      feedPrepCopy(
        bottleRow!,
        "UTC",
        "ml",
        { name: "Theo", pronoun: "he" },
        { hasBottleHistory: false },
      ),
    ).toEqual({
      title: "Prepare a bottle",
      subtitle: "Lull · window 2:25 – 2:55 PM",
      body: "Theo's feed at 2:40 PM",
    });

    // Unnamed / long-named babies fall back to capitalized possessive pronoun.
    expect(
      feedPrepCopy(
        bottleRow!,
        "UTC",
        "ml",
        { name: null, pronoun: "she" },
        { hasBottleHistory: false },
      ).body,
    ).toBe("Her feed at 2:40 PM");
    expect(
      feedPrepCopy(
        bottleRow!,
        "UTC",
        "ml",
        { name: null, pronoun: null },
        { hasBottleHistory: false },
      ).body,
    ).toBe("Their feed at 2:40 PM");
    expect(
      feedPrepCopy(
        bottleRow!,
        "UTC",
        "ml",
        { name: "Maximilian-Alexander Jr", pronoun: "he" },
        { hasBottleHistory: false },
      ).body,
    ).toBe("His feed at 2:40 PM");
  });
});

describe("isBottlePrepRow, feedPrepKey, feedPrepCollapseId, and feedPrepPoints", () => {
  it("qualifies bottle rows and unknown-method rows with bottle history+volume, never breast, dream_feed, or dueNow", () => {
    const rows = planRows([
      {
        id: "bottle-vol",
        kind: "feed",
        method: "bottle",
        earliest: t("14:25"),
        likely: t("14:40"),
        latest: t("14:55"),
        volumeMl: { min: 110, max: 130 },
      },
      {
        id: "bottle-no-vol",
        kind: "feed",
        method: "bottle",
        earliest: t("14:25"),
        likely: t("14:40"),
        latest: t("14:55"),
      },
      {
        id: "unknown-vol",
        kind: "feed",
        earliest: t("14:25"),
        likely: t("14:40"),
        latest: t("14:55"),
        volumeMl: { min: 110, max: 130 },
      },
      {
        id: "unknown-no-vol",
        kind: "feed",
        earliest: t("14:25"),
        likely: t("14:40"),
        latest: t("14:55"),
      },
      {
        id: "breast-vol",
        kind: "feed",
        method: "breast",
        earliest: t("14:25"),
        likely: t("14:40"),
        latest: t("14:55"),
        volumeMl: { min: 110, max: 130 },
      },
      {
        id: "dream",
        kind: "dream_feed",
        method: "bottle",
        earliest: t("22:00"),
        likely: t("22:30"),
        latest: t("23:00"),
        volumeMl: { min: 110, max: 130 },
      },
      {
        id: "due-bottle",
        kind: "feed",
        method: "bottle",
        dueNow: true,
        earliest: t("14:25"),
        likely: t("14:40"),
        latest: t("14:55"),
        volumeMl: { min: 110, max: 130 },
      },
      {
        id: "nap-1",
        kind: "nap",
        earliest: t("14:25"),
        likely: t("14:40"),
        latest: t("14:55"),
      },
    ]);
    const byId = Object.fromEntries(rows.map((r) => [r.id, r]));

    expect(isBottlePrepRow(byId["bottle-vol"]!, true, "ml")).toBe(true);
    expect(isBottlePrepRow(byId["bottle-vol"]!, false, "ml")).toBe(true);
    expect(isBottlePrepRow(byId["bottle-no-vol"]!, false, "ml")).toBe(true);
    expect(isBottlePrepRow(byId["unknown-vol"]!, true, "ml")).toBe(true);
    expect(isBottlePrepRow(byId["unknown-vol"]!, false, "ml")).toBe(false);
    expect(isBottlePrepRow(byId["unknown-no-vol"]!, true, "ml")).toBe(false);
    expect(isBottlePrepRow(byId["breast-vol"]!, true, "ml")).toBe(false);
    expect(isBottlePrepRow(byId["dream"]!, true, "ml")).toBe(false);
    expect(isBottlePrepRow(byId["due-bottle"]!, true, "ml")).toBe(false);
    expect(isBottlePrepRow(byId["nap-1"]!, true, "ml")).toBe(false);
  });

  it("builds feedPrepKey matching iOS loggedKey and collapseIds always <= 64 UTF-8 bytes", () => {
    const [row] = planRows([
      {
        id: "feed-1",
        kind: "feed",
        method: "bottle",
        earliest: t("14:25"),
        likely: t("14:40"),
        latest: t("14:55"),
      },
    ]);
    const expectedSec = Math.floor(at("14:25").getTime() / 1000);
    expect(feedPrepKey(row!)).toBe(`feed-1@${expectedSec}`);

    const babyId = "a1b2c3d4-e5f6-4a7b-8c9d-0123456789ab";
    const normalId = feedPrepCollapseId(babyId, row!);
    expect(Buffer.byteLength(normalId, "utf8")).toBeLessThanOrEqual(64);
    expect(normalId).toContain("prep.");

    const longRow = { id: "feed-" + "x".repeat(80), earliest: at("14:25"), likely: at("14:40") };
    const longId = feedPrepCollapseId(babyId, longRow);
    expect(Buffer.byteLength(longId, "utf8")).toBeLessThanOrEqual(64);

    const unicodeRow = { id: "🍼".repeat(25), earliest: at("14:25"), likely: at("14:40") };
    const unicodeId = feedPrepCollapseId(babyId, unicodeRow);
    expect(Buffer.byteLength(unicodeId, "utf8")).toBeLessThanOrEqual(64);
    expect(longId).not.toBe(unicodeId);
  });

  it("computes per-caregiver lead times and filters covered, due, past-fire, and skipped feeds", () => {
    const rows = planRows([
      {
        id: "feed-1",
        kind: "feed",
        method: "bottle",
        earliest: t("14:25"),
        likely: t("14:40"),
        latest: t("14:55"),
        volumeMl: { min: 110, max: 130 },
      },
      {
        id: "feed-2",
        kind: "feed",
        method: "bottle",
        earliest: t("17:25"),
        likely: t("17:40"),
        latest: t("17:55"),
        volumeMl: { min: 110, max: 130 },
      },
    ]);

    const points = feedPrepPoints(rows, {
      babyId: "a1b2c3d4-0000-4000-8000-000000000001",
      now: at("14:00"),
      members: [
        { id: "member-a", feedPrepLeadMin: 15 },
        { id: "member-b", feedPrepLeadMin: 30 },
      ],
      hasBottleHistory: true,
      volumeUnit: "ml",
    });

    expect(points.map((p) => [p.rowId, p.memberId, p.at.toISOString()])).toEqual([
      ["feed-1", "member-b", t("14:10")],
      ["feed-1", "member-a", t("14:25")],
      ["feed-2", "member-b", t("17:10")],
      ["feed-2", "member-a", t("17:25")],
    ]);

    // Skipping feed-1 removes it for BOTH members; feed-2 stays.
    const skipped = feedPrepPoints(rows, {
      babyId: "a1b2c3d4-0000-4000-8000-000000000001",
      now: at("14:00"),
      members: [
        { id: "member-a", feedPrepLeadMin: 15 },
        { id: "member-b", feedPrepLeadMin: 30 },
      ],
      hasBottleHistory: true,
      volumeUnit: "ml",
      skippedDecisions: [{ choice: "skip", at: at("13:50"), prediction: feedPrepKey(rows[0]!) }],
    });
    expect(skipped.map((p) => p.rowId)).toEqual(["feed-2", "feed-2"]);

    // Stale promptId skip before earliest - 1h does not skip.
    expect(
      isFeedPrepSkipped(rows[0]!, [{ choice: "skip", at: at("13:20"), promptId: "feed-1:feed_prep" }]),
    ).toBe(false);
    expect(
      isFeedPrepSkipped(rows[0]!, [{ choice: "skip", at: at("13:25"), promptId: "feed-1:feed_prep" }]),
    ).toBe(true);

    // SHOULD-1: prediction-based skip matches within ±30 min shift, and does NOT falsely skip a reused rowId 45 min later.
    const skipAt1425 = {
      choice: "skip",
      at: at("14:20"),
      promptId: "feed-1:feed_prep",
      prediction: feedPrepKey(rows[0]!), // feed-1@14:25
    };
    const [shifted3Min] = planRows([
      { id: "feed-1", kind: "feed", method: "bottle", earliest: t("14:28"), likely: t("14:43"), latest: t("14:58") },
    ]);
    const [reused45MinLater] = planRows([
      { id: "feed-1", kind: "feed", method: "bottle", earliest: t("15:10"), likely: t("15:25"), latest: t("15:40") },
    ]);
    expect(isFeedPrepSkipped(shifted3Min!, [skipAt1425])).toBe(true);
    expect(isFeedPrepSkipped(reused45MinLater!, [skipAt1425])).toBe(false);
  });
});

describe("mayFire policy for feed_prep", () => {
  const key = `feed-1@${Math.floor(at("14:25").getTime() / 1000)}`;
  const windowLeadAt = at("13:25");

  it("allows 1 plan send and 1 snooze send per (member, collapseId)", () => {
    expect(
      mayFire({ kind: "feed_prep", origin: "plan", rowId: "feed-1", prediction: key, windowLeadAt }, history(), at("14:25")),
    ).toEqual({ send: true });

    const afterPlan = history({ sent: [{ kind: "feed_prep", origin: "plan", sentAt: at("14:25") }] });
    expect(
      mayFire({ kind: "feed_prep", origin: "plan", rowId: "feed-1", prediction: key, windowLeadAt }, afterPlan, at("14:32")),
    ).toEqual({ send: false, reason: "already sent for this feed" });

    expect(
      mayFire({ kind: "feed_prep", origin: "snooze", rowId: "feed-1", prediction: key, windowLeadAt }, afterPlan, at("14:36")),
    ).toEqual({ send: true });

    const afterSnooze = history({
      sent: [
        { kind: "feed_prep", origin: "plan", sentAt: at("14:25") },
        { kind: "feed_prep", origin: "snooze", sentAt: at("14:36") },
      ],
    });
    expect(
      mayFire({ kind: "feed_prep", origin: "snooze", rowId: "feed-1", prediction: key, windowLeadAt }, afterSnooze, at("14:46")),
    ).toEqual({ send: false, reason: "10 more min snoozes once" });
  });

  it("silences feed_prep after matching skip decision (including ±30 min shift) without affecting reused slots or other nudge kinds", () => {
    const skippedByPrediction = history({
      decisions: [{ choice: "skip", at: at("14:20"), prediction: key, kind: "feed_prep", rowId: "feed-1" }],
    });
    expect(
      mayFire({ kind: "feed_prep", origin: "plan", rowId: "feed-1", prediction: key, windowLeadAt }, skippedByPrediction, at("14:25")),
    ).toEqual({ send: false, reason: "the parent skipped this feed" });
    expect(
      mayFire({ kind: "feed_prep", origin: "snooze", rowId: "feed-1", prediction: key, windowLeadAt }, skippedByPrediction, at("14:36")),
    ).toEqual({ send: false, reason: "the parent skipped this feed" });

    // Shifted +3 min (14:28) -> still skipped!
    const shiftedKey = `feed-1@${Math.floor(at("14:28").getTime() / 1000)}`;
    expect(
      mayFire({ kind: "feed_prep", origin: "plan", rowId: "feed-1", prediction: shiftedKey, windowLeadAt: at("13:28") }, skippedByPrediction, at("14:28")),
    ).toEqual({ send: false, reason: "the parent skipped this feed" });

    // Reused feed-1 +45 min later (15:10) -> NOT falsely skipped!
    const reusedKey = `feed-1@${Math.floor(at("15:10").getTime() / 1000)}`;
    expect(
      mayFire({ kind: "feed_prep", origin: "plan", rowId: "feed-1", prediction: reusedKey, windowLeadAt: at("14:10") }, skippedByPrediction, at("15:10")),
    ).toEqual({ send: true });

    // Other nudge kinds are unaffected by a feed_prep skip.
    expect(
      mayFire({ kind: "must_put_down", origin: "plan", rowId: "feed-1" }, skippedByPrediction, at("14:25")),
    ).toEqual({ send: true });
    expect(
      mayFire({ kind: "dream_feed", origin: "plan", rowId: "feed-1" }, skippedByPrediction, at("14:25")),
    ).toEqual({ send: true });
  });
});
