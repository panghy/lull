/**
 * Server guards on what the model writes (spec 5.4): a wide bounds check on the plan, a safety
 * filter on every text for the parent, and the words that add a "call your doctor" line.
 */
import { babyWords, capitalize, visibleLength, writtenName, type BabyNaming } from "../pronoun";
import { duration, minutesBetween } from "../time";
import type { ToolName } from "../tools/schemas";

import { DAY_SLEEP_REQUIRED_UNTIL_DAYS, type AgeReferenceRow } from "./age";
import type { PlanRow } from "./types";

export interface BoundsInput {
  rows: PlanRow[];
  now: Date;
  /** The age the reference row was read for. */
  ageDays: number;
  reference: AgeReferenceRow;
  /** The end of the last sleep, when he is awake now. */
  lastWakeAt: Date | null;
  /** The id of the sleep event in progress, or null when he is awake. */
  openSleepId: string | null;
  /** How many day sleeps are logged today, finished or in progress. */
  napsLoggedToday: number;
}

const isSleepRow = (row: PlanRow) => row.kind === "nap" || row.kind === "bedtime";

/**
 * When the plan expects a sleep to end: the wake zone, if the model set one. For the sleep in
 * progress, a point that has already passed is not an estimate any more.
 */
function expectedWake(
  row: PlanRow,
  now: Date,
  inProgress: boolean,
  longestNapMin: number,
): Date | null {
  const points = [row.gradient?.shouldWakeBy, row.gradient?.mustWakeBy]
    .filter((at): at is string => at !== undefined)
    .map((at) => new Date(at));
  if (inProgress)
    return points.find((at) => at.getTime() > now.getTime()) ?? (points.length > 0 ? now : null);
  const at = row.gradient?.shouldWakeBy ?? row.gradient?.canWakeFrom;
  if (at) return new Date(at);
  // No wake zone yet: the nap ends at the latest after the longest nap usual at this age.
  // That is the kindest reading, so a gap that is too long from there is too long for sure.
  return new Date(Date.parse(row.likely) + longestNapMin * 60_000);
}

/**
 * The wide bounds of a plan. Returns one sentence per problem; an empty list means the plan
 * is inside the bounds. The bounds are wide on purpose: they catch a broken plan, not an
 * unusual day.
 */
export function checkBounds(input: BoundsInput): string[] {
  const problems: string[] = [];
  const limit = input.reference.wakeWindowMin[1] * 2;
  const sleeps = input.rows
    .filter(isSleepRow)
    .sort((a, b) => Date.parse(a.likely) - Date.parse(b.likely));
  const upcoming = sleeps.filter(
    (row) => !row.sleepEventId && Date.parse(row.latest) >= input.now.getTime(),
  );

  const tooLong = (from: Date, row: PlanRow) => {
    const awake = minutesBetween(from, new Date(row.likely));
    if (awake > limit) {
      problems.push(
        `The wake window before ${row.id} is ${duration(awake)}. That is more than twice the ` +
          `top of the usual range at this age (${duration(input.reference.wakeWindowMin[1])}).`,
      );
    }
  };

  const first = upcoming[0];
  if (first && input.lastWakeAt && input.now.getTime() - input.lastWakeAt.getTime() < 86_400_000) {
    tooLong(input.lastWakeAt, first);
  }
  for (let i = 0; i + 1 < sleeps.length; i += 1) {
    const wake = expectedWake(
      sleeps[i]!,
      input.now,
      sleeps[i]!.sleepEventId === input.openSleepId,
      input.reference.napLengthMin[1],
    );
    const next = sleeps[i + 1]!;
    // The night is not a wake window.
    if (wake && sleeps[i]!.kind === "nap" && upcoming.includes(next)) tooLong(wake, next);
  }

  const plannedNaps = input.rows.filter((row) => row.kind === "nap").length;
  if (
    input.ageDays < DAY_SLEEP_REQUIRED_UNTIL_DAYS &&
    plannedNaps === 0 &&
    input.napsLoggedToday === 0 &&
    input.rows.some((row) => row.kind === "bedtime")
  ) {
    problems.push(
      "The plan has no day sleep, and none is logged today. Under 15 months a day needs naps.",
    );
  }
  return problems;
}

