import { describe, expect, it } from "vitest";

import {
  bodyInHourCycle,
  hourCycleOf,
  LULL_HOUR_CYCLE_HEADER,
  receiptInHourCycle,
  replyInHourCycle,
  updateInHourCycle,
} from "./hour-cycle";
import { clock12, clock24 } from "./time";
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

describe("LUL-93 receiptInHourCycle: a stored 24-hour receipt in the app's hour cycle", () => {
  it.each([
    // stored (24-hour), 12-hour, 24-hour
    // A single time: its AM/PM.
    ["Logged sleep from 14:10", "Logged sleep from 2:10 PM", "Logged sleep from 14:10"],
    ["Logged sleep from 09:05", "Logged sleep from 9:05 AM", "Logged sleep from 09:05"],
    ["Logged bottle 130 ml at 15:48", "Logged bottle 130 ml at 3:48 PM", "Logged bottle 130 ml at 15:48"],
    ["Logged bottle 4 oz at 07:00", "Logged bottle 4 oz at 7:00 AM", "Logged bottle 4 oz at 07:00"],
    ["Logged bottle 120 ml at 23:59", "Logged bottle 120 ml at 11:59 PM", "Logged bottle 120 ml at 23:59"],
    // Noon and midnight: 12:xx PM and 12:xx AM.
    ["Logged breast feed at 12:00", "Logged breast feed at 12:00 PM", "Logged breast feed at 12:00"],
    ["Logged wet diaper at 12:59", "Logged wet diaper at 12:59 PM", "Logged wet diaper at 12:59"],
    ["Deleted wet diaper at 00:00", "Deleted wet diaper at 12:00 AM", "Deleted wet diaper at 00:00"],
    ["Deleted wet diaper at 00:30", "Deleted wet diaper at 12:30 AM", "Deleted wet diaper at 00:30"],
    ["Logged wet diaper at 11:59", "Logged wet diaper at 11:59 AM", "Logged wet diaper at 11:59"],
    ["Logged wet diaper at 13:00", "Logged wet diaper at 1:00 PM", "Logged wet diaper at 13:00"],
    // A range in one half of the day: the AM/PM once, at its end.
    ["Logged nap 14:10–15:05", "Logged nap 2:10–3:05 PM", "Logged nap 14:10–15:05"],
    ["Logged nap 09:00–10:00", "Logged nap 9:00–10:00 AM", "Logged nap 09:00–10:00"],
    ["Logged nap 12:10–12:50", "Logged nap 12:10–12:50 PM", "Logged nap 12:10–12:50"],
    ["Logged breast feed 00:10–00:40", "Logged breast feed 12:10–12:40 AM", "Logged breast feed 00:10–00:40"],
    ["Logged nap 12:40–13:30", "Logged nap 12:40–1:30 PM", "Logged nap 12:40–13:30"],
    ["Logged breast feed 00:50–01:10", "Logged breast feed 12:50–1:10 AM", "Logged breast feed 00:50–01:10"],
    // A range across noon or midnight: both.
    ["Logged nap 11:40–12:20", "Logged nap 11:40 AM–12:20 PM", "Logged nap 11:40–12:20"],
    ["Logged nap 11:59–12:00", "Logged nap 11:59 AM–12:00 PM", "Logged nap 11:59–12:00"],
    ["Logged breast feed 23:50–00:20", "Logged breast feed 11:50 PM–12:20 AM", "Logged breast feed 23:50–00:20"],
    ["Logged night sleep 19:30–07:00", "Logged night sleep 7:30 PM–7:00 AM", "Logged night sleep 19:30–07:00"],
    // Both ends in one half of the day, but the end's clock is not after the start's: the range
    // runs past a noon and a midnight, so each end says its own.
    ["Logged night sleep 23:00–13:00", "Logged night sleep 11:00 PM–1:00 PM", "Logged night sleep 23:00–13:00"],
    ["Logged nap 14:30–12:10", "Logged nap 2:30 PM–12:10 PM", "Logged nap 14:30–12:10"],
    ["Logged night sleep 01:00–00:30", "Logged night sleep 1:00 AM–12:30 AM", "Logged night sleep 01:00–00:30"],
    ["Logged night sleep 09:00–08:59", "Logged night sleep 9:00 AM–8:59 AM", "Logged night sleep 09:00–08:59"],
    // An edit: each of its two values on its own.
    [
      "Changed nap 14:10–15:05 (was nap 14:10–14:50)",
      "Changed nap 2:10–3:05 PM (was nap 2:10–2:50 PM)",
      "Changed nap 14:10–15:05 (was nap 14:10–14:50)",
    ],
    [
      "Changed nap 11:40–12:20 (was nap 11:40–11:55)",
      "Changed nap 11:40 AM–12:20 PM (was nap 11:40–11:55 AM)",
      "Changed nap 11:40–12:20 (was nap 11:40–11:55)",
    ],
    [
      "Changed bottle 130 ml at 13:05 (was bottle 120 ml at 13:05)",
      "Changed bottle 130 ml at 1:05 PM (was bottle 120 ml at 1:05 PM)",
      "Changed bottle 130 ml at 13:05 (was bottle 120 ml at 13:05)",
    ],
    // No time, and numbers that are not times.
    ["Logged teething status", "Logged teething status", "Logged teething status"],
    ["Logged bottle 120 ml", "Logged bottle 120 ml", "Logged bottle 120 ml"],
  ])("%s", (stored, h12, h23) => {
    expect(receiptInHourCycle(stored, undefined)).toBe(h12);
    expect(receiptInHourCycle(stored, "h12")).toBe(h12);
    expect(receiptInHourCycle(stored, "h23")).toBe(h23);
  });

  it("writes every minute of the day in 12-hour time: the old clock, and its AM/PM", () => {
    const zone = "America/New_York";
    for (let minute = 0; minute < 1440; minute += 1) {
      const at = new Date(Date.parse("2026-12-08T05:00:00Z") + minute * 60_000);
      const stored = clock24(at, zone);
      expect(stored).toMatch(/^([01]\d|2[0-3]):[0-5]\d$/);
      const half = minute < 720 ? "AM" : "PM";
      expect(receiptInHourCycle(`at ${stored}`, "h12")).toBe(`at ${clock12(at, zone)} ${half}`);
      expect(receiptInHourCycle(`at ${stored}`, "h23")).toBe(`at ${stored}`);
    }
  });
});

