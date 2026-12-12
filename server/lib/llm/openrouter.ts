/**
 * The one place that talks to OpenRouter (spec 5.2).
 *
 * Every call takes the family's key as an argument. The key goes into the Authorization header
 * and nowhere else: errors and logs from this file never hold it.
 */

export const OPENROUTER_BASE_URL = "https://openrouter.ai/api/v1";
/** A chat call that takes longer than this is treated as an outage (spec 5.4). */
export const CHAT_TIMEOUT_MS = 30_000;
/** Key, credit and model list calls are small; do not let them hold a request for long. */
const LOOKUP_TIMEOUT_MS = 8_000;

export type ChatRole = "system" | "user" | "assistant" | "tool";

export interface ToolCall {
  id: string;
  type: "function";
  function: { name: string; arguments: string };
}

/** A message in the OpenAI chat format, which OpenRouter speaks. */
export interface ChatMessage {
  role: ChatRole;
  content: string | null;
  tool_calls?: ToolCall[];
  tool_call_id?: string;
}

export interface ToolDefinition {
  type: "function";
  function: { name: string; description: string; parameters: Record<string, unknown> };
}

export interface ChatRequest {
  model: string;
  messages: ChatMessage[];
  tools?: ToolDefinition[];
  /** Absent: the model's own default. */
  reasoning?: { effort: "none" | "low" | "medium" | "high" };
}

export interface ChatUsage {
  promptTokens: number | null;
  completionTokens: number | null;
  reasoningTokens: number | null;
  /** What OpenRouter charged for this call, in USD. Null when the answer had no cost. */
  costUsd: number | null;
}

export interface ChatResult {
  /** OpenRouter's generation id, to look the call up later. */
  id: string | null;
  model: string | null;
  message: ChatMessage;
  finishReason: string | null;
  usage: ChatUsage;
}

export interface KeyInfo {
  label: string | null;
  /** USD left under the key's own limit. Null for a key without a limit. */
  limitRemainingUsd: number | null;
  isFreeTier: boolean;
}

export interface ModelInfo {
  id: string;
  name: string;
  /** The model's context window in tokens. Null when OpenRouter gives none. */
  contextLength: number | null;
  supportsTools: boolean;
  reasoningMandatory: boolean;
  /** USD per token, as OpenRouter lists them. */
  promptPrice: string | null;
  completionPrice: string | null;
  reasoningPrice: string | null;
}

export type OpenRouterErrorKind =
  /** OpenRouter refused the key (401 or 403). */
  | "invalid_key"
  /** The key is out of credit (402). */
  | "no_credit"
  /** No answer in time. */
  | "timeout"
  /** The network failed, OpenRouter answered 5xx or 429, or the answer could not be read. */
  | "unavailable"
  /** OpenRouter refused the request itself (another 4xx), for example an unknown model. */
  | "rejected"
  /** Cancelled by the caller before a response arrived (for example, parent tapped Undo). */
  | "cancelled";

/** A failed OpenRouter call. The message never holds the key. */
export class OpenRouterError extends Error {
  constructor(
    readonly kind: OpenRouterErrorKind,
    message: string,
    readonly status?: number,
  ) {
    super(message);
    this.name = "OpenRouterError";
  }
}

export interface OpenRouterClient {
  /** One chat completion. Throws `OpenRouterError`. */
  chat(
    key: string,
    request: ChatRequest,
    options?: { timeoutMs?: number; signal?: AbortSignal },
  ): Promise<ChatResult>;
  /** Checks a key. Throws `OpenRouterError` with kind `invalid_key` when OpenRouter refuses it. */
  keyInfo(key: string): Promise<KeyInfo>;
  /** USD left on the account: credits bought minus credits used. Null when OpenRouter will not say. */
  creditsLeftUsd(key: string): Promise<number | null>;
  /** The public model list, with tool support and prices. */
  models(): Promise<ModelInfo[]>;
}

type FetchLike = (input: string, init: RequestInit) => Promise<Response>;

export interface OpenRouterOptions {
  fetch?: FetchLike;
  baseUrl?: string;
  /** Sent as HTTP-Referer and X-Title, which OpenRouter shows on the key's activity page. */
  appUrl?: string;
  appTitle?: string;
}

