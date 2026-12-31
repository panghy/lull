/**
 * Keeps the conversation small (spec 5.7 "Context size", LUL-13 Phase 1b): the model sees the
 * last 20 turns word for word, and older turns as a rolling summary made by one extra model call.
 */
import { eq } from "drizzle-orm";

import { findBabyById } from "../account";
import { resolveEntitlement } from "../billing/entitlement";
import { enforceLlmCaps, resolveExecution } from "../billing/routing";
import { family as familyTable } from "../db/schema";
import { getDeps } from "../deps";
import { applyCacheBreakpoints } from "../llm/cache";
import { logCall } from "../llm/calls";
import {
  COMPACT_TIMEOUT_MS,
  failureOutcome,
  formatFailureDetail,
  MANAGED_PROVIDER_PREFERENCES,
  OpenRouterError,
  STREAM_IDLE_TIMEOUT_MS,
  type ChatRequest,
} from "../llm/openrouter";
import { COMPACT_PROMPT } from "../planner/prompt";
import { readState, saveSummary } from "../planner/state";
import { openFamilyKey } from "../settings";

import {
  COMPACT_SLACK_TURNS,
  MAX_UNCOMPACTED_TURNS,
  rowsAfter,
  splitTurns,
  turnAsText,
  VERBATIM_TURNS,
} from "./store";

/** The text of the turns to fold in is cut to this length. */
const MAX_INPUT_CHARS = 60_000;

export interface CompactOptions {
  /**
   * When true (used after slow >= 30 s turns), skip normal >30 compaction and compact only if
   * the uncompacted history has already exceeded the hard cap (`MAX_UNCOMPACTED_TURNS`, 40).
   */
  onlyIfOverCap?: boolean;
}

/**
 * Folds the oldest turns into the summary once more than 30 turns are waiting (or >40 when
 * `onlyIfOverCap` is set). Returns true when a summary was saved. A failed call changes
 * nothing; the next turn tries again.
 */
export async function compactIfNeeded(
  familyId: string,
  babyId: string,
  options: CompactOptions = {},
): Promise<boolean> {
  const { db, openrouter, now } = getDeps();
  const [family] = await db
    .select()
    .from(familyTable)
    .where(eq(familyTable.id, familyId))
    .limit(1);
  if (!family) return false;
  const baby = await findBabyById(db, familyId, babyId);
  if (!baby) return false;
  const state = await readState(db, baby.id);
  // Skip compaction while a re-plan is waiting so the re-plan gets the route budget.
  if (state?.pendingSince) return false;
  const turns = splitTurns(await rowsAfter(db, baby.id, state?.summaryThroughSeq ?? 0));
  const threshold = options.onlyIfOverCap
    ? MAX_UNCOMPACTED_TURNS
    : VERBATIM_TURNS + COMPACT_SLACK_TURNS;
  if (turns.length <= threshold) return false;
  const at = now();
  const entitlement = await resolveEntitlement(db, familyId, at);
  const execution = await resolveExecution(db, {
    family,
    entitlement,
    callType: "compact",
    isMorningBatch: false,
    now: at,
    byokKey: openFamilyKey(family),
  });
  if (!execution.ok) return false;
  try {
    await enforceLlmCaps(db, {
      familyId,
      entitlement,
      billingMode: execution.billingMode,
      purpose: "compact",
      steppedDown: execution.steppedDown,
      now: at,
    });
  } catch {
    return false;
  }

  const old = turns.slice(0, turns.length - VERBATIM_TURNS);
  const throughSeq = old.at(-1)!.at(-1)!.seq;
  const text = old
    .map((turn) => turnAsText(turn, family.timeZone))
    .filter(Boolean)
    .join("\n\n")
    .slice(-MAX_INPUT_CHARS);
  const { key, model, reasoning: reasoningLevel, billingMode, slot: managedSlot } = execution;
  const reasoning: ChatRequest["reasoning"] =
    reasoningLevel === "off" ? { effort: "none" } : { effort: reasoningLevel };
  const record = {
    familyId,
    memberId: null,
    purpose: "compact" as const,
    model,
    reasoning: reasoningLevel,
    billingMode,
    managedSlot,
    toolCalls: [],
    validation: null,
    at,
  };
  const started = performance.now();
  try {
    const result = await openrouter.chat(
      key,
      {
        model,
        reasoning,
        ...(billingMode === "managed" ? { provider: MANAGED_PROVIDER_PREFERENCES } : {}),
        messages: applyCacheBreakpoints(
          [
            { role: "system", content: COMPACT_PROMPT },
            {
              role: "user",
              content:
                (state?.summary ? `Earlier summary:\n${state.summary}\n\n` : "") +
                `Conversation to fold in:\n${text}`,
            },
          ],
          [0],
          { model },
        ),
      },
      { timeoutMs: COMPACT_TIMEOUT_MS, idleTimeoutMs: STREAM_IDLE_TIMEOUT_MS },
    );
    await logCall(db, {
      ...record,
      provider: result.provider ?? null,
      usage: result.usage,
      latencyMs: performance.now() - started,
      outcome: "ok",
      generationId: result.id,
    });
    const summary = result.message.content?.trim();
    if (!summary) return false;
    await saveSummary(db, baby.id, summary.slice(0, 4_000), throughSeq);
    return true;
  } catch (error) {
    if (!(error instanceof OpenRouterError)) throw error;
    const failedLatencyMs = performance.now() - started;
    const detail = formatFailureDetail(error);
    if (error.kind !== "cancelled") {
      console.warn("openrouter call failed", {
        purpose: "compact",
        model,
        kind: error.kind,
        status: error.status ?? null,
        reason: error.reason ?? null,
        detail,
        latencyMs: Math.round(failedLatencyMs),
      });
    }
    await logCall(db, {
      ...record,
      usage: null,
      latencyMs: failedLatencyMs,
      outcome: failureOutcome(error),
      generationId: null,
      validation: detail,
    });
    return false;
  }
}
