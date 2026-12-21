/** LUL-82: edit_plan_rows takes a statusLine, and a plan change always brings a fresh line. */
import { describe, expect, it } from "vitest";

import { TOOL_ARGS } from "../tools/schemas";

import { internalLeakInTool, statusLineFromReply, stripInternalLeaksInTool } from "./guards";
import { SYSTEM_PROMPT } from "./prompt";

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

describe("the prompt", () => {
  it("asks for a fresh statusLine with every plan change", () => {
    const line = SYSTEM_PROMPT.split("\n").find((l) => l.includes("statusLine"));
    expect(line).toBeDefined();
    expect(line).toContain("update_plan");
    expect(line).toContain("edit_plan_rows");
  });
});
