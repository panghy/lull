/**
 * The baby's pronoun, and the words that follow from it. Every text the server writes about
 * the baby (a push, a safety line, the planner's prompt) takes its words from here, so no
 * text assumes "he".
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

/** The text with a capital first letter, for the start of a sentence. */
export function capitalize(text: string): string {
  return text.charAt(0).toUpperCase() + text.slice(1);
}
