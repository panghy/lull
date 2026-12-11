import { describe, expect, it } from "vitest";

import { onboardingQuestionsPrompt, systemPrompt } from "./prompt";

const MALE = /\b(?:he|him|his|he's|himself)\b/i;
const FEMALE = /\b(?:she|her|hers|she's|herself)\b/i;

describe("the system prompt", () => {
  it("tells the model the pronoun, with the three forms in use", () => {
    expect(systemPrompt("he")).toContain(
      'The parent calls the baby "he": write "he is asleep", "wake him", "his nap".',
    );
    expect(systemPrompt("she")).toContain(
      'The parent calls the baby "she": write "she is asleep", "wake her", "her nap".',
    );
    expect(systemPrompt("they")).toContain(
      'The parent calls the baby "they": write "they are asleep", "wake them", "their nap".',
    );
  });

  it("says they for a baby whose pronoun is not chosen yet", () => {
    const prompt = systemPrompt(null);

    expect(prompt).toContain(
      'The parent has not chosen a pronoun for the baby yet: write "they are asleep", ' +
        '"wake them", "their nap".',
    );
    expect(prompt).not.toMatch(MALE);
    expect(prompt).not.toMatch(FEMALE);
  });

  it("points at the name in the context", () => {
    for (const pronoun of ["he", "she", "they", null] as const) {
      expect(systemPrompt(pronoun)).toContain(
        "The baby's name is in the context (baby.name): use it where it reads better than the pronoun.",
      );
    }
  });

  it("writes its own rules and examples with that pronoun, and with no other", () => {
    const he = systemPrompt("he");
    const she = systemPrompt("she");

    expect(he).toContain("Plan for the baby he is today");
    expect(he).toContain("\"He's 15 weeks;");
    expect(he).toContain('"Let him sleep" is a valid choice');
    expect(he).toContain("on his back");
    expect(he).not.toMatch(FEMALE);

    expect(she).toContain("Plan for the baby she is today");
    expect(she).toContain("\"She's 15 weeks;");
    expect(she).toContain('"Let her sleep" is a valid choice');
    expect(she).toContain('("Wake her by 4:00 to protect bedtime.")');
    expect(she).toContain("on her back");
    expect(she).not.toMatch(MALE);
  });

  it("makes the verbs agree with they", () => {
    const they = systemPrompt("they");

    expect(they).toContain("what they are doing now");
    expect(they).toContain("Plan for the baby they are today");
    expect(they).toContain("\"They're 15 weeks;");
    expect(they).toContain("what to try when they stir,");
    expect(they).toContain("when they are near their feed interval and show hunger");
    expect(they).toContain("or they are fine again");
    expect(they).toContain("on their back");
    expect(they).not.toMatch(/\bthey (?:is|stirs|shows|takes)\b/);
    expect(they).not.toMatch(MALE);
    expect(they).not.toMatch(FEMALE);
  });

  it("is the same text every time for one pronoun, so a provider can cache it", () => {
    expect(systemPrompt("she")).toBe(systemPrompt("she"));
    expect(systemPrompt("she")).not.toBe(systemPrompt("he"));
  });

  it("keeps the rules that do not depend on the pronoun", () => {
    for (const pronoun of ["he", "she", "they", null] as const) {
      const prompt = systemPrompt(pronoun);
      expect(prompt).toContain("You are Lull, a calm planner for one baby's day.");
      expect(prompt).toContain("update the plan in the same turn");
      expect(prompt).toContain("No medical advice.");
    }
  });
});

describe("the prompt for the onboarding questions", () => {
  it("asks about the baby with the pronoun", () => {
    expect(onboardingQuestionsPrompt("he")).toContain("how many naps he takes now");
    expect(onboardingQuestionsPrompt("he")).toContain("what helps him settle");
    expect(onboardingQuestionsPrompt("she")).toContain("how many naps she takes now");
    expect(onboardingQuestionsPrompt("she")).toContain("what helps her settle");
    expect(onboardingQuestionsPrompt("she")).not.toMatch(MALE);
    expect(onboardingQuestionsPrompt(null)).toContain("how many naps they take now");
    expect(onboardingQuestionsPrompt(null)).toContain("what helps them settle");
  });
});
