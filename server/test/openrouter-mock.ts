/**
 * A scripted OpenRouter, for tests. It stands in for `fetch`, so the client under test is the
 * real one: its URLs, headers, time-out handling and parsing all run.
 *
 * A test queues the model's steps with `script(...)`, or sets `respond` to compute an answer
 * from the request (a small scripted "model"). Every request is recorded.
 */
import { messageText } from "@/lib/llm/cache";
import type {
  ChatMessage,
  ChatRole,
  OpenRouterProviderPreferences,
  ToolCall,
  ToolDefinition,
} from "@/lib/llm/openrouter";

export interface MockToolCall {
  name: string;
  args: unknown;
  /** Sent as the arguments text as is, for a call that is not valid JSON. */
  rawArgs?: string;
}

/** One step of the model: tool calls, text, or a failure. */
export type Step =
  | {
      calls?: MockToolCall[];
      text?: string;
      /** When called with `stream: true`, emit `text` in these exact SSE chunks. */
      chunks?: string[];
      /** When true in stream mode, send each tool call's arguments in one atomic chunk (like Gemini). */
      atomicToolCalls?: boolean;
      /** When true in stream mode, emit `text` and `calls` together in the same SSE chunk. */
      combinedTextAndCalls?: boolean;
      /** Optional reasoning text sent as `delta.reasoning` in stream mode (must never leak). */
      reasoning?: string;
      /** Hook awaited before each streamed text chunk index (lets tests disconnect mid-stream). */
      onChunk?: (index: number) => Promise<void> | void;
      /** Emits a mid-stream OpenRouter error frame after sending `chunks` / `text`. */
      streamError?: { code: number; message: string };
      /** Optional top-level OpenRouter `provider` field returned on the completion / SSE chunks. */
      provider?: string;
      usage?: Partial<MockUsage>;
      /** Runs while the model "thinks": lets a test do something during a slow call. */
      during?: () => Promise<void>;
    }
  | {
      fail: number | "timeout" | "network";
      message?: string;
      /** Extra fields of the error object: a string `code`, `metadata` (LUL-119). */
      error?: Record<string, unknown>;
      /** Response headers of the failure, for example `retry-after`. */
      headers?: Record<string, string>;
      /** Sent as the body as is, for a failure that is not JSON (an HTML error page). */
      rawBody?: string;
    };

export interface MockUsage {
  prompt_tokens: number;
  completion_tokens: number;
  reasoning_tokens: number;
  cached_tokens?: number;
  cache_write_tokens?: number;
  /** Null: the answer has no cost, as some providers send. */
  cost: number | null;
}

export interface ChatCall {
  /** The key in the Authorization header. */
  key: string;
  body: {
    model: string;
    messages: ChatMessage[];
    tools?: ToolDefinition[];
    reasoning?: { effort: string };
    provider?: OpenRouterProviderPreferences;
    stream?: boolean;
  };
  /** The names of the tools offered in this request. */
  tools: string[];
  /** The JSON context of the turn's opening message, when the request has one. */
  context: any;
  /** The last message of the request: what the model is answering (plain text). */
  last: {
    role: ChatRole;
    content: string | null;
    tool_calls?: ToolCall[];
    tool_call_id?: string;
  };
  response: unknown;
}

export const tool = (name: string, args: unknown): MockToolCall => ({ name, args });
export const say = (text: string): Step => ({ text });
export const calls = (...list: MockToolCall[]): Step => ({ calls: list });

export interface MockModel {
  id: string;
  name?: string;
  tools?: boolean;
  prompt?: string;
  completion?: string;
  reasoningMandatory?: boolean;
  /** Left out: OpenRouter gives none. */
  contextLength?: number;
}

