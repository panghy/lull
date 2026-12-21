import { describe, expect, it } from "vitest";

import type { EventRow } from "../serialize";
import { bottleFollowUpKind, isQuietBottleFollowUp } from "./bottle-follow-up";

const AT = new Date("2026-12-21T09:10:00.000Z");
const bottle = (payload: Record<string, unknown>, extra: Partial<EventRow> = {}): EventRow =>
  ({
    id: "b1",
    type: "feed_bottle",
    startAt: AT,
    endAt: AT,
    payload,
    rev: 1,
    ...extra,
  }) as unknown as EventRow;
const logged = { milk: "formula", offeredMl: 120, takenMl: 120 };

describe("LUL-81 isQuietBottleFollowUp", () => {
  it("Took it all (only the follow-up answer is added) is quiet", () => {
    expect(isQuietBottleFollowUp(bottle(logged), bottle({ ...logged, followUp: "all" }))).toBe(true);
  });

  it("Took less at half or more of offered is quiet", () => {
    expect(
      isQuietBottleFollowUp(bottle(logged), bottle({ ...logged, takenMl: 60, followUp: "less" })),
    ).toBe(true);
    expect(
      isQuietBottleFollowUp(
        bottle(logged),
        bottle({ ...logged, offeredMl: 150, takenMl: 100, followUp: "less" }),
      ),
    ).toBe(true);
  });

  it("Took less under half of offered re-plans", () => {
    expect(
      isQuietBottleFollowUp(bottle(logged), bottle({ ...logged, takenMl: 59, followUp: "less" })),
    ).toBe(false);
  });

  it("Didn't take it (taken 0) re-plans", () => {
    expect(
      isQuietBottleFollowUp(bottle(logged), bottle({ ...logged, takenMl: 0, followUp: "none" })),
    ).toBe(false);
  });

  it("Undo of Didn't take it re-plans (the plan it moved must come back)", () => {
    expect(
      isQuietBottleFollowUp(bottle({ ...logged, takenMl: 0, followUp: "none" }), bottle(logged)),
    ).toBe(false);
  });

  it("Undo of Took it all is quiet", () => {
    expect(isQuietBottleFollowUp(bottle({ ...logged, followUp: "all" }), bottle(logged))).toBe(true);
  });

  it("Undo of Took less at half or more is quiet; under half re-plans", () => {
    expect(
      isQuietBottleFollowUp(bottle({ ...logged, takenMl: 60, followUp: "less" }), bottle(logged)),
    ).toBe(true);
    expect(
      isQuietBottleFollowUp(bottle({ ...logged, takenMl: 40, followUp: "less" }), bottle(logged)),
    ).toBe(false);
  });

  it("an odd offered amount: exactly half is quiet, a hair under re-plans", () => {
    const odd = { milk: "formula", offeredMl: 125, takenMl: 125 };
    expect(isQuietBottleFollowUp(bottle(odd), bottle({ ...odd, takenMl: 62.5, followUp: "less" }))).toBe(true);
    expect(isQuietBottleFollowUp(bottle(odd), bottle({ ...odd, takenMl: 62, followUp: "less" }))).toBe(false);
  });

  it("an edit without a follow-up answer on either side is a normal edit", () => {
    expect(isQuietBottleFollowUp(bottle(logged), bottle({ ...logged, takenMl: 100 }))).toBe(false);
  });

  it("any other change (time, milk, note, type) is a normal edit", () => {
    const answered = { ...logged, followUp: "all" };
    expect(
      isQuietBottleFollowUp(bottle(logged), bottle(answered, { startAt: new Date("2026-12-21T09:00:00Z") })),
    ).toBe(false);
    expect(
      isQuietBottleFollowUp(bottle(logged), bottle({ ...answered, milk: "breast_milk" })),
    ).toBe(false);
    expect(isQuietBottleFollowUp(bottle(logged), bottle({ ...answered, note: "spat up" }))).toBe(
      false,
    );
    expect(
      isQuietBottleFollowUp(
        bottle(logged, { type: "feed_breast" } as Partial<EventRow>),
        bottle(answered, { type: "feed_breast" } as Partial<EventRow>),
      ),
    ).toBe(false);
  });

  it("no before row (a create) is never quiet", () => {
    expect(isQuietBottleFollowUp(undefined, bottle({ ...logged, followUp: "all" }))).toBe(false);
  });

  // Review round 2 (must-fix 2): only an answer, or its Undo, is quiet. An edit of the amounts
  // that keeps the same answer is a normal edit and re-plans.
  it("an edit of an answered bottle that keeps the same answer re-plans", () => {
    expect(
      isQuietBottleFollowUp(
        bottle({ ...logged, followUp: "all" }),
        bottle({ ...logged, offeredMl: 200, takenMl: 200, followUp: "all" }),
      ),
    ).toBe(false);
    expect(
      isQuietBottleFollowUp(
        bottle({ ...logged, followUp: "all" }),
        bottle({ ...logged, offeredMl: 120, takenMl: 70, followUp: "all" }),
      ),
    ).toBe(false);
    expect(
      isQuietBottleFollowUp(
        bottle({ ...logged, takenMl: 60, followUp: "less" }),
        bottle({ ...logged, offeredMl: 240, takenMl: 120, followUp: "less" }),
      ),
    ).toBe(false);
  });

  // Must-fix 3: a bottle with no positive amount answered "none" is a re-plan, never quiet.
  it("Didn't take it on a bottle with no positive amount re-plans", () => {
    const empty = { milk: "formula", offeredMl: 0, takenMl: 0 };
    expect(isQuietBottleFollowUp(bottle(empty), bottle({ ...empty, followUp: "none" }))).toBe(false);
    expect(isQuietBottleFollowUp(bottle({ milk: "formula" }), bottle({ milk: "formula", followUp: "none" }))).toBe(false);
  });
});

