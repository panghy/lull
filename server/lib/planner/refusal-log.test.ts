/**
 * The "planner tool refused" log line: it names the tool, the field and the shape of what was
 * refused, and never a value or a validator message (no user content in logs).
 */
import { describe, expect, it } from "vitest";
import { z } from "zod";

import { DECLARED_KEYS, issueShapes, parseArguments } from "../tools/handlers";

import { refusalLogLine, toolRuleField } from "./refusal-log";

const SENTINEL = "SENTINELzq7x";
const LOWER_SENTINEL = "mayaSentinelzq7x";

describe("parseArguments: issue shapes", () => {
  it("gives the path, code and received type of each schema issue, never the value", () => {
    const parsed = parseArguments(
      "log_event",
      JSON.stringify({ type: SENTINEL, startAt: `${SENTINEL}T09:00`, endAt: 42 }),
    );
    expect(parsed.ok).toBe(false);
    if (parsed.ok) return;
    expect(parsed.issues).toEqual(
      expect.arrayContaining([
        expect.objectContaining({ path: "type", code: "invalid_value", received: "string" }),
        expect.objectContaining({ path: "startAt", received: "string" }),
        expect.objectContaining({
          path: "endAt",
          code: "invalid_type",
          expected: "string",
          received: "number",
        }),
      ]),
    );
    expect(JSON.stringify(parsed.issues)).not.toContain(SENTINEL);
  });

  it("names an extra key's parent and its type, never the key the model made up", () => {
    const parsed = parseArguments(
      "delete_event",
      JSON.stringify({ eventId: "8c0b3a52-1f7e-4c55-9a3e-0d5a4b6c7d8e", [SENTINEL]: [1] }),
    );
    expect(parsed.ok).toBe(false);
    if (parsed.ok) return;
    expect(parsed.issues).toEqual([
      { path: "arguments", code: "unrecognized_keys", received: "object" },
    ]);
    expect(JSON.stringify(parsed.issues)).not.toContain(SENTINEL);
  });

  it("gives the received type of a missing field and of null", () => {
    const parsed = parseArguments("log_event", JSON.stringify({ type: "nap", startAt: null }));
    expect(parsed.ok).toBe(false);
    if (parsed.ok) return;
    expect(parsed.issues).toEqual(
      expect.arrayContaining([expect.objectContaining({ path: "startAt", received: "null" })]),
    );
    const missing = parseArguments("log_event", JSON.stringify({ type: "nap" }));
    if (missing.ok) throw new Error("expected a refusal");
    expect(missing.issues).toEqual(
      expect.arrayContaining([expect.objectContaining({ path: "startAt", received: "missing" })]),
    );
  });

  it("has no issues for arguments that are not JSON", () => {
    const parsed = parseArguments("log_event", `{"type": "${SENTINEL}`);
    expect(parsed).toEqual({ ok: false, error: "The arguments are not valid JSON.", issues: [] });
  });
});

describe("issueShapes: only the schema's own names and Zod's own codes", () => {
  it("prints ? for a key that no tool schema declares, even a well-formed one", () => {
    // A record keyed by what the model wrote (a name, say) fails under that key.
    const schema = z.strictObject({ payload: z.record(z.string(), z.number()) });
    const value = { payload: { Maya: "x" } };
    const result = schema.safeParse(value);
    if (result.success) throw new Error("expected a failure");
    expect(issueShapes(result.error, value)).toEqual([
      { path: "payload.?", code: "invalid_type", expected: "number", received: "string" },
    ]);
  });

  it("knows the keys the tool schemas declare, nested in arrays and optionals", () => {
    for (const key of ["rows", "dueNow", "eventId", "startAt", "payload", "ladder", "questions"]) {
      expect(DECLARED_KEYS.has(key)).toBe(true);
    }
    expect(DECLARED_KEYS.has("Maya")).toBe(false);
  });

  it("passes only Zod's own issue codes, and only simple format and type names", () => {
    const error = new z.ZodError([
      { code: SENTINEL, path: ["rows"], message: SENTINEL, input: SENTINEL } as never,
      {
        code: "invalid_format",
        format: `${SENTINEL} format`,
        path: ["startAt"],
        message: SENTINEL,
        input: SENTINEL,
      } as never,
    ]);
    const shapes = issueShapes(error, { rows: [], startAt: SENTINEL });
    expect(shapes).toEqual([
      { path: "rows", code: "other", received: "array" },
      { path: "startAt", code: "invalid_format", received: "string" },
    ]);
    expect(JSON.stringify(shapes)).not.toContain(SENTINEL);
  });
});

