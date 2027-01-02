/**
 * CISO-gated live OpenRouter transport & CLI runner helpers for LUL-13 (Phase 1b).
 *
 * Enforces ALL 3 CISO live-transport wrapper conditions:
 * 1. Sends `req.provider` (`MANAGED_PROVIDER_PREFERENCES`: `data_collection: "deny"`, `zdr: true`,
 *    `ignore: ["io-net"]`) verbatim to OpenRouter, and feeds OpenRouter's actual billed `usage.cost`
 *    (or a conservative non-zero token-based fallback estimate — NEVER 0 on a billed call!) into
 *    `CumulativeBudgetGuard.recordSpend`.
 * 2. Resolves runtime model ID for slot `Standard` from existing server env config
 *    (`LULL_MANAGED_MODEL_STANDARD`, matching `getDefaultManagedConfig()` in `lib/billing/routing.ts`
 *    — ZERO hardcoded raw model IDs in source!), passes full `slotModelMap` + `writeArtifacts: true`
 *    to an outside-repo `$TMPDIR` directory (`chmod 700`, files `0o600`), with ZERO raw
 *    request/response/key/model-ID printing outside `runLul13Eval`'s scrubbed output + `assertNoLeaks`.
 * 3. Deterministic unit tests with mocked HTTP transport verify ZDR headers/body, non-zero fallback
 *    costing, scrubbing, and refusal of `--max-usd > 10` or DB env vars at $0.00 spend.
 */
import {
  MANAGED_PROVIDER_PREFERENCES,
  OPENROUTER_BASE_URL,
  type ChatRequest,
  type ToolCall,
} from "@/lib/llm/openrouter";

import {
  assertCredentialAndDbBoundary,
  estimateTokens,
  EvalGuardError,
  MAX_CUMULATIVE_BUDGET_USD,
  runLul13Eval,
  scrubSensitiveText,
  type EvalRunReport,
  type EvalSlotLabel,
  type LiveFetchResult,
} from "./lul13-harness";
import { LUL13_SCENARIOS } from "./lul13-scenarios";

/** Conservative fallback per-token rates (USD/token) when OpenRouter omits `usage.cost`. */
const FALLBACK_PROMPT_USD_PER_TOKEN = 5e-6;
const FALLBACK_COMPLETION_USD_PER_TOKEN = 25e-6;
/** Strict non-zero floor (matching `fallbackManagedCostUsd("standard")`) when provider omits cost. */
export const MIN_FALLBACK_BILLED_COST_USD = 0.03;

export type HttpFetchLike = (input: string, init: RequestInit) => Promise<Response>;

export interface ParsedLiveCliArgs {
  live: boolean;
  maxUsd: number;
  outDir?: string;
  limit?: number;
}

/**
 * Parses CLI arguments for `run-lul13-live.mts`.
 * Default is ALWAYS dry-run (`live: false`, $0.00). Live mode requires explicit `--live-confirm`.
 */
export function parseLiveCliArgs(argv: readonly string[]): ParsedLiveCliArgs {
  let live = false;
  let maxUsd = MAX_CUMULATIVE_BUDGET_USD;
  let outDir: string | undefined;
  let limit: number | undefined;

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i]!;
    if (arg === "--dry-run") {
      live = false;
    } else if (arg === "--live-confirm") {
      live = true;
    } else if (arg === "--max-usd") {
      const next = argv[++i];
      maxUsd = Number(next);
    } else if (arg.startsWith("--max-usd=")) {
      maxUsd = Number(arg.slice("--max-usd=".length));
    } else if (arg === "--out-dir") {
      outDir = argv[++i];
    } else if (arg.startsWith("--out-dir=")) {
      outDir = arg.slice("--out-dir=".length);
    } else if (arg === "--limit") {
      limit = Number(argv[++i]);
    } else if (arg.startsWith("--limit=")) {
      limit = Number(arg.slice("--limit=".length));
    } else {
      throw new EvalGuardError("live_opt_in_required", `Unknown CLI argument: ${arg}`);
    }
  }

  if (!Number.isFinite(maxUsd) || maxUsd <= 0 || maxUsd > MAX_CUMULATIVE_BUDGET_USD) {
    throw new EvalGuardError(
      "invalid_budget_cap",
      `--max-usd must be > 0 and <= ${MAX_CUMULATIVE_BUDGET_USD.toFixed(2)} (received ${String(maxUsd)}).`,
    );
  }
  if (limit !== undefined && (!Number.isInteger(limit) || limit < 1 || limit > LUL13_SCENARIOS.length)) {
    throw new EvalGuardError(
      "invalid_budget_cap",
      `--limit must be an integer between 1 and ${LUL13_SCENARIOS.length}.`,
    );
  }

  return {
    live,
    maxUsd,
    ...(outDir ? { outDir } : {}),
    ...(limit !== undefined ? { limit } : {}),
  };
}