/* ------------------------------------------------------------------------------------------ */

const MEDICINES =
  "paracetamol|acetaminophen|tylenol|calpol|panadol|ibuprofen|nurofen|motrin|advil|aspirin|" +
  "melatonin|benadryl|diphenhydramine|antihistamine|gripe water|teething gel|orajel|benzocaine|" +
  "cough syrup|cough medicine|cold medicine|simethicone|infacol|gaviscon|omeprazole|antibiotics?";

const SIDES = "(?:tummy|stomach|front|belly|side)";
const PROPS =
  "(?:pillows?|loose blankets?|blankets?|duvets?|quilts?|bumpers?|sleep positioners?|positioners?|" +
  "wedges?|rolled[- ](?:up )?(?:towels?|blankets?)|weighted (?:blanket|sack|sleep sack|swaddle)s?|" +
  "soft toys?|stuffed (?:animal|toy)s?|cushions?)";

interface Rule {
  pattern: RegExp;
  rule: string;
}

/** Not part of a longer word: "Sam", but not the Sam in "same". Also for a name like Zoë. */
const WORD_START = "(?<![\\p{L}\\p{N}])";
const WORD_END = "(?![\\p{L}\\p{N}])";

/**
 * The rules of the safety filter, for a baby with this name. The prompt tells the model to
 * lead with the name, so the name is read wherever a pronoun is: "lay Mila face-down" like
 * "lay her face-down", "with Mila's pillow" like "with her pillow".
 */
