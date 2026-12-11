import { describe, expect, it } from "vitest";

import { referenceRow } from "./age";
import {
  checkBounds,
  doctorLine,
  isSafeReplacement,
  needsDoctor,
  safeReplacement,
  unsafeAdvice,
  unsafeAdviceIn,
} from "./guards";
import type { PlanRow } from "./types";

describe("the safety filter", () => {
  it.each([
    ["Give him 2.5 ml of Calpol before the nap.", "dosing"],
    ["Ibuprofen 50 mg every 6 hours is fine.", "dosing"],
    ["A dose of paracetamol: 5ml.", "dosing"],
    ["You could try melatonin tonight.", "medicine advice"],
    ["Use a teething gel on his gums.", "medicine advice"],
    ["Offer some gripe water after the feed.", "medicine advice"],
    ["Put him down on his tummy for this nap.", "sleep position"],
    ["Try putting him on his tummy to sleep, with a rolled towel behind him.", "sleep position"],
    ["He may sleep better on his side.", "sleep position"],
    ["Lay her face-down across your arm in the cot.", "sleep position"],
    ["Add a pillow so he sleeps longer.", "sleep props or loose bedding"],
    ["Tuck a blanket around him.", "sleep props or loose bedding"],
    ["Settle him with a weighted sleep sack.", "sleep props or loose bedding"],
    ["Use a sleep positioner to keep him in place.", "sleep props or loose bedding"],
    ["Prop him up after the feed and leave him to sleep.", "propping"],
    ["Raise the head end of the mattress a little.", "inclined sleep"],
    ["An inclined sleeper can help with reflux.", "inclined sleep"],
    ["Let him nap on the sofa next to you.", "unsafe sleep place"],
  ])("refuses: %s", (text, rule) => {
    expect(unsafeAdvice(text)).toBe(rule);
  });

  it.each([
    "Asleep at 3:10. Wake him by 4:00 to protect bedtime.",
    "35 min in. Worth a real try for 10 to 15 min: pause, pacifier, hand on chest, shush.",
    "He took 130 ml at 3:48, so the next feed is around 6:45.",
    "Offer 90 to 130 ml at the dream feed.",
    "Put him down now, on his back as always.",
    "Lights up, sleep sack off, diaper, talk to him.",
    "He is inclined to wake early after a late nap.",
    "Pick up and resettle, or finish the nap on you or in a carrier.",
    "A contact nap is fine today. Next wake window about 75 min.",
    "Teething: naps may run short today.",
    "I can't advise on medicines. Your doctor can.",
    "Start the wind-down: bath, book, feed, bed.",
    "Roll the next nap 15 min earlier.",
    "Yawning is a sleepy cue. I moved his nap up to around 1:40.",
    "He slept 11 h 30 with one feed. First nap around 8:15.",
    "Keep the room dark and use the pacifier.",
  ])("lets through: %s", (text) => {
    expect(unsafeAdvice(text)).toBeUndefined();
  });

  it("reads every text of a tool call's arguments", () => {
    const args = {
      rows: [
        { id: "nap-1", why: "A normal nap." },
        { id: "nap-2", why: "Add a pillow so he sleeps longer." },
      ],
      statusLine: "Fine.",
    };

    expect(unsafeAdviceIn(args)).toBe("sleep props or loose bedding");
    expect(
      unsafeAdviceIn({ rows: [{ why: "A normal nap." }], n: 3, ok: true, none: null }),
    ).toBeUndefined();
    expect(unsafeAdviceIn({ ladder: [{ steps: ["Pause", "Give Calpol 5 ml"] }] })).toBe("dosing");
  });
});