describe("toolRuleField", () => {
  it.each([
    ["rows.3.dueNow: only a feed row may set dueNow", "rows.3.dueNow"],
    ["edits.0: remove takes no other field", "edits.0"],
    ["eventId: there is no event 8c0b3a52-1f7e-4c55-9a3e-0d5a4b6c7d8e in the log", "eventId"],
    ["deadline: must be in the future", "deadline"],
    // LUL-80: edit_plan_rows' refusals before any edit is read (handlers.test.ts checks the real texts)
    ["edits: there is no plan yet to edit. Call update_plan first.", "edits"],
    ["edits: edit_plan_rows fixes rows of a plan sent in this turn; it is not for a new plan. Send update_plan with the whole plan.", "edits"],
  ])("takes the field from %j", (error, field) => {
    expect(toolRuleField(error)).toBe(field);
  });

  it.each([
    "The dream feed reminder for feed-1 ended at 9:40 PM; don't show it.",
    `${SENTINEL} is not a field`,
    "8c0b3a52-1f7e-4c55-9a3e-0d5a4b6c7d8e: no such row",
    "feed-1: not a path",
    "send at least one zone time, stirPoints or ladder",
    "",
  ])("names no field for %j", (error) => {
    expect(toolRuleField(error)).toBeUndefined();
  });

  it.each([
    [`${LOWER_SENTINEL}: parent word echoed as leading segment`],
    [`rows.${LOWER_SENTINEL}: known then unknown segment`],
    [`rows.3.${LOWER_SENTINEL}: known, index, then unknown segment`],
    [`rows.3.${SENTINEL}: uppercase unknown segment after index`],
    [`${LOWER_SENTINEL}.dueNow: unknown then known segment`],
    [`${LOWER_SENTINEL}.3.dueNow: unknown, index, then known segment`],
    ["rows.01.dueNow: leading-zero numeric segment"],
  ])("returns ? when any path segment is not in DECLARED_KEYS or a valid index: %j", (error) => {
    const field = toolRuleField(error);
    expect(field).toBe("?");
    expect(field).not.toContain(LOWER_SENTINEL);
    expect(field).not.toContain(SENTINEL);
  });
});

describe("refusalLogLine", () => {
  const base = { turnId: "t-1", step: 2, tool: "log_event" as const, outcome: "repair" as const };

  it("keeps the schema issues and drops the error text", () => {
    const line = refusalLogLine({
      ...base,
      refusal: {
        kind: "schema",
        error: `startAt: ${SENTINEL}`,
        issues: [{ path: "startAt", code: "invalid_format", format: "regex", received: "string" }],
      },
    });
    expect(line).toEqual({
      event: "tool_refused",
      turnId: "t-1",
      step: 2,
      tool: "log_event",
      outcome: "repair",
      kind: "schema",
      issues: [{ path: "startAt", code: "invalid_format", format: "regex", received: "string" }],
    });
  });

  it("gives a tool refusal its field only", () => {
    const line = refusalLogLine({
      ...base,
      outcome: "dropped",
      refusal: { kind: "tool", error: `eventId: there is no event ${SENTINEL} in the log` },
    });
    expect(line).toEqual({
      event: "tool_refused",
      turnId: "t-1",
      step: 2,
      tool: "log_event",
      outcome: "dropped",
      kind: "tool",
      field: "eventId",
    });
  });

  it("logs ? and never leaks a sentinel word in a tool refusal field path", () => {
    for (const error of [
      `${LOWER_SENTINEL}: leaked leading parent word`,
      `rows.3.${LOWER_SENTINEL}: leaked trailing parent word`,
      `${LOWER_SENTINEL}.dueNow: leaked prefix before known key`,
    ]) {
      const line = refusalLogLine({
        ...base,
        outcome: "repair",
        refusal: { kind: "tool", error },
      });
      expect(line).toEqual({
        event: "tool_refused",
        turnId: "t-1",
        step: 2,
        tool: "log_event",
        outcome: "repair",
        kind: "tool",
        field: "?",
      });
      expect(JSON.stringify(line)).not.toContain(LOWER_SENTINEL);
    }
  });

  it.each(["json", "unstorable", "placeholder", "unsafe", "leak"] as const)(
    "logs only the kind for a %s refusal",
    (kind) => {
      const line = refusalLogLine({ ...base, refusal: { kind, error: `x: ${SENTINEL}` } });
      expect(line).toEqual({
        event: "tool_refused",
        turnId: "t-1",
        step: 2,
        tool: "log_event",
        outcome: "repair",
        kind,
      });
      expect(JSON.stringify(line)).not.toContain(SENTINEL);
    },
  );
});