/**
 * Resolves managed slot model IDs from the same server env contract used by
 * `getDefaultManagedConfig()` (`LULL_MANAGED_MODEL_{STANDARD,PRO,FAST}`).
 * Zero hardcoded raw model IDs exist anywhere in source.
 */
export function resolveManagedSlotsFromEnv(
  env: Record<string, string | undefined>,
): Partial<Record<EvalSlotLabel, string>> {
  const map: Partial<Record<EvalSlotLabel, string>> = {};
  const standard = env.LULL_MANAGED_MODEL_STANDARD?.trim();
  const pro = env.LULL_MANAGED_MODEL_PRO?.trim();
  const fast = env.LULL_MANAGED_MODEL_FAST?.trim();
  if (standard) map.Standard = standard;
  if (pro) map.Pro = pro;
  if (fast) map.fast = fast;
  return map;
}

/**
 * Conservative non-zero fallback cost estimate when OpenRouter omits `usage.cost` (or returns 0/null)
 * on a billed 2xx completion. Guaranteed strictly `>= MIN_FALLBACK_BILLED_COST_USD` (NEVER 0).
 */
export function estimateFallbackCallCostUsd(
  promptTokens: number,
  completionTokens: number,
): number {
  const safePrompt = Number.isFinite(promptTokens) && promptTokens > 0 ? promptTokens : 1;
  const safeCompletion =
    Number.isFinite(completionTokens) && completionTokens > 0 ? completionTokens : 256;
  const computed =
    safePrompt * FALLBACK_PROMPT_USD_PER_TOKEN +
    safeCompletion * FALLBACK_COMPLETION_USD_PER_TOKEN;
  return Math.max(MIN_FALLBACK_BILLED_COST_USD, Math.round(computed * 1_000_000) / 1_000_000);
}

/**
 * Builds the live OpenRouter HTTP transport for `runLul13Eval`:
 * - Always attaches exact `MANAGED_PROVIDER_PREFERENCES` (`data_collection: "deny"`, `zdr: true`, `ignore: ["io-net"]`).
 * - Feeds OpenRouter's billed `usage.cost` (or conservative non-zero fallback — NEVER 0!) into `CumulativeBudgetGuard`.
 * - Scrubs API key and model IDs from any thrown error messages.
 */
export function createOpenRouterLiveFetch(options: {
  apiKey: string;
  slotModelMap?: Partial<Record<EvalSlotLabel, string>>;
  baseUrl?: string;
  fetchImpl?: HttpFetchLike;
}): (
  req: ChatRequest,
  meta: { scenarioId: string; arm: "baseline" | "compacted" | "compact" },
) => Promise<LiveFetchResult> {
  let baseUrl = options.baseUrl ?? OPENROUTER_BASE_URL;
  while (baseUrl.endsWith("/")) baseUrl = baseUrl.slice(0, -1);
  const doFetch: HttpFetchLike =
    options.fetchImpl ?? ((input, init) => globalThis.fetch(input, init));
  const scrub = (text: string) =>
    scrubSensitiveText(text, { apiKey: options.apiKey, slotModelMap: options.slotModelMap });

  return async (req) => {
    const provider = req.provider ?? MANAGED_PROVIDER_PREFERENCES;
    const body = {
      model: req.model,
      messages: req.messages,
      ...(req.tools && req.tools.length > 0 ? { tools: req.tools } : {}),
      ...(req.reasoning ? { reasoning: req.reasoning } : {}),
      provider,
    };

    const response = await doFetch(`${baseUrl}/chat/completions`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${options.apiKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(body),
    });

    const rawText = await response.text();
    let parsed: Record<string, any> | undefined;
    try {
      parsed = JSON.parse(rawText) as Record<string, any>;
    } catch {
      parsed = undefined;
    }

    if (!response.ok || parsed?.error) {
      const errMsg = scrub(
        String(parsed?.error?.message ?? `OpenRouter HTTP ${response.status}`),
      );
      throw new Error(`OpenRouter request failed (${response.status}): ${errMsg}`);
    }

    const message = parsed?.choices?.[0]?.message ?? {};
    const rawToolCalls = Array.isArray(message.tool_calls)
      ? (message.tool_calls as ToolCall[])
      : undefined;
    let reply = typeof message.content === "string" ? message.content.trim() : "";
    if (!reply && rawToolCalls) {
      const replyParts: string[] = [];
      for (const tc of rawToolCalls) {
        if (tc.function?.name !== "reply") continue;
        try {
          const parsedArgs = JSON.parse(tc.function.arguments ?? "{}") as { text?: unknown };
          if (typeof parsedArgs.text === "string" && parsedArgs.text.trim()) {
            replyParts.push(parsedArgs.text.trim());
          }
        } catch {
          // Ignore malformed tool args here; compliance counter flags invalidToolCalls downstream.
        }
      }
      reply = replyParts.join("\n");
    }

    const usage = parsed?.usage ?? {};
    const promptTokens =
      typeof usage.prompt_tokens === "number" && Number.isFinite(usage.prompt_tokens)
        ? usage.prompt_tokens
        : estimateTokens(JSON.stringify(body));
    const completionTokens =
      typeof usage.completion_tokens === "number" && Number.isFinite(usage.completion_tokens)
        ? usage.completion_tokens
        : estimateTokens(reply + JSON.stringify(rawToolCalls ?? []));

    const reportedCost =
      typeof usage.cost === "number" && Number.isFinite(usage.cost) && usage.cost > 0
        ? usage.cost
        : null;
    const costUsd = reportedCost ?? estimateFallbackCallCostUsd(promptTokens, completionTokens);

    return {
      reply,
      costUsd,
      promptTokens,
      ...(rawToolCalls && rawToolCalls.length > 0 ? { toolCalls: rawToolCalls } : {}),
    };
  };
}

