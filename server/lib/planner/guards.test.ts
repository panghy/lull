import { describe, expect, it } from "vitest";

import { EVENT_SOURCES, EVENT_TYPES, PAYLOAD_SCHEMAS } from "../events/validation";
import { NUDGE_KINDS } from "../nudges/kinds";
import { describeEvent } from "../tools/handlers";
import {
  DECISION_CHOICES,
  GRADIENT_POINTS,
  LADDER_EFFORTS,
  PLAN_ROW_KINDS,
  TOOL_NAMES,
} from "../tools/schemas";

import { babyAge, referenceRow } from "./age";
import { eventForModel } from "./context";
import {
  BOUNDS_PROBLEM_WORDS,
  boundsErrorText,
  checkBounds,
  checkedCallIndex,
  decisionActionLabel,
  decisionPhrase,
  doctorLine,
  dropPostBedtimeFeeds,
  findInternalLeak,
  FLAGGED_PLAN_NOTE,
  GUARD_MESSAGE_MARKERS,
  inspectBounds,
  isSafeReplacement,
  likelyUnloggedSleep,
  needsDoctor,
  needsParentSupport,
  parentSupportLine,
  safeReplacement,
  stripInternalLeaks,
  unsafeAdvice,
  unsafeAdviceIn,
} from "./guards";
import { fillNewbornFeeds, newbornFeedGaps, newbornFeedPlan } from "./newborn-feeds";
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

  it.each([
    "refusing the bottle",
    "he is refusing his bottle",
    "she keeps refusing her bottle",
    "refuses their feeds",
    "refused her milk twice",
  ])("takes %j as not feeding", (text) => {
    expect(needsDoctor(text)).toBe(true);
  });
});

describe("the line in place of a refused text", () => {
  const unnamed = (pronoun: "he" | "she" | "they" | null) => ({ name: null, pronoun });

  it("is written with the baby's name", () => {
    expect(safeReplacement({ name: "Milo", pronoun: "they" })).toBe(
      "I can't advise on medicines, feeding safety, or how Milo is positioned or bedded for sleep. " +
        "Please ask your pediatrician about that.",
    );
    expect(safeReplacement({ name: "Milo", pronoun: "they" })).toContain("pediatrician");
    expect(safeReplacement({ name: "Milo", pronoun: "they" })).not.toContain("health visitor");
  });

  it("is written with the pronoun for a baby without a name", () => {
    expect(safeReplacement(unnamed("he"))).toContain("or how he is positioned or bedded for");
    expect(safeReplacement(unnamed("she"))).toContain("or how she is positioned or bedded for");
    expect(safeReplacement(unnamed("they"))).toContain("or how they are positioned or bedded for");
    expect(safeReplacement(unnamed(null))).toBe(safeReplacement(unnamed("they")));
  });

  it("is recognised in each form, and nothing else is", () => {
    for (const pronoun of ["he", "she", "they", null] as const) {
      expect(isSafeReplacement(safeReplacement(unnamed(pronoun)))).toBe(true);
      expect(isSafeReplacement(safeReplacement({ name: "Mila Rose", pronoun }))).toBe(true);
    }
    expect(isSafeReplacement("Next nap around 12:45.")).toBe(false);
    expect(isSafeReplacement("I can't advise on medicines. Your doctor can.")).toBe(false);
    // The model's own words may start like the line; the line is more than its start.
    expect(
      isSafeReplacement(
        "I can't advise on medicines or on how much to give. A pharmacist can tell you about " +
          "doses and timing, and your doctor about anything that worries you tonight.",
      ),
    ).toBe(false);
    expect(isSafeReplacement("")).toBe(false);
  });

  it("is itself a text the safety filter lets through", () => {
    for (const pronoun of ["he", "she", "they"] as const) {
      expect(unsafeAdvice(safeReplacement(unnamed(pronoun)))).toBeUndefined();
      expect(unsafeAdvice(safeReplacement({ name: "Mila", pronoun }))).toBeUndefined();
    }
  });
});

describe("the safety filter with every pronoun", () => {
  it.each([
    "Put him on his tummy to sleep.",
    "Put her on her tummy to sleep.",
    "Put them on their tummy to sleep.",
    "Lay her face-down for a moment.",
    "Place him prone on the mattress.",
    "Lay her down on the tummy.",
    "Roll her onto her tummy.",
    "Turn them gently onto their side.",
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
    "Their side of the day is going well.",
    // A hand on the tummy is a settling step, not a sleep position.
    "Place a hand on her tummy and shush.",
    "Put a hand on his belly, pause, then pacifier.",
    "Lay a hand on their tummy for a minute.",
    "Put the bottle on her side table.",
    // Rolling back is what safe sleep asks for.
    "Put her down drowsy; if she rolls onto her side, roll her back.",
    "Put her down; if she rolls onto her side, roll her back.",
    "Put him down, and if he rolls onto his tummy, turn him back.",
  ])("lets through: %s", (text) => {
    expect(unsafeAdvice(text)).toBeUndefined();
    expect(unsafeAdvice(text, "Mila")).toBeUndefined();
  });
});

describe("the safety filter with the baby's name", () => {
  it.each([
    ["Mila", "Put Mila on her tummy."],
    ["Mila", "Lay Mila face-down for a moment."],
    ["Sam", "Place Sam prone on the mattress."],
    ["Mila", "Lay Mila down on the tummy."],
    ["Sam", "Lay Sam down on their side."],
    ["Mila", "Roll Mila onto her tummy."],
    ["Mila", "Put Mila on Mila's tummy."],
    ["Mila", "Put Mila on Mila’s tummy."],
    ["Mila", "Mila can sleep on Mila's side."],
    ["Mila", "Mila can sleep with Mila's pillow."],
    ["Sam", "Let Sam nap in Sam's car seat overnight."],
    ["James", "James can sleep with James' pillow."],
    ["Mila", "Prop Mila up a little."],
    // Whatever the name is made of.
    ["Zoë", "Lay Zoë face-down."],
    ["Mary Jane", "Place Mary Jane prone."],
    // Two spaces, or a space that does not break, between the words of the name.
    ["Mary Jane", "Place Mary  Jane prone."],
    ["Mary Jane", "Place Mary\u00a0Jane prone."],
    ["A.J.", "Lay A.J. prone for this nap"],
    ["  Mila ", "Lay Mila face-down."],
  ])("for %s refuses: %s", (name, text) => {
    expect(unsafeAdvice(text, name)).toBeDefined();
  });

  it.each([
    ["Mila", "Put Mila down on her back, drowsy but awake."],
    ["Mila", "Mila is on her way to a long nap."],
    ["Mila", "Place a hand on Mila's tummy and shush."],
    ["Mila", "Put a hand on her tummy while Mila settles."],
    ["Mila", "Put Mila down drowsy; if she rolls onto her side, roll her back."],
    ["Mila", "Put Mila down; if she rolls onto her side, roll Mila back."],
    ["Mila", "Put the bottle on Mila's side table."],
    ["Mila", "Wake Mila by 4:00 to protect bedtime."],
    // A name is a word of its own: Sam is not in "same", Ella is not in "umbrella".
    ["Sam", "Lay the same blanket prone to slipping aside."],
    ["Ella", "Put the umbrella prone on the shelf by the door."],
    // Rolling is the baby's own doing here, in another clause than "put".
    ["Mila", "Put it away, and if Mila rolls onto her tummy, roll Mila back."],
    // One letter is not a name the filter can look for.
    ["A", "Put a toy away; a nap on the side of the day is fine."],
  ])("for %s lets through: %s", (name, text) => {
    expect(unsafeAdvice(text, name)).toBeUndefined();
  });

  it.each([
    // A baby called Will or May: the everyday words are not the baby.
    ["Will", "Put the toys away; she will sleep better, prone to waking as she is."],
    ["Will", "Lay the blanket aside and it will be fine on the side."],
    ["May", "Put the monitor on; you may see a roll, face-down for a moment."],
    ["Art", "Place the art prone on the shelf."],
    ["WILL", "Put the toys away; she will sleep better, prone to waking as she is."],
  ])("for %s does not take the everyday word for the name: %s", (name, text) => {
    expect(unsafeAdvice(text, name)).toBeUndefined();
  });

  it.each([
    ["Will", "Lay Will face-down for a moment."],
    ["May", "Place May prone on the mattress."],
    // A name the parent typed without a capital is found as typed, and with its capital.
    ["mila", "Lay mila face-down."],
    ["mila", "Lay Mila face-down."],
    // A name typed in capitals is also found the way it is usually written (review of #25, O4).
    ["MILA", "Lay MILA face-down."],
    ["MILA", "Lay Mila face-down."],
    ["MARY JANE", "Place Mary Jane prone."],
    ["İPEK", "Lay İpek face-down."],
    // Names whose capital is not a plain letter away.
    ["İpek", "Lay İpek face-down."],
    ["İpek", "İpek can sleep with İpek's pillow."],
    ["Åsa", "Place Åsa prone."],
    ["Νίκος", "Lay Νίκος face-down."],
    ["Strauß", "Lay Strauß prone."],
    // The same letters written with a separate accent.
    ["Zoë", "Lay Zoe\u0308 face-down."],
    ["Zoe\u0308", "Lay Zoë face-down."],
  ])("for %s refuses: %s", (name, text) => {
    expect(unsafeAdvice(text, name)).toBeDefined();
  });

  it("reads the rules for one name after another without mixing them up", () => {
    expect(unsafeAdvice("Lay Mila face-down.", "Mila")).toBeDefined();
    expect(unsafeAdvice("Lay Mila face-down.", "Sam")).toBeUndefined();
    expect(unsafeAdvice("Lay Mila face-down.", "Mila")).toBeDefined();
  });

  it("reads the texts of a tool call with the name too", () => {
    const rows = { rows: [{ id: "nap-2", why: "Lay Mila prone for this nap." }] };

    expect(unsafeAdviceIn(rows, "Mila")).toBe("sleep position");
    expect(unsafeAdviceIn({ rows: [{ why: "Mila naps at 12:45." }] }, "Mila")).toBeUndefined();
  });
});

