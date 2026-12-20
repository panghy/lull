/**
 * The versioned tool registry (spec 5.3). The model gets only the tools the installed app
 * lists in its manifest, and of those only the ones the kind of turn allows.
 */
import type { ToolDefinition } from "../llm/openrouter";

import {
  jsonSchemaOf,
  TOOL_DESCRIPTIONS,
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

const definitions = new Map<ToolName, ToolDefinition>();

/** The tools in the form OpenRouter takes. */
export function toolDefinitions(names: ToolName[]): ToolDefinition[] {
  return names.map((name) => {
    let definition = definitions.get(name);
    if (!definition) {
      definition = {
        type: "function",
        function: { name, description: TOOL_DESCRIPTIONS[name], parameters: jsonSchemaOf(name) },
      };
      definitions.set(name, definition);
    }
    return definition;
  });
}
