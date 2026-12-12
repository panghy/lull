/**
 * The words for the baby. Every text the server writes about the baby (a push, a safety line,
 * the planner's prompt) takes them from here, so no text assumes "he".
 *
 * The style: lead with the baby's name ("Wake Milo by 4:00"). A pronoun is for the place
 * where the name was just said in the same sentence, and for a baby that has no name yet.
 */

export const PRONOUNS = ["he", "she", "they"] as const;
export type Pronoun = (typeof PRONOUNS)[number];

export interface PronounForms {
  /** he, she, they: "she is asleep". */
  subject: "he" | "she" | "they";
  /** him, her, them: "wake her". */
  object: "him" | "her" | "them";
  /** his, her, their: "her nap". */
  possessive: "his" | "her" | "their";
  /** The verb "to be" after the subject: he is, she is, they are. */
  is: "is" | "are";
  /** he's, she's, they're. */
  subjectIsShort: "he's" | "she's" | "they're";
  /** A verb in the form that follows the subject: `verb("stir")` is "stirs" or, after they, "stir". */
  verb(base: string): string;
}

const IRREGULAR: Record<string, string> = { be: "is", have: "has" };

/** "stir" to "stirs", "fuss" to "fusses", "cry" to "cries": the form after he and she. */
function thirdPerson(base: string): string {
  if (IRREGULAR[base]) return IRREGULAR[base];
  if (/(?:s|sh|ch|x|z|o)$/.test(base)) return `${base}es`;
  if (/[^aeiou]y$/.test(base)) return `${base.slice(0, -1)}ies`;
  return `${base}s`;
}

const SINGULAR = { is: "is", verb: thirdPerson } as const;

const FORMS: Record<Pronoun, PronounForms> = {
  he: { subject: "he", object: "him", possessive: "his", subjectIsShort: "he's", ...SINGULAR },
  she: { subject: "she", object: "her", possessive: "her", subjectIsShort: "she's", ...SINGULAR },
  they: {
    subject: "they",
    object: "them",
    possessive: "their",
    subjectIsShort: "they're",
    is: "are",
    verb: (base) => (base === "be" ? "are" : base),
  },
};

/**
 * The words for a baby's pronoun. A pronoun that is not chosen yet (null) reads as "they",
 * and so does any value that is not one of the three.
 */
export function pronounForms(pronoun: Pronoun | null | undefined): PronounForms {
  return (pronoun && Object.hasOwn(FORMS, pronoun) ? FORMS[pronoun] : undefined) ?? FORMS.they;
}

/** What a text needs to know about the baby. */
export interface BabyNaming {
  name: string | null;
  pronoun: Pronoun | null;
}

export interface BabyWords extends PronounForms {
  /** The name as it is written, or null when there is none (or it is too long for the place). */
  name: string | null;
  /** "Milo", or else the subject pronoun: "Milo is asleep", "she is asleep". */
  nameOrSubject: string;
  /** "Milo", or else the object pronoun: "wake Milo", "wake them". */
  nameOrObject: string;
  /** "Milo's", or else the possessive: "Milo's nap", "their nap". */
  nameOrPossessive: string;
  /** "is" after the name. After the pronoun in its place: "is" or, for they, "are". */
  nameIs: "is" | "are";
  /** A verb in the form that follows `nameOrSubject`: "Milo struggles", "they struggle". */
  nameVerb(base: string): string;
}

/** The name as it is written in a text: one space between its words, none around it. */
export function writtenName(name: string | null | undefined): string {
  return name?.replace(/\s+/g, " ").trim() ?? "";
}

const graphemes = new Intl.Segmenter(undefined, { granularity: "grapheme" });

/**
 * The length of a text in characters as a reader sees them: a letter with its accent, or a
 * face with its skin tone, is one. The app counts a name the same way.
 */
export function visibleLength(text: string): number {
  let count = 0;
  for (const _ of graphemes.segment(text)) count += 1;
  return count;
}

/**
 * The words for one baby: the name first, and the pronoun's forms for a second mention.
 *
 * `maxNameLength`: a name with more characters (as a reader sees them) is left out, and the
 * pronoun stands in. For a place with little room, such as the title of an alert.
 */
export function babyWords(baby: BabyNaming, options: { maxNameLength?: number } = {}): BabyWords {
  const forms = pronounForms(baby.pronoun);
  const written = writtenName(baby.name);
  const fits =
    options.maxNameLength === undefined || visibleLength(written) <= options.maxNameLength;
  const name = written !== "" && fits ? written : null;
  if (name === null) {
    return {
      ...forms,
      name,
      nameOrSubject: forms.subject,
      nameOrObject: forms.object,
      nameOrPossessive: forms.possessive,
      nameIs: forms.is,
      nameVerb: forms.verb,
    };
  }
  return {
    ...forms,
    name,
    nameOrSubject: name,
    nameOrObject: name,
    nameOrPossessive: `${name}'s`,
    // One baby: "Sam is", "Sam struggles", also when Sam's pronoun is they.
    nameIs: "is",
    nameVerb: thirdPerson,
  };
}

/** The text with a capital first letter, for the start of a sentence. */
export function capitalize(text: string): string {
  return text.charAt(0).toUpperCase() + text.slice(1);
}