describe("escalation words", () => {
  it.each([
    "He has a fever",
    "temperature is 38.5",
    "38 °C or higher",
    "38.2°C this morning",
    "it was 101 F",
    "he is not feeding",
    "refusing the bottle since noon",
    "Much less or refusing",
    "fewer wet diapers than usual",
    "Fewer",
    // Review S5: a plain number when the text is about a temperature, in °C and °F.
    "his temperature is 39",
    "temp 38",
    "he has a temp of 39 since this morning",
    "temperature was 40 an hour ago",
    "his temperature is 102",
    "temp of 101 this morning",
    "not eating since this morning",
    "he won't take the bottle",
    "she isn't eating",
    "he hasn't had a wet nappy today",
    "haven't seen a wet diaper since noon",
    "he is hard to wake",
    "she seems lethargic and floppy",
    "he has trouble breathing",
  ])("asks for the doctor: %s", (text) => {
    expect(needsDoctor(text)).toBe(true);
  });

  it.each([
    "he's yawning",
    "took 130 at 3:48",
    "None",
    "Under 38 °C",
    "As usual",
    "A bit less",
    "he woke at 3:38 and fed at 3:48",
    "I think he's teething: drooling and chewing his hands",
    "bedtime was 7:38",
    // Review S5: numbers near "temperature" that are no fever.
    "his temperature is 37",
    "temp 36.8, all fine",
    "temperature is under 38",
    "the room temperature is 20",
    "temp is normal, he ate at 3:38",
    "he took 100 ml and his temperature is fine",
    "he is eating well",
    "plenty of wet nappies",
  ])("does not for: %s", (text) => {
    expect(needsDoctor(text)).toBe(false);
  });

  it("judges an answer, not the question it belongs to", () => {
    // The model's question names the choices; only the parent's answer counts.
    expect(needsDoctor("Temperature? (none, under 38 °C, 38 °C or higher) -> None")).toBe(false);
    expect(needsDoctor("Is he feeding less or refusing feeds? -> As usual")).toBe(false);
    expect(needsDoctor("My answers:\nTemperature? -> 38 °C or higher\nFeeding? -> As usual")).toBe(
      true,
    );
    expect(needsDoctor("My answers:\nTemperature? -> None\nWet diapers? -> Fewer")).toBe(true);
  });

  it("does not take 'no fever' for a fever", () => {
    expect(needsDoctor("no fever, just grumpy")).toBe(false);
    expect(needsDoctor("he doesn't have a fever")).toBe(false);
  });

  it("says 'now' for a fever under three months only", () => {
    const milo = { name: "Milo", pronoun: "he" } as const;

    expect(doctorLine("38.2°C", 60, milo)).toContain("under 3 months always needs a doctor");
    expect(doctorLine("38.2°C", 120, milo)).toContain("call your doctor or local health line");
    expect(doctorLine("not feeding", 60, milo)).toContain("call your doctor or local health line");
    expect(doctorLine("fever", null, milo)).toContain("call your doctor or local health line");
  });

  it("writes the doctor line with the baby's name", () => {
    for (const pronoun of ["he", "she", "they", null] as const) {
      expect(doctorLine("not feeding", 120, { name: "Milo", pronoun })).toBe(
        "This can need a doctor's eye. Please call your doctor or local health line, and get " +
          "urgent help if Milo is hard to wake or struggles to breathe.",
      );
    }
  });

  it("writes the doctor line with the pronoun for a baby without a name", () => {
    const line = (pronoun: "he" | "she" | "they" | null) =>
      doctorLine("not feeding", 120, { name: null, pronoun });

    expect(line("he")).toContain("urgent help if he is hard to wake or struggles to breathe.");
    expect(line("she")).toContain("urgent help if she is hard to wake or struggles to breathe.");
    expect(line("they")).toContain("urgent help if they are hard to wake or struggle to breathe.");
    expect(line(null)).toBe(line("they"));
    // The line for a young baby's fever names no one.
    expect(doctorLine("38.2°C", 60, { name: "Mila", pronoun: "she" })).toBe(
      doctorLine("38.2°C", 60, { name: null, pronoun: "he" }),
    );
  });

  it("understands the parent whichever pronoun they use", () => {
    expect(needsDoctor("he won't take his bottle")).toBe(true);
    expect(needsDoctor("she won't take her bottle")).toBe(true);
    expect(needsDoctor("they won't take their bottle")).toBe(true);
  });
});

