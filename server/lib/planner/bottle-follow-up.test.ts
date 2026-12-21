import { describe, expect, it } from "vitest";

import type { EventRow } from "../serialize";
import { isQuietBottleFollowUp } from "./bottle-follow-up";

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
});
