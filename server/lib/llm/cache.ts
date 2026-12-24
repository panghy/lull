/**
 * Prompt-caching helpers for OpenRouter chat completions.
 *
 * Anthropic (`anthropic/*`) and Google Gemini (`google/*`) honor explicit
 * `cache_control: { type: "ephemeral" }` markers on multipart text blocks (Anthropic: max 4
 * breakpoints per request; Lull turns use the 3-breakpoint shape `[BP0, BP2, BP3]`).
 * Anthropic additionally supports `ttl: "1h"` on eligible breakpoints, selected per
 * `(model, billingMode, role)` with independent rollback switches and strict monotonic TTL
 * ordering (`1h` strictly before `5m`). OpenAI and other OpenAI-compatible providers cache
 * automatically by prefix and may reject array content or `cache_control` on non-system/user
 * roles, so they receive plain strings with the exact same byte-stable prefix layout.
 */
import type { BillingMode } from "../db/schema";

import type {
  CacheControl,
  ChatMessage,
  ChatMessageContent,
  ChatRole,
  TextContentPart,
} from "./openrouter";

/** Anthropic's documented maximum number of `cache_control` breakpoints per request. */
export const MAX_CACHE_BREAKPOINTS = 4;

/**
 * Stride used to quantize `BP2` (`stablePrefixCount`) so consecutive append-only turns keep
 * the `BP2` cache prefix byte-identical instead of shifting by +1 on every turn.
 */
export const STABLE_HISTORY_STRIDE = 5;

/** Ephemeral prompt-cache marker (default 5-minute TTL) understood by OpenRouter (Anthropic, Google explicit). */
export const EPHEMERAL_CACHE: CacheControl = Object.freeze({ type: "ephemeral" });

/** 1-hour ephemeral prompt-cache marker for eligible Anthropic breakpoints on OpenRouter. */
export const EPHEMERAL_CACHE_1H: CacheControl = Object.freeze({
  type: "ephemeral",
  ttl: "1h",
});

const CACHEABLE_ROLES: ReadonlySet<ChatRole> = new Set(["system", "user"]);

export type CacheBreakpointRole = "bp0" | "bp2" | "bp3";

export interface CacheBreakpointTarget {
  index: number;
  role: CacheBreakpointRole;
}

export type CacheTtlPolicyEnv = Readonly<
  Record<string, string | undefined> & {
    LULL_ANTHROPIC_1H_CACHE_BYOK?: string;
    LULL_ANTHROPIC_1H_CACHE_MANAGED?: string;
  }
>;

export interface SelectCacheControlInput {
  model: string;
  billingMode?: BillingMode;
  role: CacheBreakpointRole;
  /** Optional env map for deterministic tests; defaults to `process.env`. */
  env?: CacheTtlPolicyEnv;
}

const ROLE_PRIORITY: Readonly<Record<CacheBreakpointRole, number>> = {
  bp0: 0,
  bp2: 1,
  bp3: 2,
};

/** True when `model` routes to an Anthropic model on OpenRouter (`anthropic/*`). */
export function isAnthropicModel(model: string): boolean {
  return model.toLowerCase().startsWith("anthropic/");
}

/**
 * True when `model` routes to a provider on OpenRouter that expects explicit
 * `cache_control: { type: "ephemeral" }` breakpoints (`anthropic/*` and `google/*`).
 * Other providers (e.g. `openai/*`, `deepseek/*`) cache automatically by prefix and keep
 * plain string message contents.
 */
export function usesExplicitCacheBreakpoints(model: string): boolean {
  const id = model.toLowerCase();
  return id.startsWith("anthropic/") || id.startsWith("google/");
}

/**
 * Checks whether the 1-hour Anthropic cache TTL is enabled for a billing bucket.
 * Enabled by default; set `LULL_ANTHROPIC_1H_CACHE_BYOK=0` or
 * `LULL_ANTHROPIC_1H_CACHE_MANAGED=0` to roll back either bucket independently.
 */
export function isAnthropic1hCacheEnabled(
  billingMode: BillingMode,
  env: CacheTtlPolicyEnv = process.env,
): boolean {
  const raw =
    billingMode === "byok"
      ? env.LULL_ANTHROPIC_1H_CACHE_BYOK
      : env.LULL_ANTHROPIC_1H_CACHE_MANAGED;
  const normalized = raw?.trim().toLowerCase();
  return normalized !== "0" && normalized !== "false";
}

