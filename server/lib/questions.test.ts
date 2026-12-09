import { describe, expect, it } from "vitest";

import { answeredLines, clampExpiry, isOpen, questionJson, type QuestionRow } from "./questions";

const asked = new Date("2026-12-08T15:00:00Z");
const set = (changes: Partial<QuestionRow> = {}): QuestionRow => ({
  id: "q1",
  babyId: "b",
  questions: [
    { id: "i1", text: "Is he still hungry?", options: ["Yes", "No"], allowText: false },
    { id: "i2", text: "How was last night?", options: ["Good", "Rough"], allowText: true },
  ],
  purpose: "plan",
  askedAt: asked,
  expiresAt: new Date("2026-12-08T15:10:00Z"),
  status: "open",
  answers: {},
  answeredBy: null,
  ...changes,
});
const at = (hhmm: string) => new Date(`2026-12-08T${hhmm}:00Z`);

describe("a question set", () => {
  it("is open until its time is up, to the minute, whatever its stored status says", () => {
    expect(isOpen(set(), at("15:09"))).toBe(true);
    // A set nobody has marked expired yet is closed all the same.
    expect(isOpen(set(), at("15:10"))).toBe(false);
    expect(isOpen(set(), at("15:11"))).toBe(false);
    expect(isOpen(set({ status: "done" }), at("15:05"))).toBe(false);
    expect(isOpen(set({ status: "replaced" }), at("15:05"))).toBe(false);
  });

  it("shows only the items still waiting, and nothing once it is closed or complete", () => {
    expect(questionJson(set(), at("15:05"))).toEqual({
      id: "q1",
      items: set().questions,
      askedAt: "2026-12-08T15:00:00.000Z",
      expiresAt: "2026-12-08T15:10:00.000Z",
    });
    const half = set({ answers: { i1: { option: "Yes", skipped: false } } });
    expect(questionJson(half, at("15:05"))!.items.map((item) => item.id)).toEqual(["i2"]);
    expect(questionJson(set(), at("15:10"))).toBeUndefined();
    const all = set({ answers: { i1: { skipped: true }, i2: { text: "fine", skipped: false } } });
    expect(questionJson(all, at("15:05"))).toBeUndefined();
  });

  it("writes the answers for the model, with 'no answer' for a skip or a missing one", () => {
    const row = set({ answers: { i1: { option: "Yes", text: "very", skipped: false } } });

    expect(answeredLines(row)).toEqual([
      "Is he still hungry? -> Yes - very",
      "How was last night? -> (no answer)",
    ]);
    expect(answeredLines(set({ answers: { i1: { skipped: true } } }))[0]).toBe(
      "Is he still hungry? -> (no answer)",
    );
  });

  it.each([
    [undefined, 15],
    [Number.NaN, 15],
    [-3, 5],
    [0, 5],
    [4, 5],
    [5, 5],
    [7.4, 7],
    [15, 15],
    [16, 15],
    [600, 15],
  ])("clamps an expiry of %s min to %i", (asked, minutes) => {
    expect(clampExpiry(asked)).toBe(minutes);
  });
});
