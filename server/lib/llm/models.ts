/**
 * The recommended models, and the server's copy of OpenRouter's model list (names, tool
 * support, prices) in the `model_price` table. The copy is refreshed at most once a day, when
 * someone opens Settings or the model picker, or the planner needs a price.
 */
import { and, desc, eq, inArray, isNull, sql } from "drizzle-orm";

import type { Db, Tx } from "../db/client";
import { modelPrice } from "../db/schema";

import type { ModelInfo, OpenRouterClient } from "./openrouter";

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
export const SHORTLIST: { id: string; name: string; provider: string }[] = [
  { id: "anthropic/claude-sonnet-5.5", name: "Claude Sonnet 5.5", provider: "Anthropic" },
  { id: "google/gemini-3.8-flash", name: "Gemini 3.8 Flash", provider: "Google" },
  { id: "openai/gpt-6.1-sol", name: "GPT-6.1 Sol", provider: "OpenAI" },
];
/** The default while nothing is known of OpenRouter's list. See `defaultModel`. */
export const DEFAULT_MODEL = SHORTLIST[0]!.id;

const REFRESH_AFTER_MS = 24 * 3_600_000;

/** The time of the newest copy of the list, or undefined when there is none. */
async function newestCopy(db: Db | Tx): Promise<Date | undefined> {
  const [newest] = await db
    .select({ fetchedAt: modelPrice.fetchedAt })
    .from(modelPrice)
    .orderBy(desc(modelPrice.fetchedAt))
    .limit(1);
  return newest?.fetchedAt;
}

/** True when there is no copy, the copy is a day old, or it was made before names were kept. */
async function copyIsStale(db: Db | Tx, now: Date): Promise<boolean> {
  const newest = await newestCopy(db);
  if (!newest || now.getTime() - newest.getTime() >= REFRESH_AFTER_MS) return true;
  const [unnamed] = await db
    .select({ id: modelPrice.modelId })
    .from(modelPrice)
    .where(and(isNull(modelPrice.name), eq(modelPrice.fetchedAt, newest)))
    .limit(1);
  return unnamed !== undefined;
}

/**
 * Why a write failed, in a few words. The error of the database layer holds the whole
 * statement with its hundreds of values; the cause under it says what went wrong.
 */
function causeOf(error: unknown): string {
  const cause = (error as { cause?: unknown } | null)?.cause;
  const message = String(
    (cause as Error | undefined)?.message ?? (error as Error)?.message ?? error,
  );
  const firstLine = message.split("\n")[0]!;
  return /^failed query:/i.test(firstLine)
    ? "the database refused the write"
    : firstLine.slice(0, 200);
}

/** The name of the lock of the one refresh that may write at a time (an advisory lock). */
const REFRESH_LOCK = "model_price:refresh";

/**
 * Fetches OpenRouter's model list into the cache when the cache is empty or a day old, or
 * was made before names were kept (the picker needs them).
 *
 * The picker offers the rows of the newest copy only, so a copy is written whole or not at
 * all: in one transaction, with one time for every row, and by one request at a time. A
 * second request that wants to refresh waits for the first, and then finds the copy fresh.
 * A refresh that fails leaves the copy that was there.
 */