/**
 * Pure TTL selector over `(model, billingMode, role)`:
 * - BYOK `anthropic/*`: `bp0` = `1h`, `bp2` = `1h`, `bp3` = `5m` (unless `LULL_ANTHROPIC_1H_CACHE_BYOK=0`)
 * - Managed `anthropic/*`: `bp0` = `1h`, `bp2` = `5m`, `bp3` = `5m` (unless `LULL_ANTHROPIC_1H_CACHE_MANAGED=0`)
 * - `google/*`: `{ type: "ephemeral" }` ONLY (never emits `ttl`)
 * - All other providers (`openai/*`, `deepseek/*`, etc.): `null` (no `cache_control` markers)
 * - Omitted `billingMode` on `anthropic/*`: fail-safe `5m` (`{ type: "ephemeral" }`)
 */
export function selectCacheControl(input: SelectCacheControlInput): CacheControl | null {
  const { model, billingMode, role, env = process.env } = input;
  if (!usesExplicitCacheBreakpoints(model)) return null;
  if (!isAnthropicModel(model)) return EPHEMERAL_CACHE;

  if (billingMode === "byok") {
    if (isAnthropic1hCacheEnabled("byok", env) && (role === "bp0" || role === "bp2")) {
      return EPHEMERAL_CACHE_1H;
    }
    return EPHEMERAL_CACHE;
  }
  if (billingMode === "managed") {
    if (isAnthropic1hCacheEnabled("managed", env) && role === "bp0") {
      return EPHEMERAL_CACHE_1H;
    }
    return EPHEMERAL_CACHE;
  }
  return EPHEMERAL_CACHE;
}

/**
 * Quantizes `stablePrefixCount` onto a fixed stride (`STABLE_HISTORY_STRIDE = 5`):
 * - `<= 0` -> `0`
 * - `1..stride-1` -> `stablePrefixCount` (early-conversation fallback before first stride)
 * - `>= stride` -> `Math.floor(stablePrefixCount / stride) * stride` (pinned across `5..9`, steps at `10`, ...)
 */
export function quantizeStablePrefixCount(
  stablePrefixCount: number,
  stride = STABLE_HISTORY_STRIDE,
): number {
  if (!Number.isFinite(stablePrefixCount) || stablePrefixCount <= 0) return 0;
  const count = Math.floor(stablePrefixCount);
  if (stride <= 1 || count < stride) return count;
  return Math.floor(count / stride) * stride;
}

export interface TurnCacheTargetInput {
  hasSummary: boolean;
  historyLength: number;
  stablePrefixCount: number;
}

/**
 * Computes the 3-breakpoint target layout `[BP0, BP2, BP3]` for planner and chat turns:
 * - `BP0`: `messages[0]` (invariant cross-family system prompt)
 * - `BP2`: quantized `stablePrefixCount` (`STABLE_HISTORY_STRIDE = 5`), or `messages[2]` summary
 * - `BP3`: end of verbatim history (`historyEnd`) when strictly past `BP2`
 *
 * Intentionally omits `messages[1]` (the small per-baby naming/unit prompt) to maintain the
 * proven 3-breakpoint shape on Anthropic/Bedrock.
 */
export function buildTurnCacheBreakpointTargets(
  input: TurnCacheTargetInput,
): CacheBreakpointTarget[] {
  const { hasSummary, historyLength, stablePrefixCount } = input;
  const historyStart = hasSummary ? 3 : 2;
  const historyEnd = historyStart + historyLength - 1;
  const quantizedStablePrefix = quantizeStablePrefixCount(stablePrefixCount);
  const stableHistoryEnd =
    quantizedStablePrefix > 0
      ? historyStart + quantizedStablePrefix - 1
      : hasSummary
        ? 2
        : -1;

  const targets: CacheBreakpointTarget[] = [{ index: 0, role: "bp0" }];
  if (stableHistoryEnd > 1) {
    targets.push({ index: stableHistoryEnd, role: "bp2" });
  }
  if (historyLength > 0 && historyEnd > stableHistoryEnd) {
    targets.push({ index: historyEnd, role: "bp3" });
  }
  return targets;
}

/** Extracts plain text from either a string message or a multipart content block array. */
export function messageText(content: ChatMessageContent | undefined): string {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  let out = "";
  for (const part of content) {
    if (part && part.type === "text" && typeof part.text === "string") out += part.text;
  }
  return out;
}

/**
 * Returns a shallow copy of `message` whose content carries `cacheControl` (default
 * `{ type: "ephemeral" }`) on its final text block, or `null` when the message is not a
 * `system`/`user` message or has no non-empty text content.
 */
export function withCacheControl(
  message: ChatMessage,
  cacheControl: CacheControl = EPHEMERAL_CACHE,
): ChatMessage | null {
  if (!CACHEABLE_ROLES.has(message.role)) return null;
  if (typeof message.content === "string") {
    if (message.content.length === 0) return null;
    const part: TextContentPart = {
      type: "text",
      text: message.content,
      cache_control: cacheControl,
    };
    return { ...message, content: [part] };
  }
  if (Array.isArray(message.content) && message.content.length > 0) {
    const parts = message.content.map((part) => ({ ...part }));
    for (let i = parts.length - 1; i >= 0; i -= 1) {
      if (parts[i]!.type === "text" && parts[i]!.text.length > 0) {
        parts[i] = { ...parts[i]!, cache_control: cacheControl };
        return { ...message, content: parts };
      }
    }
  }
  return null;
}

