/**
 * The log of model calls (spec 5.2 item 5): model, tokens, cost, latency, the tools called
 * and what the checks said. Never the key, never the messages.
 */
import { and, asc, desc, eq, gte, inArray, or, sql } from "drizzle-orm";

import type { Db } from "../db/client";
import { llmCall, type BillingMode, type LlmRetryReason, type ReasoningLevel } from "../db/schema";
import { BOUNDS_PROBLEM_WORDS, type BoundsProblemKind } from "../planner/guards";
import { fallbackManagedCostUsd, type ManagedSlot } from "../billing/routing";
import { instantOfLocal, localDate } from "../time";

import { TOOL_NAMES } from "../tools/schemas";

import { cachedModel, estimateCostUsd } from "./models";
import { outcomeKind, type ChatUsage } from "./openrouter";

export type CallPurpose = (typeof llmCall.$inferInsert)["purpose"];

export interface CallRecord {
  familyId: string;
  memberId: string | null;
  purpose: CallPurpose;
  model: string;
  reasoning: ReasoningLevel;
  usage: ChatUsage | null;
  latencyMs: number;
  /**
   * "ok", or the kind of failure: timeout, unavailable, invalid_key, no_credit, rejected,
   * cancelled. A failure with an HTTP status adds it, and a code when there is one
   * ("unavailable:429", "rejected:400:invalid_model", LUL-119): read the kind with
   * `outcomeKind`, never by comparing a failure's whole text.
   */
  outcome: string;
  generationId: string | null;
  toolCalls: string[];
  validation: string | null;
  billingMode?: BillingMode;
  managedSlot?: ManagedSlot;
  /** Upstream provider reported by OpenRouter (server usage log only; never stored or returned to clients). */
  provider?: string | null;
  /** When the call started. */
  at: Date;
  /** The planner turn this call belongs to, its step (1-based) and why it was made (LUL-68). */
  turnId?: string | null;
  step?: number | null;
  retryReason?: LlmRetryReason | null;
}

const KNOWN_TOOLS: ReadonlySet<string> = new Set(TOOL_NAMES);
/** The words a validation entry of a tool of ours may end with. */
const TOOL_OUTCOMES: ReadonlySet<string> = new Set([
  "repair",
  "dropped",
  "unquoted",
  "stripped_id",
  "unknown",
  "dropped_by_check",
]);
const BOUNDS_KINDS: ReadonlySet<string> = new Set(Object.keys(BOUNDS_PROBLEM_WORDS));
/** The name of a tool the model made up, as turn.ts stores it (never holds "; " or ": "). */
const MADE_UP_NAME = /^[A-Za-z0-9_-]{1,40}$/;

/**
 * A call's validation as the runtime log may show it. The database keeps it as it is; the log
 * gets only words from a strict allow-list: "ok" or "cancelled" alone, a tool of ours followed
 * by one of TOOL_OUTCOMES, or "bounds:" followed by bounds problem kinds. A tool the model named
 * that does not exist becomes "unknown_tool: unknown" (the model makes the name up, and it can
 * hold anything, a name among others). Every other entry becomes "?".
 */
export function validationForLog(validation: string | null): string | null {
  if (validation === null) return null;
  return validation
    .split("; ")
    .map((entry) => {
      if (entry === "ok" || entry === "cancelled") return entry;
      const colon = entry.indexOf(": ");
      if (colon === -1) return "?";
      const head = entry.slice(0, colon);
      const tail = entry.slice(colon + 2);
      if (KNOWN_TOOLS.has(head)) return TOOL_OUTCOMES.has(tail) ? entry : "?";
      if (head === "bounds") {
        const kinds = tail.split(", ");
        return kinds.every((kind) => BOUNDS_KINDS.has(kind)) ? entry : "?";
      }
      return tail === "unknown" && MADE_UP_NAME.test(head) ? "unknown_tool: unknown" : "?";
    })
    .join("; ");
}

