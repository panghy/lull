import { describe, expect, it } from "vitest";

import { bodyInHourCycle, hourCycleOf, LULL_HOUR_CYCLE_HEADER, updateInHourCycle } from "./hour-cycle";
import { cardTimes } from "./planner/decision-card";

describe("LUL-75 hourCycleOf (X-Lull-Hour-Cycle)", () => {
  it("is the header the app sends", () => {
    expect(LULL_HOUR_CYCLE_HEADER).toBe("x-lull-hour-cycle");
  });

  it.each([
    [null, "h12"],
    [undefined, "h12"],
    ["", "h12"],
    ["h12", "h12"],
    ["h23", "h23"],
    [" H23 ", "h23"],
    ["h24", "h23"],
    ["h11", "h12"],
    ["24", "h12"],
    ["nonsense", "h12"],
  ] as const)("%s → %s (12-hour when nothing usable is sent: older apps)", (value, cycle) => {
    expect(hourCycleOf(value)).toBe(cycle);
  });

  it("reads it from a request", () => {
    const request = new Request("https://lull.test/api/plan", { headers: { "X-Lull-Hour-Cycle": "h23" } });
    expect(hourCycleOf(request.headers.get(LULL_HOUR_CYCLE_HEADER))).toBe("h23");
  });
});

describe("LUL-75 updateInHourCycle", () => {
  const update = {
    plan: { id: "p", rows: [{ id: "nap-1", why: "Nap at 4:55 PM." }] },
    statusLine: "Next nap around **1:40 PM**, bedtime ~7:00 PM.",
    decision: {
      id: "nap-1:should_wake_by",
      text: "Wake Milo by 4:55 PM so bedtime stays near «7:05 PM».",
      actions: [{ id: "a", label: "Waking now", choice: "waking_now" }],
      pointAt: "2026-12-08T21:55:00.000Z",
    },
    activeStatuses: [],
  };

  it("leaves a 12-hour response as it is", () => {
    expect(updateInHourCycle(update, "h12")).toEqual(update);
  });

  it("writes the status line and the card in 24-hour time, keeping the marks", () => {
    const out = updateInHourCycle(update, "h23");
    expect(out.statusLine).toBe("Next nap around **13:40**, bedtime ~19:00.");
    expect(out.decision?.text).toBe("Wake Milo by 16:55 so bedtime stays near «19:05».");
  });

  it("leaves everything else (plan rows, pointAt, actions) and does not change its input", () => {
    const copy = structuredClone(update);
    const out = updateInHourCycle(update, "h23");
    expect(update).toEqual(copy);
    expect(out.plan).toEqual(update.plan);
    expect(out.decision?.pointAt).toBe(update.decision.pointAt);
    expect(out.decision?.actions).toEqual(update.decision.actions);
  });

  it("keeps an explicit null status line, and a bare time with no AM/PM", () => {
    expect(updateInHourCycle({ statusLine: null }, "h23")).toEqual({ statusLine: null });
    expect(updateInHourCycle({ statusLine: "Nap around 1:40." }, "h23")).toEqual({
      statusLine: "Nap around 1:40.",
    });
  });
});

describe("LUL-75 bodyInHourCycle", () => {
  it("rewrites the `update` of a response and nothing else", () => {
    const body = {
      events: [{ id: "e", type: "note", payload: { text: "Woke at 4:55 PM" } }],
      messages: [{ text: "He can sleep until 4:55 PM." }],
      update: { statusLine: "Bedtime ~7:00 PM." },
    };
    const out = bodyInHourCycle(body, "h23");
    expect(out.update.statusLine).toBe("Bedtime ~19:00.");
    expect(out.events).toEqual(body.events);
    expect(out.messages).toEqual(body.messages);
  });

  it("passes a body with no update through", () => {
    const body = { events: [], hasMore: true };
    expect(bodyInHourCycle(body, "h23")).toEqual(body);
    expect(bodyInHourCycle(body, "h12")).toBe(body);
  });
});

describe("LUL-75 review: the status line with a shared AM/PM", () => {
  it.each([
    ["Nap 10:30-11:00 PM.", "Nap 22:30-23:00."],
    ["Nap 1:30–2:00 PM, then bedtime.", "Nap 13:30–14:00, then bedtime."],
    ["Wake between 4:30 and 5:00 PM.", "Wake between 16:30 and 17:00."],
    ["Nap 11:30-12:15 PM.", "Nap 11:30-12:15."],
    ["Nap 4:30 to 5 PM.", "Nap 16:30 to 17:00."],
    ["Bedtime around 7 PM.", "Bedtime around 19:00."],
    ["Nap **10:30**-**11:00 PM**.", "Nap **22:30**-**23:00**."],
  ])("%s", (line, h23) => {
    // As updateJson stores it (12-hour, no reference), then as the response writes it.
    const stored = cardTimes(line, "America/New_York");
    expect(stored).toBe(line);
    expect(updateInHourCycle({ statusLine: stored }, "h12").statusLine).toBe(line);
    expect(updateInHourCycle({ statusLine: stored }, "h23").statusLine).toBe(h23);
  });
});