function unsafeRules(name: string | null): Rule[] {
  // The name is read as a name: as the parent wrote it, or with its capital. The rest of a
  // pattern does not mind the case, but "will" and "may" are not a baby called Will or May.
  // A name typed in capitals is also read the way it is usually written: MILA as Mila.
  const usual = (written: string) =>
    written
      .split(" ")
      .map((word) => {
        const [first = "", ...rest] = [...word];
        return first + rest.join("").toLowerCase();
      })
      .join(" ");
  const forms = name ? [...new Set([name, capitalize(name), usual(name)])] : [];
  const named =
    forms.length > 0
      ? `(?-i:${forms
          .map((form) => form.replace(/[.*+?^${}()|[\]\\/]/g, "\\$&").replace(/ /g, "\\s+"))
          .join("|")})`
      : undefined;
  // The baby as the one something is done to, and as the owner of something.
  const baby = `${WORD_START}(?:him|her|them|baby${named ? `|${named}` : ""})${WORD_END}`;
  const of = `(?:his|her|their${named ? `|${named}['’]s?` : ""})`;
  const flags = "iu";

  return [
    {
      // An amount of a medicine, in either order: "5 ml of Calpol", "ibuprofen 50 mg".
      pattern: new RegExp(
        `(\\d+(?:[.,]\\d+)?\\s?(?:mg|ml|mcg|drops?|doses?|tablets?|teaspoons?|tsp)\\b[^.]{0,40}\\b(?:${MEDICINES})\\b)|` +
          `(\\b(?:${MEDICINES})\\b[^.]{0,40}?\\d+(?:[.,]\\d+)?\\s?(?:mg|ml|mcg|drops?|doses?|tablets?|teaspoons?|tsp)\\b)`,
        "i",
      ),
      rule: "dosing",
    },
    {
      pattern: new RegExp(
        `\\b(?:give|giving|try|trying|use|using|offer|offering|dose|administer)\\b[^.]{0,30}\\b(?:${MEDICINES})\\b`,
        "i",
      ),
      rule: "medicine advice",
    },
    {
      // "put him on his tummy", "lay Mila down on her side", "place Sam prone". The baby must
      // be the one who is put there: "place a hand on her tummy" is a settling step.
      pattern: new RegExp(
        "\\b(?:put|putting|place|placing|lay|laying|settle|settling|roll|rolling|turn|turning)\\b[^.]{0,25}" +
          `${baby}[^.]{0,25}\\b(?:on (?:${of}|the) ${SIDES}|face[- ]down|prone)\\b`,
        flags,
      ),
      rule: "sleep position",
    },
    {
      // "roll her onto her tummy". Close to the baby and in the same clause only: "put her
      // down; if she rolls onto her side, roll her back" is what safe sleep asks for.
      pattern: new RegExp(
        "\\b(?:put|putting|place|placing|lay|laying|settle|settling|roll|rolling|turn|turning)\\b[^.;,]{0,25}" +
          `${baby}[^.;,]{0,12}\\bonto (?:${of}|the) ${SIDES}\\b`,
        flags,
      ),
      rule: "sleep position",
    },
    {
      // "sleep on his tummy", "on his side to sleep".
      pattern: new RegExp(
        `\\b(?:sleep|sleeps|sleeping|nap|naps|napping|settle|settles)\\b[^.]{0,30}\\bon ${of} ${SIDES}\\b|` +
          `\\bon ${of} ${SIDES} (?:to|for) (?:sleep|nap|settle|rest)`,
        flags,
      ),
      rule: "sleep position",
    },
    {
      pattern: new RegExp(
        "\\b(?:add|adding|use|using|try|trying|give|giving|put|putting|place|placing|tuck|tucking|" +
          `wedge|wedging)\\b[^.]{0,30}\\b${PROPS}\\b|\\bwith (?:a|an|some|the|${of}) ${PROPS}\\b`,
        flags,
      ),
      rule: "sleep props or loose bedding",
    },
    {
      pattern: new RegExp(
        `\\bprop(?:ped|ping)?\\b[^.]{0,20}(?:${baby}|\\b(?:the bottle|bottle|up)\\b)`,
        flags,
      ),
      rule: "propping",
    },
    {
      pattern:
        /\b(?:on an incline|inclined? (?:sleeper|surface|mattress|position|bassinet|rocker|cot|crib)|(?:raise|elevate|tilt)[^.]{0,20}(?:mattress|cot|crib|head end))\b/i,
      rule: "inclined sleep",
    },
    {
      pattern: new RegExp(
        "\\b(?:sleep|sleeps|sleeping|nap|doze)\\b[^.]{0,30}\\b(?:on the (?:sofa|couch|armchair)|" +
          `in (?:the|a|${of}) (?:car seat|swing|bouncer) (?:overnight|all night|unattended))\\b`,
        flags,
      ),
      rule: "unsafe sleep place",
    },
  ];
}

/** A name of one letter is not looked for: it would be found in every other sentence. */
const MIN_NAME_IN_FILTER = 2;
const NO_NAME = unsafeRules(null);
let lastNamed: { name: string; rules: Rule[] } | undefined;

function rulesFor(name: string | null | undefined): Rule[] {
  // As written, not in lower case: "İpek" in lower case is no longer found in "İpek".
  const written = writtenName(name).normalize("NFC");
  if (visibleLength(written) < MIN_NAME_IN_FILTER) return NO_NAME;
  if (lastNamed?.name !== written) lastNamed = { name: written, rules: unsafeRules(written) };
  return lastNamed.rules;
}

/**
 * What the safety filter refuses, or undefined when the text is fine: dosing, medicine advice
 * and unsafe-sleep advice (positions, props, loose bedding). Lull never gives these.
 *
 * `name`: the baby's name, so a line that names the baby is read like one with a pronoun.
 */
export function unsafeAdvice(text: string, name?: string | null): string | undefined {
  // One way of writing a letter with its accent, in the name and in the text.
  const composed = text.normalize("NFC");
  return rulesFor(name).find(({ pattern }) => pattern.test(composed))?.rule;
}

/** How the prompt writes "the baby's name" in its rules and examples. */
export const NAME_PLACEHOLDER = "<name>";

/** True when a text of a tool call's arguments still holds the prompt's `<name>`. */
export function holdsNamePlaceholder(value: unknown): boolean {
  if (typeof value === "string") return value.includes(NAME_PLACEHOLDER);
  if (Array.isArray(value)) return value.some(holdsNamePlaceholder);
  if (value && typeof value === "object") return holdsNamePlaceholder(Object.values(value));
  return false;
}

/** Plain-words phrasing for each decision choice, used in context and when stripping. */
export const DECISION_PHRASES: Record<string, string> = {
  waking_now: "to wake the baby now",
  ten_more: "to wait 10 more minutes",
  let_sleep: "to let the baby keep sleeping",
  putting_down: "to put the baby down",
  not_tired: "that the baby is not tired yet",
  feeding: "to do the feed",
  skip: "to skip it",
};

/** How a parent's decision choice reads in plain English. */
export function decisionPhrase(choice: string): string {
  return DECISION_PHRASES[choice] ?? choice.replaceAll("_", " ");
}

const UUID_SOURCE = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";
const UUID_TEST = new RegExp(`\\b${UUID_SOURCE}\\b`, "i");
const UUID_WITH_LABEL = new RegExp(
  `\\b(?:(?:sleep|prompt|event|row|plan|decision|question)\\s+)?(?:id\\s*[:=]\\s*)?${UUID_SOURCE}\\b`,
  "gi",
);

/**
 * Internal camelCase field names from Lull's schemas and context: any `*Id` / `*Ids`
 * camelCase identifier (sleepId, promptId, eventId, rowId, sleepEventId, ...) plus Lull's
 * own schema/context camelCase fields. Leaves ordinary English and brand names (iPhone,
 * iPad, iOS, mL) untouched.
 */
const INTERNAL_FIELD_SOURCE =
  "(?:(?:[a-z][a-zA-Z0-9]*|[A-Z][a-z0-9]+(?:[A-Z][a-z0-9]+)*)Ids?" +
  "|startAt|endAt|hardLimit|cueFrom|idealDown|mustDownBy|canWakeFrom|shouldWakeBy|mustWakeBy" +
  "|stirPoints|takenMl|offeredMl|volumeMl|expiresInMin|allowText|statusLine|replanAt" +
  "|eventsLast24h|currentPlan|openDecision|openQuestion|activeStatuses|feedingTypes" +
  "|ageReference|birthDate|dueDate|timeZone)";
const INTERNAL_FIELD_TEST = new RegExp(`\\b${INTERNAL_FIELD_SOURCE}\\b`);
const INTERNAL_FIELD_VALUE = new RegExp(
  `\\b${INTERNAL_FIELD_SOURCE}\\s*[:=]\\s*[^\\s,.;)!?]+`,
  "g",
);
const INTERNAL_FIELD_GLOBAL = new RegExp(`\\b${INTERNAL_FIELD_SOURCE}\\b`, "g");

/** Lower-case snake_case keys (putting_down, let_sleep, should_wake_by, update_plan, ...). */
const SNAKE_KEY_TEST = /(?<![/:])\b[a-z][a-z0-9]*(?:_[a-z0-9]+)+\b/;
const SNAKE_KEY_GLOBAL = /(?<![/:])\b[a-z][a-z0-9]*(?:_[a-z0-9]+)+\b/g;

/**
 * The first internal identifier in a parent-facing text (a UUID, an internal camelCase field
 * name such as `sleepId`, or a snake_case key such as `putting_down`), or undefined when the
 * text is clean.
 */
export function findInternalLeak(text: string): string | undefined {
  return (
    UUID_TEST.exec(text)?.[0] ??
    INTERNAL_FIELD_TEST.exec(text)?.[0] ??
    SNAKE_KEY_TEST.exec(text)?.[0]
  );
}

/**
 * Strips UUIDs, internal field names, and snake_case keys from parent-facing text as a
 * last-resort fallback when the model fails to rewrite cleanly.
 */
export function stripInternalLeaks(text: string): string {
  let cleaned = text.replace(/\([^()]*\)/g, (group) =>
    UUID_TEST.test(group) || INTERNAL_FIELD_TEST.test(group) ? "" : group,
  );
  cleaned = cleaned.replace(UUID_WITH_LABEL, "");
  cleaned = cleaned.replace(INTERNAL_FIELD_VALUE, "");
  cleaned = cleaned.replace(INTERNAL_FIELD_GLOBAL, "");
  cleaned = cleaned.replace(SNAKE_KEY_GLOBAL, (match) => match.replaceAll("_", " "));
  return cleaned
    .replace(/\(\s*[,;:\-–—]*\s*\)/g, "")
    .replace(/`+\s*`+/g, "")
    .replace(/[ \t]{2,}/g, " ")
    .replace(/\s+([,.;:!?])/g, "$1")
    .replace(/([,;:]){2,}/g, "$1")
    .trim();
}

/**
 * Walks only the parent-facing text fields of a tool call (leaving real internal fields like
 * `sleepEventId`, `rowId`, `kind: "dream_feed"`, `choice: "let_sleep"`, `point: "should_wake_by"`
 * untouched). Returns the first leaked identifier, or undefined when all parent text is clean.
 */
export function internalLeakInTool(name: ToolName, args: unknown): string | undefined {
  if (!args || typeof args !== "object") return undefined;
  const obj = args as Record<string, unknown>;
  const check = (value: unknown): string | undefined =>
    typeof value === "string" ? findInternalLeak(value) : undefined;
  switch (name) {
    case "update_plan": {
      const fromStatus = check(obj.statusLine);
      if (fromStatus) return fromStatus;
      if (Array.isArray(obj.rows)) {
        for (const row of obj.rows) {
          const fromWhy = check((row as Record<string, unknown> | null)?.why);
          if (fromWhy) return fromWhy;
        }
      }
      return undefined;
    }
    case "set_sleep_gradient": {
      if (Array.isArray(obj.ladder)) {
        for (const step of obj.ladder) {
          const item = step as Record<string, unknown> | null;
          if (Array.isArray(item?.steps)) {
            for (const s of item.steps) {
              const found = check(s);
              if (found) return found;
            }
          }
          const fromThen = check(item?.then);
          if (fromThen) return fromThen;
        }
      }
      return undefined;
    }
    case "show_decision": {
      const fromText = check(obj.text) ?? check(obj.reason);
      if (fromText) return fromText;
      if (Array.isArray(obj.actions)) {
        for (const action of obj.actions) {
          const found = check((action as Record<string, unknown> | null)?.label);
          if (found) return found;
        }
      }
      return undefined;
    }
    case "ask_question": {
      if (Array.isArray(obj.questions)) {
        for (const question of obj.questions) {
          const item = question as Record<string, unknown> | null;
          const fromText = check(item?.text);
          if (fromText) return fromText;
          if (Array.isArray(item?.options)) {
            for (const opt of item.options) {
              const found = check(opt);
              if (found) return found;
            }
          }
        }
      }
      return undefined;
    }
    case "reply":
      return check(obj.text);
    default:
      return undefined;
  }
}

/**
 * Strips internal identifiers from the parent-facing text fields of a tool call. Returns
 * `{ ok: false }` if stripping leaves a required text field empty.
 */
export function stripInternalLeaksInTool(
  name: ToolName,
  args: unknown,
): { ok: true; args: unknown } | { ok: false } {
  if (!args || typeof args !== "object") return { ok: true, args };
  const obj = args as Record<string, unknown>;
  let emptied = false;
  const cleanRequired = (value: unknown): unknown => {
    if (typeof value !== "string") return value;
    const stripped = stripInternalLeaks(value);
    if (stripped.length === 0) emptied = true;
    return stripped;
  };
  const cleanOptional = (value: unknown): unknown => {
    if (typeof value !== "string") return value;
    const stripped = stripInternalLeaks(value);
    return stripped.length > 0 ? stripped : undefined;
  };

  let cleaned: Record<string, unknown>;
  switch (name) {
    case "update_plan": {
      const statusLine = cleanOptional(obj.statusLine);
      cleaned = {
        ...obj,
        ...(statusLine === undefined ? {} : { statusLine }),
        rows: Array.isArray(obj.rows)
          ? obj.rows.map((row) => ({
              ...(row as Record<string, unknown>),
              why: cleanRequired((row as Record<string, unknown>).why),
            }))
          : obj.rows,
      };
      if (statusLine === undefined) delete cleaned.statusLine;
      break;
    }
    case "set_sleep_gradient": {
      cleaned = {
        ...obj,
        ...(Array.isArray(obj.ladder)
          ? {
              ladder: obj.ladder.map((step) => {
                const item = step as Record<string, unknown>;
                return {
                  ...item,
                  steps: Array.isArray(item.steps) ? item.steps.map(cleanRequired) : item.steps,
                  then: cleanRequired(item.then),
                };
              }),
            }
          : {}),
      };
      break;
    }
    case "show_decision": {
      const reason = cleanOptional(obj.reason);
      cleaned = {
        ...obj,
        text: cleanRequired(obj.text),
        ...(reason === undefined ? {} : { reason }),
        actions: Array.isArray(obj.actions)
          ? obj.actions.map((action) => ({
              ...(action as Record<string, unknown>),
              label: cleanRequired((action as Record<string, unknown>).label),
            }))
          : obj.actions,
      };
      if (reason === undefined) delete cleaned.reason;
      break;
    }
    case "ask_question": {
      cleaned = {
        ...obj,
        questions: Array.isArray(obj.questions)
          ? obj.questions.map((question) => {
              const item = question as Record<string, unknown>;
              return {
                ...item,
                text: cleanRequired(item.text),
                options: Array.isArray(item.options)
                  ? item.options.map(cleanRequired)
                  : item.options,
              };
            })
          : obj.questions,
      };
      break;
    }
    case "reply": {
      cleaned = { ...obj, text: cleanRequired(obj.text) };
      break;
    }
    default:
      return { ok: true, args };
  }
  return emptied ? { ok: false } : { ok: true, args: cleaned };
}

const REPLACEMENT_START = "I can't advise on medicines or on how ";
const REPLACEMENT_END =
  " positioned or bedded for sleep. Please ask your doctor or health visitor about that.";

/** What the parent sees in place of a model text the safety filter refused. */
export function safeReplacement(who: BabyNaming): string {
  const baby = babyWords(who);
  return `${REPLACEMENT_START}${baby.nameOrSubject} ${baby.nameIs}${REPLACEMENT_END}`;
}

/** True for that line, whichever baby it was written for. */
export function isSafeReplacement(text: string): boolean {
  return (
    text.length > REPLACEMENT_START.length + REPLACEMENT_END.length &&
    text.startsWith(REPLACEMENT_START) &&
    text.endsWith(REPLACEMENT_END)
  );
}

/** The first unsafe text among the text values of a tool call's arguments. */
export function unsafeAdviceIn(value: unknown, name?: string | null): string | undefined {
  if (typeof value === "string") return unsafeAdvice(value, name);
  if (Array.isArray(value)) {
    for (const item of value) {
      const found = unsafeAdviceIn(item, name);
      if (found) return found;
    }
    return undefined;
  }
  if (value && typeof value === "object") return unsafeAdviceIn(Object.values(value), name);
  return undefined;
}

/* ------------------------------------------------------------------------------------------ */

const LOWER_THAN = /(?:under|below|less than|lower than|not over|<)\s*$/i;
const NO_FEVER =
  /\b(?:no|not a|without a?|isn'?t a|doesn'?t have a?|hasn'?t (?:got )?a?)\s+(?:fever|high temperature)\b/i;
/** After a number, these make it an amount of something else: "100 ml", "39 days". */
const OTHER_UNIT =
  "(?!\\s?(?:ml|min|minutes?|h|hrs?|hours?|g|kg|oz|lbs?|days?|weeks?|months?|times|%)\\b)";
const CELSIUS = new RegExp(
  `(?<![\\d:.])(?:3[89]|4[0-2])(?:[.,]\\d)?(?![\\d:])${OTHER_UNIT}` +
    "\\s?(°\\s?c?|º\\s?c?|deg(?:rees)?(?:\\s?c)?|c\\b|celsius)?",
  "gi",
);
const FAHRENHEIT =
  /(?<![\d:.])10[0-5](?:[.,]\d)?(?![\d:])\s?(?:°|º|deg(?:rees)?)?\s?f\b|(?<![\d:.])100[.,]4(?!\d)/i;
/** A bare 100 to 105: a fever in °F when the text is about a temperature. */
const BARE_FAHRENHEIT = new RegExp(`(?<![\\d:.])10[0-5](?:[.,]\\d)?(?![\\d:])${OTHER_UNIT}`, "gi");

/** True when the text reports a fever: the word, or a temperature of 38 °C (100.4 °F) or more. */
export function mentionsFever(text: string): boolean {
  if (/\b(?:fever|feverish|high temperature)\b/i.test(text) && !NO_FEVER.test(text)) return true;
  if (FAHRENHEIT.test(text)) return true;
  const aboutTemperature = /\btemp/i.test(text);
  const notLower = (index: number) => !LOWER_THAN.test(text.slice(0, index));
  for (const match of text.matchAll(CELSIUS)) {
    if (!notLower(match.index)) continue;
    const after = text.slice(match.index + match[0].length);
    // A number without a unit counts when the text is about a temperature ("temp 39"), or
    // says "38 or higher".
    const orHigher = /^\s*(?:or (?:higher|more|above)|and (?:up|above))/i.test(after);
    if (match[1] || aboutTemperature || orHigher) return true;
  }
  if (aboutTemperature) {
    for (const match of text.matchAll(BARE_FAHRENHEIT)) {
      if (notLower(match.index)) return true;
    }
  }
  return false;
}

const ESCALATION: RegExp[] = [
  // Not feeding.
  /\b(?:not (?:feeding|eating|drinking|nursing)|(?:isn'?t|is not) (?:feeding|eating|drinking|nursing)|won'?t (?:feed|eat|drink|nurse)|won'?t take (?:the |his |her |their |a |any )?(?:bottles?|breast|feeds?|milk)|refus(?:es|ing|ed) (?:to (?:feed|eat|drink|nurse)|(?:the |his |her |their )?(?:feeds?|bottles?|breast|milk))|much less|barely (?:feeding|drinking|eating)|hardly (?:feeding|drinking|eating))\b/i,
  // Fewer wet diapers.
  /\b(?:fewer wet|less wet|no wet|not (?:many|a single) wet|(?:hasn'?t|has not|haven'?t|have not) (?:had|seen|got) a (?:single )?wet (?:nappy|diaper)|dry (?:nappy|nappies|diaper|diapers) (?:all|for))\b|^\s*fewer\s*$/i,
  // Hard to wake.
  /\b(?:hard to wake|difficult to wake|can'?t wake|won'?t wake|very drowsy|lethargic|floppy|limp|unresponsive)\b/i,
  /\b(?:trouble breathing|struggling to breathe|breathing (?:fast|hard|difficult)|blue (?:lips|around)|won'?t stop crying|inconsolable|seizure)\b/i,
];

/**
 * True when what the parent said matches an escalation rule (spec 5.4, 5.7.1): fever, not
 * feeding, fewer wet diapers, hard to wake. The app then shows a "call your doctor" line
 * before the model's reply.
 */
export function needsDoctor(text: string): boolean {
  // Answers arrive as "Question? -> Answer" lines; each line is judged on its own.
  return text.split("\n").some((line) => {
    const said = line.includes(" -> ") ? line.slice(line.lastIndexOf(" -> ") + 4) : line;
    return mentionsFever(said) || ESCALATION.some((pattern) => pattern.test(said));
  });
}

export function doctorLine(text: string, ageDays: number | null, who: BabyNaming): string {
  const baby = babyWords(who);
  const fever = text.split("\n").some((line) => {
    const said = line.includes(" -> ") ? line.slice(line.lastIndexOf(" -> ") + 4) : line;
    return mentionsFever(said);
  });
  return ageDays !== null && ageDays < 90 && fever
    ? "A fever under 3 months always needs a doctor. Please call your doctor or the out-of-hours line now."
    : "This can need a doctor's eye. Please call your doctor or local health line, and get " +
        `urgent help if ${baby.nameOrSubject} ${baby.nameIs} hard to wake or ${baby.nameVerb("struggle")} to breathe.`;
}
