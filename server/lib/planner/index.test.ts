import { describe, expect, it } from "vitest";

import { clearsOpenDecision } from "./index";
import type { DecisionRecord } from "./types";

const base = { text: "x", actions: [], shownAt: "2026-12-16T22:30:00.000Z" };
const dreamFeed: DecisionRecord = {
  ...base,
  id: "dream-feed:dream_feed",
  rowId: "dream-feed",
  point: "dream_feed",
};
const dreamFeedById: DecisionRecord = { ...base, id: "dream-feed:dream_feed" };
const sleep: DecisionRecord = {
  ...base,
  id: "nap-2:should_wake_by",
  rowId: "nap-2",
  point: "should_wake_by",
};

describe("clearsOpenDecision", () => {
  it("keeps an open dream-feed decision through a sleep event", () => {
    expect(clearsOpenDecision(dreamFeed, ["sleep"])).toBe(false);
    expect(clearsOpenDecision(dreamFeedById, ["sleep"])).toBe(false);
  });

  it.each(["feed_bottle", "feed_breast", "decision", "day_start"])(
    "clears an open dream-feed decision on %s",
    (type) => {
      expect(clearsOpenDecision(dreamFeed, [type])).toBe(true);
      expect(clearsOpenDecision(dreamFeedById, ["sleep", type])).toBe(true);
    },
  );

  it.each(["sleep", "decision", "day_start"])("clears a sleep decision on %s", (type) => {
    expect(clearsOpenDecision(sleep, [type])).toBe(true);
  });

  it("keeps a sleep decision through a feed", () => {
    expect(clearsOpenDecision(sleep, ["feed_bottle", "feed_breast", "diaper"])).toBe(false);
  });

  it("does nothing without an open decision", () => {
    expect(clearsOpenDecision(null, ["sleep", "decision"])).toBe(false);
  });
});
