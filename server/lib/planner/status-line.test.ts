/** LUL-82: edit_plan_rows takes a statusLine, and a plan change always brings a fresh line. */
import { describe, expect, it } from "vitest";

import { TOOL_ARGS } from "../tools/schemas";

import {
  internalLeakInTool,
  PLAN_ROW_ID_RE,
  plainStatusText,
  statusLineFromReply,
  statusLineNamesDroppedFeed,
  stripInternalLeaksInTool,
} from "./guards";
import { planRowsDiffer } from "./plans";
import { SYSTEM_PROMPT } from "./prompt";
import type { PlanRow } from "./types";

const edits = [{ rowId: "feed-3", likely: "2026-12-08T12:00:00-05:00" }];

describe("edit_plan_rows statusLine", () => {
  it("takes a statusLine of 1 to 160 characters, as update_plan does", () => {
    const schema = TOOL_ARGS.edit_plan_rows;
    expect(schema.safeParse({ edits }).success).toBe(true);
    expect(schema.safeParse({ edits, statusLine: "Next bottle around 12:00." }).success).toBe(true);
    expect(schema.safeParse({ edits, statusLine: "x".repeat(160) }).success).toBe(true);
    expect(schema.safeParse({ edits, statusLine: "" }).success).toBe(false);
    expect(schema.safeParse({ edits, statusLine: "x".repeat(161) }).success).toBe(false);
    expect(schema.safeParse({ edits, statusLine: 3 }).success).toBe(false);
  });

  it("is leak-checked like update_plan's", () => {
    expect(internalLeakInTool("edit_plan_rows", { edits, statusLine: "Set update_plan now." })).toBe(
      "update_plan",
    );
    expect(internalLeakInTool("edit_plan_rows", { edits, statusLine: "Next bottle at 12." })).toBe(
      undefined,
    );
    const cleaned = stripInternalLeaksInTool("edit_plan_rows", {
      edits,
      statusLine: "Set update_plan now.",
    });
    expect(cleaned.ok).toBe(true);
    const args = (cleaned as { args: { statusLine?: string } }).args;
    expect(args.statusLine ?? "").not.toContain("update_plan");
  });
});

describe("edit_plan_rows why", () => {
  const withWhy = (why: string) => ({
    edits: [{ rowId: "feed-3", likely: "2026-12-08T12:00:00-05:00", why }],
  });

  it("is leak-checked like update_plan's rows[].why", () => {
    expect(internalLeakInTool("edit_plan_rows", withWhy("Moved after let_sleep."))).toBe("let_sleep");
    expect(internalLeakInTool("edit_plan_rows", withWhy("Before the midday nap."))).toBeUndefined();
    expect(
      internalLeakInTool("edit_plan_rows", { edits: [{ rowId: "feed-3", remove: true }] }),
    ).toBeUndefined();
  });

  it("has the identifier stripped, keeping the rest of the edit", () => {
    const cleaned = stripInternalLeaksInTool("edit_plan_rows", withWhy("Moved after let_sleep."));
    expect(cleaned.ok).toBe(true);
    const edit = (cleaned as { args: { edits: { rowId: string; why: string; likely: string }[] } })
      .args.edits[0]!;
    expect(edit.why).not.toContain("let_sleep");
    expect(edit.rowId).toBe("feed-3");
    expect(edit.likely).toBe("2026-12-08T12:00:00-05:00");
  });

  it("is refused when nothing is left of the why", () => {
    expect(stripInternalLeaksInTool("edit_plan_rows", withWhy("sleepEventId")).ok).toBe(false);
  });
});

describe("statusLineFromReply", () => {
  it("takes a short reply as it is", () => {
    expect(statusLineFromReply("Next bottle around 12:00.")).toBe("Next bottle around 12:00.");
    expect(statusLineFromReply("  Next bottle around 12:00.  ")).toBe("Next bottle around 12:00.");
  });

  it("takes the first sentence of a long reply", () => {
    const long = `Next bottle around 12:00. ${"Then the nap stays as planned. ".repeat(6)}`;
    expect(statusLineFromReply(long)).toBe("Next bottle around 12:00.");
  });

  it("takes only the first line", () => {
    expect(statusLineFromReply("Next bottle around 12:00.\nAnything else?")).toBe(
      "Next bottle around 12:00.",
    );
  });

  it("gives nothing when no line of at most 160 characters can be made", () => {
    expect(statusLineFromReply(undefined)).toBeUndefined();
    expect(statusLineFromReply("   ")).toBeUndefined();
    expect(statusLineFromReply("word ".repeat(40))).toBeUndefined();
  });
});

