import { and, eq, gte, sql } from "drizzle-orm";

import type { Db, Tx } from "../db/client";
import {
  family,
  llmCall,
  type BillingMode,
  type ReasoningLevel,
} from "../db/schema";
import { getDeps } from "../deps";
import { HttpError } from "../http";
import { cachedModel, defaultModel } from "../llm/models";
import type { TurnPurpose } from "../tools/registry";

import type { ResolvedEntitlement } from "./entitlement";
import { isManagedTier } from "./products";

export type ManagedSlot = "fast" | "standard" | "pro";
export type CallType = TurnPurpose | "compact";

export interface ManagedThresholds {
  /** Standard (paid) rolling 30d managed spend USD threshold before stepping down Sonnet -> Fast. */
  standard30dUsd: number;
  /** Standard (7-day trial) rolling 7d managed spend USD threshold before stepping down Sonnet -> Fast. */
  standardTrial7dUsd: number;
  /** Pro rolling 30d managed spend USD threshold for stage 1 (Opus -> Sonnet). */
  proStage130dUsd: number;
  /** Pro rolling 30d managed spend USD threshold for stage 2 (all -> Fast). */
  proStage230dUsd: number;
  /** Daily chat turn cap once stepped down (all managed tiers). */
  steppedDownDailyChatCap: number;
  /** Hourly chat turn burst cap across ALL tiers (including BYOK). */
  chatBurstHourlyCap: number;
  /** Daily chat turn burst cap across ALL tiers (including BYOK). */
  chatBurstDailyCap: number;
  /** Sandbox daily managed spend cap (USD) when no entitlement_override is active. */
  sandboxDailyUsdCap: number;
  /** Sandbox daily managed call count cap when no entitlement_override is active. */
  sandboxDailyCallsCap: number;
}

export interface ManagedConfig {
  /** Server-owned OpenRouter API key (`LULL_MANAGED_OPENROUTER_KEY`). Never committed. */
  openrouterKey: string | undefined;
  /** Managed model IDs read from Vercel env vars (`LULL_MANAGED_MODEL_{FAST,STANDARD,PRO}`). */
  models: Record<ManagedSlot, string | undefined>;
  thresholds: ManagedThresholds;
}

function envNumber(name: string, fallback: number): number {
  const raw = process.env[name]?.trim();
  if (!raw) return fallback;
  const parsed = Number(raw);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : fallback;
}

export function getDefaultManagedConfig(): ManagedConfig {
  return {
    openrouterKey: process.env.LULL_MANAGED_OPENROUTER_KEY?.trim() || undefined,
    models: {
      fast: process.env.LULL_MANAGED_MODEL_FAST?.trim() || undefined,
      standard: process.env.LULL_MANAGED_MODEL_STANDARD?.trim() || undefined,
      pro: process.env.LULL_MANAGED_MODEL_PRO?.trim() || undefined,
    },
    thresholds: {
      standard30dUsd: envNumber("LULL_STEPDOWN_STANDARD_30D_USD", 6.5),
      standardTrial7dUsd: envNumber("LULL_STEPDOWN_STANDARD_TRIAL_7D_USD", 2.0),
      proStage130dUsd: envNumber("LULL_STEPDOWN_PRO_STAGE1_30D_USD", 12.0),
      proStage230dUsd: envNumber("LULL_STEPDOWN_PRO_STAGE2_30D_USD", 16.0),
      steppedDownDailyChatCap: envNumber("LULL_STEPDOWN_DAILY_CHAT_CAP", 30),
      chatBurstHourlyCap: envNumber("LULL_CHAT_BURST_HOURLY_CAP", 20),
      chatBurstDailyCap: envNumber("LULL_CHAT_BURST_DAILY_CAP", 100),
      sandboxDailyUsdCap: envNumber("LULL_SANDBOX_DAILY_USD_CAP", 1.0),
      sandboxDailyCallsCap: envNumber("LULL_SANDBOX_DAILY_CALLS_CAP", 25),
    },
  };
}

/**
 * Conservative per-slot USD fallback recorded on `llm_call` when OpenRouter omits `usage.cost`
 * AND `model_price` is uncached for a managed call, so fair-use and sandbox totals are never
 * silently undercounted as $0.
 */
export function fallbackManagedCostUsd(slot: ManagedSlot | undefined): number {
  switch (slot) {
    case "fast":
      return 0.005;
    case "pro":
      return 0.1;
    case "standard":
    default:
      return 0.03;
  }
}

export function subscriptionRequiredError(): HttpError {
  return new HttpError(
    402,
    "subscription_required",
    "Subscribe to a Lull plan to use AI planning and chat.",
  );
}

const DAY_MS = 24 * 60 * 60 * 1000;
const HOUR_MS = 60 * 60 * 1000;

async function managedSpendSince(db: Db | Tx, familyId: string, since: Date): Promise<{
  usd: number;
  calls: number;
}> {
  const [row] = await db
    .select({
      totalUsd: sql<string | null>`coalesce(sum(${llmCall.costUsd}), 0)`,
      count: sql<number>`count(*)::int`,
    })
    .from(llmCall)
    .where(
      and(
        eq(llmCall.familyId, familyId),
        eq(llmCall.billingMode, "managed"),
        gte(llmCall.createdAt, since),
      ),
    );
  return {
    usd: Number(row?.totalUsd ?? 0),
    calls: Number(row?.count ?? 0),
  };
}

