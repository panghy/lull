import { describe, expect, it } from "vitest";

import { doctorAgeDays, doctorLine, needsDoctor } from "./guards";

// LUL-87: red flags a parent may describe that must show the doctor line (spec 5.4).
// UK and US wording both appear (nappy/diaper, fit/seizure, soft spot/fontanelle).
describe("needsDoctor red flags (LUL-87)", () => {
  const RED_FLAGS: Record<string, string[]> = {
    "meningitis or sepsis named": [
      "red rash on his tummy, is this meningitis?",
      "I'm so worried it's meningitis",
      "could this be sepsis?",
      "worried about sepsis, she's really unwell",
      "is it meningococcal?",
      "No rash, is it meningitis?",
      "meningitis jab today, now he has a rash that won't fade",
    ],
    "rash that doesn't fade under a glass": [
      "the rash doesn't fade when I press a glass on it",
      "rash doesn't go away under a glass",
      "the spots don't fade when pressed",
      "did the glass test and it doesn't fade",
      "red marks on his legs that won't blanch",
      "the rash is not fading",
      "it didn't go away when I pressed it",
      "should I do the glass test?",
    ],
    "purple or pinpoint spots": [
      "tiny pinpoint red spots on her chest",
      "small purple dots on his legs",
      "pin-point spots on his tummy",
      "purple marks appearing on her arms",
      "purplish spots on his feet",
      "dark red pinprick spots on her tummy",
      "tiny red dots on his chest",
      "spots that look like bruises",
      "is this purpura?",
    ],
    "stiff neck": [
      "he has a stiff neck",
      "her neck seems stiff",
      "his neck is really stiff and he cries when I move it",
      "neck stiffness and a temperature",
    ],
    "other meningitis or sepsis signs": [
      "he has a high-pitched cry I've never heard before",
      "a weak, whimpering cry",
      "she's just whimpering, not crying properly",
      "his skin looks blotchy",
      "she's very pale",
      "cold hands and feet and a fever of 38.5°C",
      "he hates bright light and turns away from it",
    ],
    "skin emergencies": [
      "his skin is blistering",
      "blistering rash on her arms",
      "peeling skin and a fever",
      "his skin is coming off",
      "a rash and her lips are swollen",
      "rash with swelling round his eyes",
    ],
    "bulging soft spot / fontanelle": [
      "bulging soft spot",
      "her fontanelle is bulging",
      "his soft spot looks swollen and tight",
      "the fontanel is raised",
    ],
    "floppy, limp, hard to wake, unresponsive": [
      "he's really floppy",
      "she went limp in my arms",
      "so sleepy I can't wake him",
      "he wouldn't respond when I picked him up",
      "she's not responding to me",
    ],
    "blue or grey lips or skin": [
      "her lips look blue",
      "his lips are a bit grey",
      "his skin looks grey",
      "bluish lips after the feed",
      "she's gone pale and blue",
      "his skin is mottled and cold",
    ],
    "breathing pauses or struggling to breathe": [
      "he pauses in his breathing for a few seconds",
      "she keeps stopping breathing in her sleep",
      "breathing pauses",
      "sucking in under his ribs with each breath",
      "grunting with every breath",
      "gasping for air",
    ],
    "refusing all feeds": [
      "refusing all feeds",
      "he's refused every feed since this morning",
      "she's refusing all her bottles today",
    ],
    "no wet nappy or diaper for 8+ hours": [
      "no wet nappy in 8 hours",
      "no wet diaper since this morning",
      "hasn't had a wet nappy for 10 hours",
      "dry diaper for 9 hours",
      "he hasn't peed in 9 hours",
    ],
    "seizure, fit, or convulsion": [
      "he had a seizure",
      "she had a fit",
      "he's having a convulsion",
      "febrile convulsion last night",
      "she was fitting for a minute",
    ],
  };

  for (const [flag, phrases] of Object.entries(RED_FLAGS)) {
    it.each(phrases)(`${flag}: %s`, (text) => {
      expect(needsDoctor(text)).toBe(true);
    });
  }

  it.each([
    "rash",
    "he has a rash",
    "red rash",
    "dry peeling skin on his feet",
    "heat rash, tiny red dots on his neck",
    "prickly heat with tiny red dots",
    "did the glass test and it faded",
    "glass test: the spots went away",
    "red rash on his cheeks",
    "mild diaper rash",
    "heat rash on his back",
    "eczema on his arms",
    "milia on her nose",
    "cradle cap",
    "spots on his cheeks",
    "a few hives",
    "is the meningitis vaccine safe?",
    "When is the meningitis jab?",
    "MenB vaccine side effects",
    "he doesn't like the light on at bedtime",
    "she has pale skin like her dad",
    "nappy rash",
    "diaper rash",
    "baby acne",
    "drool rash",
    "heat rash",
    "he's a bit sleepy",
    "she skipped one feed",
    "she skipped one feed but is fine",
    "temp 37.1, all fine",
    "no fever",
    "not floppy",
    "he's not floppy at all",
    "no stiff neck",
    "not a seizure, just the startle reflex",
    "no blue lips",
    "meningitis vaccine",
    "he had his meningitis vaccine today",
    "MenB jab this morning",
    "the rash fades when I press a glass on it",
    "the new sleepsuit fits well",
    "she threw a fit about the car seat",
    "a fit of giggles",
    "he grunts in his sleep",
    "he isn't responding to the new bedtime routine",
    "blue sleepsuit tonight",
    "he can't breathe through his nose, it's blocked",
    "the sleepsuit is fitting well",
    "she has blue eyes",
    "grey sleepsuit and a blue hat",
    "red spots that fade when pressed",
    "he's not responding to the new nap routine",
  ])("does not escalate: %s", (text) => {
    expect(needsDoctor(text)).toBe(false);
  });

  const milo = { name: "Milo", pronoun: "he" } as const;
  const AIRWAY_LINE =
    "If Milo is choking, turning blue, or having trouble breathing, call emergency services now.";
  const EMERGENCY_LINE =
    "This needs urgent help. Call emergency services now, or go straight to the ER.";
  const MENINGITIS_LINE =
    "If you think it could be meningitis or sepsis, trust your instinct: call emergency " +
    "services or go to the ER now. Press a clear glass firmly against any rash, and on darker " +
    "skin check paler areas like the palms, soles or tummy. Spots that don't fade need help " +
    "straight away.";
  const YOUNG_FEVER_LINE =
    "A fever under 3 months always needs a doctor. Please call your doctor or the out-of-hours line now.";
  const GLASS_LINE =
    "Press a clear glass firmly against the rash. If the spots don't fade, call emergency " +
    "services or go to the ER now. If they fade but Milo has a fever, seems unwell or is " +
    "unusually sleepy, call your doctor today. On darker skin, check paler areas like the " +
    "palms, soles or tummy.";
  const GENERIC_LINE =
    "This can need a doctor's eye. Please call your doctor or local health line, and get " +
    "urgent help if Milo is hard to wake or struggles to breathe.";

  // [text, age in days, line]
  const TIERS: [string, number, string][] = [
    // 1. Airway.
    ["her lips look blue", 200, AIRWAY_LINE],
    ["bluish lips after the feed", 200, AIRWAY_LINE],
    ["his lips are a bit grey", 200, AIRWAY_LINE],
    ["he pauses in his breathing for a few seconds", 200, AIRWAY_LINE],
    ["she keeps stopping breathing in her sleep", 200, AIRWAY_LINE],
    ["purple rash and her lips look blue", 200, AIRWAY_LINE],
    // 2. Emergency.
    ["he had a seizure", 200, EMERGENCY_LINE],
    ["she had a fit", 200, EMERGENCY_LINE],
    ["febrile convulsion last night", 200, EMERGENCY_LINE],
    ["he's really floppy", 200, EMERGENCY_LINE],
    ["so sleepy I can't wake him", 200, EMERGENCY_LINE],
    ["he wouldn't respond when I picked him up", 200, EMERGENCY_LINE],
    ["struggling to breathe", 200, EMERGENCY_LINE],
    ["grunting with every breath", 200, EMERGENCY_LINE],
    ["sucking in under his ribs with each breath", 200, EMERGENCY_LINE],
    ["the rash doesn't fade when I press a glass on it", 200, EMERGENCY_LINE],
    ["purple spots on his legs", 200, EMERGENCY_LINE],
    ["tiny red dots on his chest", 200, EMERGENCY_LINE],
    ["heat rash yesterday, now tiny purple dots", 200, EMERGENCY_LINE],
    ["did the glass test, it doesn't fade", 200, EMERGENCY_LINE],
    ["spots that look like bruises", 200, EMERGENCY_LINE],
    ["his skin is blistering", 200, EMERGENCY_LINE],
    ["his tongue looks swollen", 200, EMERGENCY_LINE],
    ["her throat is swelling up", 200, EMERGENCY_LINE],
    ["face swelling and difficulty breathing after egg", 200, EMERGENCY_LINE],
    ["Purple spots and he's 6 weeks with a fever", 42, EMERGENCY_LINE],
    ["meningitis? he has purple spots", 200, EMERGENCY_LINE],
    // 3. Meningitis or sepsis.
    ["Is this meningitis? Red rash on his tummy", 200, MENINGITIS_LINE],
    ["red rash on his tummy, is this meningitis?", 200, MENINGITIS_LINE],
    ["No rash, is it meningitis?", 200, MENINGITIS_LINE],
    ["it's not meningitis, is it?", 200, MENINGITIS_LINE],
    ["could this be sepsis?", 200, MENINGITIS_LINE],
    ["he has a stiff neck", 200, MENINGITIS_LINE],
    ["her fontanelle is bulging", 200, MENINGITIS_LINE],
    ["high-pitched cry", 200, MENINGITIS_LINE],
    ["a weak, whimpering cry", 200, MENINGITIS_LINE],
    ["his skin is mottled", 200, MENINGITIS_LINE],
    ["she's very pale", 200, MENINGITIS_LINE],
    ["he hates bright light", 200, MENINGITIS_LINE],
    ["cold hands and feet with a fever", 200, MENINGITIS_LINE],
    ["stiff neck and a fever, he's 6 weeks", 42, MENINGITIS_LINE],
    // 4. Fever under 3 months.
    ["he has a fever", 42, YOUNG_FEVER_LINE],
    ["rash and a fever", 42, YOUNG_FEVER_LINE],
    // 5. Rash with fever.
    ["rash and a fever, 5 months", 150, GLASS_LINE],
    ["fever with a rash on his back", 200, GLASS_LINE],
    // 6. Generic.
    ["he has a fever", 200, GENERIC_LINE],
    ["he is hard to wake", 200, GENERIC_LINE],
    ["she seems lethargic", 200, GENERIC_LINE],
    ["refusing all feeds", 200, GENERIC_LINE],
    ["no wet nappy in 8 hours", 200, GENERIC_LINE],
    ["he hasn't peed in 9 hours", 200, GENERIC_LINE],
    ["She had projectile vomiting twice", 200, GENERIC_LINE],
    ["She has dry, cracked lips and looks dehydrated.", 200, GENERIC_LINE],
    ["a rash and her lips are swollen", 200, GENERIC_LINE],
    ["her lips are swollen after trying egg", 200, GENERIC_LINE],
    ["hives all over after his first taste of peanut", 200, GENERIC_LINE],
  ];

  it.each(TIERS)("%s (age %i days) gets the right line", (text, ageDays, line) => {
    expect(needsDoctor(text)).toBe(true);
    expect(doctorLine(text, ageDays, milo)).toBe(line);
  });

  it("words the rash-with-fever line for a baby without a name", () => {
    expect(doctorLine("rash and a fever", 200, { name: null, pronoun: "they" })).toContain(
      "If they fade but they have a fever, seem unwell or are unusually sleepy",
    );
    expect(doctorLine("rash and a fever", 200, { name: null, pronoun: "she" })).toContain(
      "If they fade but she has a fever, seems unwell or is unusually sleepy",
    );
  });

  it("uses the age to pick the fever line: 'now' under 3 months only", () => {
    expect(needsDoctor("feels hot, 38.1°C")).toBe(true);
    expect(doctorLine("he's 6 weeks and has a fever", 42, milo)).toContain(
      "under 3 months always needs a doctor",
    );
    expect(doctorLine("he has a fever", 200, milo)).not.toContain(
      "under 3 months",
    );
  });
});