describe("statusLineFromReply skips filler (review)", () => {
  it.each([
    ["Sure!\nThe next bottle is now around 12:00.", "The next bottle is now around 12:00."],
    ["Done.\nThe next bottle is now around 12:00.\nAnything else?", "The next bottle is now around 12:00."],
    ["Here's what I changed:\n- The next bottle is now around 12:00.", "The next bottle is now around 12:00."],
    // Review of b4ccb60: a whole line after a filler line, when it fits.
    ["Okay, done!\nNap two moves to 12:30. Bedtime stays at 7:00.", "Nap two moves to 12:30. Bedtime stays at 7:00."],
    ["Sure! I moved the next bottle to around 12:00. " + "It keeps the rest of the day as it was planned. ".repeat(4), "I moved the next bottle to around 12:00."],
  ])("%j -> %j", (reply, line) => {
    expect(statusLineFromReply(reply)).toBe(line);
  });

  it.each(["Sure!", "Done.", "Here's what I changed:", "Okay, done!\nAll set:"])(
    "gives nothing for filler only: %j",
    (reply) => {
      expect(statusLineFromReply(reply)).toBeUndefined();
    },
  );
});

describe("statusLineFromReply keeps inner dots (review of b4ccb60)", () => {
  const first = "I moved the next bottle to 12:30 and made it 2.5 oz so she gets enough before her nap.";

  it("(a) a decimal amount stays whole: the full first sentence", () => {
    const reply =
      `${first} That keeps the afternoon calm, and the nap after it can stay where it was ` +
      "planned this morning, so bedtime does not have to move at all tonight.";
    expect(reply.length).toBeGreaterThan(160);
    expect(statusLineFromReply(reply)).toBe(first);
  });

  it("(a) a first sentence over 160 characters gives nothing, never a fragment", () => {
    const long =
      "I moved the next bottle to 12:30 and made it 2.5 oz so she gets enough before her nap, " +
      "and I kept the rest of the afternoon and the evening just as they were planned this morning.";
    expect(long.length).toBeGreaterThan(160);
    expect(statusLineFromReply(`${long} Bedtime stays at 7.`)).toBeUndefined();
  });

  it("(b) p.m. does not end the line", () => {
    expect(statusLineFromReply("Sure!\nNext bottle at 12:30 p.m. now.")).toBe(
      "Next bottle at 12:30 p.m. now.",
    );
  });

  it("(c) the whole line after a filler line", () => {
    const line = "Nap two now starts around 1 p.m. and runs about an hour, then bedtime stays at 7.";
    expect(statusLineFromReply(`Done!\n${line}`)).toBe(line);
  });

  it("12.30 stays whole in a sentence", () => {
    const sentence = "The next bottle moves to 12.30 so the nap can start on time.";
    const reply = `${sentence} ${"The rest of the day stays exactly as planned this morning. ".repeat(3)}`;
    expect(statusLineFromReply(reply)).toBe(sentence);
  });
});

