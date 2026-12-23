/**
 * The runtime log line for a refused tool call ("planner tool refused"). It says which tool,
 * which field and what shape of value was refused, so a repair retry can be explained from
 * the logs. It never holds a value the model sent or a validator message: both can carry
 * what the parent wrote.
 */
import { DECLARED_KEYS, type IssueShape } from "../tools/handlers";
import type { ToolName } from "../tools/schemas";

/**
 * Which check refused the call: the JSON, the tool's schema, a character that cannot be
 * stored, the name placeholder, the safety filter, an internal id in a text for the parent,
 * or the tool's own rules.
 */
export type RefusalKind = "json" | "schema" | "unstorable" | "placeholder" | "unsafe" | "leak" | "tool";

export interface Refusal {
  kind: RefusalKind;
  /** The text the model gets back. It goes to the model only, never to the log. */
  error: string;
  /** For a schema refusal: the shapes of the problems. */
  issues?: IssueShape[];
}

/** A dotted path of field names and indexes ("rows.3.dueNow"), at most 80 characters. */
const FIELD_PATH = /^([a-z][A-Za-z0-9_]{0,39}(?:\.(?:\d{1,3}|[A-Za-z][A-Za-z0-9_]{0,39}))*): /;
/** A canonical non-negative integer array index ("0", "3", "12"). */
const INDEX_SEGMENT = /^(?:0|[1-9]\d*)$/;

/**
 * The field a tool's own rule names at the start of its error ("rows.3.dueNow: only a feed
 * row ..."). Every dot-separated segment must be in `DECLARED_KEYS` or a non-negative integer
 * index (matching `issueShapes`); if any segment fails validation, returns `"?"` so raw user or
 * model text never reaches the log. Errors that start with anything else (words, an id) name no
 * field.
 */
export function toolRuleField(error: string): string | undefined {
  const match = FIELD_PATH.exec(error);
  if (!match || match[1]!.length > 80) return undefined;
  const field = match[1]!;
  for (const segment of field.split(".")) {
    if (!INDEX_SEGMENT.test(segment) && !DECLARED_KEYS.has(segment)) {
      return "?";
    }
  }
  return field;
}

export interface RefusalLogLine {
  event: "tool_refused";
  turnId: string;
  step: number;
  tool: ToolName;
  outcome: "repair" | "dropped";
  kind: RefusalKind;
  field?: string;
  issues?: IssueShape[];
}

export function refusalLogLine(input: {
  turnId: string;
  step: number;
  tool: ToolName;
  outcome: "repair" | "dropped";
  refusal: Refusal;
}): RefusalLogLine {
  const { refusal } = input;
  const field = refusal.kind === "tool" ? toolRuleField(refusal.error) : undefined;
  return {
    event: "tool_refused",
    turnId: input.turnId,
    step: input.step,
    tool: input.tool,
    outcome: input.outcome,
    kind: refusal.kind,
    ...(field !== undefined ? { field } : {}),
    ...(refusal.kind === "schema" && refusal.issues ? { issues: refusal.issues } : {}),
  };
}
