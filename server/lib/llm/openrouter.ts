/**
 * The one place that talks to OpenRouter (spec 5.2).
 *
 * Every call takes the family's key as an argument. The key goes into the Authorization header
 * and nowhere else: errors and logs from this file never hold it.
 */

export const OPENROUTER_BASE_URL = "https://openrouter.ai/api/v1";
/** Overall turn/call cap (fits inside route maxDuration = 120 s with safety margin). */
export const CHAT_TIMEOUT_MS = 90_000;
/** Abort a streamed model call if no bytes arrive from OpenRouter for this long. */
export const STREAM_IDLE_TIMEOUT_MS = 20_000;
/** Overall cap for background conversation compaction calls. */
export const COMPACT_TIMEOUT_MS = 60_000;
/** Key, credit and model list calls are small; do not let them hold a request for long. */
const LOOKUP_TIMEOUT_MS = 8_000;
/**
 * When a streamed step offers tools, briefly hold the opening words before releasing them to
 * `onTextDelta` so short split-packet preambles ("Let me check.") followed by a tool call
 * never flash and reset. Releases as soon as this grace window passes, enough text accumulates,
 * or the stream ends cleanly.
 */
const TOOL_STEP_TEXT_HOLD_MS = 200;
const TOOL_STEP_TEXT_HOLD_CHARS = 48;

export type ChatRole = "system" | "user" | "assistant" | "tool";

export interface ToolCall {
  id: string;
  type: "function";
  function: { name: string; arguments: string };
}

export interface CacheControl {
  type: "ephemeral";
}

export interface TextContentPart {
  type: "text";
  text: string;
  cache_control?: CacheControl;
}

export type ChatMessageContent = string | TextContentPart[] | null;

/** A message in the OpenAI chat format, which OpenRouter speaks. */
export interface ChatMessage {
  role: ChatRole;
  content: ChatMessageContent;
  tool_calls?: ToolCall[];
  tool_call_id?: string;
}

/** An assistant reply returned by OpenRouter (`content` is always plain text or null). */
export interface AssistantChatMessage extends ChatMessage {
  role: "assistant";
  content: string | null;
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
  /** OpenRouter provider routing preferences (e.g. `{ data_collection: "deny" }` for managed tiers). */
  provider?: { data_collection?: "deny" | "allow" };
}

export interface ChatUsage {
  promptTokens: number | null;
  completionTokens: number | null;
  reasoningTokens: number | null;
  /** Prompt tokens served from the provider's prompt cache. Null when unreported. */
  cachedTokens: number | null;
  /** Prompt tokens written into the provider's prompt cache. Null when unreported. */
  cacheWriteTokens: number | null;
  /** What OpenRouter charged for this call, in USD. Null when the answer had no cost. */
  costUsd: number | null;
}