export interface OpenRouterMock {
  fetch: (input: string, init: RequestInit) => Promise<Response>;
  /** Chat requests, in order. */
  chats: ChatCall[];
  /** Every request path, in order ("GET /key", "POST /chat/completions"). */
  requests: string[];
  /** Queues steps. Each chat request takes the next one. */
  script(...steps: Step[]): void;
  /** Answers a chat request when the queue is empty. Default: a test failure. */
  respond: ((call: Omit<ChatCall, "response">) => Step) | undefined;
  /** Steps still queued: a test can check that the model was asked as often as scripted. */
  pending(): number;
  /** Keys OpenRouter accepts, with what `/key` says about them. */
  keys: Map<string, { limitRemaining: number | null; label?: string }>;
  /** What `/credits` answers. Null: the endpoint refuses (403). */
  credits: { total: number; used: number } | null;
  models: MockModel[];
  /** While set, `/key`, `/credits` and `/models` fail this way. */
  lookupsFail: number | "network" | undefined;
}

export const VALID_KEY = "sk-or-v1-test-0000000000000000000000000000abcd";

function contextOf(messages: ChatMessage[]): unknown {
  for (let i = messages.length - 1; i >= 0; i -= 1) {
    const content = messageText(messages[i]!.content);
    if (messages[i]!.role !== "user" || !content.startsWith("Context (JSON):\n")) continue;
    const end = content.indexOf("\n\n");
    return JSON.parse(content.slice("Context (JSON):\n".length, end === -1 ? undefined : end));
  }
  return undefined;
}

const jsonResponse = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

