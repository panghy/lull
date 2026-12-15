/**
 * The log of model calls (spec 5.2 item 5): model, tokens, cost, latency, the tools called
 * and what the checks said. Never the key, never the messages.
 */
import { and, desc, eq, gte, sql } from "drizzle-orm";

import type { Db } from "../db/client";
import { llmCall, type BillingMode, type ReasoningLevel } from "../db/schema";
import { fallbackManagedCostUsd, type ManagedSlot } from "../billing/routing";
import { instantOfLocal, localDate } from "../time";

import { cachedModel, estimateCostUsd } from "./models";
import type { ChatUsage } from "./openrouter";

export type CallPurpose = (typeof llmCall.$inferInsert)["purpose"];

export interface CallRecord {
  familyId: string;
  memberId: string | null;
  purpose: CallPurpose;
  model: string;
  reasoning: ReasoningLevel;
  usage: ChatUsage | null;
  latencyMs: number;
  /** "ok", or the kind of failure: timeout, unavailable, invalid_key, no_credit, rejected. */
  outcome: string;
  generationId: string | null;
  toolCalls: string[];
  validation: string | null;
  billingMode?: BillingMode;
  managedSlot?: ManagedSlot;
  at: Date;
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
        promptTokens: record.usage?.promptTokens ?? null,
        cachedTokens,
        cacheWriteTokens,
        completionTokens: record.usage?.completionTokens ?? null,
        latencyMs: Math.round(record.latencyMs),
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
  options: { redactAll?: boolean; allowManagedDetails?: boolean } = {},
) {
  const rows = await db
    .select()
    .from(llmCall)
    .where(eq(llmCall.familyId, familyId))
    .orderBy(desc(llmCall.createdAt), desc(llmCall.id))
    .limit(limit);
  return rows.map((row) => {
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
      outcome: row.outcome ?? "ok",
      tools: row.toolCalls,
      validation: redact ? redactManagedValidation(row.validation, row.outcome) : row.validation,
    };
  });
}
