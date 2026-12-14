import { describe, expect, it } from "vitest";

import { dreamFeedContextLine } from "./planner/context";
import {
  DREAM_FEED_OPTION_OFF,
  DREAM_FEED_OPTION_OPEN,
  DREAM_FEED_OPTION_UNSURE,
  mapDreamFeedAnswer,
} from "./questions";

describe("mapDreamFeedAnswer", () => {
  it("maps each onboarding dream feed answer deterministically to open, off, or unset", () => {
    expect(mapDreamFeedAnswer({ option: DREAM_FEED_OPTION_OPEN, skipped: false })).toBe("open");
    expect(mapDreamFeedAnswer({ option: DREAM_FEED_OPTION_OFF, skipped: false })).toBe("off");
    expect(mapDreamFeedAnswer({ option: DREAM_FEED_OPTION_UNSURE, skipped: false })).toBeUndefined();
    expect(mapDreamFeedAnswer({ skipped: true })).toBeUndefined();

    // Tolerates common paraphrases or free-text answers.
    expect(mapDreamFeedAnswer({ option: "Yes", skipped: false })).toBe("open");
    expect(mapDreamFeedAnswer({ option: "No", skipped: false })).toBe("off");
    expect(mapDreamFeedAnswer({ text: "Yes, around 10:30", skipped: false })).toBe("open");
    expect(mapDreamFeedAnswer({ text: "We don't do dream feeds", skipped: false })).toBe("off");
    expect(mapDreamFeedAnswer({ text: "Not open to it", skipped: false })).toBe("off");
    expect(mapDreamFeedAnswer({ text: "No, not open to it", skipped: false })).toBe("off");
    expect(mapDreamFeedAnswer({ text: "Yes, actually don't want a dream feed", skipped: false })).toBe("off");
    expect(mapDreamFeedAnswer({ text: "Yes, no dream feed", skipped: false })).toBe("off");
    expect(mapDreamFeedAnswer({ text: "Maybe later", skipped: false })).toBeUndefined();

    // Mixed open + unrelated negation leaves it unset for the model instead of forcing "off".
    expect(mapDreamFeedAnswer({ text: "Open to it, don't know when", skipped: false })).toBeUndefined();
    expect(mapDreamFeedAnswer({ text: "yes, open to it, don't mind", skipped: false })).toBeUndefined();
    expect(
      mapDreamFeedAnswer({ text: "open to it, skip it if he sleeps through", skipped: false }),
    ).toBeUndefined();
  });
});

describe("dreamFeedContextLine", () => {
  it("describes open, off, and unset dreamFeed preferences for the model context", () => {
    expect(dreamFeedContextLine("open")).toMatch(/open to.*dream feed.*optional/i);
    expect(dreamFeedContextLine("open")).toMatch(/why/i);
    expect(dreamFeedContextLine("off")).toMatch(/do not include a dream_feed row/i);
    expect(dreamFeedContextLine("off")).toMatch(/night feeds.*allowed/i);
    expect(dreamFeedContextLine(null)).toMatch(/history-based/i);
  });
});