export async function refreshModelsIfStale(
  db: Db,
  openrouter: OpenRouterClient,
  now: Date,
): Promise<void> {
  if (!(await copyIsStale(db, now))) return;

  let models: ModelInfo[];
  try {
    models = await openrouter.models();
  } catch (error) {
    // Settings and the planner work without the list; tool support is then unknown.
    console.warn("the OpenRouter model list could not be refreshed", (error as Error).message);
    return;
  }
  try {
    const written = await db.transaction(async (tx) => {
      await tx.execute(sql`SELECT pg_advisory_xact_lock(hashtextextended(${REFRESH_LOCK}, 0))`);
      // Another request may have written the copy while this one fetched or waited.
      if (!(await copyIsStale(tx, now))) return false;
      for (let start = 0; start < models.length; start += 200) {
        await tx
          .insert(modelPrice)
          .values(
            models.slice(start, start + 200).map((model) => ({
              modelId: model.id,
              name: model.name,
              contextLength: model.contextLength,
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
              name: sql.raw("excluded.name"),
              contextLength: sql.raw("excluded.context_length"),
              promptPrice: sql.raw("excluded.prompt_price"),
              completionPrice: sql.raw("excluded.completion_price"),
              reasoningPrice: sql.raw("excluded.reasoning_price"),
              supportsTools: sql.raw("excluded.supports_tools"),
              reasoningMandatory: sql.raw("excluded.reasoning_mandatory"),
              fetchedAt: sql.raw("excluded.fetched_at"),
            },
          });
      }
      return true;
    });
    // Once per copy: the shortlist in the code needs a new entry.
    const offered = new Set(models.filter((model) => model.supportsTools).map((model) => model.id));
    const gone = SHORTLIST.filter((entry) => !offered.has(entry.id)).map((entry) => entry.id);
    if (written && gone.length > 0) {
      console.warn(
        `recommended models are no longer offered by OpenRouter with tools: ${gone.join(", ")}`,
      );
    }
  } catch (error) {
    // The copy that was there stays as it was, and the next call tries again.
    console.warn("the copy of the OpenRouter model list could not be written", causeOf(error));
  }
}

export type CachedModel = typeof modelPrice.$inferSelect;

export async function cachedModel(db: Db, modelId: string): Promise<CachedModel | undefined> {
  const [row] = await db.select().from(modelPrice).where(eq(modelPrice.modelId, modelId)).limit(1);
  return row;
}

/**
 * A model as OpenRouter lists it now: its row in the newest copy. A model that OpenRouter
 * has dropped keeps its old row (for the prices of the call log) but is not listed.
 */
export async function listedModel(db: Db, modelId: string): Promise<CachedModel | undefined> {
  const newest = await newestCopy(db);
  if (!newest) return undefined;
  const [row] = await db
    .select()
    .from(modelPrice)
    .where(and(eq(modelPrice.modelId, modelId), eq(modelPrice.fetchedAt, newest)))
    .limit(1);
  return row;
}

/**
 * What a model id says about the model: the words and numbers of its name, without the
 * provider and without a variant ("anthropic/claude-sonnet-5.5:thinking" is claude, sonnet,
 * 5, 5).
 */
function idParts(id: string): (string | number)[] {
  const name = id.slice(id.indexOf("/") + 1).split(":")[0]!;
  return (name.match(/[a-z]+|\d+/gi) ?? []).map((part) =>
    /^\d/.test(part) ? Number(part) : part.toLowerCase(),
  );
}

/** How many parts two model ids share from their start. */
function sharedParts(a: (string | number)[], b: (string | number)[]): number {
  let length = 0;
  while (length < a.length && length < b.length && a[length] === b[length]) length += 1;
  return length;
}

/** Orders two model ids by version: numbers by their value, so 5.10 comes after 5.6. */
function compareParts(a: (string | number)[], b: (string | number)[]): number {
  for (let index = 0; index < Math.min(a.length, b.length); index += 1) {
    const [left, right] = [a[index]!, b[index]!];
    if (left === right) continue;
    if (typeof left === "number" && typeof right === "number") return left - right;
    return String(left) < String(right) ? -1 : 1;
  }
  return a.length - b.length;
}

/** The words of a model id's name, in order, without version numbers. */
const idWords = (parts: (string | number)[]): string[] =>
  parts.filter((part): part is string => typeof part === "string");

/** The version numbers of a model id's name, in order. */
const idNumbers = (parts: (string | number)[]): number[] =>
  parts.filter((part): part is number => typeof part === "number");

const VARIANT_SUFFIXES = new Set([
  "mini",
  "lite",
  "nano",
  "beta",
  "alpha",
  "preview",
  "exp",
  "experimental",
  "thinking",
  "free",
]);

/**
 * A variant of a model: a colon tag (`:thinking`, `:free`), a dash suffix for a smaller,
 * preview, build or dated snapshot (`-mini`, `-lite`, `-beta`, `-001`, `-20261201`,
 * `-2026-12-01`), or an extra dash suffix tacked onto the dropped model itself. Ranks
 * below plain models of the same family.
 */
function isVariant(id: string, wantedName: string): boolean {
  if (id.includes(":")) return true;
  const name = id.slice(id.indexOf("/") + 1).toLowerCase();
  if (name.startsWith(`${wantedName}-`)) return true;
  const wantedSegments = new Set(wantedName.split("-"));
  return name
    .split("-")
    .slice(1)
    .some(
      (segment) =>
        !wantedSegments.has(segment) &&
        (VARIANT_SUFFIXES.has(segment) || /^(?:\d{4,}|0\d+)$/.test(segment)),
    );
}

/**
 * The model of a family that has not chosen one: the first recommended model that OpenRouter
 * lists with tools.
 *
 * When OpenRouter has dropped all three, the family still gets a model that can plan, until
 * the shortlist in the code is renewed: of the provider of a recommended model (in the
 * shortlist's order), the listed model with tools whose name is most like the recommended
 * one's (it shares the most words from the start), preferring plain models over colon
 * variants (":thinking") and dash suffixes ("-mini", "-lite", "-beta", "-preview", dates)
 * within the same family, then fewer extra words ("gpt-5" before "gpt-5-pro"), and then the
 * later version ("claude-sonnet-5.10" before "claude-sonnet-5.6" for "claude-sonnet-5.5").
 * With no such provider left, the first model of the picker. While nothing is known of
 * OpenRouter's list, or it has no model with tools, the first recommended model.
 */
export async function defaultModel(db: Db): Promise<string> {
  const newest = await newestCopy(db);
  if (!newest) return DEFAULT_MODEL;
  const offered = (ids?: string[]) =>
    db
      .select({ id: modelPrice.modelId })
      .from(modelPrice)
      .where(
        and(
          eq(modelPrice.fetchedAt, newest),
          eq(modelPrice.supportsTools, true),
          ...(ids ? [inArray(modelPrice.modelId, ids)] : []),
        ),
      );
  const recommended = (await offered(SHORTLIST.map((entry) => entry.id))).map((row) => row.id);
  const first = SHORTLIST.find((entry) => recommended.includes(entry.id));
  if (first) return first.id;

  const all = (await offered()).map((row) => row.id);
  for (const entry of SHORTLIST) {
    const slash = entry.id.indexOf("/");
    const provider = entry.id.slice(0, slash + 1);
    const wantedName = entry.id.slice(slash + 1).toLowerCase();
    const wantedWords = idWords(idParts(entry.id));
    const [nearest] = all
      .filter((id) => id.startsWith(provider))
      .map((id) => {
        const parts = idParts(id);
        const words = idWords(parts);
        const shared = sharedParts(words, wantedWords);
        return {
          id,
          parts,
          numbers: idNumbers(parts),
          shared,
          extraWords: words.length - shared,
          variant: isVariant(id, wantedName),
        };
      })
      .sort(
        (a, b) =>
          b.shared - a.shared ||
          Number(a.variant) - Number(b.variant) ||
          a.extraWords - b.extraWords ||
          compareParts(b.numbers, a.numbers) ||
          compareParts(b.parts, a.parts) ||
          (a.id < b.id ? 1 : a.id > b.id ? -1 : 0),
      );
    if (nearest) return nearest.id;
  }
  return (await pickerModels(db, ""))[0]?.id ?? DEFAULT_MODEL;
}

/**
 * Of these model ids, the ones a family cannot choose now: they are not in the newest copy of
 * OpenRouter's list, or they are listed there without tools.
 */
export async function droppedModels(db: Db, modelIds: string[]): Promise<string[]> {
  const newest = await newestCopy(db);
  if (!newest) return [];
  const rows = await db
    .select({ id: modelPrice.modelId, supportsTools: modelPrice.supportsTools })
    .from(modelPrice)
    .where(and(inArray(modelPrice.modelId, modelIds), eq(modelPrice.fetchedAt, newest)));
  return modelIds.filter((id) => {
    const row = rows.find((candidate) => candidate.id === id);
    return !row || row.supportsTools === false;
  });
}

/** True when the cache holds OpenRouter's list, so a missing id means "no such model". */
export async function modelListKnown(db: Db): Promise<boolean> {
  const [row] = await db.select({ id: modelPrice.modelId }).from(modelPrice).limit(1);
  return row !== undefined;
}

/**
 * An estimate of a call's cost from the cached prices, for an answer that had no cost.
 * Accounts for prompt-cache read discounts (50% for OpenAI, 90% for Anthropic/Google/others)
 * and ephemeral cache-write surcharges (1.25x) when cache token counts are available.
 */
export function estimateCostUsd(
  model: CachedModel | undefined,
  promptTokens: number | null,
  completionTokens: number | null,
  cache?: { cachedTokens?: number | null; cacheWriteTokens?: number | null },
): number | null {
  if (!model?.promptPrice || !model.completionPrice) return null;
  if (promptTokens === null && completionTokens === null) return null;
  const totalPrompt = Math.max(0, promptTokens ?? 0);
  const cachedRead = Math.min(totalPrompt, Math.max(0, cache?.cachedTokens ?? 0));
  const cacheWrite = Math.min(
    Math.max(0, totalPrompt - cachedRead),
    Math.max(0, cache?.cacheWriteTokens ?? 0),
  );
  const uncachedPrompt = Math.max(0, totalPrompt - cachedRead - cacheWrite);
  const cacheReadMultiplier = model.modelId.startsWith("openai/") ? 0.5 : 0.1;
  const cacheWriteMultiplier = 1.25;
  const promptUnit = Number(model.promptPrice);
  const promptCost =
    (uncachedPrompt + cachedRead * cacheReadMultiplier + cacheWrite * cacheWriteMultiplier) *
    promptUnit;
  return promptCost + (completionTokens ?? 0) * Number(model.completionPrice);
}

/** One row of the model picker (`GET /api/models`). */
export interface PickerModel {
  id: string;
  /** "Claude Sonnet 5.5": OpenRouter's name without the provider in front. */
  name: string;
  /** "Anthropic": from OpenRouter's name, or else the first part of the id. */
  provider: string;
  contextLength: number | null;
  /** USD per million tokens. Null when OpenRouter gives no price. */
  promptUsdPerMillion: number | null;
  completionUsdPerMillion: number | null;
  /** One of the three models Lull was tried with. */
  recommended: boolean;
}

/** "0.000002" per token is 2 per million. Rounded, so 0.000000825 is 0.825 and not 0.8250000001. */
function perMillion(price: string | null): number | null {
  if (price === null) return null;
  const value = Number(price) * 1_000_000;
  return Number.isFinite(value) ? Math.round(value * 10_000) / 10_000 : null;
}

/** OpenRouter writes "Provider: Model". */
function nameParts(id: string, name: string | null): { name: string; provider: string } {
  const full = name?.trim() || id;
  const colon = full.indexOf(": ");
  if (colon > 0 && colon < full.length - 2) {
    return { provider: full.slice(0, colon), name: full.slice(colon + 2) };
  }
  return { provider: id.includes("/") ? id.slice(0, id.indexOf("/")) : id, name: full };
}

/**
 * The models the parent can choose: every model of the cache that can call tools, the
 * recommended ones first (in the shortlist's order), then by name. `query` filters by what
 * the parent typed: every word must be in the id, the name or the provider, in any case.
 *
 * Without a copy of OpenRouter's list the recommended models are still offered.
 */
export async function pickerModels(db: Db, query: string): Promise<PickerModel[]> {
  const all = await db.select().from(modelPrice);
  // The newest copy only: a model OpenRouter no longer lists stays in the table (the call
  // log's prices), but it is not offered.
  const newest = Math.max(...all.map((row) => row.fetchedAt.getTime()));
  const rows = all.filter((row) => row.fetchedAt.getTime() === newest);

  const models: PickerModel[] = [];
  for (const row of rows) {
    if (row.supportsTools !== true) continue;
    const listed = SHORTLIST.find((model) => model.id === row.modelId);
    const parts = nameParts(row.modelId, row.name);
    models.push({
      id: row.modelId,
      name: listed?.name ?? parts.name,
      provider: parts.provider,
      contextLength: row.contextLength,
      promptUsdPerMillion: perMillion(row.promptPrice),
      completionUsdPerMillion: perMillion(row.completionPrice),
      recommended: listed !== undefined,
    });
  }
  // Without any copy the recommended models are offered as they are. With a copy, one that
  // is missing from it is a model OpenRouter no longer lists.
  for (const listed of all.length === 0 ? SHORTLIST : []) {
    models.push({
      id: listed.id,
      name: listed.name,
      provider: listed.provider,
      contextLength: null,
      promptUsdPerMillion: null,
      completionUsdPerMillion: null,
      recommended: true,
    });
  }

  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  const rank = (model: PickerModel) => {
    const index = SHORTLIST.findIndex((listed) => listed.id === model.id);
    return index === -1 ? SHORTLIST.length : index;
  };
  return models
    .filter((model) => {
      const text = `${model.id} ${model.name} ${model.provider}`.toLowerCase();
      return words.every((word) => text.includes(word));
    })
    .sort(
      (a, b) =>
        rank(a) - rank(b) ||
        a.name.localeCompare(b.name, "en", { sensitivity: "base" }) ||
        a.id.localeCompare(b.id),
    );
}