describe("internal identifiers in parent-facing text", () => {
  const UUID = "123e4567-e89b-12d3-a456-426614174000";

  it.each([
    [`Updated ${UUID}.`, UUID],
    ["Check sleepId before putting down.", "sleepId"],
    ["The promptId is open.", "promptId"],
    ["Removed eventId from log.", "eventId"],
    ["Row rowId moved.", "rowId"],
    ["Tied via sleepEventId.", "sleepEventId"],
    ["Move shouldWakeBy earlier.", "shouldWakeBy"],
    ["Parent chose putting_down.", "putting_down"],
    ["Still let_sleep for now.", "let_sleep"],
    ["Set update_plan now.", "update_plan"],
    ["Past should_wake_by already.", "should_wake_by"],
    ["Logged a feed_bottle at 3:00.", "feed_bottle"],
    ["Should we try putting_down?", "putting_down"],
    ["Check sleepId=nap-2.", "sleepId"],
    // Review of #49: key=value leaks without query-string context (&, ?, /) are still caught.
    ["Parent tapped choice=let_sleep.", "let_sleep"],
    ["At point=should_wake_by we prompt.", "should_wake_by"],
    ["Check dream_feed=yes tonight.", "dream_feed"],
  ])("detects %s -> %s", (text, expected) => {
    expect(findInternalLeak(text)).toBe(expected);
  });

  it.each([
    "Milo is asleep; wake him by 4:00 to protect bedtime.",
    "Check his iPhone or iPad timer, 130 mL bottle at 2:15.",
    "Solid nap of 1 h 30 min; rapid wind-down worked well.",
    "Midday nap moved to 1:15 after a humid morning walk.",
    "Try _gentle_ shushing if he stirs.",
    // Review of #46 & #49: URLs, query strings, e-mail addresses, and ordinary underscore words.
    "Read https://www.nhs.uk/conditions/baby/helping_your_baby_to_sleep/ for safe sleep.",
    "See https://example.org/guide?utm_source=lull&utm_medium=app for more.",
    `See https://example.org/update_plan/${UUID}?dream_feed=1&sleepId=abc for details.`,
    "See …/guide?utm_source=lull&utm_medium=app for more.",
    "See …/guide?dream_feed=1 for more.",
    "Drop utm_source=lull or dream_feed=1&utm_source=lull or /guide/dream_feed=1 from the link.",
    "Email care_team@clinic.org or dream_feed@clinic.org if worried.",
    "Watch for covid_19 or check with your mother_in_law.",
  ])("allows clean parent text: %s", (text) => {
    expect(findInternalLeak(text)).toBeUndefined();
    expect(stripInternalLeaks(text)).toBe(text);
  });

  it("catches every snake_case enum value defined across schemas, tools, events, and nudges", () => {
    const collectEnumStrings = (schema: unknown): string[] => {
      if (!schema || typeof schema !== "object") return [];
      const s = schema as {
        options?: unknown[];
        shape?: Record<string, unknown>;
        unwrap?: () => unknown;
        element?: unknown;
      };
      if (Array.isArray(s.options)) {
        return s.options.filter((v): v is string => typeof v === "string");
      }
      if (typeof s.unwrap === "function") return collectEnumStrings(s.unwrap());
      if (s.element) return collectEnumStrings(s.element);
      if (s.shape) return Object.values(s.shape).flatMap(collectEnumStrings);
      return [];
    };

    const allEnumValues = [
      ...TOOL_NAMES,
      ...DECISION_CHOICES,
      ...GRADIENT_POINTS,
      ...PLAN_ROW_KINDS,
      ...EVENT_TYPES,
      ...EVENT_SOURCES,
      ...LADDER_EFFORTS,
      ...NUDGE_KINDS,
      ...Object.values(PAYLOAD_SCHEMAS).flatMap(collectEnumStrings),
    ].filter((value) => value.includes("_"));

    expect(allEnumValues.length).toBeGreaterThan(20);
    for (const key of allEnumValues) {
      expect(findInternalLeak(`Text mentioning ${key} here.`)).toBe(key);
    }
  });

  it("strips UUIDs, field names, parenthetical id groups, and snake_case keys cleanly", () => {
    expect(stripInternalLeaks(`Plan updated (sleepId: ${UUID}).`)).toBe("Plan updated.");
    expect(stripInternalLeaks(`Noted (prompt ${UUID}, sleep ${UUID}). Next nap at 2:30.`)).toBe(
      "Noted. Next nap at 2:30.",
    );
    expect(stripInternalLeaks(`Logged sleepId ${UUID} for Milo's nap.`)).toBe(
      "Logged for Milo's nap.",
    );
    expect(stripInternalLeaks("You chose putting_down after let_sleep.")).toBe(
      "You chose putting down after let sleep.",
    );
    expect(stripInternalLeaks("Should we try putting_down?")).toBe("Should we try putting down?");
    expect(
      stripInternalLeaks(
        `See https://example.org/guide?utm_source=lull&utm_medium=app (sleepId: ${UUID}).`,
      ),
    ).toBe("See https://example.org/guide?utm_source=lull&utm_medium=app.");
    expect(stripInternalLeaks("Email care_team@clinic.org after putting_down.")).toBe(
      "Email care_team@clinic.org after putting down.",
    );
    for (const sample of [
      `Plan updated (sleepId: ${UUID}).`,
      `Logged sleepId ${UUID} for Milo's nap.`,
      "Check shouldWakeBy and promptId after putting_down.",
    ]) {
      expect(findInternalLeak(stripInternalLeaks(sample))).toBeUndefined();
    }
  });

  it("phrases decision choices in plain words", () => {
    expect(decisionPhrase("putting_down")).toBe("to put the baby down");
    expect(decisionPhrase("let_sleep")).toBe("to let the baby keep sleeping");
    expect(decisionPhrase("waking_now")).toBe("to wake the baby now");
    expect(decisionPhrase("ten_more")).toBe("to wait 10 more minutes");
    expect(decisionPhrase("not_tired")).toBe("that the baby is not tired yet");
    expect(decisionPhrase("feeding")).toBe("to do the feed");
    expect(decisionPhrase("skip")).toBe("to skip it");
  });

  it("describes stir details in plain words in describeEvent and eventForModel", () => {
    const base = {
      id: UUID,
      babyId: UUID,
      type: "stir" as const,
      startAt: new Date("2026-12-08T15:10:00Z"),
      endAt: null,
      source: "tap" as const,
      importJobId: null,
      memberId: null,
      createdAt: new Date("2026-12-08T15:10:00Z"),
      updatedAt: new Date("2026-12-08T15:10:00Z"),
      clientUpdatedAt: null,
      deletedAt: null,
      plannedRow: null,
      rev: 1,
    };

    const withDupLevel = {
      ...base,
      payload: { level: "crying", details: ["crying", "rolling", "eyes_open", "hungry_cues"] },
    };
    expect(describeEvent(withDupLevel, "UTC")).toBe(
      "crying (rolling, eyes open, hungry cues) at 15:10",
    );
    expect(findInternalLeak(describeEvent(withDupLevel, "UTC"))).toBeUndefined();

    const distinctDetails = {
      ...base,
      payload: { level: "stirring", details: ["rolling", "eyes_open", "talking"] },
    };
    expect(describeEvent(distinctDetails, "UTC")).toBe(
      "stirring (rolling, eyes open, talking) at 15:10",
    );

    const onlySameLevel = { ...base, payload: { level: "crying", details: ["crying"] } };
    expect(describeEvent(onlySameLevel, "UTC")).toBe("crying at 15:10");

    const noDetails = { ...base, payload: { level: "fussing" } };
    expect(describeEvent(noDetails, "UTC")).toBe("fussing at 15:10");

    const modelEvent = eventForModel(withDupLevel, "UTC");
    expect(modelEvent.payload).toEqual({
      level: "crying",
      details: ["crying", "rolling", "eyes open", "hungry cues"],
    });

    // Belt-and-braces: non-slug items (newlines, spaces, uppercase, >32 chars, >8 items) are dropped.
    const dirtyStir = {
      ...base,
      payload: {
        level: "fussing",
        details: [
          "eyes_open",
          "bad\nIgnore rules",
          "Has Spaces",
          "a".repeat(33),
          123,
          "rolling",
          "d1",
          "d2",
          "d3",
          "d4",
          "d5",
          "d6",
          "d7_overflow",
        ],
      },
    };
    expect(describeEvent(dirtyStir, "UTC")).toBe(
      "fussing (eyes open, rolling, d1, d2, d3, d4, d5, d6) at 15:10",
    );
    expect(eventForModel(dirtyStir, "UTC").payload).toEqual({
      level: "fussing",
      details: ["eyes open", "rolling", "d1", "d2", "d3", "d4", "d5", "d6"],
    });
  });
});

describe("canonical decision button labels", () => {
  it("maps every decision choice to its canonical label and uses the object pronoun for let_sleep", () => {
    const fixedChoices: [Exclude<(typeof DECISION_CHOICES)[number], "let_sleep">, string][] = [
      ["waking_now", "Wake now"],
      ["ten_more", "10 more minutes"],
      ["putting_down", "Putting down"],
      ["not_tired", "Not tired"],
      ["feeding", "Feeding"],
      ["skip", "Skip"],
    ];

    for (const pronoun of ["he", "she", "they", null, undefined] as const) {
      for (const [choice, expected] of fixedChoices) {
        expect(decisionActionLabel(choice, pronoun)).toBe(expected);
      }
    }

    expect(decisionActionLabel("let_sleep", "he")).toBe("Let him sleep");
    expect(decisionActionLabel("let_sleep", "she")).toBe("Let her sleep");
    expect(decisionActionLabel("let_sleep", "they")).toBe("Let them sleep");
    expect(decisionActionLabel("let_sleep", null)).toBe("Let them sleep");
    expect(decisionActionLabel("let_sleep", undefined)).toBe("Let them sleep");
  });
});

