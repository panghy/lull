/**
 * Prompt-caching helpers for OpenRouter chat completions.
 *
 * Anthropic (`anthropic/*`) and Google Gemini (`google/*`) honor explicit
 * `cache_control: { type: "ephemeral" }` markers on multipart text blocks (Anthropic: max 4
 * breakpoints per request). OpenAI and other OpenAI-compatible providers cache automatically
 * by prefix and may reject array content or `cache_control` on non-system/user roles, so they
 * receive plain strings with the exact same byte-stable prefix layout.
 */
import type {
  CacheControl,
  ChatMessage,
  ChatMessageContent,
  ChatRole,
  TextContentPart,
} from "./openrouter";

/** Anthropic's documented maximum number of `cache_control` breakpoints per request. */
export const MAX_CACHE_BREAKPOINTS = 4;

/** Ephemeral prompt-cache marker understood by OpenRouter (Anthropic, Google explicit). */
export const EPHEMERAL_CACHE: CacheControl = { type: "ephemeral" };

const CACHEABLE_ROLES: ReadonlySet<ChatRole> = new Set(["system", "user"]);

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
 * Returns a shallow copy of `message` whose content carries `cache_control: { type: "ephemeral" }`
 * on its final text block, or `null` when the message is not a `system`/`user` message or has
 * no non-empty text content.
 */
export function withCacheControl(message: ChatMessage): ChatMessage | null {
  if (!CACHEABLE_ROLES.has(message.role)) return null;
  if (typeof message.content === "string") {
    if (message.content.length === 0) return null;
    const part: TextContentPart = {
      type: "text",
      text: message.content,
      cache_control: EPHEMERAL_CACHE,
    };
    return { ...message, content: [part] };
  }
  if (Array.isArray(message.content) && message.content.length > 0) {
    const parts = message.content.map((part) => ({ ...part }));
    for (let i = parts.length - 1; i >= 0; i -= 1) {
      if (parts[i]!.type === "text" && parts[i]!.text.length > 0) {
        parts[i] = { ...parts[i]!, cache_control: EPHEMERAL_CACHE };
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
  /** Maximum breakpoints to place (clamped to `MAX_CACHE_BREAKPOINTS = 4`). */
  maxBreakpoints?: number;
}

/**
 * Marks up to `maxBreakpoints` (clamped to `MAX_CACHE_BREAKPOINTS = 4`) `system`/`user` message
 * positions with `cache_control: { type: "ephemeral" }` for explicit-caching providers
 * (`anthropic/*`, `google/*`). Leaves plain strings untouched for other providers.
 *
 * When a target index points to an `assistant`, `tool`, or empty message, walks backward within
 * the same segment until the nearest markable `system`/`user` message is found without colliding
 * with an earlier breakpoint.
 */
export function applyCacheBreakpoints(
  messages: readonly ChatMessage[],
  targetIndices: readonly number[],
  options: number | CacheBreakpointOptions = {},
): ChatMessage[] {
  const { model, maxBreakpoints = MAX_CACHE_BREAKPOINTS } =
    typeof options === "number" ? { maxBreakpoints: options } : options;
  const out = [...messages];
  if (model !== undefined && !usesExplicitCacheBreakpoints(model)) return out;

  const limit = Math.max(0, Math.min(maxBreakpoints, MAX_CACHE_BREAKPOINTS));
  if (limit === 0 || out.length === 0 || targetIndices.length === 0) return out;

  const unique = [...new Set(targetIndices)]
    .filter((index) => Number.isInteger(index) && index >= 0 && index < out.length)
    .sort((a, b) => a - b);

  let selected = unique;
  if (selected.length > limit) {
    // Always preserve the earliest target (the system-prefix breakpoint) plus the newest history targets.
    selected = [unique[0]!, ...unique.slice(unique.length - (limit - 1))];
  }

  let prevMarked = -1;
  for (const target of selected) {
    for (let idx = target; idx > prevMarked; idx -= 1) {
      const marked = withCacheControl(out[idx]!);
      if (marked) {
        out[idx] = marked;
        prevMarked = idx;
        break;
      }
    }
  }
  return out;
}
