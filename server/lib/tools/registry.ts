/**
 * The versioned tool registry (spec 5.3). The model gets only the tools the installed app
 * lists in its manifest, and of those only the ones the kind of turn allows.
 *
 * Wire definitions (`toolDefinitions`) emit slimmed JSON Schemas (LUL-13 Phase 1b) that keep
 * every structural constraint (types, enums, required fields, closed objects, min/max bounds)
 * and critical behavioral hints (LUL-99, LUL-177) while dropping repetitive regex patterns and
 * prose already stated in `SYSTEM_PROMPT`. Canonical Zod validation (`TOOL_ARGS`) and
 * `shared/schemas/` stay untouched.
 */
import type { ToolDefinition } from "../llm/openrouter";

import {
  jsonSchemaOf,
  TOOL_NAMES,
  toolRef,
  WRITE_TOOLS,
  type ToolName,
} from "./schemas";

export type TurnPurpose = "plan" | "chat" | "onboarding_questions" | "onboarding_answers";

/** What each kind of turn may use. The manifest narrows this further. */
const ALLOWED: Record<TurnPurpose, ToolName[]> = {
  // A re-plan the parent did not ask for never changes the log.
  plan: TOOL_NAMES.filter((name) => !WRITE_TOOLS.includes(name)),
  // Chat turns reply in plain assistant text so every provider streams tokens incrementally.
  chat: TOOL_NAMES.filter((name) => name !== "reply"),
  onboarding_questions: ["ask_question"],
  onboarding_answers: ["set_profile_fact", "reply"],
};

/**
 * Server-side tools that come with an app tool. edit_plan_rows only changes plan rows, which
 * every build that lists update_plan@1 can already show, so it is offered whenever
 * update_plan@1 is, and never without it (LUL-68).
 */
const COMPANIONS: Partial<Record<ToolName, string>> = {
  edit_plan_rows: "update_plan@1",
};

/** The tools of a manifest that this server knows, at the version the manifest names. */
export function supportedTools(manifest: readonly string[]): ToolName[] {
  const listed = new Set(manifest);
  return TOOL_NAMES.filter((name) => {
    const companionOf = COMPANIONS[name];
    return companionOf !== undefined ? listed.has(companionOf) : listed.has(toolRef(name));
  });
}

/** The tools to offer in a turn: in the manifest and allowed for this kind of turn. */
export function toolsForTurn(manifest: readonly string[], purpose: TurnPurpose): ToolName[] {
  const allowed = new Set(ALLOWED[purpose]);
  return supportedTools(manifest).filter((name) => allowed.has(name));
}

/** Slimmed wire tool descriptions preserving all behavioral contracts (LUL-99, LUL-177). */
export const WIRE_TOOL_DESCRIPTIONS: Record<ToolName, string> = {
  update_plan:
    "Replace the plan until tomorrow morning (sleeps + milk feeds if feeds in last 24h). earliest/likely/latest are starts, never ends.",
  edit_plan_rows:
    "Edit/remove named plan rows for small changes or server check fixes; use update_plan if shifted or no plan. Times are starts.",
  set_sleep_gradient:
    "Set put-down zone, wake zone, stirPoints, and stir ladder on one sleep row.",
  show_decision:
    'Show decision card (2-3 buttons) at a gradient point. Plain enums (no extra quotes); no baby name in labels; AM/PM times ("4:00 PM"); set rowId+point for row times.',
  ask_question: "Ask 1-3 short tap questions when the answer changes the plan.",
  set_profile_fact: "Save a lasting baby/family fact or preference.",
  reply: "Send one short plain-text line on a re-plan or onboarding turn.",
  log_event: "Log a parent-reported event (Undo receipt).",
  edit_event: "Edit a logged event by eventId (Undo receipt).",
  delete_event: "Delete a logged event by eventId (Undo receipt).",
  get_events: "Read raw events (max 7d).",
  get_daily_summaries: "Read daily summaries (YYYY-MM-DD, max 14d).",
  get_profile: "Read baby profile, facts, statuses, feedingTypes.",
  get_age_reference: "Read age ranges and 4-week shifts.",
};

