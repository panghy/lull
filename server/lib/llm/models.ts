/**
 * The model shortlist, and the cache of OpenRouter's model list (tool support and prices) in
 * the `model_price` table. The cache is refreshed at most once a day, when someone opens
 * Settings or the planner needs a price.
 */
import { desc, eq, sql } from "drizzle-orm";

import type { Db } from "../db/client";
import { modelPrice } from "../db/schema";

import type { OpenRouterClient } from "./openrouter";

/**
 * The models the picker offers, chosen from live runs of the PRD day at medium reasoning
 * (2026-12-10). The first one is the default for a family that has not chosen yet.
 * - Claude Sonnet 5.5: the default. Fastest (median 4 s) and the clearest explanations;
 *   about $0.44 a day.
 * - Gemini 3.8 Flash: the cheapest (about $0.16 a day), but the slowest (median 11 s,
 *   up to 29 s).
 * - GPT-6.1 Sol: a cheaper middle option (about $0.20 a day, median 7 s).
 * All three made valid tool calls on the first try in those runs.
 */
export const SHORTLIST: { id: string; name: string }[] = [
  { id: "anthropic/claude-sonnet-5.5", name: "Claude Sonnet 5.5" },
  { id: "google/gemini-3.8-flash", name: "Gemini 3.8 Flash" },
  { id: "openai/gpt-6.1-sol", name: "GPT-6.1 Sol" },
];
export const DEFAULT_MODEL = SHORTLIST[0]!.id;

const REFRESH_AFTER_MS = 24 * 3_600_000;

/** Fetches OpenRouter's model list into the cache when the cache is empty or a day old. */
export async function refreshModelsIfStale(
  db: Db,
  openrouter: OpenRouterClient,
  now: Date,
): Promise<void> {
  const [newest] = await db
    .select({ fetchedAt: modelPrice.fetchedAt })
    .from(modelPrice)
    .orderBy(desc(modelPrice.fetchedAt))
    .limit(1);
  if (newest && now.getTime() - newest.fetchedAt.getTime() < REFRESH_AFTER_MS) return;

  let models;
  try {
    models = await openrouter.models();
  } catch (error) {
    // Settings and the planner work without the list; tool support is then unknown.
    console.warn("the OpenRouter model list could not be refreshed", (error as Error).message);
    return;
  }
  for (let start = 0; start < models.length; start += 200) {
    await db
      .insert(modelPrice)
      .values(
        models.slice(start, start + 200).map((model) => ({
          modelId: model.id,
          promptPrice: model.promptPrice,
          completionPrice: model.completionPrice,
          reasoningPrice: model.reasoningPrice,
          supportsTools: model.supportsTools,
          reasoningMandatory: model.reasoningMandatory,
          fetchedAt: now,
        })),
      )
      .onConflictDoUpdate({
        target: modelPrice.modelId,
        set: {
          promptPrice: sql.raw("excluded.prompt_price"),
          completionPrice: sql.raw("excluded.completion_price"),
          reasoningPrice: sql.raw("excluded.reasoning_price"),
          supportsTools: sql.raw("excluded.supports_tools"),
          reasoningMandatory: sql.raw("excluded.reasoning_mandatory"),
          fetchedAt: sql.raw("excluded.fetched_at"),
        },
      });
  }
}

export type CachedModel = typeof modelPrice.$inferSelect;

export async function cachedModel(db: Db, modelId: string): Promise<CachedModel | undefined> {
  const [row] = await db.select().from(modelPrice).where(eq(modelPrice.modelId, modelId)).limit(1);
  return row;
}

/** True when the cache holds OpenRouter's list, so a missing id means "no such model". */
export async function modelListKnown(db: Db): Promise<boolean> {
  const [row] = await db.select({ id: modelPrice.modelId }).from(modelPrice).limit(1);
  return row !== undefined;
}

/** An estimate of a call's cost from the cached prices, for an answer that had no cost. */
export function estimateCostUsd(
  model: CachedModel | undefined,
  promptTokens: number | null,
  completionTokens: number | null,
): number | null {
  if (!model?.promptPrice || !model.completionPrice) return null;
  if (promptTokens === null && completionTokens === null) return null;
  return (
    (promptTokens ?? 0) * Number(model.promptPrice) +
    (completionTokens ?? 0) * Number(model.completionPrice)
  );
}