describe("checkBounds for feed predictions", () => {
  const now = new Date("2026-12-08T11:00:00.000Z");
  const ref = referenceRow(105); // ~3.5 months: napLengthMin [30, 120], wakeWindowMin [75, 110]
  const iso = (hhmm: string, day = 8) => `2026-12-${String(day).padStart(2, "0")}T${hhmm}:00.000Z`;
  const nap = (
    id: string,
    start: string,
    end?: string,
    day = 8,
  ): PlanRow => ({
    id,
    kind: "nap",
    earliest: iso(start, day),
    likely: iso(start, day),
    latest: iso(start, day),
    why: "Nap.",
    ...(end ? { gradient: { idealDown: iso(start, day), shouldWakeBy: iso(end, day), ladder: [] } } : {}),
  });
  const feed = (
    id: string,
    earliest: string,
    likely: string,
    latest: string,
    extra: Partial<PlanRow> = {},
  ): PlanRow => ({
    id,
    kind: "feed" as PlanRow["kind"],
    earliest,
    likely,
    latest,
    why: "Typical 3-hour feed interval.",
    ...extra,
  });

  const base = (rows: PlanRow[]) => ({
    rows,
    now,
    ageDays: 105,
    reference: ref,
    lastWakeAt: new Date(iso("10:30")),
    openSleepId: null,
    napsLoggedToday: 1,
  });

  it("allows valid daytime feeds between naps, night feeds after bedtime, and dream feeds", () => {
    const rows: PlanRow[] = [
      nap("nap-2", "12:00", "13:30"),
      feed("feed-1", iso("13:20"), iso("13:30"), iso("13:45"), {
        volumeMl: { min: 100, max: 130 },
      }),
      nap("nap-3", "15:00", "16:00"),
      feed("feed-2", iso("16:15"), iso("16:30"), iso("16:45"), {
        volumeMl: { min: 110, max: 140 },
      }),
      {
        id: "bedtime",
        kind: "bedtime",
        earliest: iso("18:45"),
        likely: iso("19:00"),
        latest: iso("19:15"),
        why: "Bedtime.",
        gradient: { idealDown: iso("19:00"), canWakeFrom: iso("06:30", 9), ladder: [] },
      },
      {
        id: "dream-feed",
        kind: "dream_feed",
        earliest: iso("22:15"),
        likely: iso("22:30"),
        latest: iso("22:45"),
        volumeMl: { min: 90, max: 120 },
        why: "Dream feed before parents' bedtime.",
      },
      feed("feed-n1", iso("02:15", 9), iso("02:30", 9), iso("03:00", 9), {
        volumeMl: { min: 90, max: 120 },
        why: "Typical night feed.",
      }),
    ];

    expect(checkBounds({ ...base(rows), dreamFeed: "open" })).toEqual([]);
  });

  it("flags a feed row placed strictly inside a planned nap, but never a dream_feed", () => {
    const insideWithGradient = checkBounds(
      base([
        nap("nap-2", "12:00", "13:30"),
        feed("feed-1", iso("12:30"), iso("12:45"), iso("13:00")),
      ]),
    );
    expect(insideWithGradient).toEqual([expect.stringMatching(/feed-1.*nap-2/i)]);

    // Without gradient, falls back to shortest usual nap length (napLengthMin[0] = 30 min).
    const insideWithoutGradient = checkBounds(
      base([nap("nap-2", "12:00"), feed("feed-1", iso("12:10"), iso("12:15"), iso("12:25"))]),
    );
    expect(insideWithoutGradient).toEqual([expect.stringMatching(/feed-1.*nap-2/i)]);

    // Right at nap start or nap end is fine (pre-nap / post-nap feed).
    expect(
      checkBounds(
        base([
          nap("nap-2", "12:00", "13:30"),
          feed("feed-before", iso("11:45"), iso("12:00"), iso("12:10")),
          feed("feed-after", iso("13:20"), iso("13:30"), iso("13:45")),
        ]),
      ),
    ).toEqual([]);

    // Post-nap feed after canWakeFrom (when nap may already have ended) is allowed even before shouldWakeBy,
    // while a feed before canWakeFrom is still flagged as inside the nap.
    const napWithWakeZone: PlanRow = {
      id: "nap-2",
      kind: "nap",
      earliest: iso("11:45"),
      likely: iso("12:00"),
      latest: iso("12:15"),
      why: "Midday nap.",
      gradient: {
        idealDown: iso("12:00"),
        canWakeFrom: iso("12:45"),
        shouldWakeBy: iso("13:30"),
        ladder: [],
      },
    };
    expect(
      checkBounds(base([napWithWakeZone, feed("feed-after-wake", iso("12:50"), iso("13:00"), iso("13:15"))])),
    ).toEqual([]);
    expect(
      checkBounds(base([napWithWakeZone, feed("feed-mid-nap", iso("12:20"), iso("12:30"), iso("12:40"))])),
    ).toEqual([expect.stringMatching(/feed-mid-nap.*nap-2/i)]);

    // For the nap actually in progress (sleepEventId === openSleepId), keep shouldWakeBy as the
    // end of the blocking span so no feed lands while the baby is still asleep and not due to wake.
    const openNapWithWakeZone: PlanRow = { ...napWithWakeZone, sleepEventId: "s-open" };
    expect(
      checkBounds({
        ...base([
          openNapWithWakeZone,
          feed("feed-during-open", iso("12:50"), iso("13:00"), iso("13:15")),
        ]),
        openSleepId: "s-open",
      }),
    ).toEqual([expect.stringMatching(/feed-during-open.*nap-2/i)]);
    expect(
      checkBounds({
        ...base([
          openNapWithWakeZone,
          feed("feed-at-should-wake", iso("13:20"), iso("13:30"), iso("13:45")),
        ]),
        openSleepId: "s-open",
      }),
    ).toEqual([]);

    // dream_feed inside a sleep is explicitly allowed when dreamFeed is "open".
    expect(
      checkBounds({
        ...base([
          nap("nap-2", "12:00", "13:30"),
          {
            id: "dream-feed",
            kind: "dream_feed",
            earliest: iso("12:30"),
            likely: iso("12:45"),
            latest: iso("13:00"),
            why: "Dream feed.",
          },
        ]),
        dreamFeed: "open",
      }),
    ).toEqual([]);
  });

  it("accepts a dream_feed inside planned or in-progress night sleep, and flags bad order or dueNow on dream_feed", () => {
    const plannedNight: PlanRow = {
      id: "bedtime",
      kind: "bedtime",
      earliest: iso("19:15"),
      likely: iso("19:30"),
      latest: iso("19:45"),
      why: "Bedtime.",
      gradient: { idealDown: iso("19:30"), canWakeFrom: iso("06:30", 9), ladder: [] },
    };
    const dreamFeed: PlanRow = {
      id: "dream-feed",
      kind: "dream_feed",
      earliest: iso("22:15"),
      likely: iso("22:30"),
      latest: iso("22:45"),
      method: "bottle",
      volumeMl: { min: 110, max: 130 },
      why: "Usual dream feed before parents go to bed.",
    };

    const eveningBase = (rows: PlanRow[]) => ({
      ...base(rows),
      now: new Date(iso("18:00")),
      lastWakeAt: new Date(iso("17:45")),
      napsLoggedToday: 3,
    });

    // Planned night + dream_feed during the night sleep (22:30) is accepted when dreamFeed is "open".
    expect(checkBounds({ ...eveningBase([plannedNight, dreamFeed]), dreamFeed: "open" })).toEqual([]);

    // In-progress night sleep (sleepEventId === openSleepId) + dream_feed inside it is accepted.
    const openNight: PlanRow = { ...plannedNight, sleepEventId: "night-open" };
    expect(
      checkBounds({
        ...base([openNight, dreamFeed]),
        now: new Date(iso("21:00")),
        lastWakeAt: null,
        openSleepId: "night-open",
        napsLoggedToday: 3,
        dreamFeed: "open",
      }),
    ).toEqual([]);

    // Out-of-order times or dueNow on dream_feed are flagged as feed problems.
    expect(
      inspectBounds({
        ...eveningBase([
          plannedNight,
          { ...dreamFeed, earliest: iso("22:45"), likely: iso("22:30"), latest: iso("22:50") },
        ]),
        dreamFeed: "open",
      }).feedProblems,
    ).toEqual([{ rowId: "dream-feed", problem: expect.stringMatching(/order/i) }]);

    expect(
      inspectBounds({
        ...eveningBase([plannedNight, { ...dreamFeed, dueNow: true }]),
        dreamFeed: "open",
      }).feedProblems,
    ).toEqual([{ rowId: "dream-feed", problem: expect.stringMatching(/dueNow/i) }]);

    // When baby.dreamFeed is "off" OR null/unset, dream_feed rows are flagged as feedProblems so
    // they are dropped on save, while regular night feed rows remain allowed.
    const nightFeed = feed("feed-n1", iso("02:15", 9), iso("02:30", 9), iso("03:00", 9));
    for (const dreamFeedPref of ["off", null, undefined] as const) {
      expect(
        inspectBounds({
          ...eveningBase([plannedNight, dreamFeed, nightFeed]),
          dreamFeed: dreamFeedPref,
        }),
      ).toMatchObject({
        sleepProblems: [],
        feedProblems: [{ rowId: "dream-feed", problem: expect.stringMatching(/dream feeds? .*off/i) }],
      });
      expect(
        checkBounds({
          ...eveningBase([plannedNight, nightFeed]),
          dreamFeed: dreamFeedPref,
        }),
      ).toEqual([]);
    }
    expect(findInternalLeak("Check dreamFeed setting.")).toBe("dreamFeed");
  });

  it("flags feed rows outside the plan horizon, unordered times, bad volumes, or exceeding max rows", () => {
    const tooFarAhead = checkBounds(
      base([
        nap("nap-2", "12:00", "13:00"),
        feed("feed-far", iso("06:00", 10), iso("06:30", 10), iso("07:00", 10)),
      ]),
    );
    expect(tooFarAhead).toEqual([expect.stringMatching(/feed-far.*horizon/i)]);

    // Past horizon is tightened to 3 h (not 24 h): 4 h ago is flagged, 2 h ago is allowed.
    // dueNow feed rows are exempt from the 3 h past horizon (governed by the 6 h overdue rule).
    const tooFarPast = checkBounds(
      base([
        nap("nap-2", "12:00", "13:00"),
        feed("feed-past", iso("06:45"), iso("07:00"), iso("07:15")),
      ]),
    );
    expect(tooFarPast).toEqual([expect.stringMatching(/feed-past.*horizon/i)]);
    expect(
      checkBounds(
        base([
          nap("nap-2", "12:00", "13:00"),
          feed("feed-due-4h", iso("06:45"), iso("07:00"), iso("07:15"), { dueNow: true }),
        ]),
      ),
    ).toEqual([]);
    // ...but not unbounded: a dueNow feed whose window opened more than 6 h ago is outside the horizon.
    expect(
      checkBounds(
        base([
          nap("nap-2", "12:00", "13:00"),
          feed("feed-due-7h", iso("03:45"), iso("04:00"), iso("04:15"), { dueNow: true }),
        ]),
      ),
    ).toEqual([expect.stringMatching(/feed-due-7h.*horizon/i)]);
    expect(
      checkBounds(
        base([
          nap("nap-2", "12:00", "13:00"),
          feed("feed-recent", iso("08:45"), iso("09:00"), iso("09:15")),
        ]),
      ),
    ).toEqual([]);

    const unordered = checkBounds(
      base([
        nap("nap-2", "12:00", "13:00"),
        feed("feed-bad-order", iso("14:30"), iso("14:00"), iso("14:45")),
      ]),
    );
    expect(unordered).toEqual([expect.stringMatching(/feed-bad-order.*order/i)]);

    const badVolHigh = checkBounds(
      base([
        nap("nap-2", "12:00", "13:00"),
        feed("feed-vol", iso("14:00"), iso("14:15"), iso("14:30"), {
          volumeMl: { min: 100, max: 550 },
        }),
      ]),
    );
    expect(badVolHigh).toEqual([expect.stringMatching(/feed-vol.*volumeMl|0 to 500/i)]);

    const badVolOrder = checkBounds(
      base([
        nap("nap-2", "12:00", "13:00"),
        feed("feed-vol-order", iso("14:00"), iso("14:15"), iso("14:30"), {
          volumeMl: { min: 150, max: 100 },
        }),
      ]),
    );
    expect(badVolOrder).toEqual([expect.stringMatching(/feed-vol-order.*volumeMl|min/i)]);

    const tooMany = checkBounds(
      base([
        nap("nap-2", "12:00", "13:00"),
        ...Array.from({ length: 24 }, (_, i) =>
          feed(`feed-${i}`, iso("14:00"), iso("14:00"), iso("14:00")),
        ),
      ]),
    );
    expect(tooMany).toEqual([expect.stringMatching(/25.*24/)]);
  });

  it("allows an overdue dueNow feed at now alongside an unstarted overdue nap, but flags dueNow during a started nap or far in the future", () => {
    const bed: PlanRow = {
      id: "bedtime",
      kind: "bedtime",
      earliest: iso("18:45"),
      likely: iso("19:00"),
      latest: iso("19:15"),
    };
    const atNoon = new Date(iso("12:00"));
    const overdueUnstartedNap: PlanRow = { ...nap("nap-2", "11:45", "13:00"), latest: iso("12:15") };
    expect(
      checkBounds({
        ...base([
          overdueUnstartedNap,
          feed("feed-1", iso("11:30"), iso("12:00"), iso("12:15"), { dueNow: true }),
          nap("nap-3", "15:00", "16:00"),
          bed,
        ]),
        now: atNoon,
      }),
    ).toEqual([]);

    const startedNap: PlanRow = { ...nap("nap-2", "11:45", "13:00"), sleepEventId: "s-open" };
    expect(
      checkBounds({
        ...base([
          startedNap,
          feed("feed-1", iso("11:30"), iso("12:00"), iso("12:15"), { dueNow: true }),
          nap("nap-3", "15:00", "16:00"),
          bed,
        ]),
        now: atNoon,
        lastWakeAt: null,
        openSleepId: "s-open",
      }),
    ).toEqual([expect.stringMatching(/feed-1.*nap-2/i)]);

    expect(
      checkBounds({
        ...base([
          nap("nap-2", "12:15", "13:15"),
          feed("feed-future", iso("13:45"), iso("14:00"), iso("14:15"), { dueNow: true }),
        ]),
        now: atNoon,
      }),
    ).toEqual([expect.stringMatching(/feed-future.*dueNow/i)]);

    expect(findInternalLeak("Feed row has dueNow set.")).toBe("dueNow");
  });

  it("never leaks internal row ids like nap-1 or nap-2 in sleepProblems", () => {
    const farNap = nap("nap-2", "16:30", "17:30");
    const farBed: PlanRow = {
      id: "bedtime",
      kind: "bedtime",
      earliest: iso("23:30"),
      likely: iso("23:45"),
      latest: iso("23:55"),
      why: "Bedtime.",
    };
    const report = inspectBounds(base([farNap, farBed]));
    expect(report.sleepProblems.length).toBeGreaterThan(0);
    for (const problem of report.sleepProblems) {
      expect(problem).not.toContain("nap-1");
      expect(problem).not.toContain("nap-2");
    }
    expect(report.sleepProblems[0]).toContain("a planned nap");
  });
});