export interface ChatResult {
  /** OpenRouter's generation id, to look the call up later. */
  id: string | null;
  model: string | null;
  message: AssistantChatMessage;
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

/** Why a call timed out: stream/header silence vs overall call cap. */
export type TimeoutReason = "idle_timeout" | "total_timeout";

/** A failed OpenRouter call. The message never holds the key. */
export class OpenRouterError extends Error {
  constructor(
    readonly kind: OpenRouterErrorKind,
    message: string,
    readonly status?: number,
    readonly reason?: TimeoutReason,
  ) {
    super(message);
    this.name = "OpenRouterError";
  }
}

export interface ToolCallDelta {
  index: number;
  name?: string;
  argumentsDelta?: string;
}

export interface ChatStreamCallbacks {
  /** A parent-facing content delta (`choices[0].delta.content`). Never reasoning text. */
  onTextDelta?: (text: string) => void;
  /** Fired once when the first tool-call delta arrives in this completion. */
  onToolCallStart?: () => void;
  /** Fired as tool-call deltas arrive (with the tool name once known and new arguments text). */
  onToolCallDelta?: (delta: ToolCallDelta) => void;
}

export interface ChatCallOptions {
  /** Overall cap for the call in milliseconds (default `CHAT_TIMEOUT_MS`). */
  timeoutMs?: number;
  /**
   * Idle timeout in milliseconds (default `STREAM_IDLE_TIMEOUT_MS`): abort if no bytes arrive
   * for this long, while resetting whenever OpenRouter sends data or keepalive comments.
   */
  idleTimeoutMs?: number;
  signal?: AbortSignal;
  /**
   * Optional callbacks invoked as SSE chunks arrive. Every chat call streams (`stream: true`)
   * so slow-but-progressing responses stay alive under the idle timeout even without callbacks.
   */
  stream?: ChatStreamCallbacks;
}

export interface OpenRouterClient {
  /** One chat completion. Throws `OpenRouterError`. */
  chat(key: string, request: ChatRequest, options?: ChatCallOptions): Promise<ChatResult>;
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

const MAX_FAILURE_DETAIL_CHARS = 160;

/** Collapses whitespace and strips API keys / bearer tokens from upstream error text. */
function sanitizeFailureText(text: string): string {
  return text
    .replace(/\bsk-or-(?:v\d+-)?[A-Za-z0-9_-]{6,}\b/gi, "[key]")
    .replace(/\bsk-[A-Za-z0-9_-]{16,}\b/g, "[key]")
    .replace(/\bBearer\s+[A-Za-z0-9._~+/=-]{6,}/gi, "Bearer [redacted]")
    .replace(/\b(api[_-]?key\s*[=:]\s*)[^\s,;'"&]+/gi, "$1[redacted]")
    .replace(/\s+/g, " ")
    .trim();
}

/**
 * Formats an `OpenRouterError` for `llm_call.validation` and server logs.
 *
 * - Preserves `error.reason` (`"idle_timeout"` / `"total_timeout"`) verbatim so iOS Settings ->
 *   Debug keeps showing `"timeout · idle"` / `"timeout · total"`.
 * - For HTTP and transport failures, returns a concise single-line sanitized summary (at most
 *   160 chars) combining `http <status>` (when present) and the error reason with any secrets
 *   removed.
 */
export function formatFailureDetail(error: OpenRouterError): string | null {
  if (error.reason) return error.reason;
  if (error.kind === "cancelled") return "cancelled";

  let detail = error.message ?? "";
  if (error.status !== undefined) {
    const prefix = new RegExp(`^OpenRouter answered ${error.status}:\\s*`, "i");
    detail = detail.replace(prefix, "");
  }
  detail = sanitizeFailureText(detail);
  if (detail.toLowerCase() === "no detail") detail = "";

  const combined =
    error.status !== undefined
      ? detail
        ? `http ${error.status}: ${detail}`
        : `http ${error.status}`
      : detail;
  if (!combined) return null;
  if (combined.length > MAX_FAILURE_DETAIL_CHARS) {
    return `${combined.slice(0, MAX_FAILURE_DETAIL_CHARS - 1).trimEnd()}…`;
  }
  return combined;
}

function extractRawErrorText(raw: string): string {
  const trimmed = raw.trim();
  if (!trimmed) return "";
  if (trimmed.startsWith("{")) {
    try {
      const parsed = JSON.parse(trimmed) as {
        error?: { message?: unknown } | string;
        message?: unknown;
      };
      const nested =
        typeof parsed?.error === "string"
          ? parsed.error
          : (textOrNull(parsed?.error?.message) ?? textOrNull(parsed?.message));
      if (nested && nested.trim()) return nested.trim();
    } catch {
      // Fall through to plain text.
    }
  }
  return trimmed;
}

function extractErrorDetail(
  failure: unknown,
  fallback?: { recordMessage?: unknown; rawText?: string; statusText?: string },
): string | null {
  if (typeof failure === "string" && failure.trim()) return failure.trim();
  if (failure && typeof failure === "object") {
    const obj = failure as {
      message?: unknown;
      metadata?: unknown;
    };
    const msg = textOrNull(obj.message)?.trim() ?? "";
    const metadata =
      obj.metadata && typeof obj.metadata === "object"
        ? (obj.metadata as { raw?: unknown; provider_name?: unknown })
        : undefined;
    const provider = textOrNull(metadata?.provider_name)?.trim() ?? "";
    const rawText = textOrNull(metadata?.raw);
    const rawMsg = rawText ? extractRawErrorText(rawText) : "";
    if (msg && rawMsg && !msg.toLowerCase().includes(rawMsg.toLowerCase().slice(0, 40))) {
      return `${msg} (${provider ? `${provider}: ` : ""}${rawMsg})`;
    }
    if (msg) {
      return provider && msg === "Provider returned error" ? `${msg} (${provider})` : msg;
    }
    if (rawMsg) return provider ? `${provider}: ${rawMsg}` : rawMsg;
  }
  const topMsg = textOrNull(fallback?.recordMessage)?.trim();
  if (topMsg) return topMsg;
  if (fallback?.rawText) {
    const stripped = fallback.rawText
      .replace(/<style\b[^>]*>[\s\S]*?<\/style>/gi, " ")
      .replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, " ")
      .replace(/<[^>]+>/g, " ")
      .replace(/\s+/g, " ")
      .trim();
    if (stripped) return stripped;
  }
  const statusText = fallback?.statusText?.trim();
  return statusText || null;
}

function extractNetworkCause(error: unknown): string | null {
  if (!error || typeof error !== "object") return null;
  const err = error as {
    code?: unknown;
    message?: unknown;
    cause?: { code?: unknown; message?: unknown };
  };
  const code = textOrNull(err.cause?.code) ?? textOrNull(err.code);
  if (code) return sanitizeFailureText(code).slice(0, 80);
  const message = textOrNull(err.cause?.message) ?? textOrNull(err.message);
  if (!message) return null;
  const cleaned = sanitizeFailureText(message);
  return cleaned ? cleaned.slice(0, 100) : null;
}

function redactedFailureError(
  status: number,
  rawMessage: unknown,
  key: string | undefined,
): OpenRouterError {
  // An error text may quote the request. The key must never reach a log: it is taken
  // out first, and only then is the text cut.
  let detail = textOrNull(rawMessage) ?? "no detail";
  if (key) detail = detail.replaceAll(key, "[key]");
  detail = sanitizeFailureText(detail) || "no detail";
  detail = detail.slice(0, 300);
  return new OpenRouterError(errorKind(status), `OpenRouter answered ${status}: ${detail}`, status);
}

function parseUsage(raw: unknown): ChatUsage {
  const usage = (raw && typeof raw === "object" ? raw : {}) as Record<string, unknown>;
  const promptDetails = (usage.prompt_tokens_details ?? {}) as Record<string, unknown>;
  const completionDetails = (usage.completion_tokens_details ?? {}) as Record<string, unknown>;
  return {
    promptTokens: numberOrNull(usage.prompt_tokens),
    completionTokens: numberOrNull(usage.completion_tokens),
    reasoningTokens: numberOrNull(completionDetails.reasoning_tokens),
    cachedTokens:
      numberOrNull(promptDetails.cached_tokens) ?? numberOrNull(usage.cache_read_input_tokens),
    cacheWriteTokens:
      numberOrNull(promptDetails.cache_write_tokens) ??
      numberOrNull(usage.cache_creation_input_tokens),
    costUsd: numberOrNull(usage.cost),
  };
}

function parseChatBody(body: Record<string, unknown>): ChatResult {
  const choice = (
    body.choices as { message?: unknown; finish_reason?: unknown }[] | undefined
  )?.[0];
  const raw = choice?.message as Partial<ChatMessage> | undefined;
  if (!raw || typeof raw !== "object") {
    throw new OpenRouterError("unavailable", "OpenRouter's answer had no message");
  }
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
    usage: parseUsage(body.usage),
  };
}

interface TimeoutBudget {
  readonly signal: AbortSignal;
  readonly reason: TimeoutReason | undefined;
  readonly timedOut: boolean;
  touch(): void;
  cleanup(): void;
}

/**
 * Combines an overall cap (`totalMs`), an optional idle timer (`idleMs`, reset via `touch()`
 * whenever bytes arrive), and an optional caller `AbortSignal`. Uses `setTimeout` rather than
 * `AbortSignal.timeout` so timers are released promptly and testable with fake timers.
 */
function createTimeoutBudget(
  totalMs: number,
  idleMs: number | undefined,
  callerSignal: AbortSignal | undefined,
): TimeoutBudget {
  const controller = new AbortController();
  const safeTotalMs = Math.max(1, Math.round(totalMs));
  const safeIdleMs =
    idleMs !== undefined && idleMs > 0 && idleMs < safeTotalMs ? Math.max(1, Math.round(idleMs)) : undefined;

  let reason: TimeoutReason | undefined;
  let totalTimer: ReturnType<typeof setTimeout> | undefined;
  let idleTimer: ReturnType<typeof setTimeout> | undefined;
  let cleaned = false;

  const clearTimers = () => {
    if (totalTimer !== undefined) {
      clearTimeout(totalTimer);
      totalTimer = undefined;
    }
    if (idleTimer !== undefined) {
      clearTimeout(idleTimer);
      idleTimer = undefined;
    }
  };

  const onCallerAbort = () => {
    clearTimers();
    controller.abort(callerSignal?.reason ?? new DOMException("Aborted", "AbortError"));
  };
  if (callerSignal) {
    if (callerSignal.aborted) onCallerAbort();
    else callerSignal.addEventListener("abort", onCallerAbort, { once: true });
  }

  const armIdle = () => {
    if (cleaned || safeIdleMs === undefined || controller.signal.aborted) return;
    if (idleTimer !== undefined) clearTimeout(idleTimer);
    idleTimer = setTimeout(() => {
      idleTimer = undefined;
      if (cleaned || controller.signal.aborted) return;
      reason = "idle_timeout";
      clearTimers();
      controller.abort(new DOMException("OpenRouter idle timeout", "TimeoutError"));
    }, safeIdleMs);
  };

  if (!controller.signal.aborted) {
    totalTimer = setTimeout(() => {
      totalTimer = undefined;
      if (cleaned || controller.signal.aborted) return;
      reason = "total_timeout";
      clearTimers();
      controller.abort(new DOMException("OpenRouter total timeout", "TimeoutError"));
    }, safeTotalMs);
    armIdle();
  }

  return {
    signal: controller.signal,
    get reason() {
      return reason;
    },
    get timedOut() {
      return reason !== undefined;
    },
    touch() {
      armIdle();
    },
    cleanup() {
      if (cleaned) return;
      cleaned = true;
      clearTimers();
      callerSignal?.removeEventListener("abort", onCallerAbort);
    },
  };
}

function timeoutError(
  reason: TimeoutReason | undefined,
  totalMs: number,
  idleMs: number | undefined,
): OpenRouterError {
  const effective: TimeoutReason = reason ?? "total_timeout";
  if (effective === "idle_timeout") {
    return new OpenRouterError(
      "timeout",
      `OpenRouter sent no data for ${idleMs ?? totalMs} ms`,
      undefined,
      "idle_timeout",
    );
  }
  return new OpenRouterError(
    "timeout",
    `OpenRouter did not answer in ${totalMs} ms`,
    undefined,
    "total_timeout",
  );
}

export function createOpenRouterClient(options: OpenRouterOptions = {}): OpenRouterClient {
  const doFetch: FetchLike = options.fetch ?? ((input, init) => fetch(input, init));
  const baseUrl = options.baseUrl ?? OPENROUTER_BASE_URL;
  const appUrl = options.appUrl ?? "https://lull.family";
  const appTitle = options.appTitle ?? "Lull";

  async function sendRequest(
    path: string,
    init: {
      method: "GET" | "POST";
      key?: string;
      body?: unknown;
      accept?: string;
      timeoutMs: number;
      idleTimeoutMs?: number;
      signal?: AbortSignal;
    },
  ): Promise<{ response: Response; budget: TimeoutBudget }> {
    if (init.signal?.aborted) {
      throw new OpenRouterError("cancelled", "OpenRouter call was cancelled");
    }
    const headers: Record<string, string> = { "http-referer": appUrl, "x-title": appTitle };
    if (init.key !== undefined) headers.authorization = `Bearer ${init.key}`;
    if (init.body !== undefined) headers["content-type"] = "application/json";
    if (init.accept !== undefined) headers.accept = init.accept;

    const budget = createTimeoutBudget(init.timeoutMs, init.idleTimeoutMs, init.signal);
    let response: Response;
    try {
      response = await doFetch(`${baseUrl}${path}`, {
        method: init.method,
        headers,
        body: init.body === undefined ? undefined : JSON.stringify(init.body),
        signal: budget.signal,
      });
    } catch (error) {
      const timedOutReason = budget.reason;
      budget.cleanup();
      if (init.signal?.aborted) {
        throw new OpenRouterError("cancelled", "OpenRouter call was cancelled");
      }
      if (timedOutReason || isTimeout(error)) {
        throw timeoutError(timedOutReason, init.timeoutMs, init.idleTimeoutMs);
      }
      const netCause = extractNetworkCause(error);
      throw new OpenRouterError(
        "unavailable",
        netCause ? `OpenRouter could not be reached (${netCause})` : "OpenRouter could not be reached",
      );
    }
    budget.touch();
    return { response, budget };
  }

  async function readJsonRecord(
    response: Response,
    key: string | undefined,
    callerSignal: AbortSignal | undefined,
    budget: TimeoutBudget,
    timeoutMs: number,
    idleTimeoutMs?: number,
  ): Promise<Record<string, unknown>> {
    let body: unknown;
    let rawText: string | undefined;
    try {
      if (typeof response.text === "function") {
        rawText = await response.text();
        try {
          body = rawText.trim() ? JSON.parse(rawText) : undefined;
        } catch {
          body = undefined;
        }
      } else {
        body = await response.json();
      }
    } catch (error) {
      if (callerSignal?.aborted) {
        throw new OpenRouterError("cancelled", "OpenRouter call was cancelled");
      }
      if (budget.timedOut || isTimeout(error)) {
        throw timeoutError(budget.reason, timeoutMs, idleTimeoutMs);
      }
      body = undefined;
    }
    const record = (body && typeof body === "object" ? body : {}) as Record<string, unknown>;

    // OpenRouter can answer 200 with an error body when the upstream provider failed.
    const failure = record.error as { message?: unknown; code?: unknown; metadata?: unknown } | string | undefined;
    if (!response.ok || failure) {
      const failureCode =
        failure && typeof failure === "object" ? numberOrNull(failure.code) : null;
      const status = response.ok ? (failureCode ?? 502) : response.status;
      const detail = extractErrorDetail(failure, {
        recordMessage: record.message,
        rawText,
        statusText: response.statusText,
      });
      throw redactedFailureError(status, detail, key);
    }
    if (body === undefined) {
      throw new OpenRouterError("unavailable", "OpenRouter's answer was not JSON");
    }
    return record;
  }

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
    const { response, budget } = await sendRequest(path, init);
    try {
      return await readJsonRecord(response, init.key, init.signal, budget, init.timeoutMs);
    } finally {
      budget.cleanup();
    }
  }