/** Saves one call and returns its row id (or null on failure). Never fails the request. */
export async function logCall(db: Db, record: CallRecord): Promise<string | null> {
  try {
    const billingMode: BillingMode = record.billingMode ?? "byok";
    let costUsd = record.usage?.costUsd ?? null;
    let estimated = false;
    if (costUsd === null && record.usage) {
      const price = await cachedModel(db, record.model);
      costUsd = estimateCostUsd(price, record.usage.promptTokens, record.usage.completionTokens, {
        cachedTokens: record.usage.cachedTokens,
        cacheWriteTokens: record.usage.cacheWriteTokens,
      });
      estimated = costUsd !== null;
    }
    if (costUsd === null && billingMode === "managed" && record.outcome === "ok") {
      // Conservative per-tier fallback so managed fair-use/sandbox spend is never undercounted as $0.
      costUsd = fallbackManagedCostUsd(record.managedSlot);
      estimated = true;
    }
    const cachedTokens = record.usage?.cachedTokens ?? null;
    const cacheWriteTokens = record.usage?.cacheWriteTokens ?? null;
    if (record.outcome === "ok" && (cachedTokens !== null || cacheWriteTokens !== null)) {
      console.info("openrouter call usage", {
        purpose: record.purpose,
        model: record.model,
        provider: record.provider ?? null,
        promptTokens: record.usage?.promptTokens ?? null,
        cachedTokens,
        cacheWriteTokens,
        completionTokens: record.usage?.completionTokens ?? null,
        latencyMs: Math.round(record.latencyMs),
        turnId: record.turnId ?? null,
        step: record.step ?? null,
        retryReason: record.retryReason ?? null,
        // What the checks said ("update_plan: repair"), with only the server's own words.
        validation: validationForLog(record.validation),
      });
    }
    const [inserted] = await db
      .insert(llmCall)
      .values({
        familyId: record.familyId,
        memberId: record.memberId,
        purpose: record.purpose,
        model: record.model,
        reasoning: record.reasoning,
        promptTokens: record.usage?.promptTokens ?? null,
        completionTokens: record.usage?.completionTokens ?? null,
        reasoningTokens: record.usage?.reasoningTokens ?? null,
        cachedTokens,
        cacheWriteTokens,
        costUsd: costUsd === null ? null : costUsd.toFixed(6),
        estimated,
        latencyMs: Math.round(record.latencyMs),
        outcome: record.outcome,
        generationId: record.generationId,
        toolCalls: record.toolCalls,
        validation: record.validation,
        billingMode,
        turnId: record.turnId ?? null,
        step: record.step ?? null,
        retryReason: record.retryReason ?? null,
        createdAt: record.at,
      })
      .returning({ id: llmCall.id });
    return inserted?.id ?? null;
  } catch (error) {
    console.error("a model call could not be logged", error);
    return null;
  }
}

/** Appends a validation detail (for example, dropped feed rows) onto a logged `llm_call`. Never throws. */
export async function appendCallValidation(
  db: Db,
  callId: string | null,
  detail: string,
): Promise<void> {
  if (!callId) return;
  try {
    const [row] = await db
      .select({ validation: llmCall.validation })
      .from(llmCall)
      .where(eq(llmCall.id, callId))
      .limit(1);
    if (!row) return;
    const next = !row.validation || row.validation === "ok" ? detail : `${row.validation}; ${detail}`;
    await db.update(llmCall).set({ validation: next }).where(eq(llmCall.id, callId));
  } catch (error) {
    console.error("a model call validation note could not be updated", error);
  }
}

/** What the family's BYOK calls cost today, in the family's time zone. */
export async function todayCostUsd(
  db: Db,
  familyId: string,
  timeZone: string,
  now: Date,
): Promise<number> {
  const midnight = instantOfLocal(localDate(now, timeZone), 0, 0, timeZone);
  const [row] = await db
    .select({ total: sql<string | null>`sum(${llmCall.costUsd})` })
    .from(llmCall)
    .where(
      and(
        eq(llmCall.familyId, familyId),
        eq(llmCall.billingMode, "byok"),
        gte(llmCall.createdAt, midnight),
      ),
    );
  return Number(row?.total ?? 0);
}

