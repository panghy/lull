import { describe, expect, it } from "vitest";

import { babyWords, capitalize, PRONOUNS, pronounForms, type Pronoun } from "./pronoun";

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

describe("the words for a baby: the name first", () => {
  it("leads with the name, whatever the pronoun", () => {
    for (const pronoun of ["he", "she", "they", null] as const) {
      const baby = babyWords({ name: "Milo", pronoun });

      expect(baby.name).toBe("Milo");
      expect(baby.nameOrSubject).toBe("Milo");
      expect(baby.nameOrObject).toBe("Milo");
      expect(baby.nameOrPossessive).toBe("Milo's");
    }
  });

  it("puts the verb after a name in the form for one person, also when the pronoun is they", () => {
    const baby = babyWords({ name: "Sam", pronoun: "they" });

    expect(baby.nameIs).toBe("is");
    expect(baby.nameVerb("struggle")).toBe("struggles");
    // The pronoun itself keeps its own verb, for the place where the name was just said.
    expect(baby.is).toBe("are");
    expect(baby.verb("struggle")).toBe("struggle");
  });

  it("keeps the pronoun's forms for the place where the name was just said", () => {
    expect(babyWords({ name: "Mila", pronoun: "she" })).toMatchObject({
      subject: "she",
      object: "her",
      possessive: "her",
    });
    expect(babyWords({ name: "Mila", pronoun: null })).toMatchObject({
      subject: "they",
      object: "them",
      possessive: "their",
    });
  });

  it.each([null, "", "   "])("falls back to the pronoun when there is no name (%j)", (name) => {
    const she = babyWords({ name, pronoun: "she" });
    const they = babyWords({ name, pronoun: null });

    expect(she.name).toBeNull();
    expect([she.nameOrSubject, she.nameOrObject, she.nameOrPossessive]).toEqual([
      "she",
      "her",
      "her",
    ]);
    expect(she.nameIs).toBe("is");
    expect(she.nameVerb("struggle")).toBe("struggles");
    expect([they.nameOrSubject, they.nameOrObject, they.nameOrPossessive]).toEqual([
      "they",
      "them",
      "their",
    ]);
    expect(they.nameIs).toBe("are");
    expect(they.nameVerb("struggle")).toBe("struggle");
  });

  it("takes the name without the spaces around it", () => {
    expect(babyWords({ name: "  Milo ", pronoun: "he" }).nameOrObject).toBe("Milo");
  });

  it("counts the length of a name in characters as a reader sees them", () => {
    // Six faces with a skin tone: 6 characters for a reader, 24 units in the text.
    const faces = "👶🏽".repeat(6);
    const accents = "e\u0301".repeat(20);

    expect(faces.length).toBe(24);
    expect(babyWords({ name: faces, pronoun: "she" }, { maxNameLength: 20 }).name).toBe(faces);
    expect(babyWords({ name: accents, pronoun: "she" }, { maxNameLength: 20 }).name).toBe(accents);
    expect(
      babyWords({ name: "👶🏽".repeat(21), pronoun: "she" }, { maxNameLength: 20 }).name,
    ).toBeNull();
  });

  it("drops a name that is too long for the place, and says the pronoun", () => {
    const long = { name: "Maximilian-Alexander Jr", pronoun: "he" } as const;

    expect(babyWords(long).nameOrObject).toBe("Maximilian-Alexander Jr");
    expect(babyWords(long, { maxNameLength: 20 }).nameOrObject).toBe("him");
    expect(
      babyWords({ name: "Maximilian-Alexander", pronoun: "he" }, { maxNameLength: 20 }).name,
    ).toBe("Maximilian-Alexander");
  });
});