describe("statusLineFromReply: abbreviations and markdown (review of 6395915)", () => {
  const tail =
    "That keeps the rest of the afternoon calm, and the nap after it can stay where it " +
    "was planned this morning, so bedtime does not move.";

  it("Dr. does not end a sentence", () => {
    const first =
      "Dr. Smith said to keep feeds every three hours, so the next bottle is at 12:30.";
    expect(statusLineFromReply(`${first} ${tail}`)).toBe(first);
  });

  it("e.g. does not end a sentence, and never gives a fragment", () => {
    const first =
      "I spaced the feeds out a bit, e.g. the next one is at 12:30 instead of noon, so she can finish her nap.";
    const got = statusLineFromReply(`${first} ${tail}`);
    expect(got).toBe(first);
    expect(got ?? "").not.toMatch(/e\.g\.$/);
  });

  it.each(["Mr.", "Mrs.", "Ms.", "St.", "vs.", "approx.", "etc.", "i.e."])(
    "%s does not end a sentence",
    (abbr) => {
      const first = `The next bottle moves to 12:30, ${abbr} the plan stays calm after the nap.`;
      expect(statusLineFromReply(`${first} ${tail}`)).toBe(first);
    },
  );

  it("filler is skipped only as the first sentence of a line", () => {
    const long = `${"The next bottle is now later. ".repeat(6)}`.trim();
    expect(long.length).toBeGreaterThan(160);
    expect(statusLineFromReply(`Sure! ${long}`)).toBe("The next bottle is now later.");
    expect(statusLineFromReply(`Sure! Done! ${long}`)).toBeUndefined();
  });

  it.each([
    ["## Updated plan\nNext bottle 12:30.", "Next bottle 12:30."],
    ["Sure!\n**Next bottle:** 12:30.", "Next bottle: 12:30."],
    ["# Plan\n- __Nap two__ now starts at 1 p.m.", "Nap two now starts at 1 p.m."],
    ["The next bottle is at `12:30` now.", "The next bottle is at 12:30 now."],
    ["The next bottle is *a bit* later now.", "The next bottle is a bit later now."],
    ["The next bottle is _a bit_ later now.", "The next bottle is a bit later now."],
  ])("markdown is plain text: %j -> %j", (reply, line) => {
    expect(statusLineFromReply(reply)).toBe(line);
  });

  it("a heading alone gives nothing", () => {
    expect(statusLineFromReply("## Updated plan for the afternoon")).toBeUndefined();
  });
});

describe("plainStatusText (review of 6395915)", () => {
  it.each([
    ["**Next bottle:** 12:30.", "Next bottle: 12:30."],
    ["## Next bottle at 12:30.", "Next bottle at 12:30."],
    ["Next bottle at `12:30`.", "Next bottle at 12:30."],
    ["Next bottle *around* 12:30.", "Next bottle around 12:30."],
    ["Next bottle 2 * 60 ml.", "Next bottle 2 * 60 ml."],
    ["Plain text stays as it is.", "Plain text stays as it is."],
  ])("%j -> %j", (text, plain) => {
    expect(plainStatusText(text)).toBe(plain);
  });
});

describe("markdown cannot hide an internal id in a statusLine (review of c5b1179)", () => {
  it.each([
    ["Moved **feed**-3 to 12:30.", "feed-3"],
    ["Moved `nap`-2 later.", "nap-2"],
    ["Moved __nap__-2 later.", "nap-2"],
    ["Kept the `let`_sleep choice.", "let_sleep"],
  ])("%j is a leak (%s), and is stripped on a repeat", (statusLine, leak) => {
    for (const tool of ["update_plan", "edit_plan_rows"] as const) {
      const args = { ...(tool === "update_plan" ? { rows: [] } : { edits }), statusLine };
      expect(internalLeakInTool(tool, args)).toBe(leak);
      const cleaned = stripInternalLeaksInTool(tool, args);
      expect(cleaned.ok).toBe(true);
      const line = (cleaned as { args: { statusLine?: string } }).args.statusLine;
      if (line !== undefined) {
        expect(plainStatusText(line)).not.toContain(leak);
        expect(internalLeakInTool(tool, { ...args, statusLine: line })).toBeUndefined();
      }
    }
  });

  it("an innocent line with markdown is no leak", () => {
    for (const statusLine of ["**Next bottle:** 12:30.", "Nap two at `1 p.m.`, _then_ bedtime."]) {
      expect(internalLeakInTool("edit_plan_rows", { edits, statusLine })).toBeUndefined();
      expect(internalLeakInTool("update_plan", { rows: [], statusLine })).toBeUndefined();
    }
  });
});