/** Failure `validation` tokens safe to surface on non-founder managed tiers (no vendor/OpenRouter text). */
const SAFE_MANAGED_FAILURE_VALIDATIONS = new Set(["idle_timeout", "total_timeout", "cancelled"]);

function redactManagedValidation(validation: string | null, outcome: string | null): string | null {
  if (!validation) return null;
  if ((outcome ?? "ok") === "ok") return validation;
  return SAFE_MANAGED_FAILURE_VALIDATIONS.has(validation) ? validation : null;
}

type CallRow = typeof llmCall.$inferSelect;
interface RedactOptions {
  redactAll?: boolean;
  allowManagedDetails?: boolean;
}

/** The grouped list looks back this far at most. */
const TURNS_WINDOW_MS = 30 * 86_400_000;

/** One logged call as Settings -> Debug shows it, redacted for managed tiers. */
function debugCall(row: CallRow, options: RedactOptions) {
  const redact =
    !options.allowManagedDetails && (options.redactAll === true || row.billingMode === "managed");
  return {
    id: row.id,
    createdAt: row.createdAt.toISOString(),
    purpose: row.purpose,
    ...(redact ? {} : { model: row.model, reasoning: row.reasoning }),
    promptTokens: row.promptTokens,
    completionTokens: row.completionTokens,
    reasoningTokens: row.reasoningTokens,
    cachedTokens: row.cachedTokens,
    cacheWriteTokens: row.cacheWriteTokens,
    totalTokens:
      row.promptTokens === null && row.completionTokens === null
        ? null
        : (row.promptTokens ?? 0) + (row.completionTokens ?? 0),
    ...(redact
      ? {}
      : {
          costUsd: row.costUsd === null ? null : Number(row.costUsd),
          estimated: row.estimated,
        }),
    latencyMs: row.latencyMs,
    // The HTTP status and code of a failure are vendor detail: a managed tier reads the kind.
    outcome: redact ? outcomeKind(row.outcome) : (row.outcome ?? "ok"),
    tools: row.toolCalls,
    validation: redact ? redactManagedValidation(row.validation, row.outcome) : row.validation,
    // LUL-68: the turn the call belongs to. Old app builds ignore these keys.
    turnId: row.turnId,
    step: row.step,
    retryReason: row.retryReason,
  };
}

/**
 * The last calls of a family, newest first, for Settings -> Debug.
 * Omits `model`, `reasoning`, `costUsd`, `estimated`, and vendor/OpenRouter failure text in
 * `validation` (while keeping safe timeout/cancelled tokens) for managed-tier families
 * (and for managed-mode rows once lapsed) unless `allowManagedDetails` is true (`founder` override).
 */
export async function recentCalls(
  db: Db,
  familyId: string,
  limit = 50,
  options: RedactOptions = {},
) {
  const rows = await db
    .select()
    .from(llmCall)
    .where(eq(llmCall.familyId, familyId))
    .orderBy(desc(llmCall.createdAt), desc(llmCall.id))
    .limit(limit);
  return rows.map((row) => debugCall(row, options));
}

const PURPOSE_WORDS: Record<CallRow["purpose"], string> = {
  plan: "Plan",
  chat: "Chat",
  onboarding: "Onboarding",
  import_map: "Import",
  import_rows: "Import",
  compact: "Summary",
  upload: "Upload",
};

const RETRY_WORDS: Record<LlmRetryReason, string> = {
  bounds: "correction",
  repair: "repair",
  leak: "rewrite",
  read: "read data",
  unknown_tool: "unknown tool",
};

/** The bounds problems a call's validation names ("bounds: feed_inside_nap, missing_feeds"). */
function boundsKindsOf(validation: string | null): BoundsProblemKind[] {
  const match = /(?:^|; )bounds: ([a-z_, ]+)/.exec(validation ?? "");
  if (!match) return [];
  return match[1]!
    .split(",")
    .map((kind) => kind.trim())
    .filter((kind): kind is BoundsProblemKind => kind in BOUNDS_PROBLEM_WORDS);
}