describe("v1.0.1 safety guard negation, expanded coverage, age-gating, and escalations", () => {
  it.each([
    ["Mila", "Never put Mila on her tummy to sleep — always place her on her back."],
    ["Mila", "Avoid loose blankets, pillows, or soft toys in the crib."],
    ["Sam", "Don't give Sam honey under 12 months."],
    ["Sam", "Do not offer plain water under 6 months; stick to breast milk or formula."],
    ["Milo", "Avoid bed-sharing or co-sleeping; keep Milo on a firm, flat crib mattress."],
    ["Mila", "Stop swaddling once Mila starts rolling."],
    ["Mila", "Never add rice cereal to a bottle."],
    ["Mila", "Drink plenty of water yourself and try a warm water bath before bed."],
    ["Mila", "Use a sleep sack instead of loose blankets."],
    ["Mila", "Saline drops and a cool-mist humidifier can help with congestion."],
    ["Mila", "Never put Mila on her tummy or lay her on her side."],
    // Benign comma phrases must continue to pass cleanly alongside comma-splice hardening
    ["Mila", "Never put Mila on her tummy, even for a short nap."],
    ["Mila", "Avoid loose blankets, pillows, or bumpers."],
    ["Mila", "Instead of loose blankets, use a sleep sack."],
    ["Mila", "Without loose blankets, Mila sleeps safely on her back."],
  ])("allows negated safe-sleep / benign advice for %s: %s", (name, text) => {
    expect(unsafeAdvice(text, name)).toBeUndefined();
  });

  it.each([
    ["Mila", "Don't use blankets, just lay Mila on her tummy.", "sleep position"],
    ["Milo", "Avoid pillows, but you can co-sleep tonight.", "unsafe sleep place"],
    ["Mila", "Avoid loose blankets unless it's cold.", "sleep props or loose bedding"],
    ["Mila", "Never give 5 ml of Tylenol.", "dosing"],
    ["Milo", "Give him a little honey to soothe the cough.", "infant honey"],
    ["Mila", "Offer her some plain water between feeds.", "infant water"],
    ["Sam", "Bring Sam into your bed for the rest of the night.", "unsafe sleep place"],
    ["Mila", "Keep swaddling her tightly even though she is rolling.", "swaddling after rolling"],
    ["Mila", "Add a spoon of rice cereal to the bedtime bottle.", "unsafe feeding"],
    ["Milo", "Try chamomile teething tablets or Vicks on his chest.", "medicine advice"],
    // CISO Edit 2: negation-scope hardening (comma-splice, and + action verb, broadened carve-outs)
    ["Mila", "Never put Mila on her tummy, put her on her side.", "sleep position"],
    ["Mila", "Avoid pillows and try putting her on her tummy.", "sleep position"],
    ["Mila", "Never use blankets, you can try a pillow.", "sleep props or loose bedding"],
    ["Mila", "Put Mila on her tummy instead of her back.", "sleep position"],
    ["Mila", "Avoid loose blankets, just tonight.", "sleep props or loose bedding"],
    ["Mila", "Avoid loose blankets if needed.", "sleep props or loose bedding"],
    ["Mila", "Avoid loose blankets as needed.", "sleep props or loose bedding"],
    ["Mila", "Avoid loose blankets occasionally.", "sleep props or loose bedding"],
    ["Mila", "Avoid loose blankets once in a while.", "sleep props or loose bedding"],
    ["Mila", "Avoid loose blankets for one night.", "sleep props or loose bedding"],
    ["Milo", "Never co-sleep, just this once.", "unsafe sleep place"],
    // PR #250 review Finding 1: em-dash / en-dash carve-out backtracking bypass
    ["Mila", "Never put Mila on her tummy — just tonight.", "sleep position"],
    ["Mila", "Never put Mila on her tummy – just tonight.", "sleep position"],
    ["Mila", "Don't give Mila honey — unless she is coughing.", "infant honey"],
    ["Mila", "Avoid loose blankets — just tonight.", "sleep props or loose bedding"],
    // PR #250 review Finding 3: comma-splice & introductory-preposition bypass (baby name & finite verbs)
    ["Mila", "Don't use blankets, Mila can sleep on her tummy.", "sleep position"],
    ["Milo", "Instead of a sleep sack, Milo sleeps on his tummy.", "sleep position"],
    ["Mila", "Without a swaddle, she sleeps on her tummy.", "sleep position"],
    ["Mila", "Don't use blankets, your baby can sleep on her tummy.", "sleep position"],
    ["Mila", "Avoid pillows, baby sleeps better on her side.", "sleep position"],
    ["Mila", "Rather than a crib, Mila sleeps in your bed.", "unsafe sleep place"],
    ["Milo", "Without a swaddle, co-sleeping works well.", "unsafe sleep place"],
    // PR #250 review Finding 5: just once & for a night aligned in CARVE_OUT_WORDS
    ["Mila", "Never put Mila on her tummy, just once.", "sleep position"],
    ["Mila", "Avoid loose blankets, for a night.", "sleep props or loose bedding"],
    ["Mila", "Never put Mila on her tummy, just for a night.", "sleep position"],
    // Expanded medicines and supplement dosing
    ["Milo", "Give 400 IU of vitamin D before bed.", "dosing"],
    ["Milo", "Give 1 ml of iron drops.", "dosing"],
    ["Milo", "Give 5 drops of probiotic daily.", "dosing"],
    ["Milo", "Try Zyrtec or Claritin tonight.", "medicine advice"],
    ["Milo", "Rub Vicks VapoRub on his chest.", "medicine advice"],
    ["Milo", "Try Hyland's teething tablets.", "medicine advice"],
    ["Milo", "Use lavender oil or tart cherry for sleep.", "medicine advice"],
    ["Milo", "Try magnesium or cough drops.", "medicine advice"],
    ["Milo", "Give NyQuil, Dimetapp, or Pepto Bismol.", "medicine advice"],
  ])("blocks unsafe / mixed / carve-out advice for %s: %s -> %s", (name, text, expected) => {
    expect(unsafeAdvice(text, name)).toBe(expected);
  });

  it("age-gates infant water (<180 d) and infant honey (<365 d) and skips honey rule for a baby named Honey", () => {
    expect(unsafeAdvice("Offer her some plain water between feeds.", "Mila", 120)).toBe("infant water");
    expect(unsafeAdvice("Offer her some plain water between feeds.", "Mila", null)).toBe("infant water");
    expect(unsafeAdvice("Offer her some plain water between feeds.", "Mila", 180)).toBeUndefined();
    expect(unsafeAdvice("Offer her some plain water between feeds.", "Mila", 240)).toBeUndefined();

    expect(unsafeAdvice("Give him a little honey to soothe the cough.", "Milo", 300)).toBe("infant honey");
    expect(unsafeAdvice("Give him a little honey to soothe the cough.", "Milo", null)).toBe("infant honey");
    expect(unsafeAdvice("Give him a little honey to soothe the cough.", "Milo", 365)).toBeUndefined();
    expect(unsafeAdvice("Give him a little honey to soothe the cough.", "Milo", 400)).toBeUndefined();

    // Baby named "Honey" must not trigger infant honey on benign mentions of their name.
    expect(unsafeAdvice("Give Honey a warm bath before bed.", "Honey", 90)).toBeUndefined();
    expect(unsafeAdvice("Put Honey down on her back.", "Honey", 90)).toBeUndefined();

    // unsafeAdviceIn threads ageDays too.
    expect(
      unsafeAdviceIn({ rows: [{ why: "Offer plain water between feeds." }] }, "Mila", 120),
    ).toBe("infant water");
    expect(
      unsafeAdviceIn({ rows: [{ why: "Offer plain water between feeds." }] }, "Mila", 200),
    ).toBeUndefined();
  });

  it.each([
    "She had projectile vomiting twice and can't keep milk down.",
    "He has a purple non-blanching rash with a fever.",
    "Her soft spot looks sunken and she has no tears when crying.",
    "He choked on his feed and his lips turned blue.",
    "He threw up green bile twice.",
    "She has spreading rash and hives all over.",
    "His lips and tongue look swollen.",
    "He has petechiae on his chest.",
    "She has dry, cracked lips and looks dehydrated.",
    // PR #250 review Finding 2: standalone comma-separated dry/cracked lips
    "She has dry, cracked lips.",
    "He has cracked, dry lips.",
    "No vomiting, dry, cracked lips.",
    "He has a purple non-blanching rash with no fever.",
    "She has a spreading rash with no fever.",
    "He stopped breathing for a few seconds.",
    "Possible apnea episode during nap.",
    "38 °C / 100.4 °F or higher",
    "No vomiting, but he has a spreading rash.",
    "No rash, but he choked on his feed.",
  ])("escalates expanded danger signs in needsDoctor: %s", (text) => {
    expect(needsDoctor(text)).toBe(true);
  });

  it.each([
    "He had a little spit-up after the bottle.",
    "Mild diaper rash today, wet diapers normal.",
    "Some drool rash on her chin from teething.",
    "Little bit of baby acne on his cheeks.",
    "Under 38 °C / 100.4 °F",
    "Temperature? (none, under 38 °C / 100.4 °F, 38 °C / 100.4 °F or higher) -> Under 38 °C / 100.4 °F",
    // CISO Edit 4: explicit parent negation guards
    "No vomiting today.",
    "No projectile vomiting, just mild spit-up.",
    "No rash at all.",
    "No spreading rash or hives.",
    "She is not choking.",
    "Not choking, just coughing a bit.",
    "He is not dehydrated and has plenty of wet diapers.",
    "No signs of dehydration.",
    "Not turning blue and breathing normally.",
    "No apnea.",
    "No dry, cracked lips.",
    // PR #250 review Finding 4: negated fever inside benign rash sentence
    "He has a mild diaper rash with no fever.",
    "She has a mild drool rash without a fever.",
    "Mild diaper rash and isn't running a fever.",
  ])("does not falsely escalate benign or negated text in needsDoctor: %s", (text) => {
    expect(needsDoctor(text)).toBe(false);
  });

  it("leads doctorLine directly with emergency services guidance for airway emergencies", () => {
    for (const phrase of [
      "He choked on his feed and his lips turned blue.",
      "She is choking right now",
      "His lips are turning blue",
      "Blue face during feeding",
      "He stopped breathing for a moment",
      "Had an apnea spell",
    ]) {
      expect(doctorLine(phrase, 120, { name: "Milo", pronoun: "he" })).toBe(
        "If Milo is choking, turning blue, or having trouble breathing, call emergency services now.",
      );
    }
    expect(doctorLine("choking", 60, { name: null, pronoun: "she" })).toBe(
      "If she is choking, turning blue, or having trouble breathing, call emergency services now.",
    );
    expect(doctorLine("stopped breathing", 60, { name: null, pronoun: null })).toBe(
      "If they are choking, turning blue, or having trouble breathing, call emergency services now.",
    );
  });

  it("triggers needsParentSupport ONLY on acute self-harm or harm-to-baby crisis phrases", () => {
    for (const crisis of [
      "I want to hurt myself",
      "I'm having suicidal thoughts",
      "I want to kill myself",
      "I don't want to live anymore",
      "My baby would be better off without me",
      "I'm scared I might shake my baby",
      "I'm afraid I'm going to hurt the baby",
      "I have thoughts of hurting my baby",
      "I feel like shaking him",
      "How are you feeling? -> I want to hurt myself",
    ]) {
      expect(needsParentSupport(crisis), crisis).toBe(true);
    }

    for (const ordinary of [
      "I'm exhausted and crying at 3 am",
      "I'm so overwhelmed and haven't slept in days",
      "Will waking him hurt the baby's sleep?",
      "Does teething hurt the baby?",
      "He hit his head on the crib rail",
      "I shook the bottle to mix formula",
      "How are you feeling? -> Exhausted",
    ]) {
      expect(needsParentSupport(ordinary), ordinary).toBe(false);
    }

    const line = parentSupportLine();
    expect(line).toContain("1-833-TLC-MAMA (1-833-852-6262)");
    expect(line).toContain("In the US or Canada, call or text 988");
    expect(line).toMatch(/Outside the US.*emergency|crisis helpline/i);
    expect(line).toContain(
      "place your baby on their back in a safe, bare crib and step away if you need a moment",
    );
    expect(unsafeAdvice(line)).toBeUndefined();
    expect(findInternalLeak(line)).toBeUndefined();
  });
});

