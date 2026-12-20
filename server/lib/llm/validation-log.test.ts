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
    ["bounds: wake_window, no_day_sleep", "bounds: wake_window, no_day_sleep"],
  ])("keeps the server's own words: %j", (validation, logged) => {
    expect(validationForLog(validation)).toBe(logged);
  });

  it.each([
    ["remind_maya_nap: unknown", "unknown_tool: unknown"],
    // turn.ts never stores a made-up name with a space; such an entry is not ours.
    ["Remind Maya: unknown", "?"],
    ["log_event: repair; maya_nap: unknown", "log_event: repair; unknown_tool: unknown"],
    ["maya_tool: repair", "?"],
    ["maya_tool: unknown", "unknown_tool: unknown"],
    ["Maya's nap", "?"],
  ])("hides a name the model made up: %j", (validation, logged) => {
    expect(validationForLog(validation)).toBe(logged);
  });

  // Review regression: an invented tool name holding "; " split into entries that passed.
  it.each([
    ["maya_was_up_all_night; x", "?; ?"],
    ["q; bounds: maya_cried_all_night; z", "?; ?; ?"],
    ["q; log_event: maya_cried_at_three; z", "?; ?; ?"],
  ])("lets no piece of a split name through: %j", (validation, logged) => {
    expect(validationForLog(validation)).toBe(logged);
    expect(validationForLog(validation)).not.toContain("maya");
  });

  it.each([
    ["log_event: maya_cried", "?"],
    ["bounds: maya", "?"],
    ["bounds: wake_window, maya", "?"],
    ["okay", "?"],
    ["get_events", "?"],
  ])("keeps only the allowed words after a known head: %j", (validation, logged) => {
    expect(validationForLog(validation)).toBe(logged);
  });

  it("keeps null", () => {
    expect(validationForLog(null)).toBeNull();
  });
});