  /** Reads an OpenRouter SSE chat completion stream and reassembles `ChatResult`. */
  async function readChatStream(
    response: Response,
    key: string,
    callbacks: ChatStreamCallbacks,
    timeoutMs: number,
    idleTimeoutMs: number | undefined,
    budget: TimeoutBudget,
    callerSignal: AbortSignal | undefined,
    holdOpeningText: boolean,
  ): Promise<ChatResult> {
    if (!response.body) {
      throw new OpenRouterError("unavailable", "OpenRouter's stream had no body");
    }
    const reader = response.body.getReader();
    const decoder = new TextDecoder("utf-8");

    let id: string | null = null;
    let model: string | null = null;
    let finishReason: string | null = null;
    let content: string | null = null;
    let sawChoice = false;
    let sawToolCall = false;
    let usage: ChatUsage = {
      promptTokens: null,
      completionTokens: null,
      reasoningTokens: null,
      cachedTokens: null,
      cacheWriteTokens: null,
      costUsd: null,
    };
    const toolMap = new Map<number, { id: string; name: string; arguments: string }>();

    let lineBuf = "";
    let dataLines: string[] = [];
    let pendingTextDeltas: string[] = [];
    let pendingTextChars = 0;
    let textReleased = !holdOpeningText;
    let holdTimer: ReturnType<typeof setTimeout> | undefined;
    let streamDone = false;

    const clearHoldTimer = () => {
      if (holdTimer !== undefined) {
        clearTimeout(holdTimer);
        holdTimer = undefined;
      }
    };

    const onAbort = () => {
      clearHoldTimer();
      void reader.cancel().catch(() => undefined);
    };
    budget.signal.addEventListener("abort", onAbort, { once: true });

    const flushPendingText = (force = false) => {
      if (sawToolCall) {
        clearHoldTimer();
        pendingTextDeltas = [];
        pendingTextChars = 0;
        return;
      }
      if (!force && !textReleased) {
        if (pendingTextChars >= TOOL_STEP_TEXT_HOLD_CHARS) {
          textReleased = true;
          clearHoldTimer();
        } else {
          if (pendingTextDeltas.length > 0 && holdTimer === undefined) {
            holdTimer = setTimeout(() => {
              holdTimer = undefined;
              if (sawToolCall || streamDone) return;
              textReleased = true;
              flushPendingText(true);
            }, TOOL_STEP_TEXT_HOLD_MS);
          }
          return;
        }
      }
      if (force) {
        textReleased = true;
        clearHoldTimer();
      }
      if (pendingTextDeltas.length === 0) return;
      const batch = pendingTextDeltas;
      pendingTextDeltas = [];
      pendingTextChars = 0;
      for (const text of batch) callbacks.onTextDelta?.(text);
    };

    const handlePayload = (rawPayload: string) => {
      const payload = rawPayload.trim();
      if (payload === "") return;
      if (payload === "[DONE]") {
        streamDone = true;
        return;
      }
      let parsed: unknown;
      try {
        parsed = JSON.parse(payload);
      } catch {
        throw new OpenRouterError("unavailable", "OpenRouter sent malformed SSE data");
      }
      if (!parsed || typeof parsed !== "object") return;
      const chunk = parsed as Record<string, unknown>;

      const topError = chunk.error as
        | { message?: unknown; code?: unknown; metadata?: unknown }
        | string
        | undefined;
      if (topError) {
        const status =
          (typeof topError === "object" ? numberOrNull(topError.code) : null) ?? 502;
        throw redactedFailureError(status, extractErrorDetail(topError), key);
      }

      if (id === null) id = textOrNull(chunk.id);
      if (model === null) model = textOrNull(chunk.model);
      if (chunk.usage && typeof chunk.usage === "object") {
        usage = parseUsage(chunk.usage);
      }

      const choices = Array.isArray(chunk.choices)
        ? (chunk.choices as Record<string, unknown>[])
        : [];
      const choice = choices[0];
      if (!choice) return;
      sawChoice = true;

      const choiceError = choice.error as
        | { message?: unknown; code?: unknown; metadata?: unknown }
        | string
        | undefined;
      if (choiceError) {
        const status =
          (typeof choiceError === "object" ? numberOrNull(choiceError.code) : null) ?? 502;
        throw redactedFailureError(status, extractErrorDetail(choiceError), key);
      }

      const reason = textOrNull(choice.finish_reason);
      if (reason !== null) {
        finishReason = reason;
        if (reason === "error") {
          throw new OpenRouterError("unavailable", "OpenRouter's stream ended with an error");
        }
      }

      const delta = (choice.delta && typeof choice.delta === "object"
        ? choice.delta
        : undefined) as Record<string, unknown> | undefined;
      if (!delta) return;

      // Process tool_calls before content so a chunk carrying both holds its text without emitting.
      if (Array.isArray(delta.tool_calls) && delta.tool_calls.length > 0) {
        for (const rawTc of delta.tool_calls) {
          if (!rawTc || typeof rawTc !== "object") continue;
          const tc = rawTc as {
            index?: unknown;
            id?: unknown;
            function?: { name?: unknown; arguments?: unknown };
          };
          if (!sawToolCall) {
            sawToolCall = true;
            clearHoldTimer();
            pendingTextDeltas = [];
            pendingTextChars = 0;
            callbacks.onToolCallStart?.();
          }
          const index = typeof tc.index === "number" && Number.isInteger(tc.index) ? tc.index : 0;
          let entry = toolMap.get(index);
          if (!entry) {
            entry = { id: "", name: "", arguments: "" };
            toolMap.set(index, entry);
          }
          if (typeof tc.id === "string" && tc.id.length > 0 && entry.id === "") {
            entry.id = tc.id;
          }
          if (typeof tc.function?.name === "string") {
            entry.name += tc.function.name;
          }
          const argumentsDelta =
            typeof tc.function?.arguments === "string" ? tc.function.arguments : undefined;
          if (argumentsDelta !== undefined) {
            entry.arguments += argumentsDelta;
          }
          callbacks.onToolCallDelta?.({
            index,
            ...(entry.name ? { name: entry.name } : {}),
            ...(argumentsDelta !== undefined ? { argumentsDelta } : {}),
          });
        }
      }

      if (typeof delta.content === "string" && delta.content.length > 0) {
        content = (content ?? "") + delta.content;
        if (!sawToolCall) {
          pendingTextDeltas.push(delta.content);
          pendingTextChars += delta.content.length;
        }
      }
    };

    const flushEvent = () => {
      if (dataLines.length === 0) return;
      const joined = dataLines.join("\n");
      dataLines = [];
      handlePayload(joined);
    };

    const processLine = (rawLine: string) => {
      const line = rawLine.endsWith("\r") ? rawLine.slice(0, -1) : rawLine;
      if (line === "") {
        flushEvent();
        return;
      }
      if (line.startsWith(":")) return;
      if (line.startsWith("data:")) {
        const value = line.slice("data:".length);
        dataLines.push(value.startsWith(" ") ? value.slice(1) : value);
      }
    };

    try {
      while (!streamDone) {
        const { done, value } = await reader.read();
        if (callerSignal?.aborted) {
          throw new OpenRouterError("cancelled", "OpenRouter call was cancelled");
        }
        if (budget.timedOut) {
          throw timeoutError(budget.reason, timeoutMs, idleTimeoutMs);
        }
        if (done) break;
        if (value && value.byteLength > 0) budget.touch();
        lineBuf += decoder.decode(value, { stream: true });
        for (;;) {
          const newline = lineBuf.indexOf("\n");
          if (newline === -1) break;
          const line = lineBuf.slice(0, newline);
          lineBuf = lineBuf.slice(newline + 1);
          processLine(line);
          if (streamDone) break;
        }
        flushPendingText(streamDone);
      }
      if (!streamDone) {
        lineBuf += decoder.decode();
        if (lineBuf.length > 0) processLine(lineBuf);
        flushEvent();
      }
      flushPendingText(true);
    } catch (error) {
      if (error instanceof OpenRouterError) throw error;
      if (callerSignal?.aborted) {
        throw new OpenRouterError("cancelled", "OpenRouter call was cancelled");
      }
      if (budget.timedOut || isTimeout(error)) {
        throw timeoutError(budget.reason, timeoutMs, idleTimeoutMs);
      }
      const streamCause = extractNetworkCause(error);
      throw new OpenRouterError(
        "unavailable",
        streamCause
          ? `OpenRouter's stream could not be read (${streamCause})`
          : "OpenRouter's stream could not be read",
      );
    } finally {
      clearHoldTimer();
      pendingTextDeltas = [];
      pendingTextChars = 0;
      budget.signal.removeEventListener("abort", onAbort);
      await reader.cancel().catch(() => undefined);
    }

    if (callerSignal?.aborted) {
      throw new OpenRouterError("cancelled", "OpenRouter call was cancelled");
    }
    if (budget.timedOut) {
      throw timeoutError(budget.reason, timeoutMs, idleTimeoutMs);
    }

    const toolCalls: ToolCall[] = [...toolMap.entries()]
      .sort(([a], [b]) => a - b)
      .map(([, entry]) => ({
        id: entry.id,
        type: "function" as const,
        function: { name: entry.name, arguments: entry.arguments },
      }))
      .filter(isToolCall);

    if (!sawChoice && content === null && toolCalls.length === 0) {
      throw new OpenRouterError("unavailable", "OpenRouter's stream had no message");
    }

    return {
      id,
      model,
      message: {
        role: "assistant",
        content,
        ...(toolCalls.length > 0 ? { tool_calls: toolCalls } : {}),
      },
      finishReason,
      usage,
    };
  }

  return {
    async chat(key, request, callOptions = {}) {
      const timeoutMs = callOptions.timeoutMs ?? CHAT_TIMEOUT_MS;
      const idleTimeoutMs = callOptions.idleTimeoutMs ?? STREAM_IDLE_TIMEOUT_MS;
      const { response, budget } = await sendRequest("/chat/completions", {
        method: "POST",
        key,
        body: { ...request, stream: true },
        accept: "text/event-stream, application/json",
        timeoutMs,
        idleTimeoutMs,
        signal: callOptions.signal,
      });
      try {
        const contentType = response.headers?.get("content-type")?.toLowerCase() ?? "";
        if (response.ok && contentType.includes("text/event-stream")) {
          return await readChatStream(
            response,
            key,
            callOptions.stream ?? {},
            timeoutMs,
            idleTimeoutMs,
            budget,
            callOptions.signal,
            Boolean(callOptions.stream && request.tools && request.tools.length > 0),
          );
        }
        const body = await readJsonRecord(
          response,
          key,
          callOptions.signal,
          budget,
          timeoutMs,
          idleTimeoutMs,
        );
        return parseChatBody(body);
      } finally {
        budget.cleanup();
      }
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