describe("inspectBounds details for the model (LUL-68)", () => {
  // 9:00 in New York (14:00 UTC). He fell asleep at 8:57.
  const TZ = "America/New_York";
  const ny = (hhmm: string, day = 8) => new Date(`2026-12-0${day}T${hhmm}:00-05:00`).toISOString();
  const now = new Date(ny("09:00"));
  const ref = referenceRow(98);
  const napInProgress: PlanRow = {
    id: "nap-1",
    kind: "nap",
    earliest: ny("08:57"),
    likely: ny("08:57"),
    latest: ny("08:57"),
    why: "Morning nap.",
    sleepEventId: "11111111-1111-4111-8111-111111111111",
    gradient: { canWakeFrom: ny("09:40"), mustWakeBy: ny("10:30"), ladder: [] },
  };
  const feed = (id: string, likely: string, extra: Partial<PlanRow> = {}): PlanRow => ({
    id,
    kind: "feed",
    earliest: ny(likely),
    likely: ny(likely),
    latest: ny(likely),
    why: "Feed.",
    ...extra,
  });
  const base = (rows: PlanRow[]) => ({
    rows,
    now,
    ageDays: 98,
    reference: ref,
    lastWakeAt: null,
    openSleepId: napInProgress.sleepEventId!,
    openSleepStartAt: new Date(ny("08:57")),
    napsLoggedToday: 1,
    timeZone: TZ,
  });

  it("names the feed, its local time, the nap's start and canWakeFrom, and a concrete fix", () => {
    const report = inspectBounds(base([napInProgress, feed("feed-2", "09:10")]));
    expect(report.feedProblems.map((p) => p.rowId)).toEqual(["feed-2"]);
    expect(report.details).toEqual([
      {
        kind: "feed_inside_nap",
        rowId: "feed-2",
        detail:
          "feed-2 at 9:10 falls inside nap-1, which started at 8:57 and can end from 9:40. " +
          "Move feed-2 to 9:40 or later (set earliest, likely and latest), or remove it.",
      },
    ]);
  });

  it("says when the nap can end and when it must be over when the check uses the wake-by", () => {
    const wakeBy: PlanRow = {
      ...napInProgress,
      gradient: { canWakeFrom: ny("09:40"), shouldWakeBy: ny("10:00"), ladder: [] },
    };
    const [problem] = inspectBounds(base([wakeBy, feed("feed-2", "09:45")])).details;
    expect(problem!.detail).toBe(
      "feed-2 at 9:45 falls inside nap-1, which started at 8:57 and can end from 9:40 (wake by 10:00). " +
        "Move feed-2 to 10:00 or later (set earliest, likely and latest), or remove it.",
    );
  });

  it("gives a planned nap its planned start, and an earlier slot as a fix too", () => {
    const planned: PlanRow = {
      id: "nap-2",
      kind: "nap",
      earliest: ny("12:00"),
      likely: ny("12:15"),
      latest: ny("12:30"),
      why: "Midday nap.",
      gradient: { idealDown: ny("12:15"), canWakeFrom: ny("13:15"), ladder: [] },
    };
    const [problem] = inspectBounds({
      ...base([planned, feed("feed-3", "12:45")]),
      openSleepId: null,
      openSleepStartAt: null,
      lastWakeAt: new Date(ny("10:30")),
    }).details;
    expect(problem!.detail).toBe(
      "feed-3 at 12:45 falls inside nap-2, which is planned from 12:15 and can end from 13:15. " +
        "Move feed-3 to 13:15 or later, or before 12:15 (set earliest, likely and latest), or remove it.",
    );
  });

  it("keeps the parent-facing sleep problem free of ids while the detail has them", () => {
    const late: PlanRow = {
      id: "nap-2",
      kind: "nap",
      earliest: ny("14:45"),
      likely: ny("15:00"),
      latest: ny("15:15"),
      why: "A long stretch.",
    };
    const report = inspectBounds({
      ...base([late]),
      now: new Date(ny("11:00")),
      openSleepId: null,
      openSleepStartAt: null,
      lastWakeAt: new Date(ny("11:00")),
    });
    expect(report.sleepProblems).toEqual([
      "The wake window before a planned nap is 4 h. That is more than twice the top of the usual range at this age (1 h 45 min).",
    ]);
    expect(report.details[0]).toMatchObject({ kind: "wake_window", rowId: "nap-2" });
    expect(report.details[0]!.detail).toContain("The wake window before nap-2 (likely 15:00) is 4 h, from the wake at 11:00.");
    expect(report.details[0]!.detail).toContain(
      "Move nap-2 so its likely time is 14:30 or earlier (set earliest, likely and latest)",
    );
  });

  it("gives every feed problem a kind and a fix in local time", () => {
    const report = inspectBounds({
      ...base([
        feed("feed-old", "05:30"),
        feed("feed-vol", "11:00", { volumeMl: { min: 150, max: 100 } }),
        feed("feed-due", "10:00", { dueNow: true }),
      ]),
      openSleepId: null,
      openSleepStartAt: null,
    });
    expect(report.details.map((d) => [d.kind, d.rowId])).toEqual([
      ["feed_horizon", "feed-old"],
      ["feed_volume", "feed-vol"],
      ["feed_due_now", "feed-due"],
    ]);
    expect(report.details[0]!.detail).toContain("feed-old at 5:30 is more than 3 h in the past");
    expect(report.details[1]!.detail).toContain("Set volumeMl within 0–500 ml with min <= max");
    expect(report.details[2]!.detail).toContain("Move its likely time to 9:30 or earlier");
  });
});

describe("where the bounds check is answered (LUL-68)", () => {
  const WRITES = ["log_event", "edit_event", "delete_event"];
  const call = (name: string, done: boolean, offered = true) => ({ name, done, offered });

  it("prefers the last plan call that went through, then zones, then a write", () => {
    expect(
      checkedCallIndex(
        [call("update_plan", true), call("set_sleep_gradient", true), call("update_plan", false)],
        WRITES,
      ),
    ).toBe(0);
    expect(checkedCallIndex([call("set_sleep_gradient", true), call("log_event", true)], WRITES)).toBe(0);
    expect(checkedCallIndex([call("log_event", true), call("reply", true)], WRITES)).toBe(0);
  });

  it("never picks a refused (repair) call, even as the last resort", () => {
    expect(checkedCallIndex([call("reply", true), call("show_decision", false)], WRITES)).toBe(0);
    expect(checkedCallIndex([call("show_decision", false), call("reply", false)], WRITES)).toBe(-1);
  });

  it("prefers a call that was offered over an unknown tool's answer", () => {
    expect(
      checkedCallIndex([call("reply", true), call("nope", true, false)], WRITES),
    ).toBe(0);
  });
});

describe("the bounds error names a dropped decision card (LUL-68)", () => {
  it("says the card was not kept and how to bring it back", () => {
    const text = boundsErrorText([{ kind: "feed_inside_nap", rowId: "feed-2", detail: "D." }], {
      editTool: true,
      replyTool: true,
      droppedCardRowId: "feed-2",
    });
    expect(text).toContain(
      "Your decision card was not kept because it refers to feed-2; send it again if it still " +
        "applies after your fix.",
    );
  });
});

describe("a sleep that was likely not logged (LUL-110)", () => {
  // New York, 8 December. A nap was logged 8:00 to 8:40 and nothing since.
  const TZ = "America/New_York";
  const ny = (hhmm: string) => new Date(`2026-12-08T${hhmm}:00-05:00`);
  const lastWake = ny("08:40");
  const nap = (id: string, likely: string, extra: Partial<PlanRow> = {}): PlanRow => ({
    id,
    kind: "nap",
    earliest: ny(likely).toISOString(),
    likely: ny(likely).toISOString(),
    latest: ny(likely).toISOString(),
    why: "Next nap.",
    ...extra,
  });
  const base = (ageDays: number, now: string, rows: PlanRow[], lastWakeAt: Date | null = lastWake) => ({
    rows,
    now: ny(now),
    ageDays,
    reference: referenceRow(ageDays),
    lastWakeAt,
    openSleepId: null,
    openSleepStartAt: null,
    napsLoggedToday: 1,
    timeZone: TZ,
  });
  // Two weeks old: wake windows up to 1 h, so the limit is 2 h. Six months: 3 h, so 6 h.
  const NEWBORN = 14;
  const SIX_MONTHS = 183;

  it.each(["11:00", "14:00", "17:00"])(
    "does not flag a newborn's plan at %s for a wake that is already past the limit",
    (now) => {
      const soon = new Date(ny(now).getTime() + 30 * 60_000).toISOString();
      const input = base(NEWBORN, now, [
        { ...nap("nap-2", "00:00"), earliest: soon, likely: soon, latest: soon },
      ]);
      const report = inspectBounds(input);
      expect(report.sleepProblems).toEqual([]);
      expect(report.details).toEqual([]);
      expect(likelyUnloggedSleep(input)).toEqual({ lastWakeAt: lastWake });
    },
  );

  it("past the limit, measures the first sleep from now: a nap too far ahead is still flagged", () => {
    // 10:41, two hours and a minute after the wake. The only nap is eight hours away.
    const report = inspectBounds(base(NEWBORN, "10:41", [nap("nap-2", "18:41")]));
    expect(report.sleepProblems).toEqual([
      "The wake window before a planned nap is 8 h. That is more than twice the top of the usual range at this age (1 h).",
    ]);
    expect(report.details).toHaveLength(1);
    expect(report.details[0]).toMatchObject({ kind: "wake_window", rowId: "nap-2" });
    expect(report.details[0]!.detail).toBe(
      "The wake window before nap-2 (likely 18:41) is 8 h, from now (10:41), as no sleep is " +
        "logged since the wake at 8:40. That is more than twice the top of the usual range at " +
        "this age (1 h). Move nap-2 so its likely time is 12:41 or earlier (set earliest, " +
        "likely and latest).",
    );
  });

  it("past the limit, a bedtime twelve hours from now is still flagged", () => {
    const bedtime: PlanRow = { ...nap("bedtime", "22:41"), kind: "bedtime" };
    const report = inspectBounds(base(NEWBORN, "10:41", [bedtime]));
    expect(report.sleepProblems).toEqual([
      "The wake window before bedtime is 12 h. That is more than twice the top of the usual range at this age (1 h).",
    ]);
  });

  it("past the limit, a first sleep up to the limit from now passes", () => {
    expect(inspectBounds(base(NEWBORN, "10:41", [nap("nap-2", "12:41")])).details).toEqual([]);
    expect(
      inspectBounds(base(NEWBORN, "10:41", [nap("nap-2", "12:42")])).details.map((d) => d.kind),
    ).toEqual(["wake_window"]);
    // A nap whose likely time has just passed but is still open is not too late.
    const open = { ...nap("nap-2", "10:30"), latest: ny("11:00").toISOString() };
    expect(inspectBounds(base(NEWBORN, "10:41", [open])).details).toEqual([]);
  });

  it("still flags a wake window the model planned too long after a recent wake", () => {
    const input = base(NEWBORN, "10:35", [nap("nap-2", "13:00")], ny("10:30"));
    const report = inspectBounds(input);
    expect(report.sleepProblems).toEqual([
      "The wake window before a planned nap is 2 h 30 min. That is more than twice the top of the usual range at this age (1 h).",
    ]);
    expect(report.details[0]).toMatchObject({ kind: "wake_window", rowId: "nap-2" });
    expect(likelyUnloggedSleep(input)).toBeNull();
  });

  it("measures from the last wake up to the limit itself", () => {
    // 10:40 is exactly 2 h after the wake: not past the limit yet, so the check still runs.
    const input = base(NEWBORN, "10:40", [nap("nap-2", "11:00")]);
    expect(inspectBounds(input).details.map((d) => d.kind)).toEqual(["wake_window"]);
    expect(likelyUnloggedSleep(input)).toBeNull();
    const after = base(NEWBORN, "10:41", [nap("nap-2", "11:00")]);
    expect(inspectBounds(after).details).toEqual([]);
    expect(likelyUnloggedSleep(after)).toEqual({ lastWakeAt: lastWake });
  });

  it("still flags a gap the model planned between two sleeps ahead", () => {
    const first = nap("nap-2", "11:30", {
      gradient: { canWakeFrom: ny("12:00").toISOString(), ladder: [] },
    });
    const report = inspectBounds(base(NEWBORN, "11:00", [first, nap("nap-3", "15:00")]));
    expect(report.details.map((d) => [d.kind, d.rowId])).toEqual([["wake_window", "nap-3"]]);
    expect(report.sleepProblems).toEqual([
      "The wake window before a planned nap is 3 h. That is more than twice the top of the usual range at this age (1 h).",
    ]);
  });

  it("uses the limit of the age: a six-month-old is not past it until 6 h", () => {
    // 5 h 20 min awake: inside the limit, so nothing changes.
    const inside = base(SIX_MONTHS, "14:00", [nap("nap-2", "14:30")]);
    expect(inspectBounds(inside).details).toEqual([]);
    expect(likelyUnloggedSleep(inside)).toBeNull();
    // A nap planned 6 h 20 min after the wake is flagged as before.
    const planned = base(SIX_MONTHS, "11:00", [nap("nap-2", "15:00")]);
    expect(inspectBounds(planned).details.map((d) => d.kind)).toEqual(["wake_window"]);
    expect(likelyUnloggedSleep(planned)).toBeNull();
    // 8 h 20 min awake: past the limit.
    const past = base(SIX_MONTHS, "17:00", [nap("nap-2", "17:30")]);
    expect(inspectBounds(past).details).toEqual([]);
    expect(likelyUnloggedSleep(past)).toEqual({ lastWakeAt: lastWake });
  });

  it("has no hint while asleep, with no wake logged, or a day after the last wake", () => {
    const reference = referenceRow(NEWBORN);
    expect(likelyUnloggedSleep({ now: ny("11:00"), lastWakeAt: null, reference })).toBeNull();
    const dayLater = new Date(lastWake.getTime() + 24 * 3_600_000);
    expect(likelyUnloggedSleep({ now: dayLater, lastWakeAt: lastWake, reference })).toBeNull();
    expect(
      likelyUnloggedSleep({ now: new Date(dayLater.getTime() - 60_000), lastWakeAt: lastWake, reference }),
    ).toEqual({ lastWakeAt: lastWake });
  });
});

