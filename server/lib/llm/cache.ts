/**
 * Prompt-caching helpers for OpenRouter chat completions.
 *
 * Anthropic (and other providers using explicit breakpoints on OpenRouter) read
 * `cache_control: { type: "ephemeral" }` on multipart text content blocks, up to 4
 * breakpoints per request. OpenAI and Google Gemini cache automatically by prefix and
 * benefit from the exact same byte-stable prefix layout.
 */
import type { CacheControl, ChatMessage, ChatMessageContent, TextContentPart } from "./openrouter";

/** Anthropic's documented maximum number of `cache_control` breakpoints per request. */
export const MAX_CACHE_BREAKPOINTS = 4;

/** Ephemeral prompt-cache marker understood by OpenRouter (Anthropic, Gemini explicit). */
export const EPHEMERAL_CACHE: CacheControl = { type: "ephemeral" };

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
 * on its final text block, or `null` when the message has no non-empty text content.
 */
export function withCacheControl(message: ChatMessage): ChatMessage | null {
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

/**
 * Marks up to `maxBreakpoints` (clamped to `MAX_CACHE_BREAKPOINTS = 4`) message positions with
 * `cache_control: { type: "ephemeral" }`.
 *
 * When a target message has empty or `null` content (for example, an assistant `tool_calls`
 * message with no text), walks backward within the same segment until the nearest markable
 * message is found without colliding with an earlier breakpoint.
 */
export function applyCacheBreakpoints(
  messages: readonly ChatMessage[],
  targetIndices: readonly number[],
  maxBreakpoints = MAX_CACHE_BREAKPOINTS,
): ChatMessage[] {
  const limit = Math.max(0, Math.min(maxBreakpoints, MAX_CACHE_BREAKPOINTS));
  const out = [...messages];
  if (limit === 0 || out.length === 0 || targetIndices.length === 0) return out;

  const unique = [...new Set(targetIndices)]
    .filter((index) => Number.isInteger(index) && index >= 0 && index < out.length)
    .sort((a, b) => a - b);

  let selected = unique;
  if (selected.length > limit) {
    const hasSystem = selected[0] === 0;
    selected = hasSystem
      ? [0, ...selected.slice(selected.length - (limit - 1))]
      : selected.slice(selected.length - limit);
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
