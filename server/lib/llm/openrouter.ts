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

export type CacheControlTtl = "5m" | "1h";

export interface CacheControl {
  type: "ephemeral";
  ttl?: CacheControlTtl;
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

export interface OpenRouterProviderPreferences {
  data_collection?: "deny" | "allow";
  zdr?: boolean;
  ignore?: readonly string[];
}

/** Provider routing policy enforced on all managed OpenRouter calls (CISO-verified slug). */
export const MANAGED_PROVIDER_PREFERENCES: Readonly<OpenRouterProviderPreferences> = Object.freeze({
  data_collection: "deny",
  zdr: true,
  ignore: Object.freeze(["io-net"]),
});

export interface ChatRequest {
  model: string;
  messages: ChatMessage[];
  tools?: ToolDefinition[];
  /** Absent: the model's own default. */
  reasoning?: { effort: "none" | "low" | "medium" | "high" };
  /** OpenRouter provider routing preferences (e.g. `MANAGED_PROVIDER_PREFERENCES` for managed tiers). */
  provider?: OpenRouterProviderPreferences;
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
  /** Upstream provider reported by OpenRouter (for server-side usage logging only). */
  provider?: string | null;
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
  /** OpenRouter refused the key (401, or a 403 about the key). */
  | "invalid_key"
  /** The key is out of credit (402). */
  | "no_credit"
  /** No answer in time. */
  | "timeout"
  /**
   * The network failed, OpenRouter answered 5xx or 429, the answer could not be read, or
   * OpenRouter sent a routing or provider failure as a 4xx ("No endpoints found", an upstream
   * provider error). A 4xx that names nothing is here too: it is tried once more (LUL-119).
   */
  | "unavailable"
  /**
   * OpenRouter refused the request and will refuse it again: the model id is wrong, unknown or
   * not open to this key (`isModelProblem`), or the input was flagged by moderation.
   */
  | "rejected"
  /** Cancelled by the caller before a response arrived (for example, parent tapped Undo). */
  | "cancelled";

/** Why a call timed out: stream/header silence vs overall call cap. */
export type TimeoutReason = "idle_timeout" | "total_timeout";

/** What the answer said beyond the kind (LUL-119). Never text of the prompt or the answer. */
export interface FailureDetail {
  /** A short code, [a-z0-9_] and at most 40 characters: ours ("no_endpoints") or OpenRouter's. */
  code?: string | null;
  /** True when the same call may work a moment later. Default: only for "unavailable". */
  transient?: boolean;
  /** What `Retry-After` asked for, in milliseconds. */
  retryAfterMs?: number;
}

/** A failed OpenRouter call. The message never holds the key. */
export class OpenRouterError extends Error {
  /** A short code for the log: ours ("no_endpoints", "invalid_model") or OpenRouter's own. */
  readonly code: string | null;
  /** True when the same call may work a moment later, so one retry in the turn is worth it. */
  readonly transient: boolean;
  /** What `Retry-After` asked for, in milliseconds. Undefined when OpenRouter sent none. */
  readonly retryAfterMs: number | undefined;