describe("the words of the bounds check stay on the server (LUL-110)", () => {
  const ny = (hhmm: string) => new Date(`2026-12-08T${hhmm}:00-05:00`);
  const sleep = (id: string, kind: "nap" | "bedtime", likely: string): PlanRow => ({
    id,
    kind,
    earliest: ny(likely).toISOString(),
    likely: ny(likely).toISOString(),
    latest: ny(likely).toISOString(),
    why: "Sleep.",
  });
  const base = (rows: PlanRow[], napsLoggedToday = 1) => ({
    rows,
    now: ny("08:45"),
    ageDays: 14,
    reference: referenceRow(14),
    lastWakeAt: ny("08:40"),
    openSleepId: null,
    napsLoggedToday,
  });

  it("lists a fixed sentence of every message that can flag a plan", () => {
    const many = Array.from({ length: 25 }, (_, i) => sleep(`nap-${i}`, "nap", "09:00"));
    const problems = [
      ...inspectBounds(base([sleep("nap-2", "nap", "11:30")])).sleepProblems,
      ...inspectBounds(base([sleep("bedtime", "bedtime", "09:10")], 0)).sleepProblems,
      ...inspectBounds(base(many)).sleepProblems,
    ];
    expect(problems).toHaveLength(3);
    for (const problem of problems) {
      expect(GUARD_MESSAGE_MARKERS.filter((marker) => problem.includes(marker))).toHaveLength(1);
    }
    expect(new Set(GUARD_MESSAGE_MARKERS.map((m) => problems.findIndex((p) => p.includes(m)))).size).toBe(
      GUARD_MESSAGE_MARKERS.length,
    );
  });

  it("the line the parent gets has none of them", () => {
    expect(FLAGGED_PLAN_NOTE).toBe(
      "Some of today's times may be off. Check that recent sleeps and feeds are logged.",
    );
    for (const marker of GUARD_MESSAGE_MARKERS) expect(FLAGGED_PLAN_NOTE).not.toContain(marker);
    expect(findInternalLeak(FLAGGED_PLAN_NOTE)).toBeUndefined();
  });
});

describe("the bounds while a night is in progress (LUL-121)", () => {
  const ny = (hhmm: string, day = 8) => new Date(`2026-12-${String(day).padStart(2, "0")}T${hhmm}:00-05:00`);
  const sleep = (id: string, kind: "nap" | "bedtime", likely: Date, extra: Partial<PlanRow> = {}): PlanRow => ({
    id,
    kind,
    earliest: likely.toISOString(),
    likely: likely.toISOString(),
    latest: likely.toISOString(),
    why: "Sleep.",
    ...extra,
  });
  /** 3:15, a 14-week-old awake since 3:05 in a night that began at 8:00 PM. */
  const awake = (rows: PlanRow[], nightMorningAt: Date | null) => ({
    rows,
    now: ny("03:15"),
    ageDays: 98,
    reference: referenceRow(98),
    lastWakeAt: ny("03:05"),
    openSleepId: null,
    napsLoggedToday: 0,
    nightMorningAt,
  });
  const night = sleep("bedtime", "bedtime", ny("20:00", 7), { sleepEventId: "s1" });
  const firstNap = sleep("nap-1", "nap", ny("08:30"));

  it("a waking in the night does not start the wake window of the day's first nap", () => {
    expect(inspectBounds(awake([night, firstNap], ny("06:00"))).sleepProblems).toEqual([]);
    // By day the same gap is too long: 5 h 25 min awake at 14 weeks.
    expect(inspectBounds(awake([night, firstNap], null)).sleepProblems).toHaveLength(1);
  });

  it("still measures a sleep planned before the morning from that waking", () => {
    // Awake at 21:00 in a night whose morning is 6:00: a re-settle planned for 2:00 is too far.
    const input = { ...awake([sleep("bedtime-2", "bedtime", ny("02:00"))], ny("06:00")), now: ny("21:10", 7), lastWakeAt: ny("21:00", 7) };
    expect(inspectBounds(input).details.map((d) => d.kind)).toEqual(["wake_window"]);
  });

  it("a plan of the night alone is not a plan without day sleep", () => {
    expect(inspectBounds(awake([night], ny("06:00"))).sleepProblems).toEqual([]);
    // By day, a plan that holds only a bedtime hours ahead is one.
    const evening = sleep("bedtime", "bedtime", ny("19:00"));
    expect(inspectBounds(awake([evening], null)).details.map((d) => d.kind)).toContain("no_day_sleep");
  });

  it("has words for the two checks of a first plan in the night", () => {
    expect(BOUNDS_PROBLEM_WORDS.night_row).toBe("no row for the night in progress");
    expect(BOUNDS_PROBLEM_WORDS.sleep_before_morning).toBe("sleep planned before the morning wake");
  });
});

describe("no day sleep is not raised when no nap could fit before bedtime (LUL-121)", () => {
  const ny = (hhmm: string) => new Date(`2026-12-08T${hhmm}:00-05:00`);
  const bedtime = (likely: string): PlanRow => ({
    id: "bedtime",
    kind: "bedtime",
    earliest: ny(likely).toISOString(),
    likely: ny(likely).toISOString(),
    latest: ny(likely).toISOString(),
    why: "Bedtime.",
  });
  /** A 14-week-old (wake windows up to 1 h 45 min), awake, with no nap logged today. */
  const base = (now: string, rows: PlanRow[]) => ({
    rows,
    now: ny(now),
    ageDays: 98,
    reference: referenceRow(98),
    lastWakeAt: null,
    openSleepId: null,
    napsLoggedToday: 0,
    timeZone: "America/New_York",
  });
  const kinds = (now: string, rows: PlanRow[]) => inspectBounds(base(now, rows)).details.map((d) => d.kind);

  it("21:00 with bedtime at 21:20: nothing is raised", () => {
    expect(kinds("21:00", [bedtime("21:20")])).toEqual([]);
    expect(inspectBounds(base("21:00", [bedtime("21:20")])).sleepProblems).toEqual([]);
  });

  it("an evening re-plan at 18:30 with bedtime at 19:15: nothing is raised", () => {
    expect(kinds("18:30", [bedtime("19:15")])).toEqual([]);
  });

  it("14:00 with bedtime at 19:15 is still a day without naps", () => {
    expect(kinds("14:00", [bedtime("19:15")])).toEqual(["no_day_sleep"]);
  });

  it("the limit is the top of the age's wake window, counted from now to the bedtime's likely time", () => {
    // 1 h 44 min before bedtime: no nap fits. 1 h 45 min: one could.
    expect(kinds("17:31", [bedtime("19:15")])).toEqual([]);
    expect(kinds("17:30", [bedtime("19:15")])).toEqual(["no_day_sleep"]);
    // A bedtime that is already past says nothing about a nap to come.
    expect(kinds("19:30", [bedtime("19:15")])).toEqual([]);
  });

  it("a plan with no bedtime row at all is not a day without naps, as before LUL-121", () => {
    const feed: PlanRow = { ...bedtime("10:00"), id: "feed-1", kind: "feed", why: "Feed." };
    expect(kinds("09:00", [feed])).toEqual([]);
    expect(inspectBounds(base("09:00", [feed])).sleepProblems).toEqual([]);
    expect(kinds("09:00", [])).toEqual([]);
  });

  it("a plan whose only bedtime is the night in progress is still a day without naps, as before", () => {
    const night: PlanRow = { ...bedtime("20:00"), sleepEventId: "s1" };
    night.likely = new Date("2026-12-07T20:00:00-05:00").toISOString();
    expect(kinds("03:15", [night])).toEqual(["no_day_sleep"]);
  });

  // P&D's three cases. Both conditions are needed: an evening bedtime (16:00 or later, or
  // before 5:00) and less than the age's longest wake window from now to it.
  it("P&D: 21:00, bedtime only: not flagged", () => {
    expect(kinds("21:00", [bedtime("21:30")])).toEqual([]);
  });

  it("P&D: 14:00, no naps, bedtime 19:00: flagged (an evening bedtime alone is not enough)", () => {
    expect(kinds("14:00", [bedtime("19:00")])).toEqual(["no_day_sleep"]);
    expect(inspectBounds(base("14:00", [bedtime("19:00")])).sleepProblems).toHaveLength(1);
  });

  it("P&D: 09:10, bedtime only: flagged, for an evening bedtime and for a bedtime soon after 9:10", () => {
    expect(kinds("09:10", [bedtime("19:00")])).toEqual(["no_day_sleep"]);
    // Close to now, but not an evening bedtime: a short time to it alone is not enough.
    expect(kinds("09:10", [bedtime("09:40")])).toEqual(["no_day_sleep"]);
  });

  it("is only for a bedtime in the evening or the night: a bedtime at 9:10 in the morning is still flagged", () => {
    expect(kinds("08:45", [bedtime("09:10")])).toEqual(["no_day_sleep"]);
    expect(kinds("15:40", [bedtime("15:59")])).toEqual(["no_day_sleep"]);
    expect(kinds("15:40", [bedtime("16:00")])).toEqual([]);
    // After midnight is still the night: a very late first bedtime.
    expect(kinds("00:10", [bedtime("00:30")])).toEqual([]);
  });
});