/** Compact inline enum summary covering all 7 strictly-validated PAYLOAD_SCHEMAS fields (MUST-1). */
const WIRE_EVENT_PAYLOAD_DESC =
  "sleep:{location:crib|contact|stroller|car,settled:pacifier|rocked|fed|own,note?}; " +
  "feed_breast:{sides:[left|right],note?}; " +
  "feed_bottle:{milk:breast_milk|formula,offeredMl?,takenMl?,note?}; " +
  "diaper:{kind:wet|dirty|both,note?}; " +
  "cue:{kind,note?}; " +
  "stir:{level:stirring|fussing|crying|awake,sleepId?}; " +
  "settled:{sleepId?}; day_start:{}; note:{text}; " +
  "status:{kind:teething|sick|travel|regression,details?}. note<=280";

/** Compact per-property wire descriptions overriding verbose canonical schema prose. */
const WIRE_PROP_DESCRIPTIONS: Partial<Record<ToolName, Record<string, string>>> = {
  update_plan: {
    rows: "Sleeps, dream feeds, milk feeds in time order",
    statusLine: 'Home status line; AM/PM times ("7:00 PM")',
  },
  edit_plan_rows: {
    edits: "Per-row edits; others stay unchanged",
    statusLine: 'Home status line; AM/PM times ("7:00 PM")',
  },
  set_sleep_gradient: {
    rowId: 'Row id (e.g. "nap-2", "bedtime")',
    sleepEventId: "Sleep event UUID",
    cueFrom: "Cues start",
    idealDown: "Wind-down start",
    mustDownBy: "Latest put-down",
    canWakeFrom: "Earliest wake",
    shouldWakeBy: "Protect day/bedtime wake",
    mustWakeBy: "Hard latest wake",
    stirPoints: "Expected cycle ends",
    ladder: "Resettle ladder",
  },
  show_decision: {
    text: 'Card line with baby name + AM/PM ("4:00 PM")',
    recommended: "Preferred choice (plain enum)",
    deadline: "Expiry time",
    rowId: "Row id (with point)",
    point: "Gradient point (plain enum)",
  },
  ask_question: {
    questions: "1-3 (3-6 onboarding)",
    expiresInMin: "5-15 min (default 15)",
  },
  set_profile_fact: {
    key: "snake_case key",
  },
  reply: {
    text: "Short plain text",
  },
  log_event: {
    endAt: "Omit if ongoing",
    payload: WIRE_EVENT_PAYLOAD_DESC,
  },
  edit_event: {
    eventId: "Event UUID",
    endAt: "null clears end",
    payload: `Replaces payload. ${WIRE_EVENT_PAYLOAD_DESC}`,
  },
  delete_event: {
    eventId: "Event UUID",
  },
  get_events: {
    to: "Max 7d after from",
  },
  get_daily_summaries: {
    fromDate: "YYYY-MM-DD",
    toDate: "YYYY-MM-DD (max 14d)",
  },
  get_age_reference: {
    ageDays: "Default: today",
  },
};

const WIRE_ITEM_PROP_DESCRIPTIONS: Partial<Record<ToolName, Record<string, string>>> = {
  update_plan: {
    id: 'Stable id ("nap-1","bedtime","feed-1")',
    earliest: "Earliest start",
    likely: "Likely start",
    latest: "Latest start",
    hardLimit: "Real limit only",
    durationMin: "Sleep min (sleeps only)",
    method: "Feed method",
    volumeMl: "Bottle/dream_feed ml",
    dueNow: "Overdue feed (likely=now)",
    why: "Short plain reason (no ids)",
    sleepEventId: "Open sleep UUID (end in set_sleep_gradient)",
  },
  edit_plan_rows: {
    rowId: "Row id",
    earliest: "New earliest",
    likely: "New likely",
    latest: "New latest",
    volumeMl: "New ml range",
    why: "New reason (no ids)",
    dueNow: "false clears; true near now",
    remove: "true removes (alone)",
  },
  set_sleep_gradient: {
    fromMin: "Start min",
    toMin: "End min (omit last)",
    steps: "Steps in order",
    limitMin: "Max min",
    then: "Fallback + plan impact",
  },
  show_decision: {
    label: "Short label (no name)",
    choice: "Plain enum",
  },
  ask_question: {
    allowText: "Allow free text",
  },
};

