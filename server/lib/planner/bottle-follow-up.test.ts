import { describe, expect, it } from "vitest";

import type { EventRow } from "../serialize";
import {
  bottleFollowUpKind,
  isQuietBottleFollowUp,
  pendingAfterAbsorb,
} from "./bottle-follow-up";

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
    // Review round 3: "less" keeps the offered amount; a new Offered is a new fact and re-plans.
    expect(
      isQuietBottleFollowUp(
        bottle(logged),
        bottle({ ...logged, offeredMl: 150, takenMl: 100, followUp: "less" }),
      ),
    ).toBe(false);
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

// Review round 3, must-fix A: the app's event form drops `followUp` on any amount edit, so the
// server sees "followUp changed". Only the shape of an answer, or of its Undo, is quiet.
describe("LUL-81 round 3: a followUp change is quiet only in the shape of an answer or its Undo", () => {
  const kind = (a: Record<string, unknown>, b: Record<string, unknown>) =>
    bottleFollowUpKind(bottle(a), bottle(b));

  it("the form editing an answered \"all\" 120/120 to 200/200 (followUp dropped) re-plans", () => {
    expect(kind({ ...logged, followUp: "all" }, { ...logged, offeredMl: 200, takenMl: 200 })).toBe(
      "replan",
    );
  });

  it("the form editing an answered \"all\" 120/120 to 70/120 (followUp dropped) re-plans", () => {
    expect(kind({ ...logged, followUp: "all" }, { ...logged, offeredMl: 120, takenMl: 70 })).toBe(
      "replan",
    );
  });

  it("the form editing an answered \"less\" 60/120 to 100/120 (followUp dropped) re-plans", () => {
    expect(
      kind({ ...logged, takenMl: 60, followUp: "less" }, { ...logged, offeredMl: 120, takenMl: 100 }),
    ).toBe("replan");
  });

  it("the editor saving \"all\" with a raised Offered (150/150 on a 120 bottle) re-plans", () => {
    expect(kind(logged, { ...logged, offeredMl: 150, takenMl: 150, followUp: "all" })).toBe("replan");
  });

  it("an answer whose other side is not finished re-plans (a saved \"didn't finish\" bottle)", () => {
    expect(
      kind({ ...logged, takenMl: 100 }, { ...logged, takenMl: 100, followUp: "less" }),
    ).toBe("replan");
  });

  it("a changed answer (\"all\" to \"less\") is not an answer or its Undo: re-plan", () => {
    expect(
      kind({ ...logged, followUp: "all" }, { ...logged, takenMl: 80, followUp: "less" }),
    ).toBe("replan");
  });

  it("the card's own answers and their Undos stay quiet", () => {
    expect(kind(logged, { ...logged, followUp: "all" })).toBe("quiet");
    expect(kind({ ...logged, followUp: "all" }, logged)).toBe("quiet");
    expect(kind(logged, { ...logged, takenMl: 60, followUp: "less" })).toBe("quiet");
    expect(kind({ ...logged, takenMl: 60, followUp: "less" }, logged)).toBe("quiet");
    // a finished bottle logged with only one amount is still the bottle as given
    expect(kind({ milk: "formula", takenMl: 120 }, { ...logged, followUp: "all" })).toBe("quiet");
  });
});

// Review round 3, nit 1 & LUL-101: absorbing repeat answers at a turn's commit clears the
// pending wake only when that wake is no older than the turn's server claim/lease start time
// (else it is another wake, e.g. the restore after a cancelled turn, and stays).
describe("LUL-81 round 3 & LUL-101: pendingAfterAbsorb", () => {
  const claimedAt = new Date("2026-12-21T11:05:00.000Z");
  const afterClaim = new Date("2026-12-21T11:05:02.000Z");
  const absorbed = { ids: ["b1"] };

  it("clears the wake the absorbed answer set (after or matching server claim time)", () => {
    expect(
      pendingAfterAbsorb(
        { pendingEventIds: ["b1"], pendingReason: null, pendingSince: afterClaim },
        absorbed,
        claimedAt,
      ),
    ).toEqual({ pendingEventIds: [], pendingSince: null, retryAfter: null });
    expect(
      pendingAfterAbsorb(
        { pendingEventIds: ["b1"], pendingReason: null, pendingSince: claimedAt },
        absorbed,
        claimedAt,
      ),
    ).toEqual({ pendingEventIds: [], pendingSince: null, retryAfter: null });
  });

  it("keeps an older wake (the restore after a cancelled turn, pendingSince before server claim time)", () => {
    expect(
      pendingAfterAbsorb(
        {
          pendingEventIds: ["b1"],
          pendingReason: null,
          pendingSince: new Date("2026-12-21T11:04:00.000Z"),
        },
        absorbed,
        claimedAt,
      ),
    ).toEqual({ pendingEventIds: [] });
  });

  it("keeps other pending ids and a pending reason", () => {
    expect(
      pendingAfterAbsorb(
        { pendingEventIds: ["b1", "e2"], pendingReason: null, pendingSince: afterClaim },
        absorbed,
        claimedAt,
      ),
    ).toEqual({ pendingEventIds: ["e2"] });
    expect(
      pendingAfterAbsorb(
        { pendingEventIds: ["b1"], pendingReason: "profile", pendingSince: afterClaim },
        absorbed,
        claimedAt,
      ),
    ).toEqual({ pendingEventIds: [] });
  });

  it("changes nothing when no absorbed id is pending", () => {
    expect(
      pendingAfterAbsorb(
        { pendingEventIds: ["e2"], pendingReason: null, pendingSince: afterClaim },
        absorbed,
        claimedAt,
      ),
    ).toBeUndefined();
  });
});
