/**
 * The log of model calls (spec 5.2 item 5): model, tokens, cost, latency, the tools called
 * and what the checks said. Never the key, never the messages.
 */
import { and, desc, eq, gte, sql } from "drizzle-orm";

import type { Db } from "../db/client";
import { llmCall, type ReasoningLevel } from "../db/schema";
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
  at: Date;
}

/** Saves one call. A failure to save is logged and never fails the request. */
export async function logCall(db: Db, record: CallRecord): Promise<void> {
  try {
    let costUsd = record.usage?.costUsd ?? null;
    let estimated = false;
    if (costUsd === null && record.usage) {
      const price = await cachedModel(db, record.model);
      costUsd = estimateCostUsd(price, record.usage.promptTokens, record.usage.completionTokens);
      estimated = costUsd !== null;
    }
    await db.insert(llmCall).values({
      familyId: record.familyId,
      memberId: record.memberId,
      purpose: record.purpose,
      model: record.model,
      reasoning: record.reasoning,
      promptTokens: record.usage?.promptTokens ?? null,
      completionTokens: record.usage?.completionTokens ?? null,
      reasoningTokens: record.usage?.reasoningTokens ?? null,
      costUsd: costUsd === null ? null : costUsd.toFixed(6),
      estimated,
      latencyMs: Math.round(record.latencyMs),
      outcome: record.outcome,
      generationId: record.generationId,
      toolCalls: record.toolCalls,
      validation: record.validation,
      createdAt: record.at,
    });
  } catch (error) {
    console.error("a model call could not be logged", error);
  }
}

/** What the family's calls cost today, in the family's time zone. */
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
    .where(and(eq(llmCall.familyId, familyId), gte(llmCall.createdAt, midnight)));
  return Number(row?.total ?? 0);
}

/** The last calls of a family, newest first, for Settings -> Debug. */
export async function recentCalls(db: Db, familyId: string, limit = 50) {
  const rows = await db
    .select()
    .from(llmCall)
    .where(eq(llmCall.familyId, familyId))
    .orderBy(desc(llmCall.createdAt), desc(llmCall.id))
    .limit(limit);
  return rows.map((row) => ({
    id: row.id,
    createdAt: row.createdAt.toISOString(),
    purpose: row.purpose,
    model: row.model,
    reasoning: row.reasoning,
    promptTokens: row.promptTokens,
    completionTokens: row.completionTokens,
    reasoningTokens: row.reasoningTokens,
    totalTokens:
      row.promptTokens === null && row.completionTokens === null
        ? null
        : (row.promptTokens ?? 0) + (row.completionTokens ?? 0),
    costUsd: row.costUsd === null ? null : Number(row.costUsd),
    estimated: row.estimated,
    latencyMs: row.latencyMs,
    outcome: row.outcome ?? "ok",
    tools: row.toolCalls,
    validation: row.validation,
  }));
}