describe("LUL-81 bottleFollowUpKind", () => {
  it("an answer at half or more is quiet", () => {
    expect(bottleFollowUpKind(bottle(logged), bottle({ ...logged, followUp: "all" }))).toBe("quiet");
  });

  it("a re-planning answer is a re-plan", () => {
    expect(bottleFollowUpKind(bottle(logged), bottle({ ...logged, takenMl: 0, followUp: "none" }))).toBe(
      "replan",
    );
  });

  // P&D: two phones answering the same bottle in one sync window re-plan once. The second
  // answer keeps the bottle in the same re-planning outcome: it is a repeat, not a new fact.
  it("a second re-planning answer of the same kind is a repeat", () => {
    expect(
      bottleFollowUpKind(
        bottle({ ...logged, takenMl: 0, followUp: "none" }),
        bottle({ ...logged, takenMl: 0, followUp: "none", note: undefined }),
      ),
    ).toBe("repeat");
    expect(
      bottleFollowUpKind(
        bottle({ ...logged, takenMl: 40, followUp: "less" }),
        bottle({ ...logged, takenMl: 50, followUp: "less" }),
      ),
    ).toBe("repeat");
  });

  it("a different offered amount, or crossing half, is not a repeat", () => {
    expect(
      bottleFollowUpKind(
        bottle({ ...logged, takenMl: 40, followUp: "less" }),
        bottle({ ...logged, offeredMl: 200, takenMl: 50, followUp: "less" }),
      ),
    ).toBe("replan");
    expect(
      bottleFollowUpKind(
        bottle({ ...logged, takenMl: 0, followUp: "none" }),
        bottle({ ...logged, takenMl: 40, followUp: "less" }),
      ),
    ).toBe("replan");
  });

  it("anything that is not a follow-up answer is undefined", () => {
    expect(bottleFollowUpKind(bottle(logged), bottle({ ...logged, takenMl: 100 }))).toBeUndefined();
    expect(bottleFollowUpKind(undefined, bottle({ ...logged, followUp: "all" }))).toBeUndefined();
  });
});