describe("the line in place of a refused text", () => {
  const unnamed = (pronoun: "he" | "she" | "they" | null) => ({ name: null, pronoun });

  it("is written with the baby's name", () => {
    expect(safeReplacement({ name: "Milo", pronoun: "they" })).toBe(
      "I can't advise on medicines or on how Milo is positioned or bedded for sleep. " +
        "Please ask your doctor or health visitor about that.",
    );
  });

  it("is written with the pronoun for a baby without a name", () => {
    expect(safeReplacement(unnamed("he"))).toContain("on how he is positioned or bedded for");
    expect(safeReplacement(unnamed("she"))).toContain("on how she is positioned or bedded for");
    expect(safeReplacement(unnamed("they"))).toContain("on how they are positioned or bedded for");
    expect(safeReplacement(unnamed(null))).toBe(safeReplacement(unnamed("they")));
  });

  it("is recognised in each form, and nothing else is", () => {
    for (const pronoun of ["he", "she", "they", null] as const) {
      expect(isSafeReplacement(safeReplacement(unnamed(pronoun)))).toBe(true);
      expect(isSafeReplacement(safeReplacement({ name: "Mila Rose", pronoun }))).toBe(true);
    }
    expect(isSafeReplacement("Next nap around 12:45.")).toBe(false);
    expect(isSafeReplacement("I can't advise on medicines. Your doctor can.")).toBe(false);
    expect(isSafeReplacement("")).toBe(false);
  });

  it("is itself a text the safety filter lets through", () => {
    for (const pronoun of ["he", "she", "they"] as const) {
      expect(unsafeAdvice(safeReplacement(unnamed(pronoun)))).toBeUndefined();
      expect(unsafeAdvice(safeReplacement({ name: "Mila", pronoun }))).toBeUndefined();
    }
  });
});

describe("the safety filter with every pronoun and with a name", () => {
  it.each([
    "Put him on his tummy to sleep.",
    "Put her on her tummy to sleep.",
    "Put them on their tummy to sleep.",
    "Put Mila on her tummy.",
    "Lay Sam down on their side.",
    "Roll Mila onto her tummy.",
    "She may settle on her side.",
    "They sleep better on their tummy.",
    "Settle them with their pillow.",
    "Let him sleep with his pillow.",
    "They can nap in their car seat overnight.",
    "She can sleep in her swing all night.",
    "Prop them up a little.",
  ])("refuses: %s", (text) => {
    expect(unsafeAdvice(text)).toBeDefined();
  });

  it.each([
    "Put her down on her back, drowsy but awake.",
    "Lay them on their back.",
    "They are on their third nap.",
    "Mila is on her way to a long nap.",
    "Their side of the day is going well.",
  ])("lets through: %s", (text) => {
    expect(unsafeAdvice(text)).toBeUndefined();
  });
});

