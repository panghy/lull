import { describe, expect, it } from "vitest";

import { capitalize, PRONOUNS, pronounForms, type Pronoun } from "./pronoun";

describe("the baby's pronoun", () => {
  it("knows three pronouns", () => {
    expect(PRONOUNS).toEqual(["he", "she", "they"]);
  });

  it.each<[Pronoun, string, string, string]>([
    ["he", "he", "him", "his"],
    ["she", "she", "her", "her"],
    ["they", "they", "them", "their"],
  ])("%s: the subject, object and possessive forms", (pronoun, subject, object, possessive) => {
    const forms = pronounForms(pronoun);

    expect(forms.subject).toBe(subject);
    expect(forms.object).toBe(object);
    expect(forms.possessive).toBe(possessive);
  });

  it("reads a pronoun that is not chosen yet as they", () => {
    expect(pronounForms(null)).toEqual(pronounForms("they"));
    expect(pronounForms(undefined)).toEqual(pronounForms("they"));
    // A value the database should never hold is not a reason to say "he".
    expect(pronounForms("it" as Pronoun)).toEqual(pronounForms("they"));
  });

  it("makes the verb agree: he is, she is, they are", () => {
    expect(pronounForms("he").is).toBe("is");
    expect(pronounForms("she").is).toBe("is");
    expect(pronounForms("they").is).toBe("are");
    expect(pronounForms("he").subjectIsShort).toBe("he's");
    expect(pronounForms("she").subjectIsShort).toBe("she's");
    expect(pronounForms("they").subjectIsShort).toBe("they're");
  });

  it.each([
    ["stir", "stirs"],
    ["take", "takes"],
    ["struggle", "struggles"],
    ["show", "shows"],
    ["fall", "falls"],
    ["fuss", "fusses"],
    ["catch", "catches"],
    ["go", "goes"],
    ["cry", "cries"],
    ["stay", "stays"],
    ["have", "has"],
    ["be", "is"],
  ])("puts the verb %s in the form that follows the subject", (base, third) => {
    expect(pronounForms("he").verb(base)).toBe(third);
    expect(pronounForms("she").verb(base)).toBe(third);
    expect(pronounForms("they").verb(base)).toBe(base === "be" ? "are" : base);
    expect(pronounForms(null).verb(base)).toBe(base === "be" ? "are" : base);
  });

  it("starts a sentence with a capital", () => {
    expect(capitalize(pronounForms("she").subject)).toBe("She");
    expect(capitalize(pronounForms("they").subjectIsShort)).toBe("They're");
    expect(capitalize("")).toBe("");
  });
});