  constructor(
    readonly kind: OpenRouterErrorKind,
    message: string,
    readonly status?: number,
    readonly reason?: TimeoutReason,
    detail: FailureDetail = {},
  ) {
    super(message);
    this.name = "OpenRouterError";
    this.code = detail.code ?? null;
    // A time-out has used its time; a failure without a status that is "unavailable" (the
    // network, a stream that broke) passes on its own.
    this.transient = detail.transient ?? kind === "unavailable";
    this.retryAfterMs = detail.retryAfterMs;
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

const MAX_CODE_CHARS = 40;

/** A code for the log: lower case, [a-z0-9_] only, at most 40 characters. Null when empty. */
function sanitizeCode(value: unknown, key?: string): string | null {
  if (typeof value !== "string") return null;
  // The caller's key first, whatever it looks like; then anything shaped like a key.
  const code = sanitizeFailureText(key ? value.replaceAll(key, "[key]") : value)
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "_")
    .replace(/^_+|_+$/g, "")
    .slice(0, MAX_CODE_CHARS)
    .replace(/_+$/, "");
  // Only digits is the status again ("400"): it would add nothing to "unavailable:400".
  return code && !/^\d+$/.test(code) ? code : null;
}

/** The model id is wrong. */
const INVALID_MODEL_RE = /not a valid model|invalid model/i;
/** Routing found no provider right now: the model is fine, and the next try may find one. */
const NO_ENDPOINTS_RE =
  /no endpoints? (?:found|available)|no (?:allowed |available )?(?:model )?providers? (?:are |is )?available|no available (?:model )?provider/i;
/** OpenRouter does not know the model, or no longer serves it. */
const MODEL_NOT_FOUND_RE =
  /\bmodel\b.*(?:\bnot found\b|\bdoes not exist\b|\bdoesn't exist\b|\bno longer (?:available|supported)\b|\bdeprecated\b|\bhas been (?:removed|retired)\b)|\b(?:unknown|no such) model\b/i;
/**
 * No provider of the model can do what the request needs ("No endpoints found that support
 * tool use"), or none passes the account's privacy settings ("… matching your data policy").
 * Neither passes on its own: it is the model's abilities or the parent's OpenRouter settings.
 */
const NO_CAPABLE_ENDPOINTS_RE = /no endpoints? (?:found|available) that support/i;
const DATA_POLICY_RE = /no endpoints? (?:found|available) matching your data policy/i;
/** The request is longer than the model takes. The same request is as long the next time. */
const CONTEXT_LENGTH_RE = /maximum context length|context (?:length|window) (?:is |was )?exceeded/i;
/** The model is there but not for this key, account or region. */
const NO_ACCESS_RE =
  /not allowed|no access|(?:do|does) not have access|don't have access|access denied|not permitted|restricted|not available in your (?:region|country)/i;
const MODERATION_RE = /moderation|\bflagged\b/i;

/** The codes that say the model itself is the problem: only these read "pick another model". */
const MODEL_PROBLEM_CODES: ReadonlySet<string> = new Set([
  "invalid_model",
  "model_not_found",
  "model_no_access",
  "no_tool_endpoints",
  "no_capable_endpoints",
  "data_policy",
]);

export interface FailureClass {
  kind: OpenRouterErrorKind;
  code: string | null;
  transient: boolean;
}

/**
 * What a failed answer is taken for (LUL-119), from the HTTP status and OpenRouter's error
 * object: `error.code`, `error.message` and which keys `error.metadata` has. Nothing else is
 * read, and the message is only matched, never kept.
 *
 * - Passing ("unavailable", tried once more): 429, 5xx, "No endpoints found" or no provider
 *   available, an upstream provider error (`metadata.provider_name` / `metadata.raw`) on any
 *   status, and a 4xx that names nothing (unsure: one more try, then the calm line).
 *   408 stays "timeout" and is tried once more as well.
 * - Lasting: 401 and a 403 about the key ("invalid_key"), 402 ("no_credit"), and "rejected":
 *   an invalid, unknown or closed model, a model none of whose providers can serve the request
 *   ("No endpoints found that support …", "… matching your data policy"): these read "pick
 *   another model" (`isModelProblem`). Also "rejected", with the calm line: a request over the
 *   model's context (trying again cannot help) and a 403 moderation refusal (about this
 *   message). Any other 400 that does not clearly name the model is passing.
 */
export function classifyFailure(status: number, error: unknown, key?: string): FailureClass {
  const record = (error && typeof error === "object" ? error : {}) as {
    code?: unknown;
    message?: unknown;
    metadata?: unknown;
  };
  const message = typeof error === "string" ? error : (textOrNull(record.message) ?? "");
  const metadata = (
    record.metadata && typeof record.metadata === "object" ? record.metadata : {}
  ) as Record<string, unknown>;
  const fromProvider = "provider_name" in metadata || "raw" in metadata;
  const moderated = "reasons" in metadata || "flagged_input" in metadata;
  // OpenRouter's own code when it is a word ("server_error"); a number is the status again.
  const named = sanitizeCode(record.code, key);
  const lasting = (kind: OpenRouterErrorKind, code: string | null): FailureClass => ({
    kind,
    code: code ?? named,
    transient: false,
  });
  const passing = (code: string | null, kind: OpenRouterErrorKind = "unavailable"): FailureClass => ({
    kind,
    code: code ?? named,
    transient: true,
  });

  if (status === 401) return lasting("invalid_key", null);
  if (status === 402) return lasting("no_credit", null);
  if (status === 408) return passing(null, "timeout");
  if (status === 429) return passing(null);
  // Before the plain "No endpoints found": these two name why, and the why does not pass.
  if (NO_CAPABLE_ENDPOINTS_RE.test(message)) {
    return lasting("rejected", /\btools?\b/i.test(message) ? "no_tool_endpoints" : "no_capable_endpoints");
  }
  if (DATA_POLICY_RE.test(message)) return lasting("rejected", "data_policy");
  const noEndpoints = NO_ENDPOINTS_RE.test(message);
  if (status >= 500 || status < 400) {
    return passing(noEndpoints ? "no_endpoints" : fromProvider ? "provider_error" : null);
  }

  // Another 4xx. What the message names decides; the order matters.
  if (status === 403 && (moderated || MODERATION_RE.test(message))) {
    return lasting("rejected", "moderation");
  }
  if (INVALID_MODEL_RE.test(message)) return lasting("rejected", "invalid_model");
  if (noEndpoints) return passing("no_endpoints");
  if (MODEL_NOT_FOUND_RE.test(message)) return lasting("rejected", "model_not_found");
  // Lasting, but not the model id: no retry and no backoff, and the calm line.
  if (CONTEXT_LENGTH_RE.test(message)) return lasting("rejected", "context_length");
  if (status === 403) {
    // A 403 that names the model is about the model; any other 403 is about the key.
    return /\bmodel\b/i.test(message) && NO_ACCESS_RE.test(message)
      ? lasting("rejected", "model_no_access")
      : lasting("invalid_key", null);
  }
  if (/\bmodel\b/i.test(message) && NO_ACCESS_RE.test(message)) {
    return lasting("rejected", "model_no_access");
  }
  if (fromProvider) return passing("provider_error");
  // Unsure: tried once more, and the calm line if it fails again. Never "pick another model".
  return passing(null);
}

/**
 * True when the failure says the model is the problem (its id, who may use it, or what its
 * providers can do under the account's settings): the parent should pick another one.
 */
export function isModelProblem(error: OpenRouterError): boolean {
  return error.kind === "rejected" && error.code !== null && MODEL_PROBLEM_CODES.has(error.code);
}

/**
 * The `llm_call.outcome` of a failed call: the kind, then the HTTP status and the code when
 * there are any ("unavailable:429", "rejected:400:invalid_model"). A failure without a status
 * keeps the plain kind ("timeout", "unavailable", "cancelled"). Never message text.
 */
export function failureOutcome(error: OpenRouterError): string {
  if (error.status === undefined) return error.kind;
  const code = sanitizeCode(error.code);
  return code ? `${error.kind}:${error.status}:${code}` : `${error.kind}:${error.status}`;
}

/** The kind an outcome starts with: "ok", or a failure kind without its status and code. */
export function outcomeKind(outcome: string | null | undefined): string {
  if (!outcome) return "ok";
  const colon = outcome.indexOf(":");
  return colon === -1 ? outcome : outcome.slice(0, colon);
}

/** The wait before the one retry of a passing failure: a short, jittered while. */
export const TRANSIENT_RETRY_MIN_MS = 300;
export const TRANSIENT_RETRY_MAX_MS = 900;
/** A longer `Retry-After` than this is not waited for: the turn fails calmly instead. */
export const RETRY_AFTER_CAP_MS = 10_000;
/** What must be left of the turn's time after the wait, for the second call to be worth it. */
export const TRANSIENT_RETRY_MIN_BUDGET_MS = 10_000;

/**
 * How long to wait before trying a failed call once more, or null for no retry: the failure
 * is lasting, `Retry-After` is over the cap, or too little of the turn's time would be left.
 */
export function transientRetryDelayMs(
  error: OpenRouterError,
  remainingMs: number,
  random: () => number = Math.random,
): number | null {
  if (!error.transient || error.kind === "cancelled") return null;
  const jitter = Math.round(
    TRANSIENT_RETRY_MIN_MS + random() * (TRANSIENT_RETRY_MAX_MS - TRANSIENT_RETRY_MIN_MS),
  );
  const asked = error.retryAfterMs ?? 0;
  if (asked > RETRY_AFTER_CAP_MS) return null;
  const delay = Math.max(jitter, asked);
  return remainingMs - delay >= TRANSIENT_RETRY_MIN_BUDGET_MS ? delay : null;
}

/** `Retry-After` in milliseconds: seconds or an HTTP date. Undefined when absent or unreadable. */
function parseRetryAfterMs(value: string | null | undefined): number | undefined {
  const text = value?.trim();
  if (!text) return undefined;
  if (/^\d+(\.\d+)?$/.test(text)) return Math.round(Number(text) * 1000);
  const at = Date.parse(text);
  return Number.isFinite(at) ? Math.max(0, at - Date.now()) : undefined;
}

/** Waits `ms`, or less when `signal` aborts. Never rejects. */
export function waitFor(ms: number, signal?: AbortSignal): Promise<void> {
  return new Promise((resolve) => {
    if (signal?.aborted) return resolve();
    const done = () => {
      clearTimeout(timer);
      signal?.removeEventListener("abort", done);
      resolve();
    };
    const timer = setTimeout(done, ms);
    signal?.addEventListener("abort", done, { once: true });
  });
}

function isTimeout(error: unknown): boolean {
  const name = (error as { name?: unknown } | null)?.name;
  return name === "TimeoutError" || name === "AbortError";
}

const numberOrNull = (value: unknown): number | null =>
  typeof value === "number" && Number.isFinite(value) ? value : null;
const textOrNull = (value: unknown): string | null => (typeof value === "string" ? value : null);
const nonEmptyTrimmedOrNull = (value: unknown): string | null => {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed.length > 0 ? trimmed : null;
};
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

function isHtmlTagNameBoundary(ch: string | undefined): boolean {
  return (
    ch === ">" ||
    ch === "/" ||
    ch === " " ||
    ch === "\t" ||
    ch === "\n" ||
    ch === "\r" ||
    ch === "\f"
  );
}

function matchRawTextTagBlock(
  raw: string,
  lower: string,
  start: number,
  tag: "style" | "script",
): number {
  const openPrefix = `<${tag}`;
  if (!lower.startsWith(openPrefix, start)) return -1;
  const afterName = start + openPrefix.length;
  if (!isHtmlTagNameBoundary(lower[afterName])) return -1;

  const openEnd = raw.indexOf(">", afterName);
  if (openEnd === -1) return -1;

  const closePrefix = `</${tag}`;
  let searchFrom = openEnd + 1;
  while (searchFrom < lower.length) {
    const closeStart = lower.indexOf(closePrefix, searchFrom);
    if (closeStart === -1) return -1;
    const afterCloseName = closeStart + closePrefix.length;
    if (isHtmlTagNameBoundary(lower[afterCloseName])) {
      const closeEnd = raw.indexOf(">", afterCloseName);
      return closeEnd === -1 ? -1 : closeEnd + 1;
    }
    searchFrom = afterCloseName;
  }
  return -1;
}

function toAsciiLowerCase(input: string): string {
  let out = "";
  for (let i = 0; i < input.length; i += 1) {
    const code = input.charCodeAt(i);
    out += code >= 65 && code <= 90 ? String.fromCharCode(code + 32) : input[i];
  }
  return out;
}

function stripRawTextTagBlocksOnce(input: string): string {
  const lower = toAsciiLowerCase(input);
  let out = "";
  let i = 0;
  let changed = false;

  while (i < input.length) {
    if (input[i] === "<") {
      const styleEnd = matchRawTextTagBlock(input, lower, i, "style");
      const blockEnd =
        styleEnd !== -1 ? styleEnd : matchRawTextTagBlock(input, lower, i, "script");
      if (blockEnd !== -1) {
        const lastLt = out.lastIndexOf("<");
        const lastGt = out.lastIndexOf(">");
        out += lastLt > lastGt ? "" : " ";
        i = blockEnd;
        changed = true;
        continue;
      }
    }
    out += input[i];
    i += 1;
  }
  return changed ? out : input;
}

function stripInnermostTagsOnce(input: string): string {
  let out = "";
  let i = 0;
  let changed = false;

  while (i < input.length) {
    if (input[i] === "<") {
      let j = i + 1;
      while (j < input.length && input[j] !== ">" && input[j] !== "<") {
        j += 1;
      }
      if (j > i + 1 && j < input.length && input[j] === ">") {
        const lastLt = out.lastIndexOf("<");
        const lastGt = out.lastIndexOf(">");
        out += lastLt > lastGt ? "" : " ";
        i = j + 1;
        changed = true;
        continue;
      }
    }
    out += input[i];
    i += 1;
  }
  return changed ? out : input;
}

function stripHtmlErrorText(raw: string): string {
  let current = raw;
  for (;;) {
    const afterBlocks = stripRawTextTagBlocksOnce(current);
    if (afterBlocks !== current) {
      current = afterBlocks;
      continue;
    }
    const afterTags = stripInnermostTagsOnce(current);
    if (afterTags !== current) {
      current = afterTags;
      continue;
    }
    return current.replace(/\s+/g, " ").trim();
  }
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
    const stripped = stripHtmlErrorText(fallback.rawText);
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
  failure?: unknown,
  retryAfterMs?: number,
): OpenRouterError {
  // An error text may quote the request. The key must never reach a log: it is taken
  // out first, and only then is the text cut.
  let detail = textOrNull(rawMessage) ?? "no detail";
  if (key) detail = detail.replaceAll(key, "[key]");
  detail = sanitizeFailureText(detail) || "no detail";
  detail = detail.slice(0, 300);
  const { kind, code, transient } = classifyFailure(status, failure, key);
  return new OpenRouterError(kind, `OpenRouter answered ${status}: ${detail}`, status, undefined, {
    code,
    transient,
    ...(retryAfterMs === undefined ? {} : { retryAfterMs }),
  });
}

/** The status of an error object in a 200 answer or a stream: its numeric code, or 502. */
function embeddedStatus(failure: unknown): number {
  const code =
    failure && typeof failure === "object" ? numberOrNull((failure as { code?: unknown }).code) : null;
  return code !== null && Number.isInteger(code) && code >= 400 && code <= 599 ? code : 502;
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
    provider: nonEmptyTrimmedOrNull(body.provider),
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
      const status = response.ok ? embeddedStatus(failure) : response.status;
      const detail = extractErrorDetail(failure, {
        recordMessage: record.message,
        rawText,
        statusText: response.statusText,
      });
      throw redactedFailureError(
        status,
        detail,
        key,
        failure,
        parseRetryAfterMs(response.headers?.get("retry-after")),
      );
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
    let provider: string | null = null;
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
        throw redactedFailureError(
          embeddedStatus(topError),
          extractErrorDetail(topError),
          key,
          topError,
        );
      }

      if (id === null) id = textOrNull(chunk.id);
      if (model === null) model = textOrNull(chunk.model);
      const chunkProvider = nonEmptyTrimmedOrNull(chunk.provider);
      if (chunkProvider !== null) provider = chunkProvider;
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
        throw redactedFailureError(
          embeddedStatus(choiceError),
          extractErrorDetail(choiceError),
          key,
          choiceError,
        );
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
      provider,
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