describe("planRowsDiffer (review of b4ccb60)", () => {
  const feed = (extra: Partial<PlanRow> = {}): PlanRow => ({
    id: "feed-3",
    kind: "feed",
    earliest: "2026-12-08T16:15:00.000Z",
    likely: "2026-12-08T16:30:00.000Z",
    latest: "2026-12-08T16:45:00.000Z",
    method: "bottle",
    volumeMl: { min: 120, max: 130 },
    why: "Before the midday nap.",
    ...extra,
  });
  const nap = (extra: Partial<PlanRow> = {}): PlanRow => ({
    id: "nap-2",
    kind: "nap",
    earliest: "2026-12-08T16:50:00.000Z",
    likely: "2026-12-08T17:15:00.000Z",
    latest: "2026-12-08T17:30:00.000Z",
    durationMin: 60,
    ...extra,
  });

  it("the same rows (other time spelling, other why) do not differ", () => {
    expect(planRowsDiffer([feed(), nap()], [feed({ why: "New words.", likely: "2026-12-08T11:30:00-05:00" }), nap()])).toBe(false);
  });

  it.each<[string, PlanRow[]]>([
    ["no rows before", []],
    ["a removed row", [feed()]],
    ["a new start", [feed({ likely: "2026-12-08T16:40:00.000Z" }), nap()]],
    ["a new volume (150 ml)", [feed({ volumeMl: { min: 150, max: 150 } }), nap()]],
    ["a volume max only", [feed({ volumeMl: { min: 120, max: 150 } }), nap()]],
    ["a volume removed", [feed({ volumeMl: undefined }), nap()]],
    ["a new method", [feed({ method: "breast" }), nap()]],
    ["a new duration", [feed(), nap({ durationMin: 90 })]],
    ["a hardLimit added", [feed(), nap({ hardLimit: "2026-12-08T17:45:00.000Z" })]],
    ["dueNow set", [feed({ dueNow: true }), nap()]],
  ])("%s differs", (_label, after) => {
    const before = _label === "no rows before" ? null : [feed(), nap()];
    expect(planRowsDiffer(before, after.length ? after : [feed(), nap()])).toBe(true);
  });

  it("a feed due now before and after: likely and latest pinned to now are not a change", () => {
    const before = feed({ dueNow: true, likely: "2026-12-08T16:30:00.000Z", latest: "2026-12-08T16:45:00.000Z" });
    const after = feed({ dueNow: true, likely: "2026-12-08T16:50:00.000Z", latest: "2026-12-08T16:50:00.000Z" });
    expect(planRowsDiffer([before, nap()], [after, nap()])).toBe(false);
    expect(planRowsDiffer([before, nap()], [{ ...after, earliest: "2026-12-08T16:20:00.000Z" }, nap()])).toBe(true);
  });
});

describe("plan row ids never reach the status line (review)", () => {
  it("is the regex of the chat suggestions", () => {
    expect(PLAN_ROW_ID_RE.test("Moved feed-3 to 12:00.")).toBe(true);
    expect(PLAN_ROW_ID_RE.test("Nap-2 is later.")).toBe(true);
    expect(PLAN_ROW_ID_RE.test("Night feed feed-n1 dropped.")).toBe(true);
    expect(PLAN_ROW_ID_RE.test("The next bottle is around 12:00.")).toBe(false);
  });

  it("a derived line with a row id is not used; the next good line is", () => {
    expect(statusLineFromReply("Moved feed-3 to around 12:00.")).toBeUndefined();
    expect(statusLineFromReply("I moved feed-3.\nThe next bottle is now around 12:00.")).toBe(
      "The next bottle is now around 12:00.",
    );
  });

  it.each(["update_plan", "edit_plan_rows"] as const)(
    "a %s statusLine with a row id is a leak, and is stripped on a repeat",
    (tool) => {
      const args = { ...(tool === "update_plan" ? { rows: [] } : { edits }), statusLine: "Moved feed-3 to 12:00." };
      expect(internalLeakInTool(tool, args)).toBe("feed-3");
      const cleaned = stripInternalLeaksInTool(tool, args);
      expect(cleaned.ok).toBe(true);
      const line = (cleaned as { args: { statusLine?: string } }).args.statusLine ?? "";
      expect(line).not.toMatch(PLAN_ROW_ID_RE);
      expect(line).toContain("12:00");
    },
  );

  it("a statusLine that is only a row id is dropped when stripped", () => {
    const cleaned = stripInternalLeaksInTool("edit_plan_rows", { edits, statusLine: "nap-2" });
    expect(cleaned.ok).toBe(true);
    expect((cleaned as { args: Record<string, unknown> }).args).not.toHaveProperty("statusLine");
  });
});