export function createOpenRouterMock(): OpenRouterMock {
  const queue: Step[] = [];
  let generation = 0;

  const mock: OpenRouterMock = {
    chats: [],
    requests: [],
    respond: undefined,
    keys: new Map([[VALID_KEY, { limitRemaining: 4.37, label: "test key" }]]),
    credits: { total: 10, used: 2.5 },
    models: [
      {
        id: "anthropic/claude-sonnet-5.5",
        name: "Anthropic: Claude Sonnet 5.5",
        prompt: "0.000002",
        completion: "0.00001",
        contextLength: 1_000_000,
      },
      {
        id: "google/gemini-3.8-flash",
        name: "Google: Gemini 3.8 Flash",
        prompt: "0.000000825",
        completion: "0.000004125",
      },
      {
        id: "openai/gpt-6.1-sol",
        name: "OpenAI: GPT-6.1 Sol",
        prompt: "0.000002",
        completion: "0.00001",
      },
      {
        id: "test/no-tools",
        name: "Test: No Tools",
        tools: false,
        prompt: "0.000001",
        completion: "0.000001",
      },
      { id: "test/must-reason", name: "Test: Must Reason", reasoningMandatory: true },
    ],
    lookupsFail: undefined,
    script(...steps) {
      queue.push(...steps);
    },
    pending: () => queue.length,

    async fetch(input, init) {
      const url = new URL(input);
      const path = url.pathname.replace(/^\/api\/v1/, "");
      const method = init.method ?? "GET";
      mock.requests.push(`${method} ${path}`);
      const headers = new Headers(init.headers);
      const key = (headers.get("authorization") ?? "").replace(/^Bearer /, "");

      if (path !== "/chat/completions") {
        if (mock.lookupsFail === "network") throw new TypeError("fetch failed");
        if (typeof mock.lookupsFail === "number") {
          return jsonResponse(
            { error: { code: mock.lookupsFail, message: "down" } },
            mock.lookupsFail,
          );
        }
      }
      if (path === "/models") {
        return jsonResponse({
          data: mock.models.map((model) => ({
            id: model.id,
            ...(model.name === undefined ? {} : { name: model.name }),
            ...(model.contextLength === undefined ? {} : { context_length: model.contextLength }),
            pricing: { prompt: model.prompt ?? "0", completion: model.completion ?? "0" },
            supported_parameters:
              model.tools === false
                ? ["max_tokens"]
                : ["max_tokens", "tools", "tool_choice", "reasoning"],
            reasoning: { mandatory: model.reasoningMandatory === true },
          })),
        });
      }
      const known = mock.keys.get(key);
      if (!known)
        return jsonResponse({ error: { code: 401, message: "No auth credentials found" } }, 401);
      if (path === "/key") {
        return jsonResponse({
          data: {
            label: known.label ?? "key",
            limit_remaining: known.limitRemaining,
            is_free_tier: false,
            usage: 1.2,
          },
        });
      }
      if (path === "/credits") {
        if (!mock.credits)
          return jsonResponse({ error: { code: 403, message: "Only management keys" } }, 403);
        return jsonResponse({
          data: { total_credits: mock.credits.total, total_usage: mock.credits.used },
        });
      }
      if (path !== "/chat/completions" || method !== "POST") {
        return jsonResponse({ error: { code: 404, message: "not found" } }, 404);
      }

      const body = JSON.parse(String(init.body)) as ChatCall["body"];
      const rawLast = body.messages.at(-1)!;
      const call: Omit<ChatCall, "response"> = {
        key,
        body,
        tools: (body.tools ?? []).map((definition) => definition.function.name),
        context: contextOf(body.messages),
        last: {
          ...rawLast,
          content: rawLast.content === null ? null : messageText(rawLast.content),
        },
      };
      const step = queue.shift() ?? mock.respond?.(call);
      if (!step) {
        mock.chats.push({ ...call, response: "unscripted" });
        throw new Error(
          `the OpenRouter mock has no step for this chat request (last message: ${String(call.last.content).slice(0, 200)})`,
        );
      }
      if ("fail" in step) {
        mock.chats.push({ ...call, response: { fail: step.fail } });
        if (step.fail === "timeout")
          throw new DOMException("The operation timed out.", "TimeoutError");
        if (step.fail === "network") throw new TypeError("fetch failed");
        if (step.rawBody !== undefined) {
          return new Response(step.rawBody, {
            status: step.fail,
            headers: { "content-type": "text/html", ...step.headers },
          });
        }
        return new Response(
          JSON.stringify({
            error: { code: step.fail, message: step.message ?? "upstream error", ...step.error },
          }),
          {
            status: step.fail,
            headers: { "content-type": "application/json", ...step.headers },
          },
        );
      }

      if (step.during) await step.during();
      if (init.signal?.aborted) {
        mock.chats.push({ ...call, response: "aborted" });
        throw new DOMException("The operation was aborted.", "AbortError");
      }
      generation += 1;
      const toolCalls = (step.calls ?? []).map((item, index) => ({
        id: `call_${generation}_${index}`,
        type: "function" as const,
        function: { name: item.name, arguments: item.rawArgs ?? JSON.stringify(item.args) },
      }));
      const usage: MockUsage = {
        prompt_tokens: 1200,
        completion_tokens: 150,
        reasoning_tokens: 40,
        cost: 0.0039,
        ...step.usage,
      };
      const response = {
        id: `gen-${generation}`,
        model: body.model,
        ...(step.provider !== undefined ? { provider: step.provider } : {}),
        choices: [
          {
            finish_reason: toolCalls.length > 0 ? "tool_calls" : "stop",
            message: {
              role: "assistant",
              content: step.text ?? null,
              ...(toolCalls.length > 0 ? { tool_calls: toolCalls } : {}),
            },
          },
        ],
        usage: {
          prompt_tokens: usage.prompt_tokens,
          completion_tokens: usage.completion_tokens,
          total_tokens: usage.prompt_tokens + usage.completion_tokens,
          ...(usage.cached_tokens !== undefined || usage.cache_write_tokens !== undefined
            ? {
                prompt_tokens_details: {
                  ...(usage.cached_tokens !== undefined
                    ? { cached_tokens: usage.cached_tokens }
                    : {}),
                  ...(usage.cache_write_tokens !== undefined
                    ? { cache_write_tokens: usage.cache_write_tokens }
                    : {}),
                },
              }
            : {}),
          completion_tokens_details: { reasoning_tokens: usage.reasoning_tokens },
          ...(usage.cost === null ? {} : { cost: usage.cost }),
        },
      };
      mock.chats.push({ ...call, response });
      if (body.stream === true) {
        const genId = response.id;
        const modelId = response.model;
        const textChunks = step.chunks ?? (step.text ? splitForStream(step.text) : []);
        const encoder = new TextEncoder();
        const streamBody = new ReadableStream<Uint8Array>({
          async start(controller) {
            const push = (frame: string) => {
              try {
                controller.enqueue(encoder.encode(frame));
              } catch {
                // Stream cancelled.
              }
            };
            push(": OPENROUTER PROCESSING\n\n");
            if (step.reasoning) {
              push(
                `data: ${JSON.stringify({
                  id: genId,
                  model: modelId,
                  choices: [{ delta: { role: "assistant", reasoning: step.reasoning } }],
                })}\n\n`,
              );
            }
            if (step.combinedTextAndCalls && step.text && toolCalls.length > 0) {
              push(
                `data: ${JSON.stringify({
                  id: genId,
                  model: modelId,
                  choices: [
                    {
                      delta: {
                        role: "assistant",
                        content: step.text,
                        tool_calls: toolCalls.map((tc, index) => ({
                          index,
                          id: tc.id,
                          type: "function",
                          function: { name: tc.function.name, arguments: tc.function.arguments },
                        })),
                      },
                    },
                  ],
                })}\n\n`,
              );
            } else {
              for (let i = 0; i < textChunks.length; i += 1) {
                if (step.onChunk) await step.onChunk(i);
                push(
                  `data: ${JSON.stringify({
                    id: genId,
                    model: modelId,
                    choices: [{ delta: { role: "assistant", content: textChunks[i] } }],
                  })}\n\n`,
                );
              }
              if (step.streamError) {
                push(`data: ${JSON.stringify({ error: step.streamError })}\n\n`);
                try {
                  controller.close();
                } catch {
                  // Already closed.
                }
                return;
              }
              for (const [index, tc] of toolCalls.entries()) {
                const argChunks = step.atomicToolCalls
                  ? [tc.function.arguments]
                  : splitForStream(tc.function.arguments);
                for (const [partIdx, argPart] of argChunks.entries()) {
                  push(
                    `data: ${JSON.stringify({
                      id: genId,
                      model: modelId,
                      choices: [
                        {
                          delta: {
                            tool_calls: [
                              {
                                index,
                                ...(partIdx === 0
                                  ? {
                                      id: tc.id,
                                      type: "function",
                                      function: { name: tc.function.name, arguments: argPart },
                                    }
                                  : { function: { arguments: argPart } }),
                              },
                            ],
                          },
                        },
                      ],
                    })}\n\n`,
                  );
                }
              }
            }
            push(
              `data: ${JSON.stringify({
                id: genId,
                model: modelId,
                choices: [{ delta: {}, finish_reason: response.choices[0]!.finish_reason }],
              })}\n\n`,
            );
            // OpenRouter sends token usage and cost in a final `choices: []` chunk before `[DONE]`.
            push(
              `data: ${JSON.stringify({
                id: genId,
                model: modelId,
                ...(step.provider !== undefined ? { provider: step.provider } : {}),
                choices: [],
                usage: response.usage,
              })}\n\n`,
            );
            push("data: [DONE]\n\n");
            try {
              controller.close();
            } catch {
              // Already closed.
            }
          },
        });
        return new Response(streamBody, {
          status: 200,
          headers: { "content-type": "text/event-stream; charset=utf-8" },
        });
      }
      return jsonResponse(response);
    },
  };
  return mock;
}

function splitForStream(text: string): string[] {
  if (text.length <= 12) return [text];
  const parts: string[] = [];
  for (let i = 0; i < text.length; i += 12) {
    parts.push(text.slice(i, i + 12));
  }
  return parts;
}
