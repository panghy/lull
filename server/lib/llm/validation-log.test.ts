/** What the "openrouter call usage" log line may show of a call's validation. */
import { describe, expect, it } from "vitest";

import { validationForLog } from "./calls";

describe("validationForLog", () => {
  it.each([
    ["ok", "ok"],
    ["cancelled", "cancelled"],
    ["update_plan: repair; show_decision: dropped", "update_plan: repair; show_decision: dropped"],
    ["log_event: unquoted; reply: stripped_id", "log_event: unquoted; reply: stripped_id"],
    ["bounds: feed_inside_nap, missing_feeds", "bounds: feed_inside_nap, missing_feeds"],
    ["show_decision: dropped_by_check", "show_decision: dropped_by_check"],
    // A tool we have but did not offer in this turn is our own name.
    ["get_events: unknown", "get_events: unknown"],
  ])("keeps the server's own words: %j", (validation, logged) => {
    expect(validationForLog(validation)).toBe(logged);
  });

  it.each([
    ["remind_maya_nap: unknown", "unknown_tool: unknown"],
    ["Remind Maya: unknown", "unknown_tool: unknown"],
    ["log_event: repair; maya_nap: unknown", "log_event: repair; unknown_tool: unknown"],
    ["maya_tool: repair", "?"],
    ["Maya's nap", "?"],
  ])("hides a name the model made up: %j", (validation, logged) => {
    expect(validationForLog(validation)).toBe(logged);
  });

  it("keeps null", () => {
    expect(validationForLog(null)).toBeNull();
  });
});
