/**
 * No text of the server may assume the baby is a "he". Texts about the baby take their words
 * from `lib/pronoun.ts`; texts for the model that fit every baby say "the baby".
 *
 * This reads the source of `lib/` and `app/` (comments left out; `.ts` and `.json`) and fails
 * for a line that says he, him or his. The few lines that may are listed below, each with its reason.
 */
import { readdirSync, readFileSync } from "node:fs";
import path from "node:path";

import { describe, expect, it } from "vitest";

const SERVER = path.resolve(import.meta.dirname, "..");
const WORDS = /\b(?:he|him|his|he's|himself)\b/i;

/** The pronoun helper itself. */
const ALLOWED_FILES = new Set(["lib/pronoun.ts"]);

const ALLOWED_LINES: { file: string; holds: string; why: string }[] = [
  // The safety filter reads what a parent or the model wrote, with any pronoun.
  ...["him|her|them", "his|her|their", "his |her |their ", "a|an|some|his|her|their|the"].map(
    (holds) => ({
      file: "lib/planner/guards.ts",
      holds,
      why: "a pattern that reads every pronoun",
    }),
  ),
  { file: "lib/db/schema.ts", holds: "baby_pronoun_check", why: "the three allowed values" },
  // Reasons kept in `nudge.detail` and in logs. No parent and no model reads them.
  { file: "lib/nudges/subject.ts", holds: '"he is awake"', why: "an internal reason" },
  { file: "lib/nudges/subject.ts", holds: '"he is asleep"', why: "an internal reason" },
  { file: "lib/nudges/fire.ts", holds: '"he is asleep"', why: "an internal reason" },
  { file: "lib/nudges/decisions.ts", holds: "to let him sleep", why: "an internal reason" },
  { file: "lib/nudges/policy.ts", holds: "let him sleep", why: "an internal reason" },
];

function sourceFiles(dir: string): string[] {
  return readdirSync(path.join(SERVER, dir), { withFileTypes: true }).flatMap((entry) => {
    const relative = `${dir}/${entry.name}`;
    if (entry.isDirectory()) return sourceFiles(relative);
    // Code, and the JSON the model reads (the age reference and its notes).
    return /\.(?:tsx?|json)$/.test(entry.name) && !/\.test\.tsx?$/.test(entry.name)
      ? [relative]
      : [];
  });
}

/** The source without its comments. Line numbers stay the same. */
function withoutComments(source: string): string {
  return source
    .replace(/\/\*[\s\S]*?\*\//g, (comment) => comment.replace(/[^\n]/g, ""))
    .replace(/(^|\s)\/\/.*$/gm, "$1");
}

describe("no text assumes the baby is a he", () => {
  it("reads the age reference the model gets, too", () => {
    expect(sourceFiles("lib")).toContain("lib/planner/age-reference.json");
  });

  const found = [...sourceFiles("lib"), ...sourceFiles("app")]
    .filter((file) => !ALLOWED_FILES.has(file))
    .flatMap((file) =>
      withoutComments(readFileSync(path.join(SERVER, file), "utf8"))
        .split("\n")
        .map((text, index) => ({ file, line: index + 1, text: text.trim() }))
        .filter(({ text }) => WORDS.test(text)),
    );

  it("says he, him or his only where the list allows it", () => {
    const notAllowed = found.filter(
      ({ file, text }) =>
        !ALLOWED_LINES.some((allowed) => allowed.file === file && text.includes(allowed.holds)),
    );

    expect(notAllowed.map(({ file, line, text }) => `${file}:${line}: ${text}`)).toEqual([]);
  });

  it("has no entry in the list that nothing needs any more", () => {
    const unused = ALLOWED_LINES.filter(
      (allowed) =>
        !found.some(({ file, text }) => allowed.file === file && text.includes(allowed.holds)),
    );

    expect(unused).toEqual([]);
  });
});