describe("the prompt", () => {
  it("asks for a fresh statusLine with every plan change", () => {
    const line = SYSTEM_PROMPT.split("\n").find((l) => l.includes("statusLine"));
    expect(line).toBeDefined();
    expect(line).toContain("update_plan");
    expect(line).toContain("edit_plan_rows");
  });
});

describe("LUL-130: statusLineNamesDroppedFeed", () => {
  const TZ = "America/New_York";
  const droppedFeed: PlanRow = {
    id: "feed-4",
    kind: "feed",
    earliest: "2026-12-08T21:30:00-05:00",
    likely: "2026-12-08T21:45:00-05:00",
    latest: "2026-12-08T22:00:00-05:00",
    why: "Post-bedtime feed.",
  };
  const droppedOnTheHour: PlanRow = {
    id: "feed-5",
    kind: "feed",
    earliest: "2026-12-08T20:45:00-05:00",
    likely: "2026-12-08T21:00:00-05:00",
    latest: "2026-12-08T21:15:00-05:00",
    why: "Post-bedtime feed on the hour.",
  };
  const keptDreamFeed: PlanRow = {
    id: "dream-feed",
    kind: "dream_feed",
    earliest: "2026-12-08T22:15:00-05:00",
    likely: "2026-12-08T22:30:00-05:00",
    latest: "2026-12-08T22:45:00-05:00",
    why: "Dream feed.",
  };
  const keptNightFeed: PlanRow = {
    id: "feed-n1",
    kind: "feed",
    earliest: "2026-12-09T03:15:00-05:00",
    likely: "2026-12-09T03:30:00-05:00",
    latest: "2026-12-09T03:45:00-05:00",
    why: "Night feed.",
  };
  const keptRows = [keptDreamFeed, keptNightFeed];

  it.each([
    "Asleep since 8:00 PM. Next feeding around 9:45 PM.",
    "Next feed at 9:45 pm.",
    "Next bottle around 21:45.",
    "Nursing around 9:45.",
    "Time to nurse at 9:45 p.m.",
    "Milk feed around 9:45PM.",
  ])("detects dropped feed across feed words and clock formats: %j", (line) => {
    expect(statusLineNamesDroppedFeed(line, [droppedFeed], keptRows, TZ)).toBe(true);
  });

  it("detects on-the-hour dropped feed written as 9 PM / 9pm / 21:00, but not 9 oz", () => {
    expect(statusLineNamesDroppedFeed("Next bottle around 9 PM.", [droppedOnTheHour], keptRows, TZ)).toBe(true);
    expect(statusLineNamesDroppedFeed("Next feed at 9pm.", [droppedOnTheHour], keptRows, TZ)).toBe(true);
    expect(statusLineNamesDroppedFeed("Next feed at 21:00.", [droppedOnTheHour], keptRows, TZ)).toBe(true);
    expect(statusLineNamesDroppedFeed("Offered 9 oz milk today.", [droppedOnTheHour], keptRows, TZ)).toBe(false);
  });

  it("keeps line intact when it names a kept feed row, wrong AM/PM, or no feed", () => {
    expect(
      statusLineNamesDroppedFeed("Asleep since 8:00 PM. Dream feed around 10:30 PM.", [droppedFeed], keptRows, TZ),
    ).toBe(false);
    expect(
      statusLineNamesDroppedFeed("Next feed around 3:30 AM.", [droppedFeed], keptRows, TZ),
    ).toBe(false);
    expect(
      statusLineNamesDroppedFeed("Next bottle around 9:45 AM.", [droppedFeed], keptRows, TZ),
    ).toBe(false);
    expect(
      statusLineNamesDroppedFeed("Asleep since 8:00 PM. Morning around 6:45 AM.", [droppedFeed], keptRows, TZ),
    ).toBe(false);
  });
});
