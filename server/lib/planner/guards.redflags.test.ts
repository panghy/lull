import { describe, expect, it } from "vitest";

import { doctorLine, needsDoctor } from "./guards";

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
    ],
    "rash that doesn't fade under a glass": [
      "the rash doesn't fade when I press a glass on it",
      "rash doesn't go away under a glass",
      "the spots don't fade when pressed",
      "did the glass test and it doesn't fade",
      "red marks on his legs that won't blanch",
    ],
    "purple or pinpoint spots": [
      "tiny pinpoint red spots on her chest",
      "small purple dots on his legs",
      "pin-point spots on his tummy",
      "purple marks appearing on her arms",
    ],
    "stiff neck": [
      "he has a stiff neck",
      "her neck seems stiff",
      "his neck is really stiff and he cries when I move it",
      "neck stiffness and a temperature",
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

  it("uses the age to pick the fever line: 'now' under 3 months only", () => {
    const milo = { name: "Milo", pronoun: "he" } as const;
    expect(needsDoctor("feels hot, 38.1°C")).toBe(true);
    expect(doctorLine("he's 6 weeks and has a fever", 42, milo)).toContain(
      "under 3 months always needs a doctor",
    );
    expect(doctorLine("he has a fever", 200, milo)).not.toContain("under 3 months");
  });
});
