import { describe, expect, it } from "vitest";

import type { NudgeKind } from "../db/schema";

import { mayFire, type SubjectHistory } from "./policy";

const at = (clock: string) => new Date(`2026-12-08T${clock}:00.000Z`);
const NOW = at("16:00");

const sent = (kind: NudgeKind, clock: string, origin: "plan" | "snooze" = "plan") => ({
  kind,
  origin,
  sentAt: at(clock),
});
const chose = (choice: string, clock: string) => ({ choice, at: at(clock) });
const history = (partial: Partial<SubjectHistory> = {}): SubjectHistory => ({
  sent: [],
  decisions: [],
  ...partial,
});
const plan = (kind: NudgeKind) => ({ kind, origin: "plan" as const });
const snooze = (kind: NudgeKind) => ({ kind, origin: "snooze" as const });

describe("no-nag rules", () => {
  it.each(["must_put_down", "should_wake", "must_wake", "dream_feed"] as const)(
    "lets the first %s through",
    (kind) => {
      expect(mayFire(plan(kind), history(), NOW)).toEqual({ send: true });
    },
  );

  describe("should wake", () => {
    it("goes once per sleep", () => {
      expect(
        mayFire(plan("should_wake"), history({ sent: [sent("should_wake", "15:00")] }), NOW),
      ).toEqual({
        send: false,
        reason: "already sent for this sleep",
      });
    });

    it("re-fires once after 10 more min", () => {
      const once = history({ sent: [sent("should_wake", "15:00")] });
      expect(mayFire(snooze("should_wake"), once, NOW)).toEqual({ send: true });

      const twice = history({
        sent: [sent("should_wake", "15:00"), sent("should_wake", "15:10", "snooze")],
      });
      expect(mayFire(snooze("should_wake"), twice, NOW)).toEqual({
        send: false,
        reason: "10 more min snoozes once",
      });
    });

    it("is silent after let him sleep, also as a re-fire", () => {
      const let_ = history({ decisions: [chose("let_sleep", "15:01")] });
      const reason = "the parent chose to let him sleep";
      expect(mayFire(plan("should_wake"), let_, NOW)).toEqual({ send: false, reason });
      expect(mayFire(snooze("should_wake"), let_, NOW)).toEqual({ send: false, reason });
    });

    it("is silent once must wake has gone", () => {
      expect(
        mayFire(plan("should_wake"), history({ sent: [sent("must_wake", "15:30")] }), NOW),
      ).toEqual({
        send: false,
        reason: "the must-wake alert already went",
      });
    });
  });

  describe.each([
    ["must_wake", "let_sleep", "the one reminder after let him sleep already went"],
    ["must_put_down", "not_tired", "the one reminder after not tired already went"],
  ] as const)("%s (act)", (kind, stop, reason) => {
    it("may repeat once, from the plan or as a re-fire", () => {
      const once = history({ sent: [sent(kind, "15:00")] });
      expect(mayFire(plan(kind), once, NOW)).toEqual({ send: true });
      expect(mayFire(snooze(kind), once, NOW)).toEqual({ send: true });
    });

    it("never goes a third time", () => {
      const twice = history({ sent: [sent(kind, "15:00"), sent(kind, "15:10", "snooze")] });
      expect(mayFire(plan(kind), twice, NOW)).toEqual({
        send: false,
        reason: "already sent twice",
      });
      expect(mayFire(snooze(kind), twice, NOW)).toEqual({
        send: false,
        reason: "already sent twice",
      });
    });

    it(`goes once more after ${stop}, and then no more`, () => {
      // Answered before any alert of this kind: one reminder.
      expect(mayFire(plan(kind), history({ decisions: [chose(stop, "15:01")] }), NOW)).toEqual({
        send: true,
      });
      // Answered after the first alert: one reminder.
      const answered = history({ sent: [sent(kind, "15:00")], decisions: [chose(stop, "15:01")] });
      expect(mayFire(plan(kind), answered, NOW)).toEqual({ send: true });
      // The reminder went.
      const reminded = history({ sent: [sent(kind, "15:20")], decisions: [chose(stop, "15:01")] });
      expect(mayFire(plan(kind), reminded, NOW)).toEqual({ send: false, reason });
      expect(mayFire(snooze(kind), reminded, NOW)).toEqual({ send: false, reason });
    });

    it("counts from the first such answer when there are several", () => {
      const again = history({
        sent: [sent(kind, "15:20")],
        decisions: [chose(stop, "15:30"), chose(stop, "15:01")],
      });
      expect(mayFire(plan(kind), again, NOW)).toEqual({ send: false, reason });
    });

    it("does not mind the other category's answers", () => {
      const other = history({
        sent: [sent(kind, "15:20")],
        decisions: [
          chose(stop === "let_sleep" ? "not_tired" : "let_sleep", "15:01"),
          chose(kind === "must_put_down" ? "feeding" : "skip", "15:02"),
        ],
      });
      expect(mayFire(plan(kind), other, NOW)).toEqual({ send: true });
    });
  });

  describe("must put down after skip", () => {
    const putDown = (rowId: string, origin: "plan" | "snooze" = "plan") => ({
      kind: "must_put_down" as const,
      origin,
      rowId,
    });
    const skippedRow = (rowId: string, clock: string) => ({
      choice: "skip",
      at: at(clock),
      rowId,
      kind: "must_put_down" as const,
    });

    it("is completely silent (0 further sends) after a row-scoped skip, for both plan and snooze", () => {
      const skippedBeforeSend = history({ decisions: [skippedRow("nap-2", "15:01")] });
      const reason = "the parent skipped this nap";
      expect(mayFire(putDown("nap-2", "plan"), skippedBeforeSend, NOW)).toEqual({
        send: false,
        reason,
      });
      expect(mayFire(putDown("nap-2", "snooze"), skippedBeforeSend, NOW)).toEqual({
        send: false,
        reason,
      });

      const skippedAfterSend = history({
        sent: [sent("must_put_down", "15:00")],
        decisions: [chose("not_tired", "15:01"), skippedRow("nap-2", "15:02")],
      });
      expect(mayFire(putDown("nap-2", "plan"), skippedAfterSend, NOW)).toEqual({
        send: false,
        reason,
      });
      expect(mayFire(putDown("nap-2", "snooze"), skippedAfterSend, NOW)).toEqual({
        send: false,
        reason,
      });
    });

    it("ignores an unscoped skip (missing or unparseable promptId / no rowId) for must_put_down", () => {
      const unscoped = history({ decisions: [chose("skip", "15:01")] });
      expect(mayFire(putDown("nap-2", "plan"), unscoped, NOW)).toEqual({ send: true });
      expect(mayFire(putDown("bedtime", "plan"), unscoped, NOW)).toEqual({ send: true });
      expect(mayFire(plan("must_put_down"), unscoped, NOW)).toEqual({ send: true });

      // Missing kind or missing nudge rowId also does not silence must_put_down.
      const noKind = history({ decisions: [{ choice: "skip", at: at("15:01"), rowId: "nap-2" }] });
      expect(mayFire(putDown("nap-2", "plan"), noKind, NOW)).toEqual({ send: true });
      expect(
        mayFire(plan("must_put_down"), history({ decisions: [skippedRow("nap-2", "15:01")] }), NOW),
      ).toEqual({ send: true });
    });

    it("scopes a prompt-identified skip to its own row and group", () => {
      const skippedNap3 = history({ decisions: [skippedRow("nap-3", "15:01")] });
      expect(mayFire(putDown("nap-3"), skippedNap3, NOW)).toEqual({
        send: false,
        reason: "the parent skipped this nap",
      });
      // Skipping nap-3 must not silence bedtime later in the same wake window, or dream_feed.
      expect(mayFire(putDown("bedtime"), skippedNap3, NOW)).toEqual({ send: true });
      expect(
        mayFire({ kind: "dream_feed", origin: "plan", rowId: "dream-feed" }, skippedNap3, NOW),
      ).toEqual({ send: true });

      // Skipping a dream_feed must not silence must_put_down (even with a matching rowId).
      const skippedDream = history({
        decisions: [{ choice: "skip", at: at("15:01"), rowId: "dream-feed", kind: "dream_feed" }],
      });
      expect(mayFire(putDown("bedtime"), skippedDream, NOW)).toEqual({ send: true });
      expect(mayFire(putDown("dream-feed"), skippedDream, NOW)).toEqual({ send: true });
      expect(
        mayFire({ kind: "dream_feed", origin: "plan", rowId: "dream-feed" }, skippedDream, NOW),
      ).toEqual({ send: false, reason: "the parent answered the dream feed" });
    });
  });

  describe("dream feed", () => {
    it("goes once per night", () => {
      expect(
        mayFire(plan("dream_feed"), history({ sent: [sent("dream_feed", "15:00")] }), NOW),
      ).toEqual({
        send: false,
        reason: "already sent for this night",
      });
    });

    it.each(["feeding", "skip"])("is silent after %s", (choice) => {
      expect(
        mayFire(plan("dream_feed"), history({ decisions: [chose(choice, "15:00")] }), NOW),
      ).toEqual({
        send: false,
        reason: "the parent answered the dream feed",
      });
    });
  });

  it("keeps two alerts of one kind five minutes apart", () => {
    const justNow = history({ sent: [sent("must_wake", "15:56")] });
    expect(mayFire(plan("must_wake"), justNow, NOW)).toEqual({
      send: false,
      reason: "the same alert went a moment ago",
    });
    expect(
      mayFire(plan("must_wake"), history({ sent: [sent("must_wake", "15:55")] }), NOW),
    ).toEqual({
      send: true,
    });
    // Another kind is not held back by it.
    expect(
      mayFire(plan("should_wake"), history({ sent: [sent("dream_feed", "15:59")] }), NOW),
    ).toEqual({
      send: true,
    });
  });
});
