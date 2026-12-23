import { describe, expect, it } from "vitest";

import {
  applyCacheBreakpoints,
  countCacheBreakpoints,
  EPHEMERAL_CACHE,
  MAX_CACHE_BREAKPOINTS,
  messageText,
  usesExplicitCacheBreakpoints,
  withCacheControl,
} from "./cache";
import type { ChatMessage } from "./openrouter";

describe("prompt cache breakpoints", () => {
  it("enables explicit cache breakpoints only for anthropic/ and google/ models", () => {
    expect(usesExplicitCacheBreakpoints("anthropic/claude-sonnet-5.5")).toBe(true);
    expect(usesExplicitCacheBreakpoints("Anthropic/claude-opus-4")).toBe(true);
    expect(usesExplicitCacheBreakpoints("google/gemini-3.8-flash")).toBe(true);
    expect(usesExplicitCacheBreakpoints("google/gemini-4-neon")).toBe(true);
    expect(usesExplicitCacheBreakpoints("openai/gpt-6.1-sol")).toBe(false);
    expect(usesExplicitCacheBreakpoints("deepseek/deepseek-r1")).toBe(false);
    expect(usesExplicitCacheBreakpoints("x-ai/grok-4")).toBe(false);
  });

  it("converts non-empty system/user string messages into multipart text blocks and rejects assistant/tool roles", () => {
    const sys: ChatMessage = { role: "system", content: "Static instructions." };
    const marked = withCacheControl(sys);

    expect(marked).toEqual({
      role: "system",
      content: [{ type: "text", text: "Static instructions.", cache_control: EPHEMERAL_CACHE }],
    });
    // Original message is untouched.
    expect(sys.content).toBe("Static instructions.");
    expect(messageText(marked!.content)).toBe("Static instructions.");

    // Never marks assistant or tool messages (some providers reject array content / cache_control there).
    expect(withCacheControl({ role: "assistant", content: "Hello." })).toBeNull();
    expect(withCacheControl({ role: "tool", tool_call_id: "c1", content: '{"ok":true}' })).toBeNull();
  });

  it("returns null for empty or null content and preserves existing text parts on user/system", () => {
    expect(withCacheControl({ role: "user", content: null })).toBeNull();
    expect(withCacheControl({ role: "user", content: "" })).toBeNull();

    const multi: ChatMessage = {
      role: "user",
      content: [
        { type: "text", text: "Part A" },
        { type: "text", text: "Part B" },
      ],
    };
    const marked = withCacheControl(multi);
    expect(marked).toEqual({
      role: "user",
      content: [
        { type: "text", text: "Part A" },
        { type: "text", text: "Part B", cache_control: EPHEMERAL_CACHE },
      ],
    });
    expect(messageText(marked!.content)).toBe("Part APart B");
  });

  it("walks back past assistant and tool messages to mark only the nearest system/user message", () => {
    const messages: ChatMessage[] = [
      { role: "system", content: "Static system" },
      { role: "system", content: "Baby naming" },
      { role: "user", content: "Parent (10:00): When is nap?" },
      {
        role: "assistant",
        content: null,
        tool_calls: [{ id: "c1", type: "function", function: { name: "reply", arguments: "{}" } }],
      },
      { role: "tool", tool_call_id: "c1", content: '{"sent":true}' },
      { role: "assistant", content: "Nap is at 10:30." },
      { role: "user", content: "Opening context" },
    ];

    // Target index 5 is assistant; walking back skips assistant (5), tool (4), assistant (3) and marks user (2).
    const out = applyCacheBreakpoints(messages, [1, 5], { model: "anthropic/claude-sonnet-5.5" });
    expect(countCacheBreakpoints(out)).toBe(2);
    expect(typeof out[0]!.content).toBe("string");
    expect(out[1]!.content).toEqual([
      { type: "text", text: "Baby naming", cache_control: EPHEMERAL_CACHE },
    ]);
    expect(out[2]!.content).toEqual([
      { type: "text", text: "Parent (10:00): When is nap?", cache_control: EPHEMERAL_CACHE },
    ]);
    expect(out[3]!.content).toBeNull();
    expect(typeof out[4]!.content).toBe("string");
    expect(typeof out[5]!.content).toBe("string");
    expect(typeof out[6]!.content).toBe("string");
  });

  it("leaves plain strings untouched for providers with automatic prefix caching (openai/, deepseek/)", () => {
    const messages: ChatMessage[] = [
      { role: "system", content: "Static system" },
      { role: "system", content: "Baby naming" },
      { role: "user", content: "History turn" },
      { role: "user", content: "Opening context" },
    ];

    for (const model of ["openai/gpt-6.1-sol", "deepseek/deepseek-r1"]) {
      const out = applyCacheBreakpoints(messages, [1, 2], { model });
      expect(countCacheBreakpoints(out)).toBe(0);
      expect(out).toEqual(messages);
      for (const msg of out) expect(typeof msg.content).toBe("string");
    }

    // Google Gemini and Anthropic do receive explicit markers.
    for (const model of ["anthropic/claude-sonnet-5.5", "google/gemini-3.8-flash"]) {
      const out = applyCacheBreakpoints(messages, [1, 2], { model });
      expect(countCacheBreakpoints(out)).toBe(2);
    }
  });

  it("strictly enforces the provider max breakpoint limit (4), keeping the first system target + newest history targets", () => {
    const messages: ChatMessage[] = [
      { role: "system", content: "Static" },
      { role: "system", content: "Naming" },
      { role: "user", content: "M1" },
      { role: "user", content: "M2" },
      { role: "user", content: "M3" },
      { role: "user", content: "M4" },
      { role: "user", content: "M5" },
      { role: "user", content: "Dynamic" },
    ];

    const out = applyCacheBreakpoints(messages, [1, 2, 3, 4, 5, 6], {
      model: "anthropic/claude-sonnet-5.5",
    });
    expect(MAX_CACHE_BREAKPOINTS).toBe(4);
    expect(countCacheBreakpoints(out)).toBe(4);
    // Target 1 (system naming) is kept, plus the 3 newest history targets (4, 5, 6).
    expect(typeof out[0]!.content).toBe("string");
    expect(Array.isArray(out[1]!.content)).toBe(true);
    expect(typeof out[2]!.content).toBe("string");
    expect(typeof out[3]!.content).toBe("string");
    expect(Array.isArray(out[4]!.content)).toBe(true);
    expect(Array.isArray(out[5]!.content)).toBe(true);
    expect(Array.isArray(out[6]!.content)).toBe(true);
    expect(typeof out[7]!.content).toBe("string");
  });

  it("places all 4 breakpoints [BP0, BP1, stableHistoryEnd, historyEnd] within MAX_CACHE_BREAKPOINTS for explicit providers and 0 for automatic providers", () => {
    const messages: ChatMessage[] = [
      { role: "system", content: "Invariant system prompt" },
      { role: "system", content: "Per-baby naming prompt" },
      { role: "user", content: "Parent (13:00): Explain bedtime." },
      { role: "assistant", content: "Bedtime is around 7:30." },
      { role: "user", content: "[13:30] Logged bottle.\nLull then: update_plan ()" },
      { role: "user", content: "[14:00] Logged diaper wet." },
      { role: "assistant", content: "Plan stays the same." },
      { role: "user", content: "Dynamic opening" },
    ];

    for (const model of ["anthropic/claude-sonnet-5.5", "google/gemini-3.8-flash"]) {
      const out = applyCacheBreakpoints(messages, [0, 1, 4, 6], { model });
      expect(countCacheBreakpoints(out), model).toBe(MAX_CACHE_BREAKPOINTS);
      expect(out[0]!.content).toEqual([
        { type: "text", text: "Invariant system prompt", cache_control: EPHEMERAL_CACHE },
      ]);
      expect(out[1]!.content).toEqual([
        { type: "text", text: "Per-baby naming prompt", cache_control: EPHEMERAL_CACHE },
      ]);
      expect(out[4]!.content).toEqual([
        {
          type: "text",
          text: "[13:30] Logged bottle.\nLull then: update_plan ()",
          cache_control: EPHEMERAL_CACHE,
        },
      ]);
      // Target 6 is assistant -> walks back to user at index 5.
      expect(out[5]!.content).toEqual([
        { type: "text", text: "[14:00] Logged diaper wet.", cache_control: EPHEMERAL_CACHE },
      ]);
      expect(typeof out[6]!.content).toBe("string");
      expect(typeof out[7]!.content).toBe("string");
    }

    for (const model of ["openai/gpt-6.1-sol", "deepseek/deepseek-r1"]) {
      const out = applyCacheBreakpoints(messages, [0, 1, 4, 6], { model });
      expect(countCacheBreakpoints(out), model).toBe(0);
      expect(out).toEqual(messages);
    }
  });
});