export type StepDownState = "none" | "standard" | "fast";

export async function computeManagedStepDown(
  db: Db | Tx,
  familyId: string,
  entitlement: ResolvedEntitlement,
  now: Date,
  config: ManagedConfig = getDeps().managedConfig,
): Promise<StepDownState> {
  if (!isManagedTier(entitlement.tier)) return "none";

  if (entitlement.tier === "standard") {
    if (entitlement.isTrial) {
      const spend7d = await managedSpendSince(db, familyId, new Date(now.getTime() - 7 * DAY_MS));
      return spend7d.usd >= config.thresholds.standardTrial7dUsd ? "fast" : "none";
    }
    const spend30d = await managedSpendSince(db, familyId, new Date(now.getTime() - 30 * DAY_MS));
    return spend30d.usd >= config.thresholds.standard30dUsd ? "fast" : "none";
  }

  // Pro tier: two-stage soft step-down ($12 -> Sonnet, $16 -> Fast)
  const spend30d = await managedSpendSince(db, familyId, new Date(now.getTime() - 30 * DAY_MS));
  if (spend30d.usd >= config.thresholds.proStage230dUsd) return "fast";
  if (spend30d.usd >= config.thresholds.proStage130dUsd) return "standard";
  return "none";
}

export async function isManagedSteppedDown(
  db: Db | Tx,
  familyId: string,
  entitlement: ResolvedEntitlement,
  now: Date,
  config: ManagedConfig = getDeps().managedConfig,
): Promise<boolean> {
  return (await computeManagedStepDown(db, familyId, entitlement, now, config)) !== "none";
}

/**
 * The single predicate for "this family's AI runs on its own OpenRouter key": the BYOK tier, or a
 * managed tier (Standard / Pro) whose owner opted in (`family.prefer_byok`). Never inferred from a
 * stored key: a key pre-saved for a pending BYOK downgrade stays unused until renewal.
 */
export function usesByokExecution(entitlement: ResolvedEntitlement, preferByok: boolean): boolean {
  return entitlement.tier === "byok" || (isManagedTier(entitlement.tier) && preferByok);
}

export type ExecutionResolution =
  | {
      ok: true;
      billingMode: BillingMode;
      key: string;
      model: string;
      reasoning: ReasoningLevel;
      slot?: ManagedSlot;
      steppedDown: boolean;
      isSandbox: boolean;
    }
  | {
      ok: false;
      reason: "subscription_required" | "no_key" | "managed_unavailable";
    };

/**
 * Deterministic execution resolver: selects API key, model ID, and reasoning level from
 * authoritative entitlement, call type (`TurnPurpose | "compact"`), `isMorningBatch`, and
 * Postgres-backed soft step-down state.
 */
export async function resolveExecution(
  db: Db,
  input: {
    family: typeof family.$inferSelect;
    entitlement: ResolvedEntitlement;
    callType: CallType;
    isMorningBatch: boolean;
    now: Date;
    byokKey: string | undefined;
    managedConfig?: ManagedConfig;
  },
): Promise<ExecutionResolution> {
  const { family: fam, entitlement, callType, isMorningBatch, now, byokKey } = input;
  const config = input.managedConfig ?? getDeps().managedConfig;

  if (!entitlement.isActive || entitlement.tier === "free") {
    return { ok: false, reason: "subscription_required" };
  }

  if (usesByokExecution(entitlement, fam.preferByok)) {
    // Fail closed: a BYOK family without a usable key never falls back to the managed key.
    if (!byokKey) return { ok: false, reason: "no_key" };
    const model = fam.model ?? (await defaultModel(db));
    let reasoning: ReasoningLevel = fam.reasoningLevel;
    if (callType === "compact") {
      const cached = await cachedModel(db, model);
      reasoning = cached?.reasoningMandatory ? "low" : "off";
    }
    return {
      ok: true,
      billingMode: "byok",
      key: byokKey,
      model,
      reasoning,
      steppedDown: false,
      isSandbox: false,
    };
  }

  // Managed tier (Standard or Pro, or transition_grace which resolves to Standard)
  const stepDown = await computeManagedStepDown(db, fam.id, entitlement, now, config);
  const steppedDown = stepDown !== "none";

  let slot: ManagedSlot;
  let reasoning: ReasoningLevel;

  if (callType === "compact") {
    slot = "fast";
    reasoning = "off";
  } else if (entitlement.tier === "standard") {
    const isHeavy = callType !== "plan" || isMorningBatch;
    if (stepDown === "fast" || !isHeavy) {
      slot = "fast";
      reasoning = "low";
    } else {
      slot = "standard";
      reasoning = "medium";
    }
  } else {
    // Pro tier
    const isHeavy = callType !== "plan" || isMorningBatch;
    if (stepDown === "fast") {
      slot = "fast";
      reasoning = "low";
    } else if (stepDown === "standard") {
      slot = "standard";
      reasoning = "medium";
    } else if (isHeavy) {
      slot = "pro";
      reasoning = "medium";
    } else {
      slot = "standard";
      reasoning = "medium";
    }
  }

  const managedKey = config.openrouterKey;
  const model = config.models[slot];
  if (!managedKey || !model) {
    console.error("managed_llm_ops_alert", {
      reason: !managedKey ? "missing_managed_openrouter_key" : "missing_managed_model_env",
      slot,
      familyId: fam.id,
      tier: entitlement.tier,
    });
    return { ok: false, reason: "managed_unavailable" };
  }

  if (callType === "compact") {
    const cached = await cachedModel(db, model);
    reasoning = cached?.reasoningMandatory ? "low" : "off";
  }

  return {
    ok: true,
    billingMode: "managed",
    key: managedKey,
    model,
    reasoning,
    slot,
    steppedDown,
    isSandbox: entitlement.isSandbox,
  };
}