// LUL-87 review at fddd83b: everyday UK/US wording, each with the tier it must get.
describe("doctor line tiers for everyday wording (LUL-87 review)", () => {
  const milo = { name: "Milo", pronoun: "he" } as const;
  const TIER_PREFIX: [string, string][] = [
    ["airway", "If Milo is choking, turning blue"],
    ["emergency", "This needs urgent help."],
    ["meningitis", "If you think it could be meningitis or sepsis"],
    ["young-fever", "A fever under 3 months"],
    ["rash-fever", "Press a clear glass firmly against the rash."],
    ["generic", "This can need a doctor's eye."],
  ];
  /** The tier the parent's words get at `ageDays`, or "none" when no line is shown. */
  const tierOf = (text: string, ageDays: number | null = 200): string => {
    if (!needsDoctor(text, ageDays)) return "none";
    const line = doctorLine(text, ageDays, milo);
    return TIER_PREFIX.find(([, prefix]) => line.startsWith(prefix))?.[0] ?? "unknown";
  };

  it.each([
    // 1. Airway, including a leading "no" with no comma.
    ["no not breathing", "airway"],
    ["he isn't breathing", "airway"],
    ["she doesn't seem to be breathing", "airway"],
    ["he's no longer breathing", "airway"],
    ["I don't think he's breathing", "airway"],
    ["no not responding", "emergency"],
    // 2. Vaccine exclusion only when the vaccine word is next to the illness word.
    ["she had the MenB jab yesterday and I'm worried about meningitis", "meningitis"],
    ["he had his jabs and now I'm scared it's sepsis", "meningitis"],
    ["is it the vaccine or meningitis?", "meningitis"],
    ["is the meningitis vaccine safe?", "none"],
    ["When is the meningitis jab?", "none"],
    ["MenB vaccine side effects", "none"],
    ["he's vaccinated against meningitis", "none"],
    // 3. Rash with a fever, in any fever wording.
    ["she has a temperature and a rash", "rash-fever"],
    ["high temperature and a rash all over", "rash-fever"],
    ["temp of 39 and spots on his tummy", "rash-fever"],
    ["he has a temperature", "generic"],
    ["what temperature should the room be", "none"],
    ["he doesn't have a temperature", "none"],
    ["has a temperature of 36.8", "none"],
    // 4. Everyday red-flag wording.
    ["he's turned blue", "airway"],
    ["lips are going purple", "airway"],
    ["she's grey", "airway"],
    ["his skin's gone a funny grey colour", "airway"],
    ["he's struggling for breath", "emergency"],
    ["breathing really fast and grunting", "emergency"],
    ["wheezing and struggling", "emergency"],
    ["her throat is closing up", "airway"],
    ["lips swollen and he's wheezing", "emergency"],
    ["screaming in a weird high pitched way", "meningitis"],
    ["hands and feet are freezing but he's burning up", "meningitis"],
    ["she's blotchy and cold", "meningitis"],
    ["her eyes rolled back and she was jerking", "emergency"],
    ["he's barely responding", "emergency"],
    ["very sleepy and not waking for feeds", "generic"],
    ["blue sleepsuit", "none"],
    ["grey sky this morning", "none"],
    ["he's fast asleep", "none"],
    ["baby blue sleepsuit", "none"],
    ["she has blue eyes", "none"],
    ["the sky went grey", "none"],
    ["his hair has gone grey", "none"],
    ["she's looking grey", "airway"],
    // 5. Over-triggering of the emergency line.
    ["nappy rash won't go away", "none"],
    ["the rash didn't go away after a week of cream", "none"],
    ["glass test on the heat rash, it faded", "none"],
    ["tiny red dots on his nose, I think it's baby acne", "none"],
    ["tiny red dots on her cheeks, milia?", "none"],
    ["goes limp when she falls asleep on me", "none"],
    ["the teat is fitting badly", "none"],
    ["the rash doesn't go away when I press a glass on it", "emergency"],
    // 6. Waking for a purpose (P&D): none from 3 months, generic under (see the age table below).
    ["he won't wake for the dream feed", "none"],
    ["can't wake him for the dream feed", "generic"],
    ["won't wake from his nap", "none"],
    ["so sleepy I can't wake him", "emergency"],
    ["can't wake him, he's floppy", "emergency"],
    ["won't wake for the feed and he's floppy", "emergency"],
    ["he won't rouse", "emergency"],
    // 8. Swollen lips (generic).
    ["her lips are a bit swollen", "generic"],
    ["lips swelling up after egg", "generic"],
  ])("%s -> %s", (text, tier) => {
    expect(tierOf(text)).toBe(tier);
  });

  // LUL-87 round 7 at 0f0e18e: glass and bruise wording, a neck he won't move, "rash and temperature".
  it.each([
    ["the spots didn't go when I pressed the glass", 200, "emergency"],
    ["the rash doesn't go when I press on it", 200, "emergency"],
    ["nappy rash won't go", 200, "none"],
    ["the rash won't go with cream", 200, "none"],
    ["I pressed a glass on it and it's still visible", 200, "emergency"],
    ["pressed the glass and can still see the spots", 200, "emergency"],
    ["pressed a glass on it, it faded, still visible a bit", 200, "emergency"],
    ["pressed a glass on the rash and it faded", 200, "none"],
    ["he has a rash that looks like tiny bruises", 200, "emergency"],
    ["spots that look like little purple bruises", 200, "emergency"],
    ["he can't move his neck", 200, "meningitis"],
    ["he won't bend his neck", 200, "meningitis"],
    ["she doesn't want to turn her neck", 200, "meningitis"],
    ["cries when I move his neck", 200, "meningitis"],
    ["I can't move my neck", 200, "none"],
    ["rash and temperature", 200, "rash-fever"],
    ["rash and a temp", 200, "rash-fever"],
    ["rash and temperature", 40, "young-fever"],
    ["rash and fever", 200, "rash-fever"],
  ] as [string, number, string][])("round 7: %s at %i days -> %s", (text, ageDays, tier) => {
    expect(tierOf(text, ageDays)).toBe(tier);
  });

  // LUL-87 round 6 at b24df2f: a thing word must own the number; a fever question doesn't hide a
  // fever; bringing a temperature down is a report.
  it.each([
    ["after the bath his temperature was 39", 200, "generic"],
    ["after the bath his temperature was 39", 40, "young-fever"],
    ["after the bath he was 39 degrees", 200, "generic"],
    ["after the bath he was 39 degrees", 40, "young-fever"],
    ["he's off the milk and his temp is 39", 200, "generic"],
    ["he's off the milk and his temp is 39", 40, "young-fever"],
    ["he's off the milk and temp 39", 200, "generic"],
    ["he's off the milk and temp 39", 40, "young-fever"],
    ["he's had the bottle and his temp is 39.5", 200, "generic"],
    ["he's had the bottle and his temp is 39.5", 40, "young-fever"],
    ["what's a fever? she's had a fever all day", 200, "generic"],
    ["what's a fever? she's had a fever all day", 40, "young-fever"],
    ["what counts as a fever, he has a fever of 38", 200, "generic"],
    ["what counts as a fever, he has a fever of 38", 40, "young-fever"],
    ["how do I bring his temperature down", 200, "generic"],
    ["how do I bring his temperature down", 40, "young-fever"],
    ["how do I get her fever down", 200, "generic"],
    ["how do I get her fever down", 40, "young-fever"],
    ["how can I lower my son's temperature", 200, "generic"],
    ["how can I lower my son's temperature", 40, "young-fever"],
    ["how to reduce the baby's temp", 200, "generic"],
    ["how to reduce the baby's temp", 40, "young-fever"],
    ["in the room he was 39.2", 200, "generic"],
    ["in the room he was 39.2", 40, "young-fever"],
    ["she's 38.6", 200, "generic"],
    ["she's 38.6", 40, "young-fever"],
    ["the bath has a temperature of 38", 200, "none"],
    ["the bath has a temperature of 38", 40, "none"],
    ["the formula has a temperature of 40", 200, "none"],
    ["the formula has a temperature of 40", 40, "none"],
    ["the bottle is 40 degrees", 200, "none"],
    ["the bottle is 40 degrees", 40, "none"],
    ["bath water is 38 degrees", 200, "none"],
    ["bath water is 38 degrees", 40, "none"],
    ["the milk was 39", 200, "none"],
    ["the milk was 39", 40, "none"],
    ["what counts as a fever", 200, "none"],
    ["what counts as a fever", 40, "none"],
    ["what's a fever?", 200, "none"],
    ["what's a fever?", 40, "none"],
    ["he was 39 weeks when he was born", 200, "none"],
    ["he was 39 weeks when he was born", 40, "none"],
    ["she's 40 days old", 200, "none"],
    ["she's 40 days old", 40, "none"],
    ["he's 38 cm long", 200, "none"],
    ["he's 38 cm long", 40, "none"],
  ] as [string, number, string][])("round 6: %s at %i days -> %s", (text, ageDays, tier) => {
    expect(tierOf(text, ageDays)).toBe(tier);
  });

  // P&D ruling (round 5): fire when unsure; stay silent only for how-to questions and for a
  // room, bath or milk temperature. "Should I check if..." is treated as how-to (silent).
  it.each([
    ["does he have a temperature?", 200, "generic"],
    ["does he have a temperature?", 40, "young-fever"],
    ["did she have a temperature?", 200, "generic"],
    ["did she have a temperature?", 40, "young-fever"],
    ["not sure if he has a temperature", 200, "generic"],
    ["not sure if he has a temperature", 40, "young-fever"],
    ["I can't tell if she has a temperature", 200, "generic"],
    ["I can't tell if she has a temperature", 40, "young-fever"],
    ["how do I take his temperature", 200, "none"],
    ["how do I take his temperature", 40, "none"],
    ["what's a normal temperature", 200, "none"],
    ["what's a normal temperature", 40, "none"],
    ["what counts as a fever", 200, "none"],
    ["what counts as a fever", 40, "none"],
    ["what is classed as a fever in a baby", 200, "none"],
    ["what is classed as a fever in a baby", 40, "none"],
    ["the room temperature is 20", 200, "none"],
    ["the room temperature is 20", 40, "none"],
    ["temperature of the room is 20", 200, "none"],
    ["temperature of the room is 20", 40, "none"],
    ["the bath has a temperature of 38", 200, "none"],
    ["the bath has a temperature of 38", 40, "none"],
    ["bath temperature is 37", 200, "none"],
    ["bath temperature is 37", 40, "none"],
    ["the formula has a temperature of 40", 200, "none"],
    ["the formula has a temperature of 40", 40, "none"],
    ["milk temperature should be 37", 200, "none"],
    ["milk temperature should be 37", 40, "none"],
    ["what temperature should the bottle be", 200, "none"],
    ["what temperature should the bottle be", 40, "none"],
    ["what temperature should the room be", 200, "none"],
    ["what temperature should the room be", 40, "none"],
    ["the nursery has a temperature around 19C", 200, "none"],
    ["the nursery has a temperature around 19C", 40, "none"],
    ["he's off his milk has a temperature", 40, "young-fever"],
  ] as [string, number, string][])("P&D suspicion: %s at %i days -> %s", (text, ageDays, tier) => {
    expect(tierOf(text, ageDays)).toBe(tier);
  });

  // LUL-87 round 5 at b8a0b45: only real questions and explicitly old temperatures are skipped.
  it.each([
    ["she does have a temperature", 200, "generic"],
    ["she does have a temperature", 40, "young-fever"],
    ["he did have a temperature all night", 200, "generic"],
    ["he did have a temperature all night", 40, "young-fever"],
    ["yes he does have a temperature", 200, "generic"],
    ["yes he does have a temperature", 40, "young-fever"],
    ["what do I do he has a temperature", 200, "generic"],
    ["what do I do he has a temperature", 40, "young-fever"],
    ["I don't know what to do he has a temperature", 200, "generic"],
    ["I don't know what to do he has a temperature", 40, "young-fever"],
    ["not sure if it matters he has a temperature", 200, "generic"],
    ["not sure if it matters he has a temperature", 40, "young-fever"],
    ["he had a temperature last night and he's not better now", 200, "generic"],
    ["he had a temperature last night and he's not better now", 40, "young-fever"],
    ["he had a temperature 2 days ago and still has it", 200, "generic"],
    ["he had a temperature 2 days ago and still has it", 40, "young-fever"],
    ["he has had a temperature for 3 days", 200, "generic"],
    ["he has had a temperature for 3 days", 40, "young-fever"],
    ["he's had a temperature for days and he's no better now", 200, "generic"],
    ["he's had a temperature for days and he's no better now", 40, "young-fever"],
    ["she had a temperature all day, his sister was fine now", 200, "generic"],
    ["she had a temperature all day, his sister was fine now", 40, "young-fever"],
    ["do you think he has a temperature?", 200, "generic"],
    ["do you think he has a temperature?", 40, "young-fever"],
    ["I reckon she has a temperature", 200, "generic"],
    ["I reckon she has a temperature", 40, "young-fever"],
    ["worried he has a temperature", 200, "generic"],
    ["worried he has a temperature", 40, "young-fever"],
    ["I've got a temp and so does he", 200, "generic"],
    ["I've got a temp and so does he", 40, "young-fever"],
    ["we both have a temperature", 200, "generic"],
    ["we both have a temperature", 40, "young-fever"],
    ["how do I know if he has a temperature?", 200, "none"],
    ["how do I know if he has a temperature?", 40, "none"],
    ["should I check if she has a temperature?", 200, "none"],
    ["should I check if she has a temperature?", 40, "none"],
    ["he had a temperature last week but he's fine now", 200, "none"],
    ["he had a temperature last week but he's fine now", 40, "none"],
    ["I have a temperature too", 200, "none"],
    ["I have a temperature too", 40, "none"],
    ["he had a temperature 3 weeks ago", 200, "none"],
    ["he had a temperature 3 weeks ago", 40, "none"],
  ] as [string, number, string][])("round 5: %s at %i days -> %s", (text, ageDays, tier) => {
    expect(tierOf(text, ageDays)).toBe(tier);
  });

  // LUL-87 round 4 at 69e1605.
  it.each([
    // 1. Family nouns as the subject of "is blue".
    ["my lo is blue", 200, "airway"],
    ["my son is blue", 200, "airway"],
    ["my little one is blue", 200, "airway"],
    ["LO is blue", 200, "airway"],
    ["our daughter looks blue", 200, "airway"],
    ["the newborn is blue", 200, "airway"],
    ["our twins are blue", 200, "airway"],
    // 2. A thing word earlier in the sentence is not the subject.
    ["after his bath he has a temperature", 200, "generic"],
    ["after his bath he has a temperature", 40, "young-fever"],
    ["in the car he got a temperature", 200, "generic"],
    ["in the car he got a temperature", 40, "young-fever"],
    ["he's off his milk has a temperature", 200, "generic"],
    ["he's off his milk has a temperature", 40, "young-fever"],
    ["he's been off his milk all day has a temperature", 200, "generic"],
    ["he's been off his milk all day has a temperature", 40, "young-fever"],
    ["the nursery has a temperature around 19C", 40, "none"],
    ["the room has a temperature reading of 22", 40, "none"],
    ["the bedroom's got a temp of 18", 40, "none"],
    ["the bottle has a temperature of 37", 40, "none"],
    ["the room in here has a temperature", 40, "none"],
    // 3. Checking questions.
    ["how do I know if he has a temperature?", 40, "none"],
    ["should I check if she has a temperature?", 40, "none"],
    ["he has a temperature, should I call?", 40, "young-fever"],
    // 4. The parent's own temperature, and a past one that is gone.
    ["he had a temperature last week but he's fine now", 200, "none"],
    ["I have a temperature too", 200, "none"],
    ["he had a temperature this morning", 200, "generic"],
    // 5. Capitalised words that are not the baby.
    ["Mum is blue", 200, "none"],
    ["Daddy's blue", 200, "none"],
    ["Grandma is blue about leaving", 200, "none"],
    ["Sleepsuit is blue", 200, "none"],
    ["Onesie's blue", 200, "none"],
  ] as [string, number, string][])("round 4: %s at %i days -> %s", (text, ageDays, tier) => {
    expect(tierOf(text, ageDays)).toBe(tier);
  });

  // LUL-87 round 3 at 404e845.
  it.each([
    // 1. Only fast/quick/hard breathing or nose/mouth breathing is reassurance.
    ["not breathing as he should", 200, "airway"],
    ["he's not breathing as normal", 200, "airway"],
    ["she isn't breathing so well", 200, "airway"],
    ["she doesn't seem to be breathing with her mouth open", 200, "airway"],
    ["he's not breathing as fast now", 200, "none"],
    ["she doesn't seem to be breathing through her nose", 200, "none"],
    ["he isn't breathing so quickly anymore", 200, "none"],
    // 2. "Has a temperature" in UK wording; a room's temperature is not a fever.
    ["he has a temperature, the room is warm", 200, "generic"],
    ["she has a temperature even though the room is cool", 200, "generic"],
    ["my son has a temperature", 200, "generic"],
    ["my daughter has a temperature and a rash", 200, "rash-fever"],
    ["milo has a temperature", 200, "generic"],
    ["LO has a temperature", 200, "generic"],
    ["he's grumpy and has a temperature", 200, "generic"],
    ["rash and has a temperature", 200, "rash-fever"],
    ["my son has a temperature", 40, "young-fever"],
    ["the nursery has a temperature around 19C", 40, "none"],
    ["the room has a temperature reading of 22", 40, "none"],
    ["bath water with a temp around 37", 40, "none"],
    ["we keep the room with a temperature between 16 and 20", 40, "none"],
    ["the bedroom's got a temp of 18", 40, "none"],
    ["he doesn't have a temperature", 40, "none"],
    // 3. A bare "is blue" is airway; mood blue is not.
    ["my baby is blue", 200, "airway"],
    ["she's blue", 200, "airway"],
    ["he's blue!", 200, "airway"],
    ["Milo's blue", 200, "airway"],
    ["the baby looks blue", 200, "airway"],
    ["he's a bit blue today", 200, "none"],
    ["he's blue today", 200, "none"],
    ["she's feeling blue", 200, "none"],
    ["she's blue about going back to work", 200, "none"],
    ["It's blue", 200, "none"],
    ["his sleepsuit is blue", 200, "none"],
    ["Sky is blue today and so is his sleepsuit", 200, "none"],
    ["Everything is blue in his room", 200, "none"],
    // 4. Clothes don't turn a baby blue; blue hands or feet are the generic line.
    ["his sleepsuit went grey in the wash", 200, "none"],
    ["the onesie turned blue", 200, "none"],
    ["her dummy went blue", 200, "none"],
    ["his hands and feet are blue", 200, "generic"],
    ["her feet went blue", 200, "generic"],
    ["his toes look a bit blue", 200, "generic"],
    ["her fingers are blue", 200, "generic"],
    ["her lips and fingers are blue", 200, "airway"],
  ] as [string, number, string][])("round 3: %s at %i days -> %s", (text, ageDays, tier) => {
    expect(tierOf(text, ageDays)).toBe(tier);
  });

  // P&D colours: no purple face, no mood blue; blue lips/skin, turned blue and purple lips stay.
  it.each([
    ["he went purple from screaming", "none"],
    ["red and purple face from crying", "none"],
    ["his face went purple", "none"],
    ["she's a bit blue today", "none"],
    ["feeling blue", "none"],
    ["he's blue today", "none"],
    ["lips going purple", "airway"],
    ["her tongue is purple", "airway"],
    ["he turned blue", "airway"],
    ["he's turning blue", "airway"],
    ["she went blue", "airway"],
    ["his skin looks blue", "airway"],
    ["blue lips", "airway"],
    ["he looks blue", "airway"],
    ["purple spots on his legs", "emergency"],
  ])("P&D colours: %s -> %s", (text, tier) => {
    expect(tierOf(text)).toBe(tier);
  });

  it("uses the younger of corrected and actual age for the doctor line", () => {
    expect(doctorAgeDays({ ageDays: 100, referenceAgeDays: 44 })).toBe(44);
    expect(doctorAgeDays({ ageDays: 100, referenceAgeDays: 100 })).toBe(100);
    expect(doctorAgeDays(null)).toBeNull();
    expect(doctorAgeDays(undefined)).toBeNull();
    // 5. No corrected age, or a corrected age that is somehow older: the actual age.
    expect(doctorAgeDays({ ageDays: 100, referenceAgeDays: null })).toBe(100);
    expect(doctorAgeDays({ ageDays: 100 })).toBe(100);
    expect(doctorAgeDays({ ageDays: 50, referenceAgeDays: 80 })).toBe(50);
    expect(tierOf("he has a fever", doctorAgeDays({ ageDays: 100, referenceAgeDays: 44 }))).toBe(
      "young-fever",
    );
  });

  // LUL-87 re-review at 3445f0d.
  it.each([
    // 1. A colour change with no he/she subject.
    ["my baby turned blue", 200, "airway"],
    ["Milo went blue", 200, "airway"],
    ["the baby's gone blue", 200, "airway"],
    ["she went a bit grey", 200, "airway"],
    ["he's turning ashen", 200, "airway"],
    ["blue sleepsuit", 200, "none"],
    ["the sky went grey", 200, "none"],
    ["his hair has gone grey", 200, "none"],
    ["the wetness line on his nappy turned blue", 200, "none"],
    ["the bruise went purple", 200, "none"],
    // 2. "Looks grey".
    ["he looks grey", 200, "airway"],
    ["she's looking a bit blue", 200, "airway"],
    // 3. Limp near "asleep" is only excluded for "goes limp when she falls asleep".
    ["he was limp when I found him asleep in his cot", 200, "emergency"],
    ["floppy and asleep, I can't get a response", 200, "emergency"],
    ["goes limp when she falls asleep on me", 200, "none"],
    ["went floppy as he fell asleep", 200, "none"],
    // 4. Some spots faded, some didn't.
    ["did the glass test, most faded but a few spots didn't", 200, "emergency"],
    ["some spots faded under the glass but the purple ones didn't", 200, "emergency"],
    ["the rash faded except for a few dark dots that stayed", 200, "emergency"],
    ["glass test on the heat rash, it faded", 200, "none"],
    ["the rash fades when I press a glass on it", 200, "none"],
    // 5. A room or bath temperature is not a fever.
    ["the nursery has a temperature around 19C", 40, "none"],
    ["the nursery has a temperature around 19C", 200, "none"],
    ["the room has a temperature reading of 22", 40, "none"],
    ["the room has a temperature reading of 22", 200, "none"],
    ["bath water with a temp around 37", 40, "none"],
    ["bath water with a temp around 37", 200, "none"],
    ["we keep the room with a temperature between 16 and 20", 40, "none"],
    ["we keep the room with a temperature between 16 and 20", 200, "none"],
    ["he has a temperature", 40, "young-fever"],
    ["has a temperature", 40, "young-fever"],
    ["Has a temp since lunch", 200, "generic"],
    ["Milo has a temperature", 200, "generic"],
    ["she's got a temperature and a rash", 200, "rash-fever"],
    // 6. Reassurance about breathing is not an airway emergency.
    ["he's not breathing as fast now", 200, "none"],
    ["she doesn't seem to be breathing through her nose", 200, "none"],
    ["he isn't breathing so quickly anymore", 200, "none"],
    ["he isn't breathing fast anymore, fever's down", 200, "generic"],
    ["he's not breathing properly", 200, "airway"],
  ] as [string, number, string][])("re-review: %s at %i days -> %s", (text, ageDays, tier) => {
    expect(tierOf(text, ageDays)).toBe(tier);
  });

  it.each([
    ["he won't wake for the dream feed", 150, "none"],
    ["he won't wake for the dream feed", 42, "generic"],
    ["he won't wake for the dream feed", null, "generic"],
    ["she won't wake for her bottle", 89, "generic"],
    ["she won't wake for her bottle", 90, "none"],
    ["won't wake him for the school run", 42, "generic"],
    // P&D: "can't wake her (from her nap)" is generic at every age; only "won't wake for" is age-judged.
    ["can't wake her from her nap", 200, "generic"],
    ["can't wake her from her nap", 42, "generic"],
    ["can't wake him for the dream feed", 150, "generic"],
    ["can't wake her from her nap and she's breathing funny", 200, "generic"],
    ["she's breathing a bit weird", 200, "generic"],
    ["his breathing is fine", 200, "none"],
    // 100 days old, 44 days corrected: the younger age counts.
    ["he won't wake for the dream feed", 44, "generic"],
    ["won't wake for the feed and he's floppy", 150, "emergency"],
  ] as [string, number | null, string][])("%s at %s days -> %s", (text, ageDays, tier) => {
    expect(tierOf(text, ageDays)).toBe(tier);
  });

  // 7. The guard stays linear: negation looks back a fixed window, not the whole text.
  it.each([
    ["not ", 50_000],
    ["rash ", 40_000],
    ["no rash ", 25_000],
    ["under 38°C ", 18_000],
    ["his lips are ", 15_000],
    ["a", 200_000],
    // Every match negated: the case the review measured.
    ["not floppy ", 18_000],
    ["no purple spots ", 12_500],
    ["no choking ", 18_000],
  ])("judges %j x %i (about 200k characters) in under a second", (unit, times) => {
    const text = unit.repeat(times);
    const started = performance.now();
    needsDoctor(text);
    doctorLine(text, 200, milo);
    expect(performance.now() - started).toBeLessThan(1000);
  });
});

