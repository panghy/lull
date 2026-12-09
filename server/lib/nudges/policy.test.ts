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
          chose("skip", "15:02"),
        ],
      });
      expect(mayFire(plan(kind), other, NOW)).toEqual({ send: true });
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