// No dates here: the texts are rewritten as written, with no clock, zone or locale behind them.
describe("LUL-120 replyInHourCycle (the model's chat reply in the app's cycle)", () => {
  const BUG = "I moved the dream feed at 22:49 and the next feed is around 3:45 AM.";

  it("h12: a 24-hour time gets AM/PM", () => {
    expect(replyInHourCycle("The dream feed was at 22:49.", "h12")).toBe(
      "The dream feed was at 10:49 PM.",
    );
    expect(replyInHourCycle("Up at 07:05, nap at 13:10.", "h12")).toBe(
      "Up at 7:05 AM, nap at 1:10 PM.",
    );
  });

  it("h23: a time with AM/PM is 24-hour, as on a card (LUL-75)", () => {
    expect(replyInHourCycle("Next feed around 3:45 AM.", "h23")).toBe("Next feed around 03:45.");
    expect(replyInHourCycle("Bedtime is 7:30 p.m. tonight", "h23")).toBe("Bedtime is 19:30 tonight");
    expect(replyInHourCycle("Nap 10:30-11:15 AM, bed by 7 PM.", "h23")).toBe(
      "Nap 10:30-11:15, bed by 19:00.",
    );
  });

  it("the mixed sentence of the bug reads in one style", () => {
    expect(replyInHourCycle(BUG, "h12")).toBe(
      "I moved the dream feed at 10:49 PM and the next feed is around 3:45 AM.",
    );
    expect(replyInHourCycle(BUG, "h23")).toBe(
      "I moved the dream feed at 22:49 and the next feed is around 03:45.",
    );
  });

  it("no cycle (a turn that is not a chat request): as written", () => {
    expect(replyInHourCycle(BUG, undefined)).toBe(BUG);
  });

  it("leaves a bare time that could be either side of noon alone (LUL-99)", () => {
    for (const cycle of ["h12", "h23"] as const) {
      expect(replyInHourCycle("Next nap is around 4:15. Watch from 4:00.", cycle)).toBe(
        "Next nap is around 4:15. Watch from 4:00.",
      );
      expect(replyInHourCycle("Lunch at 12:10?", cycle)).toBe("Lunch at 12:10?");
    }
  });

  it.each([
    "She slept 2:30 h in total.",
    "A 13:30 h night, then 0:45 awake.",
    "That was 14:20 hours of sleep and a 16:05 min feed.",
    "Mix it 1:2, or a 3:1 ratio.",
    "They won 3:2, then 21:9.",
    "See https://lull.test/help?t=22:49 and https://lull.test:8080/a/22:49.",
    "Run `sleep 22:49` to try it.",
    "The timer shows 1:30:00 and 22:49:10.",
    "Version 2.22:49x and ID#22:49.",
    "About 120 ml, 3 naps, 2 feeds, day 14.",
  ])("leaves what is not a time alone: %s", (text) => {
    expect(replyInHourCycle(text, "h12")).toBe(text);
    expect(replyInHourCycle(text, "h23")).toBe(text);
  });

  it("is already in the cycle: the same text again", () => {
    const h12 = replyInHourCycle(BUG, "h12");
    const h23 = replyInHourCycle(BUG, "h23");
    expect(replyInHourCycle(h12, "h12")).toBe(h12);
    expect(replyInHourCycle(h23, "h23")).toBe(h23);
  });

  // Review of LUL-120, round 2: these read right for both readers because the reply is saved as
  // the model wrote it (`runTurn`) and each reader's text is made from that (`rowJson`).
  it.each([
    ["Nap ends at 11:00 AM.", "Nap ends at 11:00 AM.", "Nap ends at 11:00."],
    ["Lunch at 12:15 PM.", "Lunch at 12:15 PM.", "Lunch at 12:15."],
    ["Nap 11:30-12:15 PM.", "Nap 11:30-12:15 PM.", "Nap 11:30-12:15."],
    ["Feed at 12:00 PM.", "Feed at 12:00 PM.", "Feed at 12:00."],
    ["nap 9:30 to 11:00 AM", "nap 9:30 to 11:00 AM", "nap 09:30 to 11:00"],
    [
      "wake 7:00 AM, nap 9:30 to 11:00 AM, bed 19:00",
      "wake 7:00 AM, nap 9:30 to 11:00 AM, bed 7:00 PM",
      "wake 07:00, nap 09:30 to 11:00, bed 19:00",
    ],
    [
      "Midnight feed 12:05 AM, then 00:40.",
      "Midnight feed 12:05 AM, then 12:40 AM.",
      "Midnight feed 00:05, then 00:40.",
    ],
    [
      "Bed by 7 PM, up at 10 a.m., nap from 9 to 10:30 AM.",
      "Bed by 7 PM, up at 10 a.m., nap from 9 to 10:30 AM.",
      "Bed by 19:00, up at 10:00, nap from 09:00 to 10:30.",
    ],
  ])("from the model's own text: %s", (written, h12, h23) => {
    expect(replyInHourCycle(written, "h12")).toBe(h12);
    expect(replyInHourCycle(written, "h23")).toBe(h23);
  });

  // Review of LUL-120, round 3: a bare start of a range whose end is written 24-hour ("19:30",
  // "07:00") is 24-hour too. Read as a bare time it kept no AM/PM beside an end that got one.
  it.each([
    ["Awake from 7:00 to 19:30.", "Awake from 7:00 AM to 7:30 PM.", "Awake from 07:00 to 19:30."],
    ["Day 7:30–19:30", "Day 7:30 AM–7:30 PM", "Day 07:30–19:30"],
    ["feeds at 7:00 and 19:00", "feeds at 7:00 AM and 7:00 PM", "feeds at 07:00 and 19:00"],
    ["between 6:30 and 18:45", "between 6:30 AM and 6:45 PM", "between 06:30 and 18:45"],
    ["10:30 to 23:00", "10:30 AM to 11:00 PM", "10:30 to 23:00"],
    ["slept 1:30 until 23:15", "slept 1:30 AM until 11:15 PM", "slept 01:30 until 23:15"],
    ["Nap 9:15 through 13:05.", "Nap 9:15 AM through 1:05 PM.", "Nap 09:15 through 13:05."],
    ["Lunch 12:15 to 13:00.", "Lunch 12:15 PM to 1:00 PM.", "Lunch 12:15 to 13:00."],
    ["Up 5:45 - 07:00.", "Up 5:45 AM - 7:00 AM.", "Up 05:45 - 07:00."],
    ["Nap **9:15**–**13:05**", "Nap **9:15 AM**–**1:05 PM**", "Nap **09:15**–**13:05**"],
    // A range word at the end of a line still joins the two times.
    ["Awake from 7:00 to\n19:30.", "Awake from 7:00 AM to\n7:30 PM.", "Awake from 07:00 to\n19:30."],
  ])("a bare start of a range with a 24-hour end is 24-hour: %s", (written, h12, h23) => {
    expect(replyInHourCycle(written, "h12")).toBe(h12);
    expect(replyInHourCycle(written, "h23")).toBe(h23);
  });

  it("a dash at the start of the next line is a list mark, not a range: the time before stays bare", () => {
    const text = "at 4:15\n- 13:00 lunch";
    expect(replyInHourCycle(text, "h12")).toBe("at 4:15\n- 1:00 PM lunch");
    expect(replyInHourCycle(text, "h23")).toBe(text);
  });

  it("a bare start joined to an end with AM/PM keeps the rule of LUL-99: it shares the half", () => {
    expect(replyInHourCycle("nap 9:30 to 11:00 AM", "h12")).toBe("nap 9:30 to 11:00 AM");
    expect(replyInHourCycle("Nap 10:30-11:00 PM.", "h23")).toBe("Nap 22:30-23:00.");
    expect(replyInHourCycle("Nap 11:30-12:15 PM.", "h23")).toBe("Nap 11:30-12:15.");
  });

  it.each([
    "Nap 4:00-4:30, then 5:15 to 6:00.",
    "At 4:15, and 13:00 for lunch.",
    "Around 4:15. 13:00 is lunch.",
    "Run `7:00 to 19:30` to try it.",
  ])("no range with a 24-hour end: a bare time stays bare: %s", (text) => {
    expect(replyInHourCycle(text, "h23")).toBe(text);
    expect(replyInHourCycle(text, "h12").replace(/1:00 PM/, "13:00")).toBe(text);
  });

  it("inline code is left alone; a fenced block is rewritten like the text around it", () => {
    const text = "Run `sleep 22:49`.\n```\nnap 22:49\n```";
    expect(replyInHourCycle(text, "h12")).toBe("Run `sleep 22:49`.\n```\nnap 10:49 PM\n```");
  });

  it.each([
    ["at 4:15\n- 1:00 PM lunch", "at 4:15\n- 1:00 PM lunch", "at 4:15\n- 13:00 lunch"],
    ["at 4:15\n  - 1:00 PM lunch", "at 4:15\n  - 1:00 PM lunch", "at 4:15\n  - 13:00 lunch"],
    ["at 4:15\n• 1:00 PM lunch", "at 4:15\n• 1:00 PM lunch", "at 4:15\n• 13:00 lunch"],
    ["at 4:15\n  • 1:00 PM lunch", "at 4:15\n  • 1:00 PM lunch", "at 4:15\n  • 13:00 lunch"],
    ["at 4:15\n* 1:00 PM lunch", "at 4:15\n* 1:00 PM lunch", "at 4:15\n* 13:00 lunch"],
    ["at 4:15\n  * 1:00 PM lunch", "at 4:15\n  * 1:00 PM lunch", "at 4:15\n  * 13:00 lunch"],
    ["at 4:15\n  - 13:00 lunch", "at 4:15\n  - 1:00 PM lunch", "at 4:15\n  - 13:00 lunch"],
    ["at 4:15\n• 13:00 lunch", "at 4:15\n• 1:00 PM lunch", "at 4:15\n• 13:00 lunch"],
    ["at 4:15\n  * 13:00 lunch", "at 4:15\n  * 1:00 PM lunch", "at 4:15\n  * 13:00 lunch"],
    ["at 4:15\r\n- 13:00 lunch", "at 4:15\r\n- 1:00 PM lunch", "at 4:15\r\n- 13:00 lunch"],
    ["7:00 to\n7:30 PM", "7:00 to\n7:30 PM", "19:00 to\n19:30"],
    ["7:00–7:30 PM", "7:00–7:30 PM", "19:00–19:30"],
    ["7:00-7:30 PM", "7:00-7:30 PM", "19:00-19:30"],
    ["at 4:15 AM\n- 1:00 PM lunch", "at 4:15 AM\n- 1:00 PM lunch", "at 04:15\n- 13:00 lunch"],
  ])("LUL-128: chat reply shares the same list-line range rule: %j", (written, h12, h23) => {
    expect(replyInHourCycle(written, "h12")).toBe(h12);
    expect(replyInHourCycle(written, "h23")).toBe(h23);
  });
});