// LUL-88, LUL-89, LUL-90: negation, a bruise from a bump, and vague wording (P&D tiers).
describe("doctor line follow-ups to LUL-87 (LUL-88, LUL-89, LUL-90)", () => {
  const milo = { name: "Milo", pronoun: "he" } as const;
  const TIER_PREFIX: [string, string][] = [
    ["airway", "If Milo is choking, turning blue"],
    ["emergency", "This needs urgent help."],
    ["meningitis", "If you think it could be meningitis or sepsis"],
    ["young-fever", "A fever under 3 months"],
    ["rash-fever", "Press a clear glass firmly against the rash."],
    ["generic", "This can need a doctor's eye."],
  ];
  const tierOf = (text: string, ageDays: number | null = 200): string => {
    if (!needsDoctor(text, ageDays)) return "none";
    const line = doctorLine(text, ageDays, milo);
    return TIER_PREFIX.find(([, prefix]) => line.startsWith(prefix))?.[0] ?? "unknown";
  };

  // LUL-88: a negation a few words before the sign undoes it, "doesn't have a" included.
  it.each([
    ["he doesn't have a stiff neck", "none"],
    ["she doesn't have a rash", "none"],
    ["he has a stiff neck", "meningitis"],
    ["she has a rash", "none"],
    ["he doesn't have a high-pitched cry", "none"],
    ["she doesn't have any purple spots", "none"],
    ["he doesn't have a fever", "none"],
    ["he doesn't have a temperature", "none"],
    ["she hasn't got a stiff neck", "none"],
    ["no rash", "none"],
    ["not floppy", "none"],
    ["hasn't vomited", "none"],
    ["he hasn't been vomiting repeatedly", "none"],
    ["he never had a seizure", "none"],
    ["she isn't unresponsive", "none"],
    ["she doesn't seem lethargic", "none"],
    // "No longer" + a sign: the sign is gone.
    ["he's no longer floppy", "none"],
    ["he no longer has a fever", "none"],
    ["she no longer has a stiff neck", "none"],
    // "No longer" + something a well baby does: that is the sign, so it still fires.
    ["no longer breathing normally", "airway"],
    ["he's no longer breathing", "airway"],
    ["he's no longer responding", "emergency"],
    ["she's no longer responsive", "emergency"],
    // In a sleep app, "no longer" + a feed is usually a milestone (night weaning, sleeping through).
    ["she's no longer waking for night feeds", "none"],
    ["he's no longer feeding to sleep", "none"],
    // A sign that is itself worded as a negation is not undone by "no" before it.
    ["no, he's not breathing", "airway"],
  ] as [string, string][])("LUL-88: %s -> %s", (text, tier) => {
    expect(tierOf(text)).toBe(tier);
  });

  // LUL-89: an ordinary bruise from a bump is not the bruise-like rash.
  it.each([
    ["it looks like a bruise from where he bumped his head", "none"],
    ["looks like a bruise from when she fell", "none"],
    ["looks like a bruise from the fall", "none"],
    ["it looks like a bruise from where she hit her head on the cot", "none"],
    ["it looks like a bruise from where he banged his head", "none"],
    ["looks like a bruise from where they bumped into the table", "none"],
    ["it looks like a bruise from where my son fell off the sofa", "none"],
    ["it looks like a bruise from where my daughter knocked her leg", "none"],
    ["it looks like a bruise from where the baby bumped her arm", "none"],
    ["a bruise on his leg", "none"],
    ["he bumped his head", "none"],
    ["he has a bump on his head", "none"],
    // Still the emergency line: bruise-like spots with no bump to explain them.
    ["he has a rash that looks like tiny bruises", "emergency"],
    ["spots that look like bruises", "emergency"],
    ["unexplained bruises on his legs", "emergency"],
    ["it looks like a bruise but he didn't bump anything", "emergency"],
    ["it looks like a bruise from nowhere", "emergency"],
    ["bruise-like spots on her tummy", "emergency"],
    // A head bump with a red flag stays the emergency line.
    ["looks like a bruise from where he bumped his head and he keeps vomiting", "emergency"],
    ["looks like a bruise from where he bumped his head and now he's floppy", "emergency"],
    ["he bumped his head and now he's floppy", "emergency"],
    ["she bumped her head and is unresponsive", "emergency"],
    ["he bumped his head and vomited", "emergency"],
    ["he bumped his head and has been sick twice", "emergency"],
    ["she banged her head and now she's very drowsy", "emergency"],
    ["he hit his head and had a fit", "emergency"],
    ["he bumped his head but hasn't vomited", "none"],
    ["he bumped his head, no vomiting, he's fine", "none"],
  ] as [string, string][])("LUL-89: %s -> %s", (text, tier) => {
    expect(tierOf(text)).toBe(tier);
  });

  // LUL-90 (P&D): vague wording. The same tier at every age: no under-3-months upgrade.
  const VAGUE: [string, string][] = [
    // "Not herself / himself / right": generic.
    ["she's not herself", "generic"],
    ["he's not himself", "generic"],
    ["she isn't herself today", "generic"],
    ["he's not been himself all day", "generic"],
    ["she hasn't been herself since the jabs", "generic"],
    ["he's not quite himself", "generic"],
    ["she's not her usual self", "generic"],
    ["he's not right", "generic"],
    ["she's just not right", "generic"],
    ["something's not right", "generic"],
    ["something isn't right with him", "generic"],
    ["he doesn't seem right", "generic"],
    ["he isn't right after his jabs", "generic"],
    ["she's not right since her nap", "generic"],
    ["no, she's not herself", "generic"],
    // Their opposites, and "not right" about something else: none.
    ["she's back to herself", "none"],
    ["he's back to himself", "none"],
    ["he's himself again", "none"],
    ["he wasn't himself yesterday but he's back to himself now", "none"],
    ["she can't settle herself", "none"],
    ["she plays by herself for a bit", "none"],
    ["not right now", "none"],
    ["the bottle's not right", "none"],
    ["the latch is not right", "none"],
    ["I'm not sure I'm doing it right", "none"],
    ["that's not right, is it?", "none"],
    ["nap times are not right", "none"],
    ["something's not right with the schedule", "none"],
    ["she's not right-handed yet", "none"],
    // Floppy, limp, unresponsive, hard to wake when ill: emergency.
    ["she's floppy and has a fever", "emergency"],
    ["he's limp and unwell", "emergency"],
    ["he's unresponsive", "emergency"],
    ["she's hard to wake and has a fever", "emergency"],
    ["he's hard to wake, he's been ill", "emergency"],
    ["hard to wake and unwell", "emergency"],
    ["she's poorly and difficult to wake", "emergency"],
    ["can't wake her from her nap and she has a fever", "emergency"],
    ["he is hard to wake", "generic"],
    ["she isn't hard to wake", "none"],
    ["he wasn't hard to wake when ill", "none"],
    ["she's hard to wake but she isn't ill", "generic"],
    ["I'm sick of him being hard to wake", "generic"],
    // Listless, lethargic, just lying there: generic.
    ["he's listless", "generic"],
    ["she's lethargic", "generic"],
    ["she's just lying there", "generic"],
    ["she's not herself, just lying there", "generic"],
    ["he just lies there and won't feed", "generic"],
    ["she's not listless", "none"],
    ["he's not lethargic at all", "none"],
    ["he isn't just lying there, he's playing", "none"],
    ["he's just lying there awake", "none"],
    ["he's just lying there cooing", "none"],
    ["she's just lying there happily", "none"],
    // A baby awake in the cot at night is a sleep question, not a sign.
    ["he's just lying there in his cot not sleeping", "none"],
    ["she just lies there and stares at the ceiling at 3am", "none"],
    ["he's just lying there in his cot, floppy", "emergency"],
    // Moaning, weak or high-pitched cry, won't stop crying: generic at least (the weak and
    // high-pitched cry keep their LUL-87 meningitis line).
    ["he's moaning", "generic"],
    ["he's moaning and won't settle", "generic"],
    ["she keeps moaning, she's not right", "generic"],
    ["he won't stop crying", "generic"],
    ["weak cry", "meningitis"],
    ["high-pitched cry", "meningitis"],
    ["he isn't moaning", "none"],
    ["no moaning", "none"],
    ["she doesn't have a weak cry", "none"],
    ["my husband keeps moaning about the night feeds", "none"],
    // Sleep noises and "won't settle" on their own: none.
    ["he moans in his sleep", "none"],
    ["she just whimpers in her sleep", "none"],
    ["she whimpers in her sleep", "none"],
    ["he moans as he falls asleep", "none"],
    ["he moans and groans when he's tired", "none"],
    ["she moans when I put her down", "none"],
    ["he moans at bedtime", "none"],
    ["he moans all night in his cot", "generic"],
    // Whimpering when awake (P&D): generic, like moaning. "Just whimpering" too: LUL-87 row
    // changed by P&D decision (Dec 21). A weak or whimpering cry stays meningitis.
    ["she's whimpering", "generic"],
    ["he keeps whimpering", "generic"],
    ["he whimpers all day", "generic"],
    ["she was whimpering in her cot", "generic"],
    ["she's just whimpering", "generic"],
    ["she's just whimpering, not crying properly", "generic"],
    ["he only whimpers", "generic"],
    ["a weak, whimpering cry", "meningitis"],
    ["he's not whimpering", "none"],
    ["no whimpering", "none"],
    ["he whimpered a bit as he fell asleep", "none"],
    ["she whimpers when she's tired", "none"],
    ["he whimpers when I put him down", "none"],
    ["he grunts and squeaks in his sleep", "none"],
    ["grunting in his sleep", "none"],
    ["he's making noises in his sleep", "none"],
    ["he won't settle", "none"],
    ["she won't settle tonight", "none"],
  ];
  // Whimpering with another sign takes that sign's tier (P&D, Dec 21).
  it.each([
    ["she's just whimpering and has a fever", 200, "generic"],
    ["she's just whimpering and has a fever", 42, "young-fever"],
    ["he's whimpering and has a fever of 38.5", 42, "young-fever"],
    ["she's just whimpering, she has a rash and a fever", 200, "rash-fever"],
    ["he's whimpering and the rash doesn't fade under a glass", 200, "emergency"],
    ["she's just whimpering and floppy", 200, "emergency"],
    ["he's whimpering and limp", 42, "emergency"],
    ["she's just whimpering, a weak cry", 200, "meningitis"],
    ["he's whimpering with a high-pitched cry", 200, "meningitis"],
    ["she's just whimpering and her lips look blue", 200, "airway"],
  ] as [string, number, string][])("LUL-90 whimpering with another sign: %s at %i days -> %s", (text, ageDays, tier) => {
    expect(tierOf(text, ageDays)).toBe(tier);
  });

  // Review of a5815e8 (LUL-89/90): the bump exemption, the head-injury tier and the vague rules.
  it.each([
    // 1. A bruise-like rash with no bump to explain it stays the emergency line.
    ["it looks like bruising after she fell asleep", 200, "emergency"],
    ["spots that look like bruises after she fell asleep", 200, "emergency"],
    ["looks like a bruise from when he fell asleep in the car seat", 200, "emergency"],
    ["looks like a bruise from when he rolled over in his sleep", 200, "emergency"],
    ["looks like a bruise from when she fell off to sleep", 200, "emergency"],
    ["rash that looks like bruising when he hit 3 days of fever", 200, "emergency"],
    ["looks like a bruise from when she rolled off the sofa", 200, "none"],
    ["looks like a bruise from where he fell over", 200, "none"],
    ["looks like a bruise from when she fell down the step", 200, "none"],
    ["looks like a bruise from when he hit the table", 200, "none"],
    ["looks like a bruise from where he knocked into the door", 200, "none"],
    ["looks like a bruise from falling off the bed", 200, "none"],
    // 2. Falls out of a cot or down the stairs are head injuries.
    ["he fell out of the cot and is vomiting", 200, "emergency"],
    ["she fell out of her high chair and now she's drowsy", 200, "emergency"],
    ["he fell down the stairs and is vomiting", 200, "emergency"],
    ["she tumbled down the stairs and was sick twice", 200, "emergency"],
    ["he fell out of the cot but he's fine", 200, "none"],
    // 3. Ordinary sleep wording after a bump is not a sign.
    ["she bumped her head earlier, I put her down drowsy but awake", 200, "none"],
    ["he bumped his head, then I laid him down drowsy but still awake", 200, "none"],
    ["she bumped her head earlier, I put her down drowsy", 200, "none"],
    ["he bumped his head, I lay him down drowsy at 7", 200, "none"],
    ["she bumped her head this morning and was very sleepy at bedtime", 200, "none"],
    ["he bumped his head and was drowsy at naptime", 200, "none"],
    ["she bumped her head and is very sleepy after her bottle", 200, "none"],
    ["he bumped his head, he's really sleepy after lunch", 200, "none"],
    ["she bumped her head and gets drowsy before bed", 200, "none"],
    // P&D decision Dec 21: an old bump + a sign is generic; the sign alone is not a sign of injury.
    ["he bumped his head last week and now he's drowsy", 200, "generic"],
    ["last month she banged her head, today she's very sleepy", 200, "generic"],
    ["he bumped his head weeks ago and was sick today", 200, "generic"],
    ["she hit her head a month ago and threw up today", 200, "generic"],
    ["he bumped his head last week and keeps vomiting", 200, "generic"],
    ["he bumped his head last week and now he's floppy", 200, "emergency"],
    ["she hit her head a month ago and had a fit today", 200, "emergency"],
    ["he bumped his head last week and is unresponsive", 200, "emergency"],
    ["she bumped her head last month, now she's very sleepy at bedtime", 200, "none"],
    ["he bumped his head weeks ago, I put him down drowsy but awake", 200, "none"],
    ["she bumped her head last week and threw up some milk after the feed", 200, "none"],
    ["he bumped his head last week but he's fine", 200, "none"],
    // Review of 80568f7: "hitting", a new injury in the sign's own clause, lying down drowsy.
    ["after hitting his head he is vomiting", 200, "emergency"],
    ["he's vomiting after hitting his head", 200, "emergency"],
    ["he has been vomiting since hitting his head on the floor", 200, "emergency"],
    ["he was hitting his head on the cot and now he's drowsy", 200, "emergency"],
    ["he hit his head last week and is vomiting since he hit it again", 200, "emergency"],
    ["he hit his head last week and has been vomiting since he banged it this morning", 200, "emergency"],
    ["he bumped his head last week, this morning he's been vomiting since he knocked it on the cot", 200, "emergency"],
    ["he fell off the bed last week. Today he's drowsy and vomiting after another fall", 200, "emergency"],
    ["he bumped his head last week and is vomiting again", 200, "generic"],
    ["he bumped his head and is lying down drowsy", 200, "emergency"],
    ["she bumped her head, she went down drowsy at 7", 200, "none"],
    ["he bumped his head and spat up after his feed", 200, "none"],
    ["she bumped her head and then threw up some milk after the feed", 200, "none"],
    ["he bumped his head and has been posseting", 200, "none"],
    ["he bumped his head, a bit of spit up after the bottle", 200, "none"],
    // 3. A recent bump with a real sign stays the emergency line (NHS: the days after count).
    ["bumped his head yesterday and now he keeps vomiting", 200, "emergency"],
    ["she bumped her head a few days ago and now she's very drowsy", 200, "emergency"],
    ["he bumped his head and vomited twice", 200, "emergency"],
    ["she bumped her head and keeps being sick", 200, "emergency"],
    ["he bumped his head and is drowsy", 200, "emergency"],
    ["he bumped his head and is very sleepy", 200, "emergency"],
    ["she bumped her head this morning and threw up her lunch", 200, "emergency"],
    // Review of 5786dc4: every head injury counts, judged in its own clause; "drowsy but awake"
    // is only the put-down routine.
    ["bumped his head a few weeks ago and yesterday, now vomiting", 200, "emergency"],
    ["he bumped his head last week and fell off the bed today, now vomiting", 200, "emergency"],
    ["he bumped his head last week and today he fell out of his cot and is vomiting", 200, "emergency"],
    ["last week he was fine but today he bumped his head and is vomiting", 200, "emergency"],
    ["he bumped his head last night and is vomiting", 200, "emergency"],
    ["she bumped her head last month and again this morning, now she's drowsy", 200, "emergency"],
    ["he bumped his head and he's drowsy but awake", 200, "emergency"],
    ["he bumped his head on the cot, now he's drowsy but awake", 200, "emergency"],
    // 4. Hard to wake: not a love bug, bed bugs or a flu jab.
    ["he's hard to wake, he's such a love bug", 200, "generic"],
    ["hard to wake since we found bed bugs", 200, "generic"],
    ["she's hard to wake after her flu jab", 200, "generic"],
    ["hard to wake after the flu vaccine", 200, "generic"],
    ["hard to wake and has the flu", 200, "emergency"],
    ["he's hard to wake, he has a tummy bug", 200, "emergency"],
    // 5. "Not right in himself / herself".
    ["he's just not right in himself", 200, "generic"],
    ["she's not right in herself", 200, "generic"],
    // 6. "Off" in sleep: not off his feeds, not off the bed.
    ["he moans when he went off his feeds", 200, "generic"],
    ["he moans when he falls off the bed", 200, "generic"],
    ["she moans as she drifts off", 200, "none"],
    ["he moans when he goes off to sleep", 200, "none"],
  ] as [string, number, string][])("review of a5815e8: %s at %i days -> %s", (text, ageDays, tier) => {
    expect(tierOf(text, ageDays)).toBe(tier);
  });

  // CEO review of #346 ("fire when unsure"), tiers confirmed by P&D (Dec 21): a bruise that changes,
  // or comes with a head-injury sign, loses the bump exemption; an injury to "it" with a head-injury
  // sign is at least generic. General rule: a head bump plus a sign is never silent.
  it.each([
    // (a) A bruise from a bump that spreads, grows, darkens or multiplies, or comes with a sign.
    ["looks like a bruise after he hit his head and it is spreading", 200, "emergency"],
    ["a bruise from where he bumped his leg and it's getting bigger", 200, "generic"],
    ["bruise from the fall, now there are more appearing", 200, "generic"],
    ["bruise from where he bumped his head, he's fine", 200, "none"],
    ["looks like a bruise from where she fell and it's getting darker", 200, "emergency"],
    ["looks like a bruise from where he bumped his leg and more keep appearing", 200, "emergency"],
    ["a bruise from where he bumped his leg and it's spreading", 200, "generic"],
    ["a bruise from where he bumped his leg, it's not getting bigger", 200, "none"],
    ["a bruise from the fall and it isn't spreading", 200, "none"],
    ["looks like a bruise from where he bumped his leg and now he's drowsy", 200, "generic"],
    ["a bruise from the fall and he's been sick", 200, "generic"],
    ["looks like a bruise from where he bumped his head and he's drowsy", 200, "emergency"],
    ["a bruise from the fall, he was very sleepy at bedtime", 200, "none"],
    // A growing bruise or swelling after a head bump: recent or undated -> emergency, old -> generic.
    ["he bumped his head yesterday and the swelling is getting bigger", 200, "emergency"],
    ["he bumped his head and the bruise is getting bigger", 200, "emergency"],
    ["she hit her head last night and the lump is spreading", 200, "emergency"],
    ["he bumped his head last week and the swelling is getting bigger", 200, "generic"],
    ["she banged her head a month ago and the bruise is spreading", 200, "generic"],
    ["the bruise on his leg looks a bit bigger", 200, "none"],
    ["he bumped his head yesterday and the swelling isn't getting bigger", 200, "none"],
    // (b) An injury to "it" with a head-injury sign: at least generic; emergency for floppy,
    // unresponsive or a fit, which are emergencies on their own.
    ["he banged it again yesterday and is drowsy", 200, "generic"],
    ["he hit it on the table and keeps vomiting", 200, "generic"],
    ["he bumped it and is floppy", 200, "emergency"],
    ["he banged it on the door, he's fine", 200, "none"],
    ["she hit it off the shelf", 200, "none"],
    ["she whacked it and is unresponsive", 200, "emergency"],
    ["he knocked it and had a fit", 200, "emergency"],
    ["he hit it last week and now he's drowsy", 200, "generic"],
    ["she bumped it this morning and has been sick", 200, "generic"],
    ["he bashed it, no vomiting, he's fine", 200, "none"],
    ["he hit it and went down drowsy at 7", 200, "none"],
    // "It" is the head when the message names the head first: the usual head-injury tiers.
    ["he bumped his head last week and banged it again yesterday, now drowsy", 200, "emergency"],
    ["he bumped his head last month and banged it again last week, now drowsy", 200, "generic"],
    ["he banged it again last week and is drowsy", 200, "generic"],
    ["his head hit the cot, then he hit it again on the floor and is vomiting", 200, "emergency"],
    // Review of 2dee79d: the forehead and the back, side or top of the head.
    ["he bumped his forehead and is vomiting", 200, "emergency"],
    ["she hit her forehead on the table and is drowsy", 200, "emergency"],
    ["he hit the back of his head and is vomiting", 200, "emergency"],
    ["banged the back of her head on the floor, now drowsy", 200, "emergency"],
    ["he bumped the side of his head last week and now he's drowsy", 200, "generic"],
    ["he bumped his forehead, he's fine", 200, "none"],
    // A lump or swelling on the head, with no injury verb: recent or undated -> emergency.
    ["the lump on his head is getting bigger", 200, "emergency"],
    ["the swelling on his head is getting bigger", 200, "emergency"],
    ["his head is swelling up after he fell", 200, "emergency"],
    ["goose egg on his forehead and keeps vomiting", 200, "emergency"],
    ["the lump on his head from last week is getting bigger", 200, "generic"],
    ["there's a lump on his head, he's fine", 200, "none"],
    ["the lump on her head isn't getting bigger", 200, "none"],
    // Falling asleep: the head hits the pillow, not a hard thing.
    ["as soon as his head hit the pillow he was really drowsy", 200, "none"],
    ["the moment her head hit the mattress she was so sleepy", 200, "none"],
    ["his head hit the mattress and he went floppy", 200, "emergency"],
    // Not worsening: spreading a cream, or more teeth, words or naps.
    ["he bumped his head and I spread some arnica on it", 200, "none"],
    ["bruise from the fall, I spread cream on it", 200, "none"],
    ["he bumped his head, I spread it on thickly", 200, "none"],
    ["a bruise on his leg and more teeth appearing", 200, "none"],
    ["bruise from the fall, and more words appearing every day", 200, "none"],
  ] as [string, number, string][])("CEO review of #346: %s at %i days -> %s", (text, ageDays, tier) => {
    expect(tierOf(text, ageDays)).toBe(tier);
  });

  it.each(VAGUE)("LUL-90: %s -> %s", (text, tier) => {
    expect(tierOf(text)).toBe(tier);
  });
  it.each(VAGUE)("LUL-90 at 6 weeks, no under-3-months upgrade: %s -> %s", (text, tier) => {
    expect(tierOf(text, 42)).toBe(tier);
    expect(tierOf(text, null)).toBe(tier);
  });
});

