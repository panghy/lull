/**
 * LUL-99: the model is told to write card and status-line times with AM/PM. A time it still
 * writes bare ("Wake Milo by 4:00?", with no point behind the card) cannot be given its AM/PM
 * or written in 24-hour time (LUL-75 leaves it as written), so each saved card or status line
 * that holds one is counted: one log line, `{ metric: "planner.bare_time", kind }`, and
 * nothing else in it (no text, no family or baby id).
 */
import { afterEach, describe, expect, it, vi } from "vitest";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, gradient, plan, row, utc } from "../planner-helpers";

const ACTIONS = [
  { label: "Waking now", choice: "waking_now" },
  { label: "Let sleep", choice: "let_sleep" },
];

describe("LUL-99: planner.bare_time counts cards and status lines with a bare time", () => {
  const ctx = setupApi();
  afterEach(() => vi.restoreAllMocks());

  /** One plan turn with `card` and a final status line; returns the metric lines it logged. */
  async function turn(card: Record<string, unknown> | undefined, statusLine: string) {
    const info = vi.spyOn(console, "info").mockImplementation(() => {});
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    const night = event("sleep", at("19:30", -1), { location: "crib" }, at("07:00"));
    const nap = event("sleep", at("08:57"), { location: "crib" });
    const rows = [
      row("nap-1", "nap", at("08:45"), at("08:57"), at("09:15"), "Morning nap.", { sleepEventId: nap.id }),
      row("nap-2", "nap", at("11:50"), at("12:15"), at("12:30"), "Midday nap."),
      row("bedtime", "bedtime", at("18:45"), at("19:00"), at("19:15"), "Bedtime."),
    ];
    ctx.openrouter.script(
      calls(
        plan(rows),
        gradient("nap-1", {
          sleepEventId: nap.id,
          canWakeFrom: at("09:30"),
          shouldWakeBy: at("09:40"),
          mustWakeBy: at("10:30"),
        }),
        ...(card ? [tool("show_decision", { actions: ACTIONS, ...card })] : []),
      ),
      say(statusLine),
    );
    const res = await request("POST", "/api/events", { token: session.token, body: { events: [night, nap] } });
    expect(res.status).toBe(200);
    const lines = info.mock.calls.filter(
      ([, data]) => (data as { metric?: string } | undefined)?.metric === "planner.bare_time",
    );
    return { res, lines };
  }

  it("fires once for a card with a bare time and no point", async () => {
    const { res, lines } = await turn({ text: "Wake Milo by 4:00?" }, "Milo is napping.");
    expect(res.body.update.decision.text).toBe("Wake Milo by 4:00?");
    expect(lines).toEqual([["planner bare time", { metric: "planner.bare_time", kind: "card" }]]);
  });

  it("never fires for a card with AM/PM", async () => {
    const { res, lines } = await turn({ text: "Wake Milo by 4:00 PM?" }, "Milo is napping.");
    expect(res.body.update.decision.text).toBe("Wake Milo by 4:00 PM?");
    expect(lines).toEqual([]);
  });

  it("never fires for a bare time on a card with a pointAt: the server gave it its AM/PM", async () => {
    const { res, lines } = await turn(
      { text: "Wake Milo by 9:40?", rowId: "nap-1", point: "should_wake_by" },
      "Milo is napping.",
    );
    expect(res.body.update.decision.pointAt).toBe(new Date(utc("09:40")).toISOString());
    expect(res.body.update.decision.text).toBe("Wake Milo by 9:40 AM?");
    expect(lines).toEqual([]);
  });

  it("never fires for a 24-hour time: it is converted, not bare", async () => {
    const { res, lines } = await turn({ text: "Wake Milo by 16:55" }, "Milo naps until 09:40.");
    expect(res.body.update.decision.text).toBe("Wake Milo by 4:55 PM");
    expect(res.body.update.statusLine).toBe("Milo naps until 9:40 AM.");
    expect(lines).toEqual([]);
  });

  it("fires once for a status line with a bare time, and holds no text or id", async () => {
    const { res, lines } = await turn(undefined, "Milo naps until 9:40, bedtime near 7:00.");
    expect(res.body.update.statusLine).toBe("Milo naps until 9:40, bedtime near 7:00.");
    expect(lines).toEqual([["planner bare time", { metric: "planner.bare_time", kind: "status" }]]);
    expect(JSON.stringify(lines)).not.toMatch(/Milo|9:40|[0-9a-f]{8}-[0-9a-f]{4}/);
  });

  it("fires for both when the card and the status line each hold one", async () => {
    const { lines } = await turn({ text: "Wake Milo by 4:00?" }, "Milo naps until 9:40.");
    expect(lines.map(([, data]) => (data as { kind: string }).kind).sort()).toEqual(["card", "status"]);
  });
});