function errorKind(status: number): OpenRouterErrorKind {
  if (status === 401 || status === 403) return "invalid_key";
  if (status === 402) return "no_credit";
  if (status === 408) return "timeout";
  if (status === 429 || status >= 500) return "unavailable";
  return "rejected";
}

function isTimeout(error: unknown): boolean {
  const name = (error as { name?: unknown } | null)?.name;
  return name === "TimeoutError" || name === "AbortError";
}

const numberOrNull = (value: unknown): number | null =>
  typeof value === "number" && Number.isFinite(value) ? value : null;
const textOrNull = (value: unknown): string | null => (typeof value === "string" ? value : null);
const wholeOrNull = (value: unknown): number | null =>
  typeof value === "number" && Number.isInteger(value) && value > 0 && value <= 2_000_000_000
    ? value
    : null;
const priceOrNull = (value: unknown): string | null =>
  typeof value === "string" && /^\d+(\.\d+)?$/.test(value) ? value : null;

export function createOpenRouterClient(options: OpenRouterOptions = {}): OpenRouterClient {
  const doFetch: FetchLike = options.fetch ?? ((input, init) => fetch(input, init));
  const baseUrl = options.baseUrl ?? OPENROUTER_BASE_URL;
  const appUrl = options.appUrl ?? "https://lull.family";
  const appTitle = options.appTitle ?? "Lull";

  /** Sends one request and returns the parsed JSON body. */
  async function call(
    path: string,
    init: {
      method: "GET" | "POST";
      key?: string;
      body?: unknown;
      timeoutMs: number;
      signal?: AbortSignal;
    },
  ): Promise<Record<string, unknown>> {
    if (init.signal?.aborted) {
      throw new OpenRouterError("cancelled", "OpenRouter call was cancelled");
    }
    const headers: Record<string, string> = { "http-referer": appUrl, "x-title": appTitle };
    if (init.key !== undefined) headers.authorization = `Bearer ${init.key}`;
    if (init.body !== undefined) headers["content-type"] = "application/json";

    // The time-out must be a whole number of milliseconds.
    const timeout = AbortSignal.timeout(Math.max(1, Math.round(init.timeoutMs)));
    const signal = init.signal ? AbortSignal.any([timeout, init.signal]) : timeout;
    let response: Response;
    try {
      response = await doFetch(`${baseUrl}${path}`, {
        method: init.method,
        headers,
        body: init.body === undefined ? undefined : JSON.stringify(init.body),
        signal,
      });
    } catch (error) {
      if (init.signal?.aborted) {
        throw new OpenRouterError("cancelled", "OpenRouter call was cancelled");
      }
      if (isTimeout(error)) {
        throw new OpenRouterError("timeout", `OpenRouter did not answer in ${init.timeoutMs} ms`);
      }
      throw new OpenRouterError("unavailable", "OpenRouter could not be reached");
    }

    let body: unknown;
    try {
      body = await response.json();
    } catch {
      if (init.signal?.aborted) {
        throw new OpenRouterError("cancelled", "OpenRouter call was cancelled");
      }
      body = undefined;
    }
    const record = (body && typeof body === "object" ? body : {}) as Record<string, unknown>;

    // OpenRouter can answer 200 with an error body when the upstream provider failed.
    const failure = record.error as { message?: unknown; code?: unknown } | undefined;
    if (!response.ok || failure) {
      const status = response.ok ? (numberOrNull(failure?.code) ?? 502) : response.status;
      // An error text may quote the request. The key must never reach a log: it is taken
      // out first, and only then is the text cut.
      let detail = textOrNull(failure?.message) ?? "no detail";
      if (init.key) detail = detail.replaceAll(init.key, "[key]");
      detail = detail.slice(0, 300);
      throw new OpenRouterError(
        errorKind(status),
        `OpenRouter answered ${status}: ${detail}`,
        status,
      );
    }
    if (body === undefined) {
      throw new OpenRouterError("unavailable", "OpenRouter's answer was not JSON");
    }
    return record;
  }

  return {
    async chat(key, request, callOptions = {}) {
      const body = await call("/chat/completions", {
        method: "POST",
        key,
        body: request,
        timeoutMs: callOptions.timeoutMs ?? CHAT_TIMEOUT_MS,
        signal: callOptions.signal,
      });
      const choice = (
        body.choices as { message?: unknown; finish_reason?: unknown }[] | undefined
      )?.[0];
      const raw = choice?.message as Partial<ChatMessage> | undefined;
      if (!raw || typeof raw !== "object") {
        throw new OpenRouterError("unavailable", "OpenRouter's answer had no message");
      }
      const usage = (body.usage ?? {}) as Record<string, unknown>;
      const details = (usage.completion_tokens_details ?? {}) as Record<string, unknown>;
      const toolCalls = Array.isArray(raw.tool_calls) ? raw.tool_calls.filter(isToolCall) : [];
      return {
        id: textOrNull(body.id),
        model: textOrNull(body.model),
        message: {
          role: "assistant",
          content: typeof raw.content === "string" ? raw.content : null,
          ...(toolCalls.length > 0 ? { tool_calls: toolCalls } : {}),
        },
        finishReason: textOrNull(choice?.finish_reason),
        usage: {
          promptTokens: numberOrNull(usage.prompt_tokens),
          completionTokens: numberOrNull(usage.completion_tokens),
          reasoningTokens: numberOrNull(details.reasoning_tokens),
          costUsd: numberOrNull(usage.cost),
        },
      };
    },

    async keyInfo(key) {
      const body = await call("/key", { method: "GET", key, timeoutMs: LOOKUP_TIMEOUT_MS });
      const data = (body.data ?? {}) as Record<string, unknown>;
      return {
        label: textOrNull(data.label),
        limitRemainingUsd: numberOrNull(data.limit_remaining),
        isFreeTier: data.is_free_tier === true,
      };
    },

    async creditsLeftUsd(key) {
      try {
        const body = await call("/credits", { method: "GET", key, timeoutMs: LOOKUP_TIMEOUT_MS });
        const data = (body.data ?? {}) as Record<string, unknown>;
        const total = numberOrNull(data.total_credits);
        const used = numberOrNull(data.total_usage);
        return total === null || used === null ? null : total - used;
      } catch (error) {
        // Some keys may not read the account's credits. That is not a reason to fail.
        if (error instanceof OpenRouterError) return null;
        throw error;
      }
    },

    async models() {
      const body = await call("/models", { method: "GET", timeoutMs: LOOKUP_TIMEOUT_MS });
      const data = Array.isArray(body.data) ? (body.data as Record<string, unknown>[]) : [];
      return data
        .filter((model) => typeof model.id === "string")
        .map((model) => {
          const pricing = (model.pricing ?? {}) as Record<string, unknown>;
          const parameters = Array.isArray(model.supported_parameters)
            ? model.supported_parameters
            : [];
          const reasoning = (model.reasoning ?? {}) as Record<string, unknown>;
          return {
            id: model.id as string,
            name: textOrNull(model.name) ?? (model.id as string),
            contextLength: wholeOrNull(model.context_length),
            supportsTools: parameters.includes("tools"),
            reasoningMandatory: reasoning.mandatory === true,
            promptPrice: priceOrNull(pricing.prompt),
            completionPrice: priceOrNull(pricing.completion),
            reasoningPrice: priceOrNull(pricing.internal_reasoning),
          };
        });
    },
  };
}

function isToolCall(value: unknown): value is ToolCall {
  const call = value as Partial<ToolCall> | null;
  return (
    !!call &&
    typeof call.id === "string" &&
    typeof call.function?.name === "string" &&
    typeof call.function?.arguments === "string"
  );
}

let defaultClient: OpenRouterClient | undefined;

/**
 * The client of this server. `OPENROUTER_BASE_URL` points it at another server that speaks
 * the same API, for a local test against a stand-in. Leave it unset in production.
 */
export function getDefaultOpenRouterClient(): OpenRouterClient {
  defaultClient ??= createOpenRouterClient({
    baseUrl: process.env.OPENROUTER_BASE_URL?.trim() || undefined,
  });
  return defaultClient;
}