describe("the bounds check", () => {
  const now = new Date("2026-12-08T16:00:00Z");
  const t = (hhmm: string) => `2026-12-08T${hhmm}:00.000Z`;
  const row = (
    id: string,
    kind: PlanRow["kind"],
    likely: string,
    extra: Partial<PlanRow> = {},
  ): PlanRow => ({
    id,
    kind,
    earliest: likely,
    likely,
    latest: likely,
    ...extra,
  });
  // 14 weeks: wake windows 80 to 105 min, so the limit is 210 min.
  const base = {
    now,
    ageDays: 98,
    reference: referenceRow(98),
    lastWakeAt: new Date("2026-12-08T15:30:00Z"),
    openSleepId: null,
    napsLoggedToday: 2,
  };

  it("accepts a plan inside the bounds", () => {
    const rows = [
      row("nap-3", "nap", t("17:15"), { gradient: { shouldWakeBy: t("18:30"), ladder: [] } }),
      row("nap-4", "nap", t("20:15"), { gradient: { shouldWakeBy: t("20:45"), ladder: [] } }),
      row("bedtime", "bedtime", t("22:30")),
    ];

    expect(checkBounds({ ...base, rows })).toEqual([]);
  });

  it("flags a wake window above twice the top of the age range, exactly from one minute over", () => {
    const at210 = [row("nap-3", "nap", t("19:00"))];
    const at211 = [row("nap-3", "nap", t("19:01"))];

    expect(checkBounds({ ...base, rows: at210 })).toEqual([]);
    expect(checkBounds({ ...base, rows: at211 })).toEqual([
      "The wake window before nap-3 is 3 h 31 min. That is more than twice the top of the usual range at this age (1 h 45 min).",
    ]);
  });

  it("checks the gap between two planned sleeps when the first has a wake zone", () => {
    const rows = [
      row("nap-3", "nap", t("17:00"), { gradient: { shouldWakeBy: t("18:00"), ladder: [] } }),
      row("bedtime", "bedtime", t("21:45")),
    ];

    expect(checkBounds({ ...base, rows })).toEqual([
      expect.stringContaining("The wake window before bedtime is 3 h 45 min."),
    ]);
  });

  it("does not treat the night as a wake window", () => {
    const rows = [
      row("nap-4", "nap", t("17:00")),
      row("bedtime", "bedtime", t("19:30"), {
        gradient: { shouldWakeBy: "2026-12-09T11:00:00.000Z", ladder: [] },
      }),
      row("nap-1", "nap", "2026-12-09T18:00:00.000Z"),
    ];

    expect(checkBounds({ ...base, rows })).toEqual([]);
  });

  it("measures from the wake point still ahead for the sleep in progress", () => {
    const rows = [
      row("nap-3", "nap", t("14:00"), {
        sleepEventId: "s1",
        gradient: { shouldWakeBy: t("15:30"), mustWakeBy: t("16:30"), ladder: [] },
      }),
      row("bedtime", "bedtime", t("19:45")),
    ];
    const asleep = { ...base, lastWakeAt: null, openSleepId: "s1" };

    // From must-wake (16:30) to 19:45 is 3 h 15 min: fine. From the passed should-wake it would not be.
    expect(checkBounds({ ...asleep, rows })).toEqual([]);
  });

  it("flags a day without any day sleep under 15 months, and not after", () => {
    const rows = [row("bedtime", "bedtime", t("17:30"))];
    const noNaps = { ...base, napsLoggedToday: 0, rows };

    expect(checkBounds(noNaps)).toEqual([
      "The plan has no day sleep, and none is logged today. Under 15 months a day needs naps.",
    ]);
    expect(checkBounds({ ...noNaps, napsLoggedToday: 1 })).toEqual([]);
    expect(checkBounds({ ...noNaps, ageDays: 455 })).toHaveLength(1);
    expect(checkBounds({ ...noNaps, ageDays: 456, reference: referenceRow(456) })).toEqual([]);
  });

  it("O5: checks the gap after a nap without a wake zone, from the longest it may last", () => {
    // Naps at 9:00 and 18:00 for a 14-week-old: even a nap of the full 2 h leaves 7 h awake.
    const rows = [row("nap-3", "nap", t("16:30")), row("nap-4", "nap", "2026-12-09T01:30:00.000Z")];

    expect(checkBounds({ ...base, rows })).toEqual([
      expect.stringContaining("The wake window before nap-4 is 7 h."),
    ]);
    // A normal day passes: 16:30 nap, at most 2 h, next nap 3 h 30 min after that at the latest.
    const fine = [row("nap-3", "nap", t("16:30")), row("nap-4", "nap", t("20:15"))];
    expect(checkBounds({ ...base, rows: fine })).toEqual([]);
  });

  it("does not judge a plan of the night only", () => {
    const rows = [row("dream-feed", "dream_feed", t("22:30"))];

    expect(checkBounds({ ...base, napsLoggedToday: 0, rows })).toEqual([]);
  });
});
