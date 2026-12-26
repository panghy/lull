import { describe, expect, it, vi } from "vitest";

import {
  createOpenRouterClient,
  formatFailureDetail,
  MANAGED_PROVIDER_PREFERENCES,
  OpenRouterError,
} from "./openrouter";

const KEY = "sk-or-v1-secret-key-0000000000000000000000";

function client(respond: (url: string, init: RequestInit) => Response | Promise<Response>) {
  const seen: { url: string; init: RequestInit }[] = [];
  const openrouter = createOpenRouterClient({
    fetch: async (url, init) => {
      seen.push({ url, init });
      return respond(url, init);
    },
  });
  return { openrouter, seen };
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

const failure = async (work: Promise<unknown>): Promise<OpenRouterError> => {
  try {
    await work;
  } catch (error) {
    if (error instanceof OpenRouterError) return error;
    throw error;
  }
  throw new Error("expected the call to fail");
};

describe("the OpenRouter client", () => {
  it("sends a chat completion with the key, the tools and the reasoning effort", async () => {
    const { openrouter, seen } = client(() =>
      json({
        id: "gen-1",
        model: "a/b",
        choices: [
          {
            finish_reason: "tool_calls",
            message: {
              role: "assistant",
              content: null,
              reasoning: "thinking...",
              tool_calls: [
                {
                  id: "c1",
                  type: "function",
                  function: { name: "reply", arguments: '{"text":"hi"}' },
                },
                { bad: true },
              ],
            },
          },
        ],
        usage: {
          prompt_tokens: 10,
          completion_tokens: 5,
          cost: 0.001,
          completion_tokens_details: { reasoning_tokens: 2 },
        },
      }),
    );
    const tools = [
      {
        type: "function" as const,
        function: { name: "reply", description: "d", parameters: { type: "object" } },
      },
    ];

    const result = await openrouter.chat(KEY, {
      model: "a/b",
      messages: [{ role: "user", content: "hi" }],
      tools,
      reasoning: { effort: "low" },
    });

    expect(seen[0]!.url).toBe("https://openrouter.ai/api/v1/chat/completions");
    expect(seen[0]!.init.method).toBe("POST");
    expect(new Headers(seen[0]!.init.headers).get("authorization")).toBe(`Bearer ${KEY}`);
    expect(new Headers(seen[0]!.init.headers).get("x-title")).toBe("Lull");
    expect(JSON.parse(String(seen[0]!.init.body))).toEqual({
      model: "a/b",
      messages: [{ role: "user", content: "hi" }],
      tools,
      reasoning: { effort: "low" },
      stream: true,
    });
    expect(seen[0]!.init.signal).toBeInstanceOf(AbortSignal);
    expect(result).toEqual({
      id: "gen-1",
      model: "a/b",
      provider: null,
      // The reasoning text and a malformed tool call are not passed on.
      message: {
        role: "assistant",
        content: null,
        tool_calls: [
          { id: "c1", type: "function", function: { name: "reply", arguments: '{"text":"hi"}' } },
        ],
      },
      finishReason: "tool_calls",
      usage: {
        promptTokens: 10,
        completionTokens: 5,
        reasoningTokens: 2,
        cachedTokens: null,
        cacheWriteTokens: null,
        costUsd: 0.001,
      },
    });
  });

  it("reads an answer without usage or cost", async () => {
    const { openrouter } = client(() =>
      json({ choices: [{ message: { role: "assistant", content: "ok" } }] }),
    );

    const result = await openrouter.chat(KEY, { model: "a/b", messages: [] });

    expect(result.usage).toEqual({
      promptTokens: null,
      completionTokens: null,
      reasoningTokens: null,
      cachedTokens: null,
      cacheWriteTokens: null,
      costUsd: null,
    });
    expect(result.message).toEqual({ role: "assistant", content: "ok" });
  });

  it("forwards provider routing preferences (including ZDR + ignore) when supplied and omits them otherwise", async () => {
    expect(MANAGED_PROVIDER_PREFERENCES).toEqual({
      data_collection: "deny",
      zdr: true,
      ignore: ["io-net"],
    });
    expect(Object.isFrozen(MANAGED_PROVIDER_PREFERENCES)).toBe(true);
    expect(Object.isFrozen(MANAGED_PROVIDER_PREFERENCES.ignore)).toBe(true);

    const { openrouter, seen } = client(() =>
      json({ choices: [{ message: { role: "assistant", content: "ok" } }] }),
    );

    await openrouter.chat(KEY, {
      model: "test/managed-model",
      messages: [{ role: "user", content: "hi" }],
      provider: MANAGED_PROVIDER_PREFERENCES,
    });
    await openrouter.chat(KEY, {
      model: "a/b",
      messages: [{ role: "user", content: "hi" }],
      provider: { data_collection: "deny", zdr: true, ignore: ["io-net"] },
    });
    await openrouter.chat(KEY, {
      model: "byok/custom-model",
      messages: [{ role: "user", content: "hi" }],
    });

    const withManagedConst = JSON.parse(String(seen[0]!.init.body)) as Record<string, unknown>;
    const withInlineProvider = JSON.parse(String(seen[1]!.init.body)) as Record<string, unknown>;
    const withoutProvider = JSON.parse(String(seen[2]!.init.body)) as Record<string, unknown>;
    expect(withManagedConst.provider).toEqual({
      data_collection: "deny",
      zdr: true,
      ignore: ["io-net"],
    });
    expect(withInlineProvider.provider).toEqual({
      data_collection: "deny",
      zdr: true,
      ignore: ["io-net"],
    });
    expect("provider" in withoutProvider).toBe(false);
    expect(withoutProvider.provider).toBeUndefined();
  });

  it("parses cached_tokens and cache_write_tokens from JSON and SSE usage payloads", async () => {
    const { openrouter: jsonClient } = client(() =>
      json({
        id: "gen-cache-json",
        model: "anthropic/claude-sonnet-5.5",
        choices: [{ message: { role: "assistant", content: "ok" }, finish_reason: "stop" }],
        usage: {
          prompt_tokens: 4000,
          completion_tokens: 120,
          prompt_tokens_details: {
            cached_tokens: 3100,
            cache_write_tokens: 450,
          },
          completion_tokens_details: { reasoning_tokens: 30 },
          cost: 0.0021,
        },
      }),
    );

    const jsonRes = await jsonClient.chat(KEY, { model: "anthropic/claude-sonnet-5.5", messages: [] });
    expect(jsonRes.usage).toEqual({
      promptTokens: 4000,
      completionTokens: 120,
      reasoningTokens: 30,
      cachedTokens: 3100,
      cacheWriteTokens: 450,
      costUsd: 0.0021,
    });

    // Direct Anthropic-style fallback fields work too.
    const { openrouter: fallbackClient } = client(() =>
      json({
        id: "gen-cache-fallback",
        model: "anthropic/claude-sonnet-5.5",
        choices: [{ message: { role: "assistant", content: "ok" }, finish_reason: "stop" }],
        usage: {
          prompt_tokens: 2500,
          completion_tokens: 80,
          cache_read_input_tokens: 1800,
          cache_creation_input_tokens: 500,
        },
      }),
    );
    const fallbackRes = await fallbackClient.chat(KEY, {
      model: "anthropic/claude-sonnet-5.5",
      messages: [],
    });
    expect(fallbackRes.usage).toEqual({
      promptTokens: 2500,
      completionTokens: 80,
      reasoningTokens: null,
      cachedTokens: 1800,
      cacheWriteTokens: 500,
      costUsd: null,
    });

    // SSE streaming final usage chunk also carries cached and cache write tokens.
    const sseBody = new TextEncoder().encode(
      [
        `data: ${JSON.stringify({
          id: "gen-cache-sse",
          model: "anthropic/claude-sonnet-5.5",
          choices: [{ delta: { role: "assistant", content: "Hi!" } }],
        })}\n\n`,
        `data: ${JSON.stringify({
          id: "gen-cache-sse",
          model: "anthropic/claude-sonnet-5.5",
          choices: [{ delta: {}, finish_reason: "stop" }],
          usage: {
            prompt_tokens: 5000,
            completion_tokens: 40,
            prompt_tokens_details: { cached_tokens: 4200, cache_write_tokens: 0 },
            cost: 0.0014,
          },
        })}\n\n`,
        "data: [DONE]\n\n",
      ].join(""),
    );
    const { openrouter: sseClient } = client(
      () =>
        new Response(sseBody, {
          status: 200,
          headers: { "content-type": "text/event-stream; charset=utf-8" },
        }),
    );
    const sseRes = await sseClient.chat(KEY, { model: "anthropic/claude-sonnet-5.5", messages: [] });
    expect(sseRes.usage).toEqual({
      promptTokens: 5000,
      completionTokens: 40,
      reasoningTokens: null,
      cachedTokens: 4200,
      cacheWriteTokens: 0,
      costUsd: 0.0014,
    });
  });

  it("parses top-level provider from non-streaming JSON responses and returns null when absent or invalid", async () => {
    const withProvider = client(() =>
      json({
        id: "gen-prov-1",
        model: "a/b",
        provider: "  ProviderOne  ",
        choices: [{ message: { role: "assistant", content: "ok" }, finish_reason: "stop" }],
      }),
    );
    const trimmed = await withProvider.openrouter.chat(KEY, { model: "a/b", messages: [] });
    expect(trimmed.provider).toBe("ProviderOne");

    for (const rawProvider of [undefined, null, "", "   \t\n ", 42, { name: "ProviderOne" }]) {
      const body: Record<string, unknown> = {
        id: "gen-prov-invalid",
        model: "a/b",
        choices: [{ message: { role: "assistant", content: "ok" }, finish_reason: "stop" }],
      };
      if (rawProvider !== undefined) body.provider = rawProvider;
      const { openrouter } = client(() => json(body));
      const res = await openrouter.chat(KEY, { model: "a/b", messages: [] });
      expect(res.provider).toBeNull();
    }
  });

  it("parses top-level provider from SSE stream chunks keeping the latest non-empty trimmed string", async () => {
    const encodeSse = (frames: string[]) =>
      new Response(new TextEncoder().encode(frames.join("")), {
        status: 200,
        headers: { "content-type": "text/event-stream; charset=utf-8" },
      });

    const { openrouter: updatedClient } = client(() =>
      encodeSse([
        `data: ${JSON.stringify({
          id: "gen-prov-sse-1",
          model: "a/b",
          choices: [{ delta: { role: "assistant", content: "Hi " } }],
        })}\n\n`,
        `data: ${JSON.stringify({
          id: "gen-prov-sse-1",
          model: "a/b",
          provider: "ProviderOne",
          choices: [{ delta: { content: "there" } }],
        })}\n\n`,
        `data: ${JSON.stringify({
          id: "gen-prov-sse-1",
          model: "a/b",
          provider: "  ProviderTwo  ",
          choices: [{ delta: {}, finish_reason: "stop" }],
        })}\n\n`,
        // Trailing blank/non-string provider on usage chunk must not clobber the latest valid provider.
        `data: ${JSON.stringify({
          id: "gen-prov-sse-1",
          model: "a/b",
          provider: "   ",
          choices: [],
          usage: { prompt_tokens: 100, completion_tokens: 10 },
        })}\n\n`,
        "data: [DONE]\n\n",
      ]),
    );
    const updatedRes = await updatedClient.chat(KEY, { model: "a/b", messages: [] });
    expect(updatedRes.provider).toBe("ProviderTwo");

    const { openrouter: missingClient } = client(() =>
      encodeSse([
        `data: ${JSON.stringify({
          id: "gen-prov-sse-2",
          model: "a/b",
          provider: 123,
          choices: [{ delta: { role: "assistant", content: "Ok" } }],
        })}\n\n`,
        `data: ${JSON.stringify({
          id: "gen-prov-sse-2",
          model: "a/b",
          provider: "",
          choices: [{ delta: {}, finish_reason: "stop" }],
        })}\n\n`,
        "data: [DONE]\n\n",
      ]),
    );
    const missingRes = await missingClient.chat(KEY, { model: "a/b", messages: [] });
    expect(missingRes.provider).toBeNull();
  });

  it.each([
    [401, "invalid_key"],
    [403, "invalid_key"],
    [402, "no_credit"],
    [408, "timeout"],
    [429, "unavailable"],
    [500, "unavailable"],
    [503, "unavailable"],
    // LUL-119: a 4xx that names nothing is not taken for a model problem. The table of what
    // the error body says is in openrouter-failures.test.ts.
    [400, "unavailable"],
    [404, "unavailable"],
  ])("turns HTTP %i into the failure kind %s", async (status, kind) => {
    const { openrouter } = client(() => json({ error: { code: status, message: "nope" } }, status));

    const error = await failure(openrouter.chat(KEY, { model: "a/b", messages: [] }));

    expect(error.kind).toBe(kind);
    expect(error.status).toBe(status);
  });

  it("treats an error body in a 200 answer as a failure", async () => {
    const { openrouter } = client(() =>
      json({ error: { code: 502, message: "provider returned error" } }),
    );

    expect((await failure(openrouter.chat(KEY, { model: "a/b", messages: [] }))).kind).toBe(
      "unavailable",
    );
  });

  it("treats a network failure, a non-JSON answer and an empty answer as unavailable", async () => {
    const network = client(() => {
      throw new TypeError("fetch failed");
    });
    const html = client(() => new Response("<html>Bad gateway</html>", { status: 200 }));
    const empty = client(() => json({ choices: [] }));

    for (const { openrouter } of [network, html, empty]) {
      expect((await failure(openrouter.chat(KEY, { model: "a/b", messages: [] }))).kind).toBe(
        "unavailable",
      );
    }
  });

  it("gives up after the time-out", async () => {
    const { openrouter } = client(
      (_url, init) =>
        new Promise((_resolve, reject) => {
          init.signal!.addEventListener("abort", () => reject(init.signal!.reason));
        }),
    );

    const started = Date.now();
    const error = await failure(
      openrouter.chat(KEY, { model: "a/b", messages: [] }, { timeoutMs: 40 }),
    );

    expect(error.kind).toBe("timeout");
    expect(Date.now() - started).toBeLessThan(2_000);
  });

  it("cancels an in-flight chat call when its AbortSignal aborts", async () => {
    const controller = new AbortController();
    const { openrouter } = client(
      (_url, init) =>
        new Promise((_resolve, reject) => {
          init.signal!.addEventListener("abort", () => reject(init.signal!.reason));
          controller.abort();
        }),
    );

    const error = await failure(
      openrouter.chat(KEY, { model: "a/b", messages: [] }, { timeoutMs: 100, signal: controller.signal }),
    );

    expect(error.kind).toBe("cancelled");
  });

  it("treats an abort while reading the response body as cancelled, not unavailable", async () => {
    const controller = new AbortController();
    const { openrouter } = client(async () => ({
      ok: true,
      status: 200,
      async json() {
        controller.abort();
        throw new DOMException("The operation was aborted.", "AbortError");
      },
    }) as unknown as Response);

    const error = await failure(
      openrouter.chat(KEY, { model: "a/b", messages: [] }, { timeoutMs: 1_000, signal: controller.signal }),
    );

    expect(error.kind).toBe("cancelled");
  });

  it("never puts the key in an error", async () => {
    // Even when OpenRouter's own error text quotes it.
    const { openrouter } = client(() =>
      json({ error: { code: 401, message: `Invalid key ${KEY}` } }, 401),
    );

    const error = await failure(openrouter.keyInfo(KEY));

    expect(error.message).toBe("OpenRouter answered 401: Invalid key [key]");
    expect(JSON.stringify(error)).not.toContain(KEY);
  });

  it("O6: takes the key out of an error before the text is cut", async () => {
    // The key starts before the 300th character and ends after it.
    const message = `${"x".repeat(280)} ${KEY} trailing`;
    const { openrouter } = client(() => json({ error: { code: 400, message } }, 400));

    const error = await failure(openrouter.chat(KEY, { model: "a/b", messages: [] }));

    expect(error.message).not.toContain(KEY.slice(0, 12));
    expect(error.message).toContain("[key]");
    expect(error.message.length).toBeLessThan(360);
  });

  it("reads the key info and the credits", async () => {
    const { openrouter, seen } = client((url) =>
      url.endsWith("/key")
        ? json({
            data: {
              label: "sk-or-v1-abc...def",
              limit: 10,
              limit_remaining: 4.5,
              is_free_tier: false,
            },
          })
        : json({ data: { total_credits: 25, total_usage: 7.25 } }),
    );

    expect(await openrouter.keyInfo(KEY)).toEqual({
      label: "sk-or-v1-abc...def",
      limitRemainingUsd: 4.5,
      isFreeTier: false,
    });
    expect(await openrouter.creditsLeftUsd(KEY)).toBe(17.75);
    expect(seen.map((call) => `${call.init.method} ${call.url}`)).toEqual([
      "GET https://openrouter.ai/api/v1/key",
      "GET https://openrouter.ai/api/v1/credits",
    ]);
  });

  it("answers null for credits OpenRouter will not show, and for a key without a limit", async () => {
    const refused = client(() =>
      json({ error: { code: 403, message: "management key required" } }, 403),
    );
    const unlimited = client(() =>
      json({ data: { label: "k", limit: null, limit_remaining: null } }),
    );

    expect(await refused.openrouter.creditsLeftUsd(KEY)).toBeNull();
    expect((await unlimited.openrouter.keyInfo(KEY)).limitRemainingUsd).toBeNull();
  });

  it("reads the model list: tool support, mandatory reasoning and prices", async () => {
    const { openrouter, seen } = client(() =>
      json({
        data: [
          {
            id: "a/tools",
            name: "A: Tools",
            context_length: 200000,
            pricing: { prompt: "0.000002", completion: "0.00001", internal_reasoning: "0.00001" },
            supported_parameters: ["max_tokens", "tools", "reasoning"],
            reasoning: { mandatory: true },
          },
          {
            id: "b/plain",
            pricing: { prompt: "-1", completion: "abc" },
            supported_parameters: ["max_tokens"],
          },
          { name: "no id" },
        ],
      }),
    );

    expect(await openrouter.models()).toEqual([
      {
        id: "a/tools",
        name: "A: Tools",
        contextLength: 200000,
        supportsTools: true,
        reasoningMandatory: true,
        promptPrice: "0.000002",
        completionPrice: "0.00001",
        reasoningPrice: "0.00001",
      },
      {
        id: "b/plain",
        name: "b/plain",
        contextLength: null,
        supportsTools: false,
        reasoningMandatory: false,
        promptPrice: null,
        completionPrice: null,
        reasoningPrice: null,
      },
    ]);
    // The model list is public: no key is sent.
    expect(new Headers(seen[0]!.init.headers).get("authorization")).toBeNull();
  });

  describe("streaming chat completions", () => {
    const sseResponse = (chunks: (string | Uint8Array)[], status = 200) => {
      const encoder = new TextEncoder();
      const body = new ReadableStream<Uint8Array>({
        start(controller) {
          for (const chunk of chunks) {
            controller.enqueue(typeof chunk === "string" ? encoder.encode(chunk) : chunk);
          }
          controller.close();
        },
      });
      return new Response(body, {
        status,
        headers: { "content-type": "text/event-stream; charset=utf-8" },
      });
    };

    it("streams content deltas, ignores reasoning and comments, and assembles usage", async () => {
      const deltas: string[] = [];
      const euro = new TextEncoder().encode("€");
      const { openrouter, seen } = client(() =>
        sseResponse([
          ": OPENROUTER PROCESSING\n\n",
          'data: {"id":"gen-s1","model":"a/b","choices":[{"delta":{"role":"assistant","reasoning":"secret thought"}}]}\n\n',
          'data: {"id":"gen-s1","model":"a/b","choices":[{"delta":{"content":"Next "}}]}\n\n',
          // Split both an SSE line and a multi-byte UTF-8 character across chunks.
          new Uint8Array([
            ...new TextEncoder().encode('data: {"choices":[{"delta":{"content":"nap '),
            euro[0]!,
          ]),
          new Uint8Array([
            euro[1]!,
            euro[2]!,
            ...new TextEncoder().encode(' soon."}}]}\n\n'),
          ]),
          'data: {"choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":20,"completion_tokens":8,"cost":0.002,"completion_tokens_details":{"reasoning_tokens":3}}}\n\n',
          "data: [DONE]\n\n",
        ]),
      );

      const result = await openrouter.chat(
        KEY,
        { model: "a/b", messages: [{ role: "user", content: "hi" }] },
        { stream: { onTextDelta: (text) => deltas.push(text) } },
      );

      expect(JSON.parse(String(seen[0]!.init.body))).toMatchObject({
        model: "a/b",
        stream: true,
      });
      expect(deltas).toEqual(["Next ", "nap € soon."]);
      expect(result).toEqual({
        id: "gen-s1",
        model: "a/b",
        provider: null,
        message: { role: "assistant", content: "Next nap € soon." },
        finishReason: "stop",
        usage: {
          promptTokens: 20,
          completionTokens: 8,
          reasoningTokens: 3,
          cachedTokens: null,
          cacheWriteTokens: null,
          costUsd: 0.002,
        },
      });
    });

    it("reassembles streamed tool_calls and fires onToolCallStart once", async () => {
      const deltas: string[] = [];
      let toolStarts = 0;
      const toolDeltas: { index: number; name?: string; argumentsDelta?: string }[] = [];
      const { openrouter } = client(() =>
        sseResponse([
          'data: {"id":"gen-t1","model":"a/b","choices":[{"delta":{"content":"Let me check."}}]}\n\n',
          'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"log_event","arguments":"{\\"type\\":"}}]}}]}\n\n',
          'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"sleep\\"}"}}]}}]}\n\n',
          'data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}\n\n',
          "data: [DONE]\n\n",
        ]),
      );

      const result = await openrouter.chat(
        KEY,
        { model: "a/b", messages: [{ role: "user", content: "hi" }] },
        {
          stream: {
            onTextDelta: (text) => deltas.push(text),
            onToolCallStart: () => {
              toolStarts += 1;
            },
            onToolCallDelta: (d) => toolDeltas.push(d),
          },
        },
      );

      expect(deltas).toEqual(["Let me check."]);
      expect(toolStarts).toBe(1);
      expect(toolDeltas).toEqual([
        { index: 0, name: "log_event", argumentsDelta: '{"type":' },
        { index: 0, name: "log_event", argumentsDelta: '"sleep"}' },
      ]);
      expect(result.message).toEqual({
        role: "assistant",
        content: "Let me check.",
        tool_calls: [
          {
            id: "c1",
            type: "function",
            function: { name: "log_event", arguments: '{"type":"sleep"}' },
          },
        ],
      });
      expect(result.finishReason).toBe("tool_calls");
    });

    it("holds text without emitting onTextDelta when a chunk or read batch also carries tool_calls", async () => {
      // Same chunk carries both delta.content and delta.tool_calls.
      const deltas1: string[] = [];
      let toolStarts1 = 0;
      const sameChunk = client(() =>
        sseResponse([
          'data: {"id":"gen-mix1","model":"a/b","choices":[{"delta":{"content":"Let me check.","tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"log_event","arguments":"{\\"type\\":\\"sleep\\"}"}}]}}]}\n\n',
          'data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}\n\n',
          "data: [DONE]\n\n",
        ]),
      );
      const res1 = await sameChunk.openrouter.chat(
        KEY,
        { model: "a/b", messages: [{ role: "user", content: "hi" }] },
        {
          stream: {
            onTextDelta: (text) => deltas1.push(text),
            onToolCallStart: () => {
              toolStarts1 += 1;
            },
          },
        },
      );
      expect(deltas1).toEqual([]);
      expect(toolStarts1).toBe(1);
      expect(res1.message.tool_calls).toHaveLength(1);

      // Same read buffer carries a text SSE event followed immediately by a tool_calls SSE event.
      const deltas2: string[] = [];
      const sameBuffer = client(() =>
        sseResponse([
          'data: {"id":"gen-mix2","model":"a/b","choices":[{"delta":{"content":"Checking now."}}]}\n\n' +
            'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c2","type":"function","function":{"name":"log_event","arguments":"{\\"type\\":\\"sleep\\"}"}}]}}]}\n\n' +
            'data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}\n\n' +
            "data: [DONE]\n\n",
        ]),
      );
      const res2 = await sameBuffer.openrouter.chat(
        KEY,
        { model: "a/b", messages: [{ role: "user", content: "hi" }] },
        { stream: { onTextDelta: (text) => deltas2.push(text) } },
      );
      expect(deltas2).toEqual([]);
      expect(res2.message.tool_calls).toHaveLength(1);
    });

    it("holds short opening text across separate read batches when tools are offered so a split-packet tool call never flashes", async () => {
      const dummyTools = [
        {
          type: "function" as const,
          function: { name: "log_event", description: "Log", parameters: { type: "object" } },
        },
      ];
      const deltas: string[] = [];
      let toolStarts = 0;
      const encoder = new TextEncoder();
      const splitStream = client(() => {
        const body = new ReadableStream<Uint8Array>({
          async start(c) {
            c.enqueue(
              encoder.encode(
                'data: {"id":"gen-split","model":"a/b","choices":[{"delta":{"content":"Let me "}}]}\n\n',
              ),
            );
            await new Promise((r) => setTimeout(r, 15));
            c.enqueue(
              encoder.encode(
                'data: {"choices":[{"delta":{"content":"log that."}}]}\n\n',
              ),
            );
            await new Promise((r) => setTimeout(r, 15));
            c.enqueue(
              encoder.encode(
                'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"log_event","arguments":"{\\"type\\":\\"sleep\\"}"}}]}}]}\n\n',
              ),
            );
            c.enqueue(
              encoder.encode(
                'data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}\n\n',
              ),
            );
            c.enqueue(encoder.encode("data: [DONE]\n\n"));
            c.close();
          },
        });
        return new Response(body, {
          status: 200,
          headers: { "content-type": "text/event-stream" },
        });
      });

      const res = await splitStream.openrouter.chat(
        KEY,
        { model: "a/b", messages: [{ role: "user", content: "hi" }], tools: dummyTools },
        {
          stream: {
            onTextDelta: (text) => deltas.push(text),
            onToolCallStart: () => {
              toolStarts += 1;
            },
          },
        },
      );

      expect(deltas).toEqual([]);
      expect(toolStarts).toBe(1);
      expect(res.message.tool_calls).toHaveLength(1);
    });

    it("releases held opening text once the grace window (~200 ms) passes or enough chars accumulate, and clears timers", async () => {
      const dummyTools = [
        {
          type: "function" as const,
          function: { name: "log_event", description: "Log", parameters: { type: "object" } },
        },
      ];
      const encoder = new TextEncoder();

      // 1) Short opening chunk pauses: released once the grace window (< 300 ms) passes.
      vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
      try {
        const deltas: string[] = [];
        let releaseRest!: () => void;
        const restGate = new Promise<void>((r) => {
          releaseRest = r;
        });
        let firstEnqueued!: () => void;
        const firstReady = new Promise<void>((r) => {
          firstEnqueued = r;
        });
        const slowStream = client(() => {
          const body = new ReadableStream<Uint8Array>({
            async start(c) {
              c.enqueue(
                encoder.encode(
                  'data: {"id":"gen-grace","model":"a/b","choices":[{"delta":{"content":"Milo is "}}]}\n\n',
                ),
              );
              firstEnqueued();
              await restGate;
              c.enqueue(
                encoder.encode(
                  'data: {"choices":[{"delta":{"content":"asleep now."}}]}\n\n',
                ),
              );
              c.enqueue(encoder.encode('data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n'));
              c.enqueue(encoder.encode("data: [DONE]\n\n"));
              c.close();
            },
          });
          return new Response(body, {
            status: 200,
            headers: { "content-type": "text/event-stream" },
          });
        });

        const chatPromise = slowStream.openrouter.chat(
          KEY,
          { model: "a/b", messages: [{ role: "user", content: "hi" }], tools: dummyTools },
          { stream: { onTextDelta: (text) => deltas.push(text) } },
        );

        await firstReady;
        // Let read loop ingest the first chunk; still held before grace window expires.
        await vi.advanceTimersByTimeAsync(50);
        expect(deltas).toEqual([]);

        // By 250 ms (< 300 ms), opening text has been released even before the next chunk arrives.
        await vi.advanceTimersByTimeAsync(200);
        expect(deltas).toEqual(["Milo is "]);

        releaseRest();
        const res = await chatPromise;
        expect(deltas).toEqual(["Milo is ", "asleep now."]);
        expect(res.message.content).toBe("Milo is asleep now.");
        expect(vi.getTimerCount()).toBe(0);

        // 2) Enough opening chars (>= 48) release immediately without waiting for the 200 ms timer.
        const longDeltas: string[] = [];
        let releaseTail!: () => void;
        const tailGate = new Promise<void>((r) => {
          releaseTail = r;
        });
        let headEnqueued!: () => void;
        const headReady = new Promise<void>((r) => {
          headEnqueued = r;
        });
        const longText = "Milo's next nap should be around 4:15 after a full wake window. ";
        const fastLong = client(() => {
          const body = new ReadableStream<Uint8Array>({
            async start(c) {
              c.enqueue(
                encoder.encode(
                  `data: {"id":"gen-long","model":"a/b","choices":[{"delta":{"content":${JSON.stringify(longText)}}}]}\n\n`,
                ),
              );
              headEnqueued();
              await tailGate;
              c.enqueue(encoder.encode('data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n'));
              c.enqueue(encoder.encode("data: [DONE]\n\n"));
              c.close();
            },
          });
          return new Response(body, {
            status: 200,
            headers: { "content-type": "text/event-stream" },
          });
        });

        const longPromise = fastLong.openrouter.chat(
          KEY,
          { model: "a/b", messages: [{ role: "user", content: "hi" }], tools: dummyTools },
          { stream: { onTextDelta: (text) => longDeltas.push(text) } },
        );
        await headReady;
        await Promise.resolve();
        await Promise.resolve();
        expect(longDeltas).toEqual([longText]);
        releaseTail();
        await longPromise;
        expect(vi.getTimerCount()).toBe(0);

        // 3) A short reply ending cleanly with [DONE] flushes immediately without waiting for the timer.
        const shortDeltas: string[] = [];
        const shortDone = client(() =>
          sseResponse([
            'data: {"id":"gen-short","model":"a/b","choices":[{"delta":{"content":"All set."}}]}\n\n',
            'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n',
            "data: [DONE]\n\n",
          ]),
        );
        await shortDone.openrouter.chat(
          KEY,
          { model: "a/b", messages: [{ role: "user", content: "hi" }], tools: dummyTools },
          { stream: { onTextDelta: (text) => shortDeltas.push(text) } },
        );
        expect(shortDeltas).toEqual(["All set."]);
        expect(vi.getTimerCount()).toBe(0);
      } finally {
        vi.useRealTimers();
      }
    });

    it("turns a mid-stream error frame into an OpenRouterError without leaking the key", async () => {
      const { openrouter } = client(() =>
        sseResponse([
          'data: {"id":"gen-e1","model":"a/b","choices":[{"delta":{"content":"Hi "}}]}\n\n',
          `data: {"error":{"code":502,"message":"upstream failed for ${KEY}"}}\n\n`,
        ]),
      );

      const error = await failure(
        openrouter.chat(
          KEY,
          { model: "a/b", messages: [] },
          { stream: { onTextDelta: () => undefined } },
        ),
      );
      expect(error.kind).toBe("unavailable");
      expect(error.message).toContain("[key]");
      expect(error.message).not.toContain(KEY);
    });

    it("treats an empty stream as unavailable and honors cancellation mid-stream", async () => {
      const empty = client(() => sseResponse([": keepalive\n\n", "data: [DONE]\n\n"]));
      expect(
        (
          await failure(
            empty.openrouter.chat(
              KEY,
              { model: "a/b", messages: [] },
              { stream: { onTextDelta: () => undefined } },
            ),
          )
        ).kind,
      ).toBe("unavailable");

      const controller = new AbortController();
      const stalled = client(() => {
        const body = new ReadableStream<Uint8Array>({
          start(c) {
            c.enqueue(
              new TextEncoder().encode(
                'data: {"id":"g","choices":[{"delta":{"content":"Hi"}}]}\n\n',
              ),
            );
          },
        });
        return new Response(body, {
          status: 200,
          headers: { "content-type": "text/event-stream" },
        });
      });
      const err = await failure(
        stalled.openrouter.chat(
          KEY,
          { model: "a/b", messages: [] },
          {
            timeoutMs: 2_000,
            signal: controller.signal,
            stream: {
              onTextDelta: () => controller.abort(),
            },
          },
        ),
      );
      expect(err.kind).toBe("cancelled");
    });

    it("streams by default even without callbacks: 45 s steady stream succeeds, 25 s silence aborts at idle timeout, and total cap aborts", async () => {
      const encoder = new TextEncoder();

      // 1) 45 s total with steady bytes every 5 s (no stream callbacks passed) -> succeeds!
      vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "setInterval", "clearInterval"] });
      try {
        const steady = client((_url, init) => {
          expect(JSON.parse(String(init.body)).stream).toBe(true);
          const body = new ReadableStream<Uint8Array>({
            start(c) {
              let elapsed = 0;
              const timer = setInterval(() => {
                elapsed += 5_000;
                if (elapsed < 45_000) {
                  c.enqueue(encoder.encode(": OPENROUTER PROCESSING\n\n"));
                } else {
                  clearInterval(timer);
                  c.enqueue(
                    encoder.encode(
                      'data: {"id":"gen-45s","model":"google/gemini-4-neon","choices":[{"delta":{"role":"assistant","content":"Nap around 3:15."},"finish_reason":"stop"}]}\n\n',
                    ),
                  );
                  c.enqueue(
                    encoder.encode(
                      'data: {"id":"gen-45s","model":"google/gemini-4-neon","choices":[],"usage":{"prompt_tokens":1000,"completion_tokens":20,"cost":0.002}}\n\n',
                    ),
                  );
                  c.enqueue(encoder.encode("data: [DONE]\n\n"));
                  c.close();
                }
              }, 5_000);
              init.signal?.addEventListener("abort", () => {
                clearInterval(timer);
                try {
                  c.error(new DOMException("Aborted", "AbortError"));
                } catch {}
              });
            },
          });
          return new Response(body, {
            status: 200,
            headers: { "content-type": "text/event-stream; charset=utf-8" },
          });
        });

        const steadyPromise = steady.openrouter.chat(KEY, {
          model: "google/gemini-4-neon",
          messages: [{ role: "user", content: "plan" }],
        });
        await vi.advanceTimersByTimeAsync(46_000);
        const steadyResult = await steadyPromise;
        expect(steadyResult.message.content).toBe("Nap around 3:15.");
        expect(steadyResult.usage.promptTokens).toBe(1000);
        expect(vi.getTimerCount()).toBe(0);

        // 2) 25 s silence -> aborts at the 20 s idle timeout with reason "idle_timeout".
        const silent = client((_url, init) => {
          const body = new ReadableStream<Uint8Array>({
            start(c) {
              c.enqueue(encoder.encode(": OPENROUTER PROCESSING\n\n"));
              init.signal?.addEventListener("abort", () => {
                try {
                  c.error(new DOMException("Aborted", "AbortError"));
                } catch {}
              });
            },
          });
          return new Response(body, {
            status: 200,
            headers: { "content-type": "text/event-stream; charset=utf-8" },
          });
        });

        const silentPromise = failure(
          silent.openrouter.chat(KEY, {
            model: "google/gemini-4-neon",
            messages: [{ role: "user", content: "plan" }],
          }),
        );
        await vi.advanceTimersByTimeAsync(25_000);
        const silentErr = await silentPromise;
        expect(silentErr.kind).toBe("timeout");
        expect(silentErr.reason).toBe("idle_timeout");
        expect(vi.getTimerCount()).toBe(0);

        // 3) Steady keepalives forever -> aborts at the total cap with reason "total_timeout".
        const forever = client((_url, init) => {
          const body = new ReadableStream<Uint8Array>({
            start(c) {
              const timer = setInterval(() => {
                c.enqueue(encoder.encode(": OPENROUTER PROCESSING\n\n"));
              }, 5_000);
              init.signal?.addEventListener("abort", () => {
                clearInterval(timer);
                try {
                  c.error(new DOMException("Aborted", "AbortError"));
                } catch {}
              });
            },
          });
          return new Response(body, {
            status: 200,
            headers: { "content-type": "text/event-stream; charset=utf-8" },
          });
        });

        const capPromise = failure(
          forever.openrouter.chat(
            KEY,
            { model: "google/gemini-4-neon", messages: [{ role: "user", content: "plan" }] },
            { timeoutMs: 50_000, idleTimeoutMs: 20_000 },
          ),
        );
        await vi.advanceTimersByTimeAsync(55_000);
        const capErr = await capPromise;
        expect(capErr.kind).toBe("timeout");
        expect(capErr.reason).toBe("total_timeout");
        expect(vi.getTimerCount()).toBe(0);

        // 4) Non-SSE JSON fallback that hangs while reading body -> timeout (not unavailable).
        const slowJson = client((_url, init) => {
          const body = new ReadableStream<Uint8Array>({
            start(c) {
              init.signal?.addEventListener("abort", () => {
                try {
                  c.error(new DOMException("Aborted", "AbortError"));
                } catch {}
              });
            },
          });
          return new Response(body, {
            status: 200,
            headers: { "content-type": "application/json" },
          });
        });

        const slowJsonPromise = failure(
          slowJson.openrouter.chat(
            KEY,
            { model: "google/gemini-4-neon", messages: [{ role: "user", content: "plan" }] },
            { timeoutMs: 10_000, idleTimeoutMs: 10_000 },
          ),
        );
        await vi.advanceTimersByTimeAsync(11_000);
        const slowJsonErr = await slowJsonPromise;
        expect(slowJsonErr.kind).toBe("timeout");
        expect(slowJsonErr.reason).toBe("total_timeout");
        expect(vi.getTimerCount()).toBe(0);
      } finally {
        vi.useRealTimers();
      }
    });

    it("preserves provider metadata.raw on 503/429 JSON errors, 200 SSE errors, and non-JSON 502/503 bodies", async () => {
      // 1) 503 JSON with metadata.raw nested JSON error + provider_name.
      const metaClient = client(() =>
        json(
          {
            error: {
              code: 503,
              message: "Provider returned error",
              metadata: {
                provider_name: "Google",
                raw: JSON.stringify({ error: { message: "Model overloaded" } }),
              },
            },
          },
          503,
        ),
      );
      const metaErr = await failure(metaClient.openrouter.chat(KEY, { model: "a/b", messages: [] }));
      expect(metaErr.kind).toBe("unavailable");
      expect(metaErr.status).toBe(503);
      expect(formatFailureDetail(metaErr)).toBe(
        "http 503: Provider returned error (Google: Model overloaded)",
      );

      // 2) 200 SSE frame carrying an error with metadata.raw.
      const sseMetaClient = client(() =>
        sseResponse([
          `data: ${JSON.stringify({
            error: {
              code: 429,
              message: "Provider returned error",
              metadata: { provider_name: "OpenAI", raw: "Rate limit reached" },
            },
          })}\n\n`,
        ]),
      );
      const sseErr = await failure(
        sseMetaClient.openrouter.chat(KEY, { model: "a/b", messages: [] }),
      );
      expect(sseErr.kind).toBe("unavailable");
      expect(sseErr.status).toBe(429);
      expect(formatFailureDetail(sseErr)).toBe(
        "http 429: Provider returned error (OpenAI: Rate limit reached)",
      );

      // 3) Non-JSON HTML 502 gateway page preserves readable text instead of "no detail".
      const htmlClient = client(
        () =>
          new Response("<html><head><title>502 Bad Gateway</title></head><body><h1>502 Bad Gateway</h1></body></html>", {
            status: 502,
            headers: { "content-type": "text/html" },
          }),
      );
      const htmlErr = await failure(htmlClient.openrouter.chat(KEY, { model: "a/b", messages: [] }));
      expect(htmlErr.kind).toBe("unavailable");
      expect(htmlErr.status).toBe(502);
      expect(formatFailureDetail(htmlErr)).toContain("http 502:");
      expect(formatFailureDetail(htmlErr)).toContain("502 Bad Gateway");
    });

    it("strips <script> blocks with whitespace before > from HTML error pages", async () => {
      const scriptSpaceClient = client(
        () =>
          new Response(
            "<html><body><script>bad</script ><p>502 Bad Gateway</p></body></html>",
            { status: 502, headers: { "content-type": "text/html" } },
          ),
      );
      const scriptSpaceErr = await failure(
        scriptSpaceClient.openrouter.chat(KEY, { model: "a/b", messages: [] }),
      );
      expect(formatFailureDetail(scriptSpaceErr)).toBe("http 502: 502 Bad Gateway");
    });

    it("strips <style> blocks with whitespace before > from HTML error pages", async () => {
      const styleSpaceClient = client(
        () =>
          new Response(
            "<html><head><style>bad</style ></head><body>503 Service Unavailable</body></html>",
            { status: 503, headers: { "content-type": "text/html" } },
          ),
      );
      const styleSpaceErr = await failure(
        styleSpaceClient.openrouter.chat(KEY, { model: "a/b", messages: [] }),
      );
      expect(formatFailureDetail(styleSpaceErr)).toBe("http 503: 503 Service Unavailable");
    });

    it("strips nested <script> tags cleanly from HTML error pages", async () => {
      const nestedScriptClient = client(
        () =>
          new Response(
            "<html><body><scr<script></script>ipt>bad</script><scr<script>ipt>502 Bad Gateway</body></html>",
            { status: 502, headers: { "content-type": "text/html" } },
          ),
      );
      const nestedScriptErr = await failure(
        nestedScriptClient.openrouter.chat(KEY, { model: "a/b", messages: [] }),
      );
      expect(formatFailureDetail(nestedScriptErr)).toBe("http 502: 502 Bad Gateway");
    });

    it("keeps ASCII-only index alignment when Unicode characters like İ precede <script> blocks", async () => {
      const unicodeClient = client(
        () =>
          new Response(
            "<html><body>\u0130stanbul <SCRIPT>bad</SCRIPT >502 Bad Gateway</body></html>",
            { status: 502, headers: { "content-type": "text/html" } },
          ),
      );
      const unicodeErr = await failure(
        unicodeClient.openrouter.chat(KEY, { model: "a/b", messages: [] }),
      );
      expect(formatFailureDetail(unicodeErr)).toBe("http 502: \u0130stanbul 502 Bad Gateway");
    });
  });

  describe("formatFailureDetail", () => {
    it("preserves timeout reason strings unchanged for iOS Settings -> Debug", () => {
      expect(
        formatFailureDetail(
          new OpenRouterError("timeout", "OpenRouter sent no data for 20000 ms", undefined, "idle_timeout"),
        ),
      ).toBe("idle_timeout");
      expect(
        formatFailureDetail(
          new OpenRouterError("timeout", "OpenRouter did not answer in 90000 ms", undefined, "total_timeout"),
        ),
      ).toBe("total_timeout");
    });

    it("formats HTTP status and concise single-line reason for 503, 429, 400, 401, 402", () => {
      expect(
        formatFailureDetail(new OpenRouterError("unavailable", "OpenRouter answered 503: provider down", 503)),
      ).toBe("http 503: provider down");
      expect(
        formatFailureDetail(
          new OpenRouterError("unavailable", "OpenRouter answered 429: Rate limit\n  exceeded\tnow", 429),
        ),
      ).toBe("http 429: Rate limit exceeded now");
      expect(
        formatFailureDetail(
          new OpenRouterError("rejected", "OpenRouter answered 400: google/bad is not a valid model ID", 400),
        ),
      ).toBe("http 400: google/bad is not a valid model ID");
      expect(
        formatFailureDetail(new OpenRouterError("unavailable", "OpenRouter answered 503: no detail", 503)),
      ).toBe("http 503");
    });

    it("formats network errors and empty streams without status", () => {
      expect(
        formatFailureDetail(new OpenRouterError("unavailable", "OpenRouter could not be reached")),
      ).toBe("OpenRouter could not be reached");
      expect(
        formatFailureDetail(new OpenRouterError("unavailable", "OpenRouter's stream had no message")),
      ).toBe("OpenRouter's stream had no message");
    });

    it("strips API keys, bearer tokens, and api_key params, and truncates to at most 160 chars", () => {
      const secretLeak = formatFailureDetail(
        new OpenRouterError(
          "invalid_key",
          "OpenRouter answered 401: Invalid key sk-or-v1-secret1234567890abcdef and Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig api_key=abc123456",
          401,
        ),
      );
      expect(secretLeak).not.toContain("sk-or-v1-");
      expect(secretLeak).not.toContain("eyJhbGciOiJIUzI1NiJ9");
      expect(secretLeak).not.toContain("abc123456");
      expect(secretLeak).toContain("[key]");
      expect(secretLeak).toContain("Bearer [redacted]");
      expect(secretLeak).toContain("api_key=[redacted]");

      const veryLong = formatFailureDetail(
        new OpenRouterError("unavailable", `OpenRouter answered 503: ${"overloaded ".repeat(30)}`, 503),
      )!;
      expect(veryLong.length).toBeLessThanOrEqual(160);
      expect(veryLong.endsWith("…")).toBe(true);
      expect(veryLong.startsWith("http 503: ")).toBe(true);
    });
  });
});