/** Counts total `cache_control` markers across all messages in a request. */
export function countCacheBreakpoints(messages: readonly ChatMessage[]): number {
  let count = 0;
  for (const message of messages) {
    if (!Array.isArray(message.content)) continue;
    for (const part of message.content) {
      if (part?.cache_control) count += 1;
    }
  }
  return count;
}

export interface CacheBreakpointOptions {
  /** OpenRouter model id. When provided, only `anthropic/*` and `google/*` receive explicit markers. */
  model?: string;
  /** Billing bucket used by the Anthropic 1h/5m TTL selector (`"byok"` or `"managed"`). */
  billingMode?: BillingMode;
  /** Maximum breakpoints to place (clamped to `MAX_CACHE_BREAKPOINTS = 4`). */
  maxBreakpoints?: number;
  /** Optional env override for deterministic tests; defaults to `process.env`. */
  env?: CacheTtlPolicyEnv;
}

interface NormalizedTarget {
  index: number;
  role?: CacheBreakpointRole;
}

/**
 * Marks up to `maxBreakpoints` (clamped to `MAX_CACHE_BREAKPOINTS = 4`) `system`/`user` message
 * positions with explicit `cache_control` markers for explicit-caching providers
 * (`anthropic/*`, `google/*`). Leaves plain strings untouched for other providers.
 *
 * When a target carries a `role` (`"bp0" | "bp2" | "bp3"`), selects TTL via `selectCacheControl`
 * and strictly enforces monotonic TTL ordering so every `1h` breakpoint precedes every `5m`
 * breakpoint. When a target index points to an `assistant`, `tool`, or empty message, walks
 * backward within the same segment until the nearest markable `system`/`user` message is found
 * without colliding with an earlier breakpoint.
 */
export function applyCacheBreakpoints(
  messages: readonly ChatMessage[],
  targetIndices: readonly (number | CacheBreakpointTarget)[],
  options: number | CacheBreakpointOptions = {},
): ChatMessage[] {
  const {
    model,
    billingMode,
    maxBreakpoints = MAX_CACHE_BREAKPOINTS,
    env,
  } = typeof options === "number" ? { maxBreakpoints: options } : options;
  const out = [...messages];
  if (model !== undefined && !usesExplicitCacheBreakpoints(model)) return out;

  const limit = Math.max(0, Math.min(maxBreakpoints, MAX_CACHE_BREAKPOINTS));
  if (limit === 0 || out.length === 0 || targetIndices.length === 0) return out;

  const normalized: NormalizedTarget[] = targetIndices
    .map((entry): NormalizedTarget =>
      typeof entry === "number" ? { index: entry } : { index: entry.index, role: entry.role },
    )
    .filter(
      (entry) => Number.isInteger(entry.index) && entry.index >= 0 && entry.index < out.length,
    )
    .sort((a, b) => {
      if (a.index !== b.index) return a.index - b.index;
      const pa = a.role ? ROLE_PRIORITY[a.role] : 99;
      const pb = b.role ? ROLE_PRIORITY[b.role] : 99;
      return pa - pb;
    });

  const unique: NormalizedTarget[] = [];
  for (const entry of normalized) {
    if (unique.length === 0 || unique[unique.length - 1]!.index !== entry.index) {
      unique.push(entry);
    }
  }

  let selected = unique;
  if (selected.length > limit) {
    // Always preserve the earliest target (the system-prefix breakpoint) plus the newest history targets.
    selected = [unique[0]!, ...unique.slice(unique.length - (limit - 1))];
  }

  let prevMarked = -1;
  let seenShortTtl = false;
  for (const target of selected) {
    let control: CacheControl | null;
    if (target.role !== undefined && model !== undefined) {
      control = selectCacheControl({ model, billingMode, role: target.role, env });
    } else {
      control = EPHEMERAL_CACHE;
    }
    if (!control) continue;

    // Strict API invariant: never emit a 1h breakpoint after a 5m breakpoint.
    if (seenShortTtl && control.ttl === "1h") {
      control = EPHEMERAL_CACHE;
    }

    for (let idx = target.index; idx > prevMarked; idx -= 1) {
      const marked = withCacheControl(out[idx]!, control);
      if (marked) {
        out[idx] = marked;
        prevMarked = idx;
        if (control.ttl !== "1h") seenShortTtl = true;
        break;
      }
    }
  }
  return out;
}