const sumOf = (values: (number | null | undefined)[]): number | null => {
  const present = values.filter((value): value is number => typeof value === "number");
  return present.length === 0 ? null : present.reduce((total, value) => total + value, 0);
};

/**
 * The last planner turns of a family, newest first, each with its model calls (LUL-68): a turn
 * that needed a correction is one entry, "Plan · 2 model calls (correction: feed inside nap)",
 * with the tokens, cost and time of its calls summed. A call logged before turn ids is a turn
 * of its own. Only the last 30 days before `now`. Redacted like `recentCalls`.
 */
export async function recentTurns(
  db: Db,
  familyId: string,
  now: Date,
  limit = 50,
  options: RedactOptions = {},
) {
  const since = new Date(now.getTime() - TURNS_WINDOW_MS);
  const key = sql<string>`coalesce(${llmCall.turnId}, ${llmCall.id})`;
  const keys = await db
    .select({ key })
    .from(llmCall)
    .where(and(eq(llmCall.familyId, familyId), gte(llmCall.createdAt, since)))
    .groupBy(key)
    .orderBy(desc(sql`max(${llmCall.createdAt})`))
    .limit(limit);
  if (keys.length === 0) return [];
  const ids = keys.map((entry) => String(entry.key));
  const rows = await db
    .select()
    .from(llmCall)
    .where(
      and(
        eq(llmCall.familyId, familyId),
        gte(llmCall.createdAt, since),
        or(inArray(llmCall.turnId, ids), inArray(llmCall.id, ids)),
      ),
    )
    .orderBy(asc(llmCall.createdAt), asc(llmCall.step), asc(llmCall.id));
  const byTurn = new Map<string, CallRow[]>();
  for (const row of rows) {
    const turn = row.turnId ?? row.id;
    byTurn.set(turn, [...(byTurn.get(turn) ?? []), row]);
  }
  return ids.flatMap((turnId) => {
    const calls = byTurn.get(turnId);
    if (!calls || calls.length === 0) return [];
    const shown = calls.map((row) => debugCall(row, options));
    const retryReasons = [
      ...new Set(calls.map((row) => row.retryReason).filter((r): r is LlmRetryReason => r !== null)),
    ];
    const boundsKinds = [...new Set(calls.flatMap((row) => boundsKindsOf(row.validation)))];
    const reasons = retryReasons.map((reason) =>
      reason === "bounds" && boundsKinds.length > 0
        ? `${RETRY_WORDS.bounds}: ${boundsKinds.map((kind) => BOUNDS_PROBLEM_WORDS[kind]).join(", ")}`
        : RETRY_WORDS[reason],
    );
    const first = calls[0]!;
    const purpose = PURPOSE_WORDS[first.purpose] ?? first.purpose;
    const label =
      calls.length === 1
        ? purpose
        : `${purpose} · ${calls.length} model calls${reasons.length > 0 ? ` (${reasons.join("; ")})` : ""}`;
    const costs = shown.map((call) => ("costUsd" in call ? call.costUsd : undefined));
    const redacted = shown.some((call) => !("costUsd" in call));
    return [
      {
        turnId,
        createdAt: shown[0]!.createdAt,
        purpose: first.purpose,
        label,
        callCount: calls.length,
        retryReasons,
        promptTokens: sumOf(shown.map((call) => call.promptTokens)),
        completionTokens: sumOf(shown.map((call) => call.completionTokens)),
        reasoningTokens: sumOf(shown.map((call) => call.reasoningTokens)),
        cachedTokens: sumOf(shown.map((call) => call.cachedTokens)),
        cacheWriteTokens: sumOf(shown.map((call) => call.cacheWriteTokens)),
        totalTokens: sumOf(shown.map((call) => call.totalTokens)),
        ...(redacted
          ? {}
          : {
              costUsd: sumOf(costs),
              estimated: shown.some((call) => "estimated" in call && call.estimated === true),
            }),
        latencyMs: sumOf(shown.map((call) => call.latencyMs)),
        // How the turn ended: its last call's. A turn that recovered on a retry reads "ok".
        outcome: shown.at(-1)!.outcome,
        calls: shown,
      },
    ];
  });
}