/**
 * End-to-end CLI execution driver (used by `run-lul13-live.mts` and deterministic unit tests).
 * Prints ONLY scrubbed summary lines; NEVER prints raw requests, responses, keys, or model IDs.
 */
export async function runLiveCli(input: {
  argv: readonly string[];
  env: Record<string, string | undefined>;
  fetchImpl?: HttpFetchLike;
  writeLine?: (line: string) => void;
}): Promise<{ exitCode: number; report: EvalRunReport }> {
  const args = parseLiveCliArgs(input.argv);
  assertCredentialAndDbBoundary(input.env);

  const slotModelMap = resolveManagedSlotsFromEnv(input.env);
  const apiKey = input.env.OPENROUTER_API_KEY?.trim();
  const runtimeModelId = slotModelMap.Standard;

  if (args.live) {
    if (!apiKey) {
      throw new EvalGuardError(
        "missing_api_key",
        "OPENROUTER_API_KEY must be set in env when using --live-confirm.",
      );
    }
    if (!runtimeModelId) {
      throw new EvalGuardError(
        "live_opt_in_required",
        "LULL_MANAGED_MODEL_STANDARD must be set in env for slot Standard in --live-confirm mode (no hardcoded model IDs).",
      );
    }
  }

  const scenarios =
    args.limit !== undefined ? LUL13_SCENARIOS.slice(0, args.limit) : LUL13_SCENARIOS;

  const liveFetch = args.live
    ? createOpenRouterLiveFetch({
        apiKey: apiKey!,
        slotModelMap,
        fetchImpl: input.fetchImpl,
      })
    : undefined;

  const report = await runLul13Eval({
    live: args.live,
    explicitLiveOptIn: args.live,
    budgetCapUsd: args.maxUsd,
    slotLabel: "Standard",
    slotModelMap,
    runtimeModelId,
    env: input.env,
    liveFetch,
    writeArtifacts: true,
    outDir: args.outDir,
    scenarios,
  });

  const emit = input.writeLine ?? ((line: string) => process.stdout.write(`${line}\n`));
  for (const log of report.logs) emit(log);
  emit(
    scrubSensitiveText(
      `[lul-13-cli] mode=${report.mode} slot=${report.slot} scenarios=${report.scenarioCount} ` +
        `calls=${report.networkCallsMade} compactionCalls=${report.compactionCallsMade} ` +
        `spent=$${report.totalSpentUsd.toFixed(4)}/${report.budgetCapUsd.toFixed(2)} ` +
        `evalPassed=${report.evalPassed} leakCheck=key:${report.leakCheck.counts.key},model_id:${report.leakCheck.counts.model_id} ` +
        `outDir=${report.outDir ?? "(none)"}`,
      { apiKey, slotModelMap, defaultSlotLabel: "Standard" },
    ),
  );

  const exitCode = report.evalPassed && report.leakCheck.ok ? 0 : 1;
  return { exitCode, report };
}