function stripWireNode(node: Record<string, unknown>, keepDescription?: string): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(node)) {
    // Strip repetitive regex patterns (strict Zod validation enforces exact patterns server-side).
    if (key === "pattern") continue;
    if (key === "description") {
      if (keepDescription !== undefined) out.description = keepDescription;
      continue;
    }
    if ((key === "anyOf" || key === "oneOf") && Array.isArray(value)) {
      out[key] = value.map((branch) =>
        branch && typeof branch === "object" && !Array.isArray(branch)
          ? stripWireNode(branch as Record<string, unknown>)
          : branch,
      );
      continue;
    }
    if (key === "items" && value && typeof value === "object" && !Array.isArray(value)) {
      out.items = stripWireNode(value as Record<string, unknown>);
      continue;
    }
    if (key === "properties" && value && typeof value === "object" && !Array.isArray(value)) {
      const nested: Record<string, unknown> = {};
      for (const [propKey, propVal] of Object.entries(value as Record<string, unknown>)) {
        nested[propKey] =
          propVal && typeof propVal === "object" && !Array.isArray(propVal)
            ? stripWireNode(propVal as Record<string, unknown>)
            : propVal;
      }
      out.properties = nested;
      continue;
    }
    out[key] = value;
  }
  if (keepDescription !== undefined && out.description === undefined) {
    out.description = keepDescription;
  }
  return out;
}

/** Builds a slimmed, valid JSON Schema for sending over the wire to LLM providers. */
export function wireJsonSchemaOf(name: ToolName): Record<string, unknown> {
  const canonical = jsonSchemaOf(name);
  const propOverrides = WIRE_PROP_DESCRIPTIONS[name] ?? {};
  const itemOverrides = WIRE_ITEM_PROP_DESCRIPTIONS[name] ?? {};

  const slimmed = stripWireNode(canonical);
  const props = slimmed.properties as Record<string, Record<string, unknown>> | undefined;
  if (props) {
    for (const [propName, propSchema] of Object.entries(props)) {
      if (propOverrides[propName] !== undefined) {
        propSchema.description = propOverrides[propName];
      }
      const items = propSchema.items as Record<string, unknown> | undefined;
      const itemProps = items?.properties as Record<string, Record<string, unknown>> | undefined;
      if (itemProps) {
        // Omit server-set/ignored `dueAt` from wire schema (Zod TOOL_ARGS still accepts it).
        if (name === "update_plan" && "dueAt" in itemProps) {
          delete itemProps.dueAt;
        }
        for (const [itemPropName, itemPropSchema] of Object.entries(itemProps)) {
          if (itemOverrides[itemPropName] !== undefined) {
            itemPropSchema.description = itemOverrides[itemPropName];
          }
        }
      }
    }
  }
  return slimmed;
}

const definitions = new Map<ToolName, ToolDefinition>();

/** The slimmed wire tool definitions in the form OpenRouter takes. */
export function toolDefinitions(names: ToolName[]): ToolDefinition[] {
  return names.map((name) => {
    let definition = definitions.get(name);
    if (!definition) {
      definition = {
        type: "function",
        function: {
          name,
          description: WIRE_TOOL_DESCRIPTIONS[name],
          parameters: wireJsonSchemaOf(name),
        },
      };
      definitions.set(name, definition);
    }
    return definition;
  });
}
