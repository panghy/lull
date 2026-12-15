import { describe, expect, it } from "vitest";

import {
  applyCacheBreakpoints,
  countCacheBreakpoints,
  EPHEMERAL_CACHE,
  MAX_CACHE_BREAKPOINTS,
  messageText,
  withCacheControl,
} from "./cache";
import type { ChatMessage } from "./openrouter";

describe("prompt cache breakpoints", () => {
  it("converts non-empty string messages into multipart text blocks with ephemeral cache_control", () => {
    const msg: ChatMessage = { role: "system", content: "Static instructions." };
    const marked = withCacheControl(msg);

    expect(marked).toEqual({
      role: "system",
      content: [{ type: "text", text: "Static instructions.", cache_control: EPHEMERAL_CACHE }],
    });
    // Original message is untouched.
    expect(msg.content).toBe("Static instructions.");
    expect(messageText(marked!.content)).toBe("Static instructions.");
  });

  it("returns null for empty or null content and preserves existing text parts", () => {
    expect(withCacheControl({ role: "assistant", content: null })).toBeNull();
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

  it("places breakpoints at the requested positions and walks back past content:null messages", () => {
    const messages: ChatMessage[] = [
      { role: "system", content: "System" },
      { role: "user", content: "Turn 1" },
      {
        role: "assistant",
        content: null,
        tool_calls: [{ id: "c1", type: "function", function: { name: "reply", arguments: "{}" } }],
      },
      { role: "user", content: "Opening context" },
    ];

    // Target index 2 has content: null, so it falls back to index 1 inside the same history segment.
    const out = applyCacheBreakpoints(messages, [0, 2]);
    expect(countCacheBreakpoints(out)).toBe(2);
    expect(out[0]!.content).toEqual([
      { type: "text", text: "System", cache_control: EPHEMERAL_CACHE },
    ]);
    expect(out[1]!.content).toEqual([
      { type: "text", text: "Turn 1", cache_control: EPHEMERAL_CACHE },
    ]);
    expect(out[2]!.content).toBeNull();
    expect(out[3]!.content).toBe("Opening context");
  });

  it("strictly enforces the provider max breakpoint limit (4), keeping system + newest history targets", () => {
    const messages: ChatMessage[] = [
      { role: "system", content: "System" },
      { role: "user", content: "M1" },
      { role: "user", content: "M2" },
      { role: "user", content: "M3" },
      { role: "user", content: "M4" },
      { role: "user", content: "M5" },
      { role: "user", content: "Dynamic" },
    ];

    const out = applyCacheBreakpoints(messages, [0, 1, 2, 3, 4, 5]);
    expect(MAX_CACHE_BREAKPOINTS).toBe(4);
    expect(countCacheBreakpoints(out)).toBe(4);
    // Index 0 (system prompt) is always kept, plus the 3 latest targets (3, 4, 5).
    expect(Array.isArray(out[0]!.content)).toBe(true);
    expect(typeof out[1]!.content).toBe("string");
    expect(typeof out[2]!.content).toBe("string");
    expect(Array.isArray(out[3]!.content)).toBe(true);
    expect(Array.isArray(out[4]!.content)).toBe(true);
    expect(Array.isArray(out[5]!.content)).toBe(true);
    expect(typeof out[6]!.content).toBe("string");
  });
});