// LUL-96 (P&D): the face counts as the head for the head-injury tier: face, forehead, temple, eye,
// nose, cheek, chin, mouth or lip, jaw, ear, and the back of the head. Undated or recent bump + a
// sign -> emergency; old bump + a sign -> generic; floppy, unresponsive or a fit -> emergency at
// any age; no sign -> none. A head bump plus a sign is never silent.
describe("doctor line for a bump to the face (LUL-96)", () => {
  const milo = { name: "Milo", pronoun: "he" } as const;
  const TIER_PREFIX: [string, string][] = [
    ["airway", "If Milo is choking, turning blue"],
    ["emergency", "This needs urgent help."],
    ["meningitis", "If you think it could be meningitis or sepsis"],
    ["young-fever", "A fever under 3 months"],
    ["rash-fever", "Press a clear glass firmly against the rash."],
    ["generic", "This can need a doctor's eye."],
  ];
  const tierOf = (text: string, ageDays: number | null = 200): string => {
    if (!needsDoctor(text, ageDays)) return "none";
    const line = doctorLine(text, ageDays, milo);
    return TIER_PREFIX.find(([, prefix]) => line.startsWith(prefix))?.[0] ?? "unknown";
  };

  it.each([
    // Face, nose and forehead: undated, recent and old, with vomiting and with drowsy.
    ["he bumped his face and is vomiting", "emergency"],
    ["he bumped his face and is drowsy", "emergency"],
    ["she banged her face yesterday and is vomiting", "emergency"],
    ["she banged her face this morning and now she's drowsy", "emergency"],
    ["he bumped his face last week and now he's vomiting", "generic"],
    ["he bumped his face last week and now he's drowsy", "generic"],
    ["he hit his nose on the table and is vomiting", "emergency"],
    ["he hit his nose on the table and is drowsy", "emergency"],
    ["she bumped her nose last night and keeps vomiting", "emergency"],
    ["she bumped her nose yesterday, now drowsy", "emergency"],
    ["bumped his nose a month ago and is vomiting today", "generic"],
    ["bumped his nose last week, now drowsy", "generic"],
    ["he bumped his forehead and is vomiting", "emergency"],
    ["she hit her forehead and is drowsy", "emergency"],
    ["he banged his forehead today and is vomiting", "emergency"],
    ["she knocked her forehead yesterday and is drowsy", "emergency"],
    ["he bumped his forehead weeks ago and now he's vomiting", "generic"],
    ["she banged her forehead last month and is drowsy", "generic"],
    // The other parts of the face.
    ["hit his temple on the table and is vomiting", "emergency"],
    ["bumped his eye on the cot and is drowsy", "emergency"],
    ["banged her cheek on the cot and is vomiting", "emergency"],
    ["hit his chin on the step and is drowsy", "emergency"],
    ["she bumped her mouth and is vomiting", "emergency"],
    ["he bashed his lip and is drowsy", "emergency"],
    ["split his lip and has been sick twice", "emergency"],
    ["whacked her jaw on the table and is drowsy", "emergency"],
    ["knocked his ear on the door and is vomiting", "emergency"],
    ["he fell on his face and is drowsy", "emergency"],
    ["she hit the side of her face and is vomiting", "emergency"],
    ["his face hit the floor and he's drowsy", "emergency"],
    ["a bruise on his cheek and he keeps vomiting", "emergency"],
    ["he bumped his face, and the swelling is getting bigger", "emergency"],
    // "It" is the face once the message names it.
    ["he bumped his nose last week and banged it again yesterday, now drowsy", "emergency"],
    // Emergency signs on their own, at any age of the bump.
    ["he bumped his nose a month ago and now he's floppy", "emergency"],
    ["she hit her chin last week and had a fit", "emergency"],
    // No sign: none.
    ["he bumped his face", "none"],
    ["hit her chin on the table, she's fine", "none"],
    ["split his lip, it's swollen", "none"],
    ["bumped her lip, a bit swollen", "none"],
    ["he bumped his nose, no vomiting, he's fine", "none"],
    ["his face hit the pillow and he was really drowsy", "none"],
    // Not an injury.
    ["something in his eye", "none"],
    ["something in his eye and he's drowsy", "none"],
    ["rubbing his eyes, drowsy", "none"],
    ["he's rubbing his face and drowsy", "none"],
    ["ear infection, drowsy", "none"],
    ["ear infection and very drowsy", "generic"],
    ["a red mark on her cheek and she's drowsy", "none"],
    ["his nose is blocked and he's drowsy", "none"],
    // Lip smacking is a hunger cue, not an injury.
    ["smacking his lips and drowsy", "none"],
    // P&D: a baby touching its own ears is tiredness or an ear infection, not a bump. With drowsy
    // or a temperature it is generic (an ear infection is worth a doctor); on its own, none.
    ["he keeps hitting his ears and is drowsy", "generic"],
    ["pulling at his ear and drowsy", "generic"],
    ["keeps pulling his ear and has a fever", "generic"],
    ["batting at his ear, temp 38.2", "generic"],
    ["grabbing her ears and has a temperature", "generic"],
    ["rubbing his ears, drowsy", "generic"],
    ["hitting at his ear and drowsy", "generic"],
    ["she plays with her ears and is drowsy", "generic"],
    ["tugging at her ears", "none"],
    // A temperature named, not denied or a "temper" (review of 0a77a2d).
    ["keeps pulling his ears, no temperature", "none"],
    ["pulling his ears, he has a bad temper", "none"],
    ["pulling his ears, temp 38.4", "generic"],
    ["playing with her ears", "none"],
    ["keeps hitting his ears", "none"],
    ["he's not pulling his ears, just drowsy", "none"],
    ["rubbing his ears, drowsy at bedtime", "none"],
    ["keeps hitting his ears and is floppy", "emergency"],
    // A real knock to the ear stays in the head-injury tier.
    ["hit his ear on the table and is drowsy", "emergency"],
    ["bumped his ear and is vomiting", "emergency"],
    ["he hit his ear yesterday and keeps vomiting", "emergency"],
    ["banged her ear on the cot last week and now she's drowsy", "generic"],
    // Review of 7c1d0f5: a face-plant into something soft is falling asleep.
    ["he face-plants into the mattress and gets really drowsy", "none"],
    ["he face plants into the cot mattress when he's very sleepy", "none"],
    ["she face-planted onto my chest and was so drowsy", "none"],
    ["he face-planted off the sofa and is drowsy", "emergency"],
    ["she face-planted on the floor and is vomiting", "emergency"],
    // Blowing on a face is a wake-up trick; "a blow to the head" is an injury.
    ["I blow on his face to wake him but he's so sleepy", "none"],
    ["I blow on her face and she's really drowsy", "none"],
    ["took a blow to the head, now drowsy", "emergency"],
    ["he took a blow to the face and is vomiting", "emergency"],
    // "It" after an eye, a nose or a toy is not the head; after the head or face it is.
    ["he rubs his eyes and bangs it on the cot, he's very sleepy", "none"],
    ["blocked nose; he knocked it on the toy and is drowsy", "none"],
    ["he bumped his face last week and banged it again yesterday, now drowsy", "emergency"],
    ["he banged it again yesterday and is drowsy", "generic"],
  ] as [string, string][])("LUL-96: %s -> %s", (text, tier) => {
    expect(tierOf(text)).toBe(tier);
  });
});

