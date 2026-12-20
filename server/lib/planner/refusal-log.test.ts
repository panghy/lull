/**
 * The "planner tool refused" log line: it names the tool, the field and the shape of what was
 * refused, and never a value or a validator message (no user content in logs).
 */
import { describe, expect, it } from "vitest";

import { parseArguments } from "../tools/handlers";

import { refusalLogLine, toolRuleField } from "./refusal-log";

const SENTINEL = "SENTINELzq7x";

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

describe("toolRuleField", () => {
  it.each([
    ["rows.3.dueNow: only a feed row may set dueNow", "rows.3.dueNow"],
    ["edits.0: remove takes no other field", "edits.0"],
    ["eventId: there is no event 8c0b3a52-1f7e-4c55-9a3e-0d5a4b6c7d8e in the log", "eventId"],
    ["deadline: must be in the future", "deadline"],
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