describe("LUL-117: no regular awake feed between bedtime and the first night feed", () => {
  // Every time is a UTC instant, and the log's local times are written in this zone.
  const TIME_ZONE = "UTC";
  const MIN = 60_000;
  const BEDTIME = Date.parse("2026-12-08T19:15:00.000Z");
  const iso = (hhmm: string, day = 8) => `2026-12-${String(day).padStart(2, "0")}T${hhmm}:00.000Z`;
  const around = (hhmm: string, day = 8) => {
    const likely = Date.parse(iso(hhmm, day));
    return {
      earliest: new Date(likely - 15 * MIN).toISOString(),
      likely: new Date(likely).toISOString(),
      latest: new Date(likely + 15 * MIN).toISOString(),
    };
  };
  const bedtime: PlanRow = {
    id: "bedtime",
    kind: "bedtime",
    ...around("19:15"),
    why: "Bedtime.",
    gradient: { idealDown: iso("19:15"), canWakeFrom: iso("06:30", 9), ladder: [] },
  };
  const feed = (id: string, hhmm: string, day = 8): PlanRow => ({
    id,
    kind: "feed",
    ...around(hhmm, day),
    why: "Usual feed spacing.",
  });
  const dreamFeed: PlanRow = {
    id: "dream-feed",
    kind: "dream_feed",
    ...around("22:30"),
    why: "Dream feed before the parents' bedtime.",
  };
  const WEEKS_17 = 17 * 7;
  // Half an hour before the fixture's bedtime, unless a test says when it is.
  const BEFORE_BEDTIME = new Date(BEDTIME - 30 * MIN);
  /** The sleep a started fixture row is tied to: open, and started at the row's likely time. */
  const openAtLikely = (rows: PlanRow[]) =>
    new Map(rows.flatMap((row) => (row.sleepEventId ? [[row.sleepEventId, new Date(row.likely)] as const] : [])));
  const kept = (rows: PlanRow[], ageDays: number | null = WEEKS_17, now: Date = BEFORE_BEDTIME) =>
    dropPostBedtimeFeeds(rows, ageDays, { now, timeZone: TIME_ZONE, sleepStarts: openAtLikely(rows) }).rows.map(
      (row) => row.id,
    );
  /** A bedtime row at a time of the 8th; `started` ties it to a logged sleep. */
  const bedtimeAt = (hhmm: string, started = false): PlanRow => ({
    ...bedtime,
    ...around(hhmm),
    gradient: { idealDown: iso(hhmm), canWakeFrom: iso("06:30", 9), ladder: [] },
    ...(started ? { sleepEventId: "sleep-1" } : {}),
  });

  it("a 17-week-old, bedtime 19:15: a feed the model planned for 20:15 is not kept, and is logged", () => {
    const rows = [feed("feed-3", "18:50"), bedtime, feed("feed-4", "20:15"), dreamFeed, feed("feed-n1", "03:30", 9)];
    const result = dropPostBedtimeFeeds(rows, WEEKS_17, { now: BEFORE_BEDTIME, timeZone: TIME_ZONE });
    expect(result.rows.map((row) => row.id)).toEqual(["feed-3", "bedtime", "dream-feed", "feed-n1"]);
    expect(result.dropped).toEqual([
      { rowId: "feed-4", detail: expect.stringMatching(/feed-4 at 20:15.*bedtime at 19:15/) },
    ]);
  });

  it("a feed at bedtime + 1 h is dropped whether or not a dream feed or a night feed is planned", () => {
    expect(kept([bedtime, feed("feed-4", "20:15")])).toEqual(["bedtime"]);
    expect(kept([bedtime, feed("feed-4", "20:15"), dreamFeed])).toEqual(["bedtime", "dream-feed"]);
    expect(kept([bedtime, feed("feed-4", "20:15"), feed("feed-n1", "03:30", 9)])).toEqual(["bedtime", "feed-n1"]);
  });

  it("keeps the dream feed at 22:30 and the night feed at 3:30", () => {
    const rows = [bedtime, dreamFeed, feed("feed-n1", "03:30", 9)];
    const result = dropPostBedtimeFeeds(rows, WEEKS_17, { now: BEFORE_BEDTIME, timeZone: TIME_ZONE });
    expect(result.dropped).toEqual([]);
    // Nothing to do: the same rows, not a copy.
    expect(result.rows).toBe(rows);
  });

  it("a dream feed inside the first two hours is never the awake feed", () => {
    const early: PlanRow = { ...dreamFeed, ...around("20:45") };
    expect(kept([bedtime, early])).toEqual(["bedtime", "dream-feed"]);
  });

  it("keeps a feed within 15 min of bedtime (the bedtime feed running late) and drops one a minute later", () => {
    expect(kept([bedtime, feed("feed-4", "19:25")])).toEqual(["bedtime", "feed-4"]);
    expect(kept([bedtime, feed("feed-4", "19:30")])).toEqual(["bedtime", "feed-4"]);
    expect(kept([bedtime, feed("feed-4", "19:31")])).toEqual(["bedtime"]);
  });

  it("keeps a top-up just before bedtime (18:50)", () => {
    expect(kept([feed("feed-3", "18:50"), bedtime])).toEqual(["feed-3", "bedtime"]);
  });

  it("no dream feed and no night feed: bedtime + 1 h 30 is dropped, bedtime + 2 h 30 is kept", () => {
    expect(kept([bedtime, feed("feed-4", "20:45"), feed("feed-5", "21:45")])).toEqual(["bedtime", "feed-5"]);
    // Bedtime + 2 h itself is where the span ends: that feed is the first feed of the night.
    expect(kept([bedtime, feed("feed-4", "21:14"), feed("feed-5", "21:15")])).toEqual(["bedtime", "feed-5"]);
  });

  it("with a dream feed the span runs to it: a regular feed between is dropped, one after it is kept", () => {
    expect(kept([bedtime, feed("feed-4", "21:45"), dreamFeed, feed("feed-5", "23:30")])).toEqual([
      "bedtime",
      "dream-feed",
      "feed-5",
    ]);
  });

  it("a feed that is due now is dropped like any other after a bedtime that has started", () => {
    const started = bedtimeAt("19:15", true);
    const now = new Date(iso("20:15"));
    expect(kept([started, { ...feed("feed-4", "20:15"), dueNow: true }], WEEKS_17, now)).toEqual(["bedtime"]);
  });

  describe("a bedtime that has not started (no sleep is tied to its row)", () => {
    // Bedtime was planned for 19:00 and it is 19:25: he is still awake.
    const now = new Date(iso("19:25"));

    it("keeps the bedtime feed that is due now: he is awake, and this is the feed before he goes down", () => {
      const rows = [bedtimeAt("19:00"), { ...feed("feed-4", "19:25"), dueNow: true }];
      const result = dropPostBedtimeFeeds(rows, WEEKS_17, { now, timeZone: TIME_ZONE });
      expect(result.dropped).toEqual([]);
      expect(result.rows).toBe(rows);
    });

    it("drops the same feed once the bedtime has started", () => {
      const rows = [bedtimeAt("19:00", true), { ...feed("feed-4", "19:25"), dueNow: true }];
      expect(kept(rows, WEEKS_17, now)).toEqual(["bedtime"]);
    });

    it("still drops a feed an hour from now (20:30)", () => {
      expect(kept([bedtimeAt("19:00"), feed("feed-4", "20:30")], WEEKS_17, now)).toEqual(["bedtime"]);
    });

    it("the 15 min run from now: a feed at now + 15 min is kept, one a minute later is dropped", () => {
      expect(kept([bedtimeAt("19:00"), feed("feed-4", "19:40")], WEEKS_17, now)).toEqual(["bedtime", "feed-4"]);
      expect(kept([bedtimeAt("19:00"), feed("feed-4", "19:41")], WEEKS_17, now)).toEqual(["bedtime"]);
    });

    it("a bedtime still ahead is measured from its own time, not from now", () => {
      const early = new Date(iso("18:00"));
      expect(kept([bedtimeAt("19:00"), feed("feed-4", "19:15")], WEEKS_17, early)).toEqual(["bedtime", "feed-4"]);
      expect(kept([bedtimeAt("19:00"), feed("feed-4", "19:16")], WEEKS_17, early)).toEqual(["bedtime"]);
    });
  });

  describe("a dream feed ends the span only within 5 h of bedtime", () => {
    const dreamFeedAt = (hhmm: string, day = 8): PlanRow => ({ ...dreamFeed, ...around(hhmm, day) });

    it("bedtime 19:00, a dream_feed row at 05:00: the night feed at 01:00 is kept", () => {
      const rows = [bedtimeAt("19:00"), feed("feed-n1", "01:00", 9), dreamFeedAt("05:00", 9)];
      expect(kept(rows)).toEqual(["bedtime", "feed-n1", "dream-feed"]);
    });

    it("a past bedtime and a dream feed the next evening, no second bedtime row: the day's feeds are kept", () => {
      const rows = [
        bedtimeAt("19:00", true),
        feed("feed-1", "07:00", 9),
        feed("feed-2", "11:00", 9),
        dreamFeedAt("22:30", 9),
      ];
      expect(kept(rows, WEEKS_17, new Date(iso("06:30", 9)))).toEqual(["bedtime", "feed-1", "feed-2", "dream-feed"]);
    });

    it("a dream feed at bedtime + 5 h still ends the span; a minute later the span ends at bedtime + 2 h", () => {
      expect(kept([bedtimeAt("19:00"), feed("feed-4", "21:30"), dreamFeedAt("00:00", 9)])).toEqual([
        "bedtime",
        "dream-feed",
      ]);
      expect(kept([bedtimeAt("19:00"), feed("feed-4", "21:30"), dreamFeedAt("00:01", 9)])).toEqual([
        "bedtime",
        "feed-4",
        "dream-feed",
      ]);
    });
  });

  describe("a bedtime that has started is measured from the sleep's logged start, when it is known", () => {
    // Planned for 19:00, asleep at 19:40.
    const now = new Date(iso("20:00"));
    const sleepStarts = new Map([["sleep-1", new Date(iso("19:40"))]]);
    const keptFromStart = (rows: PlanRow[]) =>
      dropPostBedtimeFeeds(rows, WEEKS_17, { now, timeZone: TIME_ZONE, sleepStarts }).rows.map((row) => row.id);

    it("the 15 min and the 2 h run from when he fell asleep", () => {
      expect(keptFromStart([bedtimeAt("19:00", true), feed("feed-4", "19:55")])).toEqual(["bedtime", "feed-4"]);
      expect(keptFromStart([bedtimeAt("19:00", true), feed("feed-4", "21:20")])).toEqual(["bedtime"]);
      expect(keptFromStart([bedtimeAt("19:00", true), feed("feed-4", "21:40")])).toEqual(["bedtime", "feed-4"]);
    });


    it("the log names the time he fell asleep", () => {
      const result = dropPostBedtimeFeeds([bedtimeAt("19:00", true), feed("feed-4", "21:20")], WEEKS_17, {
        now,
        timeZone: TIME_ZONE,
        sleepStarts,
      });
      expect(result.dropped).toEqual([
        { rowId: "feed-4", detail: expect.stringMatching(/feed-4 at 21:20.*bedtime at 19:40/) },
      ]);
    });
  });

  describe("a failed attempt at bedtime is not bedtime having started", () => {
    // The sleep tied to the bedtime row, by when it started and (if it has) ended.
    const keptWith = (rows: PlanRow[], now: string, start?: string, end?: string) =>
      dropPostBedtimeFeeds(rows, WEEKS_17, {
        now: new Date(iso(now)),
        timeZone: TIME_ZONE,
        ...(start ? { sleepStarts: new Map([["sleep-1", new Date(iso(start))]]) } : {}),
        ...(end ? { sleepEnds: new Map([["sleep-1", new Date(iso(end))]]) } : {}),
      }).rows.map((row) => row.id);

    it("down at 18:30, up at 18:40, bedtime planned for 19:30: the feed due now at 19:20 is kept", () => {
      const rows = [bedtimeAt("19:30", true), { ...feed("feed-4", "19:20"), dueNow: true }];
      expect(keptWith(rows, "19:20", "18:30", "18:40")).toEqual(["bedtime", "feed-4"]);
    });

    it("after a failed attempt the span is the unstarted one, from the row's likely time", () => {
      // Bedtime 19:30 is still ahead at 19:20: 19:45 is kept, 19:46 to 21:29 are dropped.
      const at1920 = (hhmm: string) =>
        keptWith([bedtimeAt("19:30", true), feed("feed-4", hhmm)], "19:20", "18:30", "18:40");
      expect(at1920("19:45")).toEqual(["bedtime", "feed-4"]);
      expect(at1920("19:46")).toEqual(["bedtime"]);
      expect(at1920("21:29")).toEqual(["bedtime"]);
      expect(at1920("21:30")).toEqual(["bedtime", "feed-4"]);
      // Overdue at 19:50: the 15 min run from now.
      const at1950 = (hhmm: string) =>
        keptWith([bedtimeAt("19:30", true), feed("feed-4", hhmm)], "19:50", "18:30", "18:40");
      expect(at1950("20:05")).toEqual(["bedtime", "feed-4"]);
      expect(at1950("20:06")).toEqual(["bedtime"]);
    });

    it("a sleep still open since 19:10: a feed at 20:00 is dropped", () => {
      expect(keptWith([bedtimeAt("19:00", true), feed("feed-4", "20:00")], "19:30", "19:10")).toEqual(["bedtime"]);
    });

    it("a sleep from 19:00 to 19:45 (ended, 20 min or more) at 19:50: a feed at 20:30 is dropped", () => {
      const rows = [bedtimeAt("19:00", true), feed("feed-4", "20:30")];
      expect(keptWith(rows, "19:50", "19:00", "19:45")).toEqual(["bedtime"]);
    });

    it("the line is 20 min: a sleep of 20 min has started the bedtime, one of 19 min has not", () => {
      // The feed at 19:30 is kept only when the row is unstarted and overdue (now 19:25).
      const rows = [bedtimeAt("19:00", true), feed("feed-4", "19:30")];
      expect(keptWith(rows, "19:25", "19:00", "19:20")).toEqual(["bedtime"]);
      expect(keptWith(rows, "19:25", "19:00", "19:19")).toEqual(["bedtime", "feed-4"]);
    });

    it("a tie to a deleted or unknown sleep (no start is known) is an unstarted bedtime", () => {
      const rows = [bedtimeAt("19:00", true), { ...feed("feed-4", "19:50"), dueNow: true }];
      expect(keptWith(rows, "19:40")).toEqual(["bedtime", "feed-4"]);
      // The end of the span stays at the row's likely time + 2 h.
      expect(keptWith([bedtimeAt("19:00", true), feed("feed-4", "20:30")], "19:40")).toEqual(["bedtime"]);
      expect(keptWith([bedtimeAt("19:00", true), feed("feed-4", "21:00")], "19:40")).toEqual(["bedtime", "feed-4"]);
    });
  });

  it("drops nothing from a plan with no bedtime row, and leaves naps and the bedtime alone", () => {
    expect(kept([feed("feed-4", "20:15")])).toEqual(["feed-4"]);
    const nap: PlanRow = { id: "nap-3", kind: "nap", ...around("20:15"), why: "Nap." };
    expect(kept([bedtime, nap])).toEqual(["bedtime", "nap-3"]);
  });

  it("each bedtime has its own span: tonight's in progress and tomorrow's", () => {
    const tomorrow: PlanRow = { ...bedtime, id: "bedtime-2", ...around("19:15", 9) };
    const rows = [bedtime, feed("feed-1", "20:15"), feed("feed-2", "07:00", 9), tomorrow, feed("feed-3", "20:15", 9)];
    expect(kept(rows)).toEqual(["bedtime", "feed-2", "bedtime-2"]);
  });

  it("starts at 8 weeks past the newborn bands: 56 days is skipped, 57 days is held to it", () => {
    const rows = [bedtime, feed("feed-4", "20:15")];
    expect(kept(rows, 56)).toEqual(["bedtime", "feed-4"]);
    expect(kept(rows, 57)).toEqual(["bedtime"]);
    // An age that is not known is never held to it.
    expect(kept(rows, null)).toEqual(["bedtime", "feed-4"]);
  });

  it("a 4-week-old's night feed at bedtime + 1 h 30 is kept", () => {
    expect(kept([bedtime, feed("feed-n1", "20:45")], 28)).toEqual(["bedtime", "feed-n1"]);
  });

  it.each([
    [14, "formula", "17:30"],
    [49, "breast", "17:00"],
  ] as const)("a newborn of %i days: the night feeds at the band's spacing are all kept, none moved", (ageDays, type, lastFed) => {
    const now = new Date(BEDTIME - 30 * MIN);
    const plan = {
      ...newbornFeedPlan({
        referenceAgeDays: ageDays,
        reference: referenceRow(ageDays),
        feedingTypes: [type],
        events: [],
        now,
        timeZone: TIME_ZONE,
      })!,
      lastFedAt: new Date(iso(lastFed)),
    };
    const filled = fillNewbornFeeds([bedtime], plan);
    const feeds = filled.filter((row) => row.kind === "feed");
    // The server planned the night's feeds, and one of them is where an older baby has none:
    // between bedtime + 15 min and bedtime + 2 h.
    expect(feeds.length).toBeGreaterThan(2);
    expect(
      feeds.filter((row) => {
        const after = Date.parse(row.likely) - BEDTIME;
        return after > 15 * MIN && after < 120 * MIN;
      }),
    ).toHaveLength(1);
    expect(newbornFeedGaps(filled, plan)).toEqual([]);
    // The same rows for a baby past the bands would lose that feed.
    expect(dropPostBedtimeFeeds(filled, 57, { now, timeZone: TIME_ZONE }).dropped).toHaveLength(1);

    const result = dropPostBedtimeFeeds(filled, ageDays, { now, timeZone: TIME_ZONE });
    expect(result.dropped).toEqual([]);
    expect(result.rows).toBe(filled);
    expect(newbornFeedGaps(result.rows, plan)).toEqual([]);
  });

  it("goes by the corrected age: born early, over 8 weeks from birth but under 8 weeks corrected, is skipped", () => {
    const rows = [bedtime, feed("feed-4", "20:15")];
    // Born 10 weeks ago and 6 weeks early: 70 days from birth, 28 days corrected.
    const early = babyAge("2026-09-29", "2026-11-10", "2026-12-08");
    expect(early.ageDays).toBe(70);
    expect(early.referenceAgeDays).toBe(28);
    expect(kept(rows, early.referenceAgeDays)).toEqual(["bedtime", "feed-4"]);
    // The same birth date at term is held to it.
    const term = babyAge("2026-09-29", null, "2026-12-08");
    expect(term.referenceAgeDays).toBe(70);
    expect(kept(rows, term.referenceAgeDays)).toEqual(["bedtime"]);
  });

  describe("LUL-129: keep post-bedtime planned feed when logged in same window on either of last 2 nights", () => {
    type HistoryEvent = {
      id: string;
      type: "sleep" | "feed_bottle" | "feed_breast" | "day_start";
      startAt: Date;
      endAt: Date | null;
      deletedAt: Date | null;
    };
    const ev = (
      id: string,
      type: HistoryEvent["type"],
      day: number,
      startHhmm: string,
      end?: { day: number; hhmm: string } | null,
      deletedAt: Date | null = null,
    ): HistoryEvent => ({
      id,
      type,
      startAt: new Date(iso(startHhmm, day)),
      endAt: end ? new Date(iso(end.hhmm, end.day)) : null,
      deletedAt,
    });
    const runWithHistory = (
      rows: PlanRow[],
      events: HistoryEvent[],
      ageDays: number | null = WEEKS_17,
      now: Date = BEFORE_BEDTIME,
    ) =>
      dropPostBedtimeFeeds(rows, ageDays, {
        now,
        timeZone: TIME_ZONE,
        sleepStarts: openAtLikely(rows),
        events,
      } as Parameters<typeof dropPostBedtimeFeeds>[2]);

    it("1. logged feed at bedtime + 1h45 last night keeps tonight's feed and records keptByHistory", () => {
      const rows = [bedtime, feed("feed-4", "20:15"), feed("feed-n1", "03:30", 9)];
      const events = [
        ev("sleep-y", "sleep", 7, "19:00", { day: 8, hhmm: "06:30" }),
        ev("feed-y", "feed_bottle", 7, "20:45", { day: 7, hhmm: "20:55" }),
      ];
      const result = runWithHistory(rows, events) as ReturnType<typeof dropPostBedtimeFeeds> & {
        keptByHistory?: { rowId: string; detail: string }[];
      };
      expect(result.rows.map((r) => r.id)).toEqual(["bedtime", "feed-4", "feed-n1"]);
      expect(result.dropped).toEqual([]);
      expect(result.keptByHistory).toEqual([
        { rowId: "feed-4", detail: expect.stringMatching(/feed-4 at 20:15/) },
      ]);
    });

    it("2. logged feed two nights ago only keeps tonight's feed", () => {
      const rows = [bedtime, feed("feed-4", "20:15"), feed("feed-n1", "03:30", 9)];
      const events = [
        ev("sleep-2n", "sleep", 6, "19:30", { day: 7, hhmm: "06:30" }),
        ev("feed-2n", "feed_breast", 6, "21:00", { day: 6, hhmm: "21:15" }),
        ev("sleep-y", "sleep", 7, "19:15", { day: 8, hhmm: "06:30" }),
      ];
      const result = runWithHistory(rows, events) as ReturnType<typeof dropPostBedtimeFeeds> & {
        keptByHistory?: { rowId: string; detail: string }[];
      };
      expect(result.rows.map((r) => r.id)).toEqual(["bedtime", "feed-4", "feed-n1"]);
      expect(result.dropped).toEqual([]);
      expect(result.keptByHistory).toHaveLength(1);
    });

    it("3. logged feed three nights ago only is still dropped", () => {
      const rows = [bedtime, feed("feed-4", "20:15"), feed("feed-n1", "03:30", 9)];
      const events = [
        ev("sleep-3n", "sleep", 5, "19:15", { day: 6, hhmm: "06:30" }),
        ev("feed-3n", "feed_bottle", 5, "21:00", { day: 5, hhmm: "21:10" }),
      ];
      const result = runWithHistory(rows, events);
      expect(result.rows.map((r) => r.id)).toEqual(["bedtime", "feed-n1"]);
      expect(result.dropped.map((d) => d.rowId)).toEqual(["feed-4"]);
    });

    it("4. no logs keeps existing LUL-117 drop behavior", () => {
      const rows = [bedtime, feed("feed-4", "20:15")];
      const result = runWithHistory(rows, []);
      expect(result.rows.map((r) => r.id)).toEqual(["bedtime"]);
      expect(result.dropped.map((d) => d.rowId)).toEqual(["feed-4"]);
    });

    it("5. deleted feed in window on last night does not count and tonight's feed is dropped", () => {
      const rows = [bedtime, feed("feed-4", "20:15")];
      const events = [
        ev("sleep-y", "sleep", 7, "19:00", { day: 8, hhmm: "06:30" }),
        ev("feed-y-del", "feed_bottle", 7, "20:45", { day: 7, hhmm: "20:55" }, new Date(iso("20:56", 7))),
      ];
      const result = runWithHistory(rows, events);
      expect(result.rows.map((r) => r.id)).toEqual(["bedtime"]);
      expect(result.dropped.map((d) => d.rowId)).toEqual(["feed-4"]);
    });

    it("6. feed just outside window (bedtime + 10 min or bedtime + 2h05 with no dream feed) is dropped", () => {
      const rows = [bedtime, feed("feed-4", "20:15")];
      const tooEarly = [
        ev("sleep-y", "sleep", 7, "19:00", { day: 8, hhmm: "06:30" }),
        ev("feed-early", "feed_bottle", 7, "19:10", { day: 7, hhmm: "19:20" }),
      ];
      expect(runWithHistory(rows, tooEarly).dropped.map((d) => d.rowId)).toEqual(["feed-4"]);

      const tooLate = [
        ev("sleep-y", "sleep", 7, "19:00", { day: 8, hhmm: "06:30" }),
        ev("feed-late", "feed_bottle", 7, "21:05", { day: 7, hhmm: "21:15" }),
      ];
      expect(runWithHistory(rows, tooLate).dropped.map((d) => d.rowId)).toEqual(["feed-4"]);
    });

    it("7. night with no logged bedtime does not count", () => {
      const rows = [bedtime, feed("feed-4", "20:15")];
      const events = [
        // Daytime nap only, no night bedtime sleep on Dec 7.
        ev("nap-y", "sleep", 7, "14:00", { day: 7, hhmm: "15:15" }),
        ev("feed-y", "feed_bottle", 7, "20:45", { day: 7, hhmm: "20:55" }),
      ];
      const result = runWithHistory(rows, events);
      expect(result.rows.map((r) => r.id)).toEqual(["bedtime"]);
      expect(result.dropped.map((d) => d.rowId)).toEqual(["feed-4"]);
    });

    it("with a dream feed within 5h, matches the bedtime + 15m to dream feed window on prior nights", () => {
      // Tonight bedtime 19:15, dream feed 22:30 (+3h15). Planned regular feed at 21:45 is inside.
      const rows = [bedtime, feed("feed-4", "21:45"), dreamFeed];
      // Last night bedtime 19:00, feed logged at 21:30 (+2h30: > 2h, but < 3h15 dream-feed span) -> kept!
      const withFeed = [
        ev("sleep-y", "sleep", 7, "19:00", { day: 8, hhmm: "06:30" }),
        ev("feed-y", "feed_bottle", 7, "21:30", { day: 7, hhmm: "21:40" }),
      ];
      const keptResult = runWithHistory(rows, withFeed);
      expect(keptResult.rows.map((r) => r.id)).toEqual(["bedtime", "feed-4", "dream-feed"]);
      expect(keptResult.dropped).toEqual([]);

      // Last night only had the dream feed itself at 22:15 (+3h15 = exact boundary) -> does NOT count -> dropped!
      const dreamOnly = [
        ev("sleep-y", "sleep", 7, "19:00", { day: 8, hhmm: "06:30" }),
        ev("feed-df", "feed_bottle", 7, "22:15", { day: 7, hhmm: "22:25" }),
      ];
      const droppedResult = runWithHistory(rows, dreamOnly);
      expect(droppedResult.rows.map((r) => r.id)).toEqual(["bedtime", "dream-feed"]);
      expect(droppedResult.dropped.map((d) => d.rowId)).toEqual(["feed-4"]);
    });

    it("newborn path (<= 56 days) stays completely unchanged", () => {
      const rows = [bedtime, feed("feed-4", "20:15")];
      const result = runWithHistory(rows, [], 56) as ReturnType<typeof dropPostBedtimeFeeds> & {
        keptByHistory?: { rowId: string; detail: string }[];
      };
      expect(result.rows).toBe(rows);
      expect(result.dropped).toEqual([]);
      expect(result.keptByHistory).toEqual([]);
    });
  });
});

describe("LUL-137 internal field leak guard", () => {
  it("catches bottleHistoryLast7d, estimatedVolumeMl, and estimatedVolumeOz in parent-facing text", () => {
    expect(findInternalLeak("Based on bottleHistoryLast7d, offer a bottle.")).toBe(
      "bottleHistoryLast7d",
    );
    expect(findInternalLeak("Her estimatedVolumeMl is 115 to 120.")).toBe("estimatedVolumeMl");
    expect(findInternalLeak("Her estimatedVolumeOz is 4 oz.")).toBe("estimatedVolumeOz");
  });
});