/**
 * The hard ceiling on raw chat model calls, as a multiple of each turn cap: turns are what the
 * parent is allowed, and this stops one turn's steps from being an unbounded way around it.
 */
export const RAW_CALLS_PER_TURN_CAP = 4;

/**
 * Enforces Postgres-backed burst & sandbox caps on `llm_call` (`llm_call_family_created_idx`):
 * - 20 chat turns/hour and 100 chat turns/day across ALL tiers (including BYOK), counted by
 *   distinct `turn_id` so a turn's correction call does not count twice; raw chat model calls
 *   are also capped at RAW_CALLS_PER_TURN_CAP times each turn cap (hour and day).
 * - 30 chat turns/day when a managed family is stepped down.
 * - Sandbox daily cap ($1.00/day OR 25 managed calls/day) for `environment = "sandbox"`
 *   subscriptions without an active `entitlement_override`.
 */
export async function enforceLlmCaps(
  db: Db | Tx,
  input: {
    familyId: string;
    entitlement: ResolvedEntitlement;
    billingMode: BillingMode;
    purpose: "chat" | "plan" | "onboarding" | "compact";
    steppedDown: boolean;
    now: Date;
    managedConfig?: ManagedConfig;
  },
): Promise<void> {
  const { familyId, entitlement, billingMode, purpose, steppedDown, now } = input;
  const config = input.managedConfig ?? getDeps().managedConfig;

  if (purpose === "chat") {
    const hourAgo = new Date(now.getTime() - HOUR_MS);
    const dayAgo = new Date(now.getTime() - DAY_MS);
    // Chat turns, not model calls: the steps of one turn share a turn id (LUL-68). A row from
    // before turn ids counts as a turn of its own, as it always did.
    const turn = sql`coalesce(${llmCall.turnId}, ${llmCall.id})`;
    const [chatCounts] = await db
      .select({
        lastHour: sql<number>`count(distinct ${turn}) filter (where ${llmCall.createdAt} >= ${hourAgo})::int`,
        lastDay: sql<number>`count(distinct ${turn})::int`,
        callsLastHour: sql<number>`count(*) filter (where ${llmCall.createdAt} >= ${hourAgo})::int`,
        callsLastDay: sql<number>`count(*)::int`,
      })
      .from(llmCall)
      .where(
        and(
          eq(llmCall.familyId, familyId),
          eq(llmCall.purpose, "chat"),
          gte(llmCall.createdAt, dayAgo),
        ),
      );
    const lastHour = Number(chatCounts?.lastHour ?? 0);
    const lastDay = Number(chatCounts?.lastDay ?? 0);
    const callsLastHour = Number(chatCounts?.callsLastHour ?? 0);
    const callsLastDay = Number(chatCounts?.callsLastDay ?? 0);

    if (
      lastHour >= config.thresholds.chatBurstHourlyCap ||
      callsLastHour >= RAW_CALLS_PER_TURN_CAP * config.thresholds.chatBurstHourlyCap
    ) {
      throw new HttpError(
        429,
        "chat_rate_limited",
        "You have sent a lot of chat messages this hour. Try again shortly.",
      );
    }
    const dailyCap = steppedDown
      ? Math.min(config.thresholds.steppedDownDailyChatCap, config.thresholds.chatBurstDailyCap)
      : config.thresholds.chatBurstDailyCap;
    if (lastDay >= dailyCap || callsLastDay >= RAW_CALLS_PER_TURN_CAP * dailyCap) {
      throw new HttpError(
        429,
        "chat_daily_limit",
        "You have reached today's chat limit. Your allowance refreshes automatically.",
      );
    }
  }

  if (entitlement.isSandbox && billingMode === "managed") {
    const dayAgo = new Date(now.getTime() - DAY_MS);
    const spendDay = await managedSpendSince(db, familyId, dayAgo);
    if (
      spendDay.usd >= config.thresholds.sandboxDailyUsdCap ||
      spendDay.calls >= config.thresholds.sandboxDailyCallsCap
    ) {
      throw new HttpError(
        429,
        "sandbox_daily_limit",
        "Sandbox daily usage limit reached. Try again tomorrow.",
      );
    }
  }
}