// LUL-94 (P&D): multi-message head-injury tier (within 2 h, parent-only), sleep exclusion on
// RE_INJURY ("fell asleep again" / "fallen off to sleep"), and non-injury pressure bruises.
describe("doctor line refinements (LUL-94)", () => {
  const milo = { name: "Milo", pronoun: "he" } as const;
  const TIER_PREFIX: [string, string][] = [
    ["airway", "If Milo is choking, turning blue"],
    ["emergency", "This needs urgent help."],
    ["meningitis", "If you think it could be meningitis or sepsis"],
    ["young-fever", "A fever under 3 months"],
    ["rash-fever", "Press a clear glass firmly against the rash."],
    ["generic", "This can need a doctor's eye."],
  ];
  const TWO_HOURS_MS = 2 * 60 * 60 * 1000;
  const now = new Date("2026-12-08T12:00:00Z");

  const tierOf = (
    text: string,
    ageDays: number | null = 200,
    prev?: { text: string; ageMs: number },
  ): string => {
    const context = prev
      ? {
          previousParent: {
            text: prev.text,
            createdAt: new Date(now.getTime() - prev.ageMs),
          },
          now,
        }
      : undefined;
    if (!needsDoctor(text, ageDays, context)) return "none";
    const line = doctorLine(text, ageDays, milo, context);
    return TIER_PREFIX.find(([, prefix]) => line.startsWith(prefix))?.[0] ?? "unknown";
  };

  // Item 2: "fell asleep again" / "fallen off to sleep" is sleep, not a re-injury.
  it.each([
    ["he bumped his head last week and is drowsy, fell asleep again", "generic"],
    ["he bumped his head last week and is drowsy, fallen off to sleep", "generic"],
    ["she bumped her head last week and is drowsy, fallen off to sleep again", "generic"],
    ["he bumped his head last week and is drowsy, falls asleep again", "generic"],
    ["he bumped his head last week and is drowsy, fell back asleep again", "generic"],
    ["he bumped his head last week and is drowsy, fell right asleep again", "generic"],
    ["he bumped his head last week and is drowsy, fell to sleep again", "generic"],
    ["he bumped his head last week and fell again, now drowsy", "emergency"],
    ["he bumped his head last week, fell off the bed again and is drowsy", "emergency"],
  ] as [string, string][])("LUL-94 sleep exclusion: %s -> %s", (text, tier) => {
    expect(tierOf(text)).toBe(tier);
  });

  // Item 3: non-injury pressure-cause bruises/marks -> generic, unexplained stays emergency.
  it.each([
    ["it looks like a bruise from the car seat strap", "generic"],
    ["looks like a bruise from his harness", "generic"],
    ["bruise-like mark from the sling", "generic"],
    ["looks like a bruise from my grip", "generic"],
    ["looks like bruising from a tight sleeve", "generic"],
    ["purple bruise from the car seat strap", "generic"],
    ["purple mark from a tight sleeve", "generic"],
    ["a bruise from the car seat strap", "generic"],
    ["a bruise on his shoulder from the harness", "generic"],
    ["a mark on her arm from the sling", "generic"],
    ["bruising from my grip", "generic"],
    ["the car seat strap left a mark on his neck", "generic"],
    // Controls: unexplained, spots/rash, other emergency signs, worsening, negated, or no bruise.
    ["unexplained bruises on his legs", "emergency"],
    ["spots that look like bruises", "emergency"],
    ["looks like a bruise from the car seat strap and he's floppy", "emergency"],
    ["looks like a bruise from the car seat strap and it's spreading", "emergency"],
    ["purple bruise from the car seat strap and it's spreading", "emergency"],
    ["he has a purple mark on his chest, and a red mark from the car seat strap on his shoulder", "emergency"],
    ["there is a purple mark on his tummy; the car seat strap left a mark on his neck", "emergency"],
    ["looks like a bruise from when he fell asleep in the car seat", "emergency"],
    ["he doesn't have a bruise from the car seat strap", "none"],
    ["the car seat strap hasn't left a mark", "none"],
    ["the car seat strap is a bit tight", "none"],
  ] as [string, string][])("LUL-94 pressure bruise: %s -> %s", (text, tier) => {
    expect(tierOf(text)).toBe(tier);
  });

  // Item 1: narrow multi-message combination for the head-injury tier only (<= 2 h, parent-only).
  it.each([
    ["he bumped his head on the cot", "now he's drowsy", 30 * 60_000, "emergency"],
    ["he bumped his head on the cot", "now he's drowsy", TWO_HOURS_MS, "emergency"],
    ["he's been vomiting", "he bumped his head this morning", 45 * 60_000, "emergency"],
    ["he bumped his head last week", "now he's drowsy", 30 * 60_000, "generic"],
    ["he hit his head", "banged it again yesterday and is drowsy", 20 * 60_000, "emergency"],
    ["he banged it on the door", "now he's drowsy", 15 * 60_000, "generic"],
    // > 2 h controls: no cross-message combination.
    ["he bumped his head on the cot", "now he's drowsy", TWO_HOURS_MS + 1, "none"],
    ["he hit his head", "banged it again yesterday and is drowsy", TWO_HOURS_MS + 60_000, "generic"],
    // Other tiers stay strictly per-message; unrelated follow-ups do not re-trigger.
    ["he has a fever of 39", "what about naps?", 10 * 60_000, "none"],
    ["he has a fever of 39", "he has a rash", 10 * 60_000, "none"],
    ["he bumped his head and vomited", "what about naps?", 10 * 60_000, "none"],
    ["he had a fever today", "he bumped his head last week and is drowsy", 10 * 60_000, "generic"],
  ] as [string, string, number, string][])(
    "LUL-94 multi-message (%s -> %s, age %i ms -> %s)",
    (prevText, currText, ageMs, tier) => {
      expect(tierOf(currText, 200, { text: prevText, ageMs })).toBe(tier);
    },
  );
});
