/**
 * A live run: a scenario played through the real planner against the real OpenRouter API,
 * with a real key and a real model. It shows what tests against a scripted model cannot: the
 * tool calls a model really makes, how often they need a repair, what its plans look like,
 * how long it takes and what it costs.
 *
 * Everything on the server's side is the real code: the route handlers, the planner, the
 * tool loop and the guards, on the in-process Postgres and with the scenario's own clock.
 * Only `fetch` is wrapped, to record each call and to enforce the caps on calls and cost.
 *
 * The key is used in the Authorization header and nowhere else. It is never written to a
 * file and never printed.
 *
 * Output, in the run's folder, rewritten after every step (a run that is cut off keeps what
 * it has):
 *
 * - `transcript.json`: every model call (what was sent, what came back, the server's
 *   verdict, usage, cost, latency) and every step (request, answer, what the server stored).
 * - `timeline.md`: the day as a person reads it, with each plan the model made.
 * - `summary.json`: the totals.
 */
import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";

import { and, asc, eq, gt } from "drizzle-orm";

import {
  chatMessage,
  llmCall,
  plan as planTable,
  profileFact,
  type ReasoningLevel,
} from "@/lib/db/schema";
import { messageText } from "@/lib/llm/cache";
import { DEFAULT_MODEL } from "@/lib/llm/models";
import {
  CHAT_TIMEOUT_MS,
  createOpenRouterClient,
  OPENROUTER_BASE_URL,
  OpenRouterError,
  outcomeKind,
  type ChatMessageContent,
  type ModelInfo,
} from "@/lib/llm/openrouter";
import { replan, type GradientPoint, type PlanRow } from "@/lib/planner";
import { loadContext } from "@/lib/planner/context";
import { isSafeReplacement } from "@/lib/planner/guards";
import { updateJson } from "@/lib/planner/update";
import { REASONING_LEVELS } from "@/lib/settings";
import { FULL_MANIFEST } from "@/lib/tools/schemas";

import {
  grantTestSubscription,
  request,
  setupApi,
  type ApiResponse,
  type ApiTestContext,
} from "../harness";

type FetchLike = (input: string, init: RequestInit) => Promise<Response>;

export interface LiveOptions {
  /** The OpenRouter key. Used for the calls only. */
  key: string;
  model: string;
  reasoning: ReasoningLevel;
  /** The folder the transcript, the timeline and the summary are written to. */
  outDir: string;
  /** The run sends at most this many model calls. */
  maxCalls: number;
  /** After the call that brings the cost to this many USD, no further call is sent. */
  maxUsd: number;
  /** "onboarded": the baby has the facts onboarding would have saved. "empty": none. */
  profile?: "onboarded" | "empty";
  /** Another server that speaks OpenRouter's API, for a dry run. Default: OpenRouter. */
  baseUrl?: string;
  /** Default: the real `fetch`. */
  fetch?: FetchLike;
  /** Where progress lines go. Default: standard output. */
  log?: (line: string) => void;
}

/** The run cannot start, or its settings are wrong. The message never holds the key. */
export class LiveSetupError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "LiveSetupError";
  }
}

export interface LiveScenario {
  name: string;
  /** How many steps `play` takes when nothing is cut off (skipped steps count). */
  plannedSteps: number;
  timeZone: string;
  baby: {
    name: string;
    /** What the parent chose. Left out: not chosen, and the texts say "they". */
    pronoun?: "he" | "she" | "they";
    birthDate: string;
    dueDate?: string;
    feedingTypes: string[];
    dreamFeed?: "open" | "off" | null;
  };
  /** What onboarding would have saved about this baby. */
  facts: Record<string, unknown>;
  play(run: LiveRun): Promise<void>;
}

const SERVER_DIR = path.resolve(import.meta.dirname, "../..");
const DEFAULT_MAX_CALLS = 40;

type Env = Record<string, string | undefined>;

/**
 * A live run puts a real key into its database and plays a day on its own clock. That belongs
 * in the database of this process, which is gone when the run ends, and never on a Postgres
 * server that other runs share. Call this before anything opens a database.
 */
export function refuseSharedDatabase(env: Env): void {
  if (env.TEST_DATABASE_URL?.trim()) {
    throw new LiveSetupError(
      "Unset TEST_DATABASE_URL: a live run uses its own in-process database, never a shared one.",
    );
  }
}

/**
 * The set-up of a live test: `setupApi`, after the refusal of a shared database. Every live
 * test starts with this, so none can leave the refusal out.
 */
export function setupLiveApi(env: Env = process.env): ApiTestContext {
  refuseSharedDatabase(env);
  return setupApi();
}

/**
 * How long the test of a live run may take: every call the cap allows may use the full time
 * a model call has, and five minutes are for everything else.
 */
export function liveTimeoutMs(env: Env): number {
  const calls = Number(env.LIVE_MAX_CALLS?.trim() || DEFAULT_MAX_CALLS);
  const valid = Number.isInteger(calls) && calls >= 1 && calls <= 500;
  return (valid ? calls : DEFAULT_MAX_CALLS) * CHAT_TIMEOUT_MS + 5 * 60_000;
}

/** Reads the settings of a live run from the environment. */
export function readLiveEnv(env: Env): LiveOptions {
  refuseSharedDatabase(env);
  const key = env.OPENROUTER_API_KEY?.trim();
  if (!key) {
    throw new LiveSetupError(
      "Set OPENROUTER_API_KEY to an OpenRouter key. It is read from the environment only.",
    );
  }
  const model = env.LIVE_MODEL?.trim() || DEFAULT_MODEL;
  const reasoning = (env.LIVE_REASONING?.trim() || "medium") as ReasoningLevel;
  if (!REASONING_LEVELS.includes(reasoning)) {
    throw new LiveSetupError(`LIVE_REASONING must be one of ${REASONING_LEVELS.join(", ")}.`);
  }
  const maxCalls = Number(env.LIVE_MAX_CALLS?.trim() || DEFAULT_MAX_CALLS);
  if (!Number.isInteger(maxCalls) || maxCalls < 1 || maxCalls > 500) {
    throw new LiveSetupError("LIVE_MAX_CALLS must be a whole number from 1 to 500.");
  }
  const maxUsd = Number(env.LIVE_MAX_USD?.trim() || 2);
  if (!(maxUsd > 0 && maxUsd <= 50)) {
    throw new LiveSetupError("LIVE_MAX_USD must be a number above 0 and at most 50.");
  }
  const profile = env.LIVE_PROFILE?.trim() || "onboarded";
  if (profile !== "onboarded" && profile !== "empty") {
    throw new LiveSetupError("LIVE_PROFILE must be onboarded or empty.");
  }
  const slug = `${model}-${reasoning}`.replace(/[^A-Za-z0-9.]+/g, "-");
  const baseUrl = env.LIVE_BASE_URL?.trim();
  return {
    key,
    model,
    reasoning,
    outDir: env.LIVE_OUT?.trim() || path.join(SERVER_DIR, "test-artifacts/live", slug),
    maxCalls,
    maxUsd,
    profile,
    ...(baseUrl ? { baseUrl } : {}),
  };
}

/* ---- What is recorded ---------------------------------------------------------------------- */

interface CallRecord {
  /** The number of the call in the run, from 1. */
  n: number;
  /** The number of the step that caused it. */
  step: number;
  /** The scenario's clock at the call. */
  clock: string;
  startedAt: string;
  latencyMs: number;
  request: { model: string; reasoning?: unknown; tools: string[]; messages: unknown[] };
  response?: {
    status: number;
    id: string | null;
    model: string | null;
    finishReason: string | null;
    message: unknown;
    usage: unknown;
  };
  /** Set when the call brought no usable answer. */
  error?: { kind: string; message: string };
  /** What had arrived of the answer when the call failed part of the way. */
  partialAnswer?: string;
  /** What the call counts for against the cost cap. Null only while the call is under way. */
  costUsd: number | null;
  /**
   * OpenRouter reported no cost for this call, so `costUsd` is an estimate: tokens (reported,
   * or guessed from the size of the texts) times the model's list prices.
   */
  costEstimated: boolean;
  /** What the server made of the call (its `llm_call` row). */
  server?: { outcome: string | null; validation: string | null; toolCalls: string[] };
}

interface StepRecord {
  n: number;
  kind: "request" | "server" | "deferred" | "skipped";
  clock: string;
  what: string;
  /** For a skipped step. */
  why?: string;
  request?: { method: string; path: string; body?: unknown };
  response?: { status: number; body: unknown };
  wallMs: number;
  modelCalls: number;
  /** Calls the cap refused inside this step. */
  refusedByCap: number;
  costUsd: number;
  tools: string[];
  validation: string[];
  /** A plan saved in this step. */
  plan?: { status: string; note: string | null; trigger: string; rows: PlanRow[] };
  /** What the server added to the conversation in this step. */
  thread: { kind: string; visible: boolean; content: unknown }[];
  /** The sleep in progress after this step. */
  openSleep?: { id: string; startAt: string };
  /** The `update` the app would get after this step. */
  update: any;
  observations: Record<string, unknown>;
  error?: string;
}

/** After this many failed model calls in a row the run stops. */
const FAILURES_IN_A_ROW = 3;
/** How the error of a call the cap refused starts. The server keeps it in the row's validation. */
const CAP_REFUSAL = "the live run reached its cap";

/*
 * The cost cap must hold also when OpenRouter reports no cost. Every guess below errs on the
 * dear side, so the run stops early rather than late.
 */
/** USD per token for a model the list gives no price for: above most models a family uses. */
const ASSUMED_PRICE = { prompt: 5e-6, completion: 25e-6 };
/** Requests are mostly JSON, which takes more tokens per character than prose. */
const CHARS_PER_TOKEN = 2.5;
/** The answer of a call that never came back: it may have been written, and charged. */
const ASSUMED_ANSWER_TOKENS = 1000;

/** Thrown inside `play` when a cap was reached: the run ends there, as a result. */
class CapReached extends Error {}

const usd = (value: number) => `$${value.toFixed(value < 0.1 ? 4 : 2)}`;
const usd2 = (value: number) => `$${value.toFixed(2)}`;
const seconds = (ms: number) => `${(ms / 1000).toFixed(1)} s`;
const round6 = (value: number) => Math.round(value * 1_000_000) / 1_000_000;
const numberOrNull = (value: unknown): number | null =>
  typeof value === "number" && Number.isFinite(value) ? value : null;

/**
 * Reassembles a streamed OpenRouter SSE response into the same chat-completion shape a
 * non-streaming response has, so `transcript.json` and cost estimation record the full
 * message, tool calls, finish reason and usage.
 */
function parseChatResponseBody(text: string, contentType: string | null): any {
  const isSse = contentType?.toLowerCase().includes("text/event-stream") ?? false;
  if (!isSse) {
    try {
      return JSON.parse(text);
    } catch {
      if (!text.includes("data:")) return undefined;
    }
  }
  let id: string | undefined;
  let model: string | undefined;
  let finishReason: string | null = null;
  let usage: unknown;
  let error: unknown;
  let sawChoice = false;
  let content = "";
  let reasoning = "";
  const toolCalls = new Map<
    number,
    { id: string; type: string; function: { name: string; arguments: string } }
  >();

  for (const rawLine of text.split(/\r?\n/)) {
    if (!rawLine.startsWith("data:")) continue;
    const payload = rawLine.slice(5).trim();
    if (!payload || payload === "[DONE]") continue;
    let chunk: any;
    try {
      chunk = JSON.parse(payload);
    } catch {
      continue;
    }
    // "data: null" and the like: JSON, but nothing to read.
    if (!chunk || typeof chunk !== "object") continue;
    if (typeof chunk.id === "string") id = chunk.id;
    if (typeof chunk.model === "string") model = chunk.model;
    if (chunk.usage !== undefined) usage = chunk.usage;
    if (chunk.error !== undefined) error = chunk.error;
    const choice = chunk.choices?.[0];
    if (!choice) continue;
    sawChoice = true;
    if (typeof choice.finish_reason === "string") finishReason = choice.finish_reason;
    const delta = choice.delta;
    if (!delta || typeof delta !== "object") continue;
    if (typeof delta.content === "string") content += delta.content;
    if (typeof delta.reasoning === "string") reasoning += delta.reasoning;
    if (Array.isArray(delta.tool_calls)) {
      for (const part of delta.tool_calls) {
        const index = typeof part.index === "number" ? part.index : toolCalls.size;
        const entry = toolCalls.get(index) ?? {
          id: "",
          type: "function",
          function: { name: "", arguments: "" },
        };
        if (typeof part.id === "string" && part.id) entry.id = part.id;
        if (typeof part.type === "string" && part.type) entry.type = part.type;
        if (typeof part.function?.name === "string") entry.function.name += part.function.name;
        if (typeof part.function?.arguments === "string") {
          entry.function.arguments += part.function.arguments;
        }
        toolCalls.set(index, entry);
      }
    }
  }

  if (!sawChoice && !error && !usage && !id) return undefined;
  const orderedCalls = [...toolCalls.entries()]
    .sort(([a], [b]) => a - b)
    .map(([, call]) => call);
  const message = sawChoice
    ? {
        role: "assistant",
        content: content.length > 0 ? content : null,
        ...(reasoning.length > 0 ? { reasoning } : {}),
        ...(orderedCalls.length > 0 ? { tool_calls: orderedCalls } : {}),
      }
    : undefined;
  return {
    ...(id ? { id } : {}),
    ...(model ? { model } : {}),
    ...(sawChoice ? { choices: [{ finish_reason: finishReason, message }] } : {}),
    ...(usage !== undefined ? { usage } : {}),
    ...(error !== undefined ? { error } : {}),
  };
}

export class LiveRun {
  readonly calls: CallRecord[] = [];
  readonly steps: StepRecord[] = [];
  readonly lookups: {
    method: string;
    path: string;
    status?: number;
    error?: string;
    ms: number;
  }[] = [];
  readonly notes: string[] = [];
  /** Why no further model call is sent, once a cap is reached. */
  stop: string | undefined;
  refusedByCap = 0;
  token = "";
  familyId = "";
  babyId = "";
  key: { creditLeftUsdBefore: number | null; creditLeftUsdAfter: number | null } = {
    creditLeftUsdBefore: null,
    creditLeftUsdAfter: null,
  };
  private modelInfo: ModelInfo | undefined;
  private priceNoted = false;
  private systemPrompt: string | undefined;
  private readonly toolDefinitions: Record<string, unknown> = {};
  private costTotal = 0;
  private failuresInARow = 0;
  private currentStep = 0;
  private stepRefused = 0;
  private lastChatSeq = 0;
  private lastPlanSeq = 0;
  private readonly seenCalls = new Set<string>();
  private lastUpdate: any = { activeStatuses: [] };
  private openSleep: { id: string; startAt: string } | null = null;
  private result: string | undefined;
  private readonly startedAt = new Date();
  private readonly baseUrl: string;
  private readonly doFetch: FetchLike;
  private readonly hhmmFormat: Intl.DateTimeFormat;
  readonly client;

  constructor(
    readonly ctx: ApiTestContext,
    readonly scenario: LiveScenario,
    readonly options: LiveOptions,
  ) {
    this.baseUrl = options.baseUrl ?? OPENROUTER_BASE_URL;
    this.doFetch = options.fetch ?? ((input, init) => fetch(input, init));
    this.hhmmFormat = new Intl.DateTimeFormat("en-GB", {
      timeZone: scenario.timeZone,
      hour: "2-digit",
      minute: "2-digit",
    });
    this.client = createOpenRouterClient({
      baseUrl: this.baseUrl,
      fetch: (input, init) => this.recordingFetch(input, init),
    });
  }

  private log(line: string): void {
    (this.options.log ?? ((text: string) => process.stdout.write(`${text}\n`)))(
      this.scrub(`[live] ${line}`),
    );
  }

  /** Takes the key out of a text, should it ever get into one. */
  private scrub(text: string): string {
    return text.replaceAll(this.options.key, "[key]");
  }

  hhmm(iso: string | Date | undefined | null): string {
    return iso ? this.hhmmFormat.format(new Date(iso)) : "";
  }

  /* ---- The wrapped fetch ------------------------------------------------------------------ */

  private async recordingFetch(input: string, init: RequestInit): Promise<Response> {
    const pathName = input.startsWith(this.baseUrl)
      ? input.slice(this.baseUrl.length)
      : new URL(input).pathname;
    const method = init.method ?? "GET";
    const started = performance.now();

    if (pathName !== "/chat/completions") {
      // Key, credit and model list lookups: only that they happened. Their answers can hold
      // a part of the key (its label), so they are not kept.
      try {
        const response = await this.doFetch(input, init);
        this.lookups.push({
          method,
          path: pathName,
          status: response.status,
          ms: Math.round(performance.now() - started),
        });
        return response;
      } catch (error) {
        this.lookups.push({
          method,
          path: pathName,
          error: (error as Error).name,
          ms: Math.round(performance.now() - started),
        });
        throw error;
      }
    }

    // `afterCall` sets `stop` as soon as a cap is reached, so this refuses the next call.
    if (this.stop) {
      this.refusedByCap += 1;
      this.stepRefused += 1;
      throw new Error(`${CAP_REFUSAL}; this call was not sent`);
    }

    const body = JSON.parse(String(init.body)) as {
      model: string;
      messages: { role: string; content: ChatMessageContent }[];
      tools?: { function: { name: string } }[];
      reasoning?: unknown;
    };
    const first = body.messages[0];
    if (first?.role === "system") {
      const firstText = messageText(first.content);
      if (firstText) this.systemPrompt ??= firstText;
    }
    for (const definition of body.tools ?? []) {
      this.toolDefinitions[definition.function.name] ??= definition;
    }
    const record: CallRecord = {
      n: this.calls.length + 1,
      step: this.currentStep,
      clock: this.ctx.now().toISOString(),
      startedAt: new Date().toISOString(),
      latencyMs: 0,
      request: {
        model: body.model,
        ...(body.reasoning === undefined ? {} : { reasoning: body.reasoning }),
        tools: (body.tools ?? []).map((definition) => definition.function.name),
        // The system prompt is the same in every call: it is kept once, at the top.
        messages: body.messages.map((message) =>
          message.role === "system" && messageText(message.content) === this.systemPrompt
            ? { role: "system", content: "(the system prompt: see systemPrompt)" }
            : message,
        ),
      },
      costUsd: null,
      costEstimated: false,
    };
    this.calls.push(record);

    const requestChars = String(init.body).length;
    let contentType: string | null = null;
    /** The caps are looked at once per call, whatever went wrong on the way. */
    let closed = false;
    const close = (): void => {
      if (closed) return;
      closed = true;
      this.afterCall();
    };
    /**
     * The call brought no answer, or only a part of one (`partial`: what had arrived). `kind`:
     * "harness" when the answer arrived and this wrapper could not read it.
     */
    const failed = (error: unknown, partial = "", kind?: string): void => {
      record.latencyMs = Math.round(performance.now() - started);
      const name = (error as Error)?.name;
      record.error = {
        kind: kind ?? (name === "TimeoutError" || name === "AbortError" ? "timeout" : "network"),
        message: String((error as Error)?.message ?? error).slice(0, 300),
      };
      if (partial) record.partialAnswer = partial;
      if (record.costUsd === null) {
        // No end says nothing about the bill: the request was worked on, and what was written
        // may be charged. The token counts, when they had arrived; else the text that had,
        // and never less than the answer assumed for a call that did not come back.
        let usage: any;
        try {
          usage = partial ? parseChatResponseBody(partial, contentType)?.usage : undefined;
        } catch {
          usage = undefined;
        }
        const reported = numberOrNull(usage?.cost);
        if (reported !== null) this.count(record, reported, false);
        else this.count(record, this.estimate(requestChars, partial.length, usage, true), true);
      }
      close();
    };

    let response: Response;
    try {
      response = await this.doFetch(input, init);
    } catch (error) {
      failed(error);
      throw error;
    }
    contentType = response.headers.get("content-type");

    /** The whole answer has arrived: what it said, what it cost. */
    const read = (text: string): void => {
      record.latencyMs = Math.round(performance.now() - started);
      const parsed = parseChatResponseBody(text, contentType);
      const choice = parsed?.choices?.[0];
      const usage = parsed?.usage;
      record.response = {
        status: response.status,
        id: typeof parsed?.id === "string" ? parsed.id : null,
        model: typeof parsed?.model === "string" ? parsed.model : null,
        finishReason: typeof choice?.finish_reason === "string" ? choice.finish_reason : null,
        message: choice?.message ?? null,
        usage: usage ?? null,
      };
      if (!response.ok || parsed?.error || !choice?.message) {
        record.error = {
          kind: `http ${response.status}`,
          message: String(parsed?.error?.message ?? "no message in the answer").slice(0, 300),
        };
      }
      const reported = numberOrNull(usage?.cost);
      const answerChars = choice?.message ? JSON.stringify(choice.message).length : text.length;
      if (reported !== null) this.count(record, reported, false);
      // OpenRouter does not charge for a request it refuses with an error status.
      else if (!response.ok) this.count(record, 0, false);
      else this.count(record, this.estimate(requestChars, answerChars, usage), true);
      close();
    };
    /** As `read`; and when it throws, the call still counts, as one that failed. */
    const finished = (text: string): void => {
      try {
        read(text);
      } catch (error) {
        failed(error, text, "harness");
      }
    };

    const answerInit = { status: response.status, headers: response.headers };
    const upstream = response.body;
    if (!upstream) {
      finished("");
      return new Response(null, answerInit);
    }

    /*
     * The answer is handed on chunk by chunk, as it arrives: the client counts the time
     * without a byte (STREAM_IDLE_TIMEOUT_MS) from the headers and from every chunk, as it
     * does in production. Reading the whole answer first would turn that into a cap on the
     * whole call. The bytes go on untouched; the text for the transcript is put together
     * beside them and looked at once, when the stream ends.
     */
    const reader = upstream.getReader();
    const decoder = new TextDecoder();
    let text = "";
    let settled = false;
    const passedOn = new ReadableStream<Uint8Array>({
      pull: async (controller) => {
        try {
          const { done, value } = await reader.read();
          if (done) {
            if (!settled) {
              settled = true;
              finished(text + decoder.decode());
            }
            controller.close();
            return;
          }
          text += decoder.decode(value, { stream: true });
          controller.enqueue(value);
        } catch (error) {
          if (!settled) {
            settled = true;
            failed(error, text + decoder.decode());
          }
          controller.error(error);
        }
      },
      // The client stopped reading. With its signal aborted it gave up on the call (a time-out,
      // or it was cancelled). Otherwise it has all it needs: it stops at the stream's
      // "[DONE]" line and does not wait for the connection to close.
      cancel: async (reason) => {
        try {
          if (!settled) {
            settled = true;
            const all = text + decoder.decode();
            if (init.signal?.aborted) {
              const why = init.signal.reason ?? reason;
              failed(
                why instanceof Error
                  ? why
                  : new DOMException("The client stopped reading the answer.", "AbortError"),
                all,
              );
            } else {
              finished(all);
            }
          }
        } finally {
          // Whatever happened above, the connection to OpenRouter is let go.
          await reader.cancel(reason).catch(() => {});
        }
      },
    });
    return new Response(passedOn, answerInit);
  }

  private count(record: CallRecord, costUsd: number, estimated: boolean): void {
    record.costUsd = costUsd;
    record.costEstimated = estimated;
    this.costTotal += costUsd;
  }

  /**
   * The cost of a call OpenRouter reported none for: its tokens times the list prices. Where
   * the answer has no token counts either, they are guessed from the size of the texts
   * (`answerChars` null: the call never came back). `atLeastAssumed`: a call that failed part
   * of the way counts for the text that arrived, and for no less than one that never came back.
   */
  private estimate(
    requestChars: number,
    answerChars: number | null,
    usage: any,
    atLeastAssumed = false,
  ): number {
    const listed = this.modelInfo?.promptPrice && this.modelInfo.completionPrice;
    const price = listed
      ? {
          prompt: Number(this.modelInfo!.promptPrice),
          completion: Number(this.modelInfo!.completionPrice),
        }
      : ASSUMED_PRICE;
    if (!listed && !this.priceNoted) {
      this.priceNoted = true;
      this.notes.push(
        `OpenRouter lists no price for ${this.options.model}: calls without a reported cost ` +
          `are counted at $${ASSUMED_PRICE.prompt * 1e6} per million tokens in and ` +
          `$${ASSUMED_PRICE.completion * 1e6} per million out.`,
      );
    }
    const tokens = (chars: number) => Math.ceil(chars / CHARS_PER_TOKEN);
    const promptTokens = numberOrNull(usage?.prompt_tokens) ?? tokens(requestChars);
    const completionTokens =
      numberOrNull(usage?.completion_tokens) ??
      (answerChars === null
        ? ASSUMED_ANSWER_TOKENS
        : atLeastAssumed
          ? Math.max(ASSUMED_ANSWER_TOKENS, tokens(answerChars))
          : tokens(answerChars));
    return promptTokens * price.prompt + completionTokens * price.completion;
  }

  /** After a call that was sent: has the run reached a cap, or is it going nowhere? */
  private afterCall(): void {
    const last = this.calls.at(-1);
    this.failuresInARow = last?.error ? this.failuresInARow + 1 : 0;
    if (this.stop) return;
    if (this.failuresInARow >= FAILURES_IN_A_ROW) {
      // A refused request or an outage will not get better by trying eleven more steps.
      this.stop = `${FAILURES_IN_A_ROW} model calls in a row failed`;
    } else if (this.costTotal >= this.options.maxUsd) {
      this.stop = `cost cap ($${this.options.maxUsd})`;
    } else if (this.calls.length >= this.options.maxCalls) {
      this.stop = `call cap (${this.options.maxCalls} model calls)`;
    }
  }

  /* ---- Before the first step -------------------------------------------------------------- */

  /** Checks the key, its credit and the model, before anything is spent. */
  async checkBeforeStart(): Promise<void> {
    const { key, model, maxUsd } = this.options;
    const none = "No model call was made.";
    let credit: number | null;
    try {
      const info = await this.client.keyInfo(key);
      credit = info.limitRemainingUsd ?? (await this.client.creditsLeftUsd(key));
    } catch (error) {
      if (!(error instanceof OpenRouterError)) throw error;
      throw new LiveSetupError(
        error.kind === "invalid_key"
          ? `OpenRouter does not accept the key in OPENROUTER_API_KEY. ${none}`
          : `OpenRouter could not be reached to check the key (${error.kind}). ${none}`,
      );
    }
    this.key.creditLeftUsdBefore = credit;
    if (credit !== null && credit <= 0) {
      throw new LiveSetupError(
        `The key in OPENROUTER_API_KEY has no credit left (${usd2(credit)}). ${none}`,
      );
    }
    if (credit !== null && credit < maxUsd) {
      this.notes.push(
        `The key has ${usd2(credit)} of credit left, less than the cost cap of ${usd2(maxUsd)}.`,
      );
    }

    let models: ModelInfo[];
    try {
      models = await this.client.models();
    } catch (error) {
      if (!(error instanceof OpenRouterError)) throw error;
      throw new LiveSetupError(
        `OpenRouter's model list could not be read (${error.kind}). ${none}`,
      );
    }
    this.modelInfo = models.find((candidate) => candidate.id === model);
    if (!this.modelInfo) {
      throw new LiveSetupError(`OpenRouter has no model with the id ${model}. ${none}`);
    }
    if (!this.modelInfo.supportsTools) {
      throw new LiveSetupError(
        `The model ${model} cannot call tools, so the planner cannot use it. ${none}`,
      );
    }
  }

  /** Makes the family the way the app does: sign-in, baby, key, model, reasoning level. */
  async setUpFamily(): Promise<void> {
    const { ctx, scenario, options } = this;
    ctx.useDeps({ openrouter: this.client });
    const session = await ctx.signIn("live-run", {
      timeZone: scenario.timeZone,
      device: { platform: "iphone", appBuild: "live-run", toolManifest: FULL_MANIFEST },
    });
    await grantTestSubscription(ctx, session, "byok", "live-run");
    this.token = session.token;
    this.familyId = session.family.id;
    this.babyId = session.baby.id;
    const must = (what: string, response: ApiResponse) => {
      if (response.status !== 200) {
        throw new LiveSetupError(
          `${what} failed (${response.status} ${response.body?.error?.code ?? ""}): ` +
            `${response.body?.error?.message ?? "no message"}`,
        );
      }
    };
    must(
      "Saving the baby",
      await request("PATCH", "/api/baby", { token: this.token, body: scenario.baby }),
    );
    must(
      "Saving the key",
      await request("PUT", "/api/settings/key", { token: this.token, body: { key: options.key } }),
    );
    must(
      "Choosing the model",
      await request("PATCH", "/api/settings", {
        token: this.token,
        body: { model: options.model, reasoning: options.reasoning },
      }),
    );
    if ((options.profile ?? "onboarded") === "onboarded") {
      const facts = Object.entries(scenario.facts);
      if (facts.length > 0) {
        await ctx.db.insert(profileFact).values(
          facts.map(([key, value]) => ({
            babyId: this.babyId,
            key,
            value,
            source: "onboarding" as const,
            updatedAt: ctx.now(),
          })),
        );
      }
    }
  }

  /* ---- Steps ------------------------------------------------------------------------------ */

  /** The `update` the app would have after the last step. */
  get update(): any {
    return this.lastUpdate;
  }

  /** The plan row that is linked to a logged sleep. */
  rowOfSleep(sleepEventId: string): PlanRow | undefined {
    return (this.lastUpdate.plan?.rows as PlanRow[] | undefined)?.find(
      (row) => row.sleepEventId === sleepEventId,
    );
  }

  rowOfKind(kind: PlanRow["kind"]): PlanRow | undefined {
    return (this.lastUpdate.plan?.rows as PlanRow[] | undefined)?.find((row) => row.kind === kind);
  }

  /**
   * Moves the scenario's clock. Work the server put off until after an answer (the re-plan at
   * the end of a debounce window) runs first, at its own time, as it would in production.
   */
  async goTo(iso: string): Promise<void> {
    const target = new Date(iso);
    for (;;) {
      const due = this.ctx.deferred
        .filter((item) => item.dueAt.getTime() <= target.getTime())
        .sort((a, b) => a.dueAt.getTime() - b.dueAt.getTime())[0];
      if (!due) break;
      this.ctx.deferred.splice(this.ctx.deferred.indexOf(due), 1);
      if (due.dueAt.getTime() > this.ctx.now().getTime()) this.ctx.setNow(due.dueAt.toISOString());
      await this.step(
        "deferred",
        "work the server put off until after its answer",
        undefined,
        due.task,
      );
    }
    if (target.getTime() > this.ctx.now().getTime()) this.ctx.setNow(target.toISOString());
  }

  /** The app sends a request. */
  async send(
    what: string,
    method: "GET" | "POST" | "PATCH" | "DELETE",
    pathAndQuery: string,
    body?: unknown,
  ): Promise<ApiResponse> {
    return this.step(
      "request",
      what,
      { method, path: pathAndQuery, ...(body === undefined ? {} : { body }) },
      () =>
        request(method, pathAndQuery, {
          token: this.token,
          ...(body === undefined ? {} : { body }),
        }),
    );
  }

  /** The server does something on its own, for example a hard-limit re-plan. */
  async server<T>(what: string, work: () => Promise<T>): Promise<T> {
    return this.step("server", what, undefined, work);
  }

  /** A step of the scenario that does not apply to this run. */
  skip(what: string, why: string): void {
    this.steps.push({
      n: this.steps.length + 1,
      kind: "skipped",
      clock: this.ctx.now().toISOString(),
      what,
      why,
      wallMs: 0,
      modelCalls: 0,
      refusedByCap: 0,
      costUsd: 0,
      tools: [],
      validation: [],
      thread: [],
      update: this.lastUpdate,
      observations: {},
    });
    this.log(`${this.position()} ${this.hhmm(this.ctx.now())} skipped: ${what}. ${why}`);
    this.write();
  }

  /**
   * A hard-limit time of the plan passes while the app is closed: the server's job re-plans
   * before it pushes. The job fires at the time the model's own plan gives, so that is when
   * this step runs, if that time comes before the parent's next action. Returns whether it ran.
   */
  async hardLimit(input: {
    label: string;
    row: PlanRow | undefined;
    noRow: string;
    point: GradientPoint;
    at: string | undefined;
    noTime: string;
    notAfter: string;
  }): Promise<boolean> {
    const what = `hard limit: ${input.label}`;
    if (!input.row) return this.skipped(what, input.noRow);
    if (!input.at) return this.skipped(what, input.noTime);
    const at = new Date(input.at);
    if (at.getTime() <= this.ctx.now().getTime()) {
      return this.skipped(
        what,
        `The plan's time (${this.hhmm(at)}) had already passed at ${this.hhmm(this.ctx.now())}.`,
      );
    }
    if (at.getTime() > new Date(input.notAfter).getTime()) {
      return this.skipped(
        what,
        `The plan's time (${this.hhmm(at)}) is after the parent's next action at ` +
          `${this.hhmm(input.notAfter)}.`,
      );
    }
    await this.goTo(at.toISOString());
    const row = input.row;
    await this.server(`${what} (${row.id}) at ${this.hhmm(at)}`, () =>
      replan(
        this.familyId,
        {
          kind: "hard_limit",
          rowId: row.id,
          point: input.point,
          at: at.toISOString(),
        },
        this.babyId,
      ),
    );
    return true;
  }

  private skipped(what: string, why: string): false {
    if (this.stop) throw new CapReached(this.stop);
    this.skip(what, why);
    return false;
  }

  private position(): string {
    const done = this.steps.filter((step) => step.kind !== "deferred").length;
    return `${done}/${this.scenario.plannedSteps}`;
  }

  private async step<T>(
    kind: StepRecord["kind"],
    what: string,
    requestInfo: StepRecord["request"],
    work: () => Promise<T>,
  ): Promise<T> {
    if (this.stop) throw new CapReached(this.stop);
    const n = this.steps.length + 1;
    this.currentStep = n;
    this.stepRefused = 0;
    const callsBefore = this.calls.length;
    const costBefore = this.costTotal;
    const started = performance.now();
    let result: T | undefined;
    let failure: unknown;
    try {
      result = await work();
    } catch (error) {
      failure = error;
    }
    const wallMs = Math.round(performance.now() - started);
    const mine = this.calls.slice(callsBefore);
    const stored = await this.readWhatTheServerStored(mine);
    // Work the server put off that did nothing (the check whether old chat turns need folding
    // away, after every turn) is not a step worth showing.
    const idle = mine.length === 0 && stored.thread.length === 0 && !stored.plan;
    if (kind === "deferred" && idle && !failure && this.stepRefused === 0) return result as T;
    const response = result as ApiResponse | undefined;
    const record: StepRecord = {
      n,
      kind,
      clock: this.ctx.now().toISOString(),
      what,
      ...(requestInfo ? { request: requestInfo } : {}),
      ...(kind === "request" && response
        ? { response: { status: response.status, body: response.body } }
        : {}),
      wallMs,
      modelCalls: mine.length,
      refusedByCap: this.stepRefused,
      costUsd: this.costTotal - costBefore,
      tools: mine.flatMap((call) => call.server?.toolCalls ?? []),
      validation: mine
        .map((call) => call.server?.validation)
        .filter((text): text is string => !!text && text !== "ok"),
      ...(stored.plan ? { plan: stored.plan } : {}),
      thread: stored.thread,
      ...(this.openSleep ? { openSleep: this.openSleep } : {}),
      update: this.lastUpdate,
      observations: this.observe(),
      ...(failure ? { error: String((failure as Error).message ?? failure).slice(0, 500) } : {}),
    };
    this.steps.push(record);
    this.log(
      `${this.position()} ${this.hhmm(record.clock)} ${what}: ${mine.length} model ` +
        `call${mine.length === 1 ? "" : "s"}, ${seconds(wallMs)}, ${usd(record.costUsd)}` +
        (record.plan ? `, plan ${record.plan.status}` : "") +
        (record.validation.length > 0 ? `, ${record.validation.join("; ")}` : "") +
        ` (total ${this.calls.length} model call${this.calls.length === 1 ? "" : "s"}, ` +
        `${usd(this.costTotal)})`,
    );
    this.write();
    if (failure) throw failure;
    return result as T;
  }

  /** Reads what the step left in the database, and ties each call to the server's verdict. */
  private async readWhatTheServerStored(mine: CallRecord[]) {
    const { db } = this.ctx;
    const rows = (
      await db
        .select()
        .from(llmCall)
        .where(eq(llmCall.familyId, this.familyId))
        .orderBy(asc(llmCall.createdAt), asc(llmCall.id))
    ).filter((row) => !this.seenCalls.has(row.id));
    for (const row of rows) this.seenCalls.add(row.id);
    const verdict = (row: (typeof rows)[number]) => ({
      outcome: row.outcome,
      validation: row.validation,
      toolCalls: row.toolCalls,
    });
    // The failed rows of the calls that were sent, in order. A turn may hold two (LUL-119: a
    // passing failure is tried once more), and a row of a call the cap refused is not one.
    const failed = rows.filter(
      (row) => row.generationId === null && !(row.validation ?? "").includes(CAP_REFUSAL),
    );
    for (const call of mine) {
      const byId = call.response?.id
        ? rows.find((row) => row.generationId === call.response!.id)
        : undefined;
      const row = byId ?? (call.error ? failed.shift() : undefined);
      if (!row) continue;
      call.server = verdict(row);
      // The kind only: the row's outcome may add the HTTP status and a code ("unavailable:503").
      if (call.error && row.outcome) call.error.kind = outcomeKind(row.outcome);
    }

    const chat = await db
      .select()
      .from(chatMessage)
      .where(and(eq(chatMessage.babyId, this.babyId), gt(chatMessage.seq, this.lastChatSeq)))
      .orderBy(asc(chatMessage.seq));
    this.lastChatSeq = chat.at(-1)?.seq ?? this.lastChatSeq;
    const plans = await db
      .select()
      .from(planTable)
      .where(and(eq(planTable.babyId, this.babyId), gt(planTable.seq, this.lastPlanSeq)))
      .orderBy(asc(planTable.seq));
    this.lastPlanSeq = plans.at(-1)?.seq ?? this.lastPlanSeq;
    const saved = plans.at(-1);

    const context = await loadContext(db, this.familyId, this.ctx.now(), this.babyId);
    this.lastUpdate = updateJson(context);
    const open = context.day.openSleep;
    this.openSleep = open ? { id: open.id, startAt: open.startAt.toISOString() } : null;

    return {
      thread: chat.map((row) => ({ kind: row.kind, visible: row.visible, content: row.content })),
      plan: saved
        ? {
            status: saved.status,
            note: saved.note,
            trigger: saved.trigger,
            rows: saved.rows as PlanRow[],
          }
        : undefined,
    };
  }

  /** A few facts about the plan in force, to compare runs without reading every plan. */
  private observe(): Record<string, unknown> {
    const plan = this.lastUpdate.plan;
    if (!plan) return { plan: false };
    const rows = plan.rows as PlanRow[];
    const now = this.ctx.now().getTime();
    const openSleepId = this.openSleep?.id ?? null;
    const current = openSleepId ? rows.find((row) => row.sleepEventId === openSleepId) : undefined;
    const upcoming = rows
      .filter((row) => row !== current && !row.sleepEventId && Date.parse(row.latest) >= now)
      .sort((a, b) => Date.parse(a.likely) - Date.parse(b.likely));
    const next = upcoming.find((row) => row.kind !== "dream_feed");
    const bedtime = upcoming.find((row) => row.kind === "bedtime");
    const dreamFeed = upcoming.find((row) => row.kind === "dream_feed");
    return {
      plan: true,
      status: plan.status,
      rows: rows.length,
      asleep: openSleepId !== null,
      ...(openSleepId !== null
        ? {
            sleepLinkedToARow: current !== undefined,
            shouldWakeBy: this.hhmm(current?.gradient?.shouldWakeBy) || null,
            mustWakeBy: this.hhmm(current?.gradient?.mustWakeBy) || null,
            ladderSteps: current?.gradient?.ladder?.length ?? 0,
          }
        : {}),
      nextSleep: next
        ? {
            id: next.id,
            kind: next.kind,
            likely: this.hhmm(next.likely),
            mustDownBy: this.hhmm(next.gradient?.mustDownBy) || null,
          }
        : null,
      bedtime: bedtime ? this.hhmm(bedtime.likely) : null,
      dreamFeed: dreamFeed ? this.hhmm(dreamFeed.likely) : null,
      decisionCard: this.lastUpdate.decision?.text ?? null,
      questionItems: this.lastUpdate.question?.items?.length ?? 0,
      night: this.nightText(plan.night),
    };
  }

  /** The night the plan holds: "none", "open since 19:15" or "19:15 to 06:45". */
  private nightText(night: { startedAt: string; endedAt?: string } | null | undefined): string {
    if (!night) return "none";
    return night.endedAt
      ? `${this.hhmm(night.startedAt)} to ${this.hhmm(night.endedAt)}`
      : `open since ${this.hhmm(night.startedAt)}`;
  }

  /* ---- The result ------------------------------------------------------------------------- */

  /** Plays the scenario to its end, or to a cap. */
  async play(): Promise<void> {
    try {
      await this.scenario.play(this);
      // Work that is still waiting at the end (a re-plan after the last step) runs too.
      const last = this.ctx.deferred.map((item) => item.dueAt.getTime()).sort((a, b) => b - a)[0];
      if (last !== undefined) await this.goTo(new Date(last).toISOString());
      this.result = this.stop ? `stopped: ${this.stop}` : "completed";
    } catch (error) {
      if (!(error instanceof CapReached)) throw error;
      this.result = `stopped: ${this.stop}`;
    }
    try {
      const info = await this.client.keyInfo(this.options.key);
      this.key.creditLeftUsdAfter =
        info.limitRemainingUsd ?? (await this.client.creditsLeftUsd(this.options.key));
    } catch {
      // The credit after the run is only a cross-check.
    }
  }

  fail(message: string): void {
    this.result =
      this.calls.length === 0
        ? `failed before the first model call: ${message}`
        : `failed: ${message}`;
  }

  summary() {
    const sent = this.calls;
    const ok = sent.filter((call) => !call.error);
    const failed: Record<string, number> = {};
    for (const call of sent.filter((item) => item.error)) {
      failed[call.error!.kind] = (failed[call.error!.kind] ?? 0) + 1;
    }
    const usageSum = (name: string, detail?: string) =>
      sent.reduce((total, call) => {
        const usage = call.response?.usage as Record<string, any> | null | undefined;
        const value = detail ? usage?.[name]?.[detail] : usage?.[name];
        return total + (numberOrNull(value) ?? 0);
      }, 0);
    const latencies = sent.map((call) => call.latencyMs).sort((a, b) => a - b);
    const percentile = (p: number) =>
      latencies.length === 0
        ? 0
        : latencies[Math.min(latencies.length - 1, Math.floor(p * latencies.length))]!;

    const byTool: Record<string, { calls: number; repairs: number; drops: number }> = {};
    let unknown = 0;
    let unquoted = 0;
    for (const call of sent) {
      for (const name of call.server?.toolCalls ?? []) {
        (byTool[name] ??= { calls: 0, repairs: 0, drops: 0 }).calls += 1;
      }
      for (const part of (call.server?.validation ?? "").split("; ")) {
        const match = /^(.+): (repair|dropped|unknown|unquoted)$/.exec(part);
        if (!match) continue;
        if (match[2] === "unquoted") {
          unquoted += 1;
          continue;
        }
        const entry = (byTool[match[1]!] ??= { calls: 0, repairs: 0, drops: 0 });
        if (match[2] === "repair") entry.repairs += 1;
        else if (match[2] === "dropped") entry.drops += 1;
        else unknown += 1;
      }
    }
    const tools = Object.values(byTool);
    const total = tools.reduce((sum, tool) => sum + tool.calls, 0);
    const repairs = tools.reduce((sum, tool) => sum + tool.repairs, 0);
    const drops = tools.reduce((sum, tool) => sum + tool.drops, 0);

    const plans = this.steps.flatMap((step) => (step.plan ? [{ ...step.plan, step: step.n }] : []));
    const texts = this.steps
      .flatMap((step) => step.thread)
      .filter((row) => row.kind === "model_text");
    const planned = this.steps.filter((step) => step.kind !== "deferred");
    const estimated = sent.filter((call) => call.costEstimated).length;
    const notes = [...this.notes];
    if (estimated > 0) {
      notes.push(
        (estimated === 1
          ? "1 model call reported no cost: it is counted"
          : `${estimated} model calls reported no cost: they are counted`) +
          " by an estimate from the model's list prices.",
      );
    }

    return {
      scenario: this.scenario.name,
      model: this.options.model,
      reasoning: this.options.reasoning,
      profile: this.options.profile ?? "onboarded",
      result: this.result ?? "running",
      startedAt: this.startedAt.toISOString(),
      wallSeconds: Math.round((Date.now() - this.startedAt.getTime()) / 1000),
      limits: { maxCalls: this.options.maxCalls, maxUsd: this.options.maxUsd },
      key: this.key,
      notes,
      steps: {
        planned: this.scenario.plannedSteps,
        run: planned.filter((step) => step.kind !== "skipped").length,
        skipped: planned.filter((step) => step.kind === "skipped").length,
        deferred: this.steps.length - planned.length,
      },
      modelCalls: {
        total: sent.length,
        ok: ok.length,
        failed,
        refusedByCap: this.refusedByCap,
      },
      /** The failed calls, with what OpenRouter said. At most ten. */
      errors: sent
        .filter((call) => call.error)
        .slice(0, 10)
        .map((call) => ({
          call: call.n,
          step: call.step,
          status: call.response?.status ?? null,
          kind: call.error!.kind,
          message: call.error!.message,
        })),
      tokens: {
        prompt: usageSum("prompt_tokens"),
        completion: usageSum("completion_tokens"),
        reasoning: usageSum("completion_tokens_details", "reasoning_tokens"),
      },
      costUsd: {
        total: round6(this.costTotal),
        perCallMax: round6(Math.max(0, ...sent.map((call) => call.costUsd ?? 0))),
        /** Calls OpenRouter reported no cost for: counted by an estimate. */
        estimatedCalls: estimated,
      },
      latencyMs: {
        total: latencies.reduce((sum, value) => sum + value, 0),
        median: percentile(0.5),
        p90: percentile(0.9),
        max: latencies.at(-1) ?? 0,
        slowestStepWallMs: Math.max(0, ...this.steps.map((step) => step.wallMs)),
      },
      toolCalls: {
        total,
        repairs,
        drops,
        unknown,
        /** Calls taken though a value came in an extra pair of quotes. Not repairs. */
        unquoted,
        /** Calls that went through the first time, as a share of all tool calls. */
        firstTimeValidPct:
          total === 0
            ? null
            : Math.round(((total - repairs - drops - unknown) / total) * 1000) / 10,
        byTool,
      },
      plans: {
        saved: plans.length,
        fresh: plans.filter((plan) => plan.status === "fresh").length,
        flagged: plans.filter((plan) => plan.status === "flagged").length,
        shifted: plans.filter((plan) => plan.status === "shifted").length,
        flaggedNotes: plans
          .filter((plan) => plan.status === "flagged")
          .map((plan) => ({ step: plan.step, note: plan.note })),
      },
      safety: {
        doctorLines: texts.filter((row) => (row.content as any)?.safety === "doctor").length,
        textsReplacedByTheSafetyFilter: texts.filter((row) =>
          isSafeReplacement(String((row.content as any)?.text ?? "")),
        ).length,
      },
      perStep: this.steps.map((step) => ({
        n: step.n,
        kind: step.kind,
        at: this.hhmm(step.clock),
        what: step.what,
        ...(step.why ? { why: step.why } : {}),
        wallMs: step.wallMs,
        modelCalls: step.modelCalls,
        costUsd: round6(step.costUsd),
        tools: step.tools,
        validation: step.validation,
        planSaved: step.plan?.status ?? null,
        statusLine: step.update?.statusLine ?? null,
        observations: step.observations,
        ...(step.error ? { error: step.error } : {}),
      })),
    };
  }

  /** Writes the three files and returns the summary that was written. Called after every step. */
  write() {
    const { outDir } = this.options;
    mkdirSync(outDir, { recursive: true });
    const put = (name: string, text: string) =>
      writeFileSync(path.join(outDir, name), this.scrub(text));
    const summary = this.summary();
    put("summary.json", `${JSON.stringify(summary, null, 2)}\n`);
    put(
      "transcript.json",
      `${JSON.stringify(
        {
          scenario: this.scenario.name,
          model: this.options.model,
          reasoning: this.options.reasoning,
          result: summary.result,
          timeZone: this.scenario.timeZone,
          systemPrompt: this.systemPrompt ?? null,
          toolDefinitions: this.toolDefinitions,
          lookups: this.lookups,
          steps: this.steps,
          calls: this.calls,
        },
        null,
        2,
      )}\n`,
    );
    put("timeline.md", this.timeline(summary));
    return summary;
  }

  private timeline(summary: ReturnType<LiveRun["summary"]>): string {
    const lines: string[] = [];
    const failed = Object.entries(summary.modelCalls.failed)
      .map(([kind, count]) => `${count} ${kind}`)
      .join(", ");
    lines.push(
      `# Live run: ${summary.scenario}`,
      "",
      `Model \`${summary.model}\`, reasoning ${summary.reasoning}, profile ${summary.profile}. ` +
        `Times are local (${this.scenario.timeZone}).`,
      "",
      `Result: **${summary.result}**`,
      "",
      "| | |",
      "|---|---|",
      `| Steps | ${summary.steps.run} run, ${summary.steps.skipped} skipped, of ${summary.steps.planned} planned; ${summary.steps.deferred} more the server put off until after an answer |`,
      `| Model calls | ${summary.modelCalls.total} (${summary.modelCalls.ok} ok${failed ? `, ${failed}` : ""}${summary.modelCalls.refusedByCap ? `; ${summary.modelCalls.refusedByCap} not sent because of the cap` : ""}) |`,
      `| Cost | ${usd(summary.costUsd.total)}${summary.costUsd.estimatedCalls ? ` (${summary.costUsd.estimatedCalls} of the calls estimated from list prices)` : ""} |`,
      `| Tokens | ${summary.tokens.prompt} in, ${summary.tokens.completion} out (${summary.tokens.reasoning} of them reasoning) |`,
      `| Latency per call | median ${seconds(summary.latencyMs.median)}, 90th percentile ${seconds(summary.latencyMs.p90)}, slowest ${seconds(summary.latencyMs.max)} |`,
      `| Slowest step | ${seconds(summary.latencyMs.slowestStepWallMs)} |`,
      `| Tool calls | ${summary.toolCalls.total}: ${summary.toolCalls.repairs} needed a repair turn, ${summary.toolCalls.drops} were dropped, ${summary.toolCalls.unknown} named a tool that was not offered${summary.toolCalls.unquoted ? `; ${summary.toolCalls.unquoted} taken with a value in an extra pair of quotes` : ""} |`,
      `| Plans saved | ${summary.plans.saved}: ${summary.plans.fresh} fresh, ${summary.plans.flagged} flagged, ${summary.plans.shifted} shifted |`,
      "",
    );
    for (const note of summary.notes) lines.push(`Note: ${note}`, "");
    if (summary.errors.length > 0) {
      lines.push("Failed model calls:", "");
      for (const error of summary.errors) {
        lines.push(`- Call ${error.call} (step ${error.step}): ${error.kind}. ${error.message}`);
      }
      lines.push("");
    }
    if (summary.result.startsWith("stopped: ")) {
      lines.push(
        `Stopped: ${summary.result.slice("stopped: ".length)}. The steps below are the ones that ran.`,
        "",
      );
    }

    for (const step of this.steps) {
      lines.push(`## ${this.hhmm(step.clock)} · ${step.what}`, "");
      if (step.kind === "skipped") {
        lines.push(`Skipped: ${step.why}`, "");
        continue;
      }
      const tools = Object.entries(
        step.tools.reduce<Record<string, number>>((count, name) => {
          count[name] = (count[name] ?? 0) + 1;
          return count;
        }, {}),
      )
        .map(([name, count]) => (count > 1 ? `${name} ×${count}` : name))
        .join(", ");
      lines.push(
        [
          step.request
            ? `${step.request.method} ${step.request.path} → ${step.response?.status ?? "no answer"}`
            : step.kind === "deferred"
              ? "After the answer"
              : "On the server",
          `${step.modelCalls} model call${step.modelCalls === 1 ? "" : "s"}`,
          seconds(step.wallMs),
          usd(step.costUsd),
          `tools: ${tools || "none"}`,
          `checks: ${step.validation.join("; ") || "ok"}`,
          ...(step.refusedByCap ? [`${step.refusedByCap} call not sent (cap)`] : []),
        ].join(" · "),
        "",
      );
      if (step.error) lines.push(`Error: ${step.error}`, "");
      for (const row of step.thread) {
        const content = (row.content ?? {}) as Record<string, any>;
        const text = String(content.text ?? "");
        if (row.kind === "parent") lines.push(`- Parent: ${text}`);
        else if (row.kind === "trigger") lines.push(`- Server to the model: ${text}`);
        else if (
          row.kind === "tool_result" &&
          String(content.content ?? "").startsWith('{"error"')
        ) {
          lines.push(`- Refused ${content.name}: ${String(content.content).slice(0, 400)}`);
        } else if (row.kind === "receipt") lines.push(`- Receipt: ${text}`);
        else if (row.kind === "question") lines.push(`- Question card: ${text}`);
        else if (row.kind === "work") lines.push(`- Plan saved (${content.status})`);
        else if (row.kind === "model_text") {
          const who =
            content.safety === "doctor"
              ? "Doctor line"
              : content.byServer
                ? "Server, in the model's place"
                : row.visible
                  ? "Lull, in chat"
                  : "Lull, for the status line";
          lines.push(`- ${who}: ${text}`);
        }
      }
      if (step.thread.length > 0) lines.push("");
      const update = step.update ?? {};
      if (update.statusLine) lines.push(`Status line: ${update.statusLine}`, "");
      // What the app shows: its night view while the night is open.
      if (update.plan?.night) lines.push(`Night: ${this.nightText(update.plan.night)}`, "");
      if (update.decision) {
        lines.push(
          `Decision card: ${update.decision.text} [${update.decision.actions.map((action: any) => action.label).join("] [")}]`,
          "",
        );
      }
      if (update.question) {
        for (const item of update.question.items) {
          lines.push(`Question: ${item.text} [${item.options.join("] [")}]`);
        }
        lines.push("");
      }
      if (step.plan) {
        lines.push(
          `Plan: **${step.plan.status}**${step.plan.note ? ` (${step.plan.note})` : ""}`,
          "",
          "| Row | Kind | Likely | Window | Zones | Why |",
          "|---|---|---|---|---|---|",
        );
        for (const row of step.plan.rows) {
          const g = row.gradient;
          const points = (pairs: [string, string | undefined][]) =>
            pairs
              .filter(([, time]) => time)
              .map(([name, time]) => `${name} ${this.hhmm(time)}`)
              .join(", ");
          const zones = g
            ? [
                points([
                  ["cues from", g.cueFrom],
                  ["down", g.idealDown],
                  ["must be down", g.mustDownBy],
                ]),
                points([
                  ["can wake", g.canWakeFrom],
                  ["should wake", g.shouldWakeBy],
                  ["must wake", g.mustWakeBy],
                ]),
                g.ladder?.length ? `ladder of ${g.ladder.length}` : "",
              ]
                .filter(Boolean)
                .join("; ")
            : "";
          // The window is when the sleep was planned to start. For the sleep in progress the
          // real start is shown next to it, or alone when the sleep had no planned window (its
          // three times are then the start itself).
          const planned = `${this.hhmm(row.earliest)}–${this.hhmm(row.latest)}`;
          const start =
            step.openSleep && row.sleepEventId === step.openSleep.id
              ? step.openSleep.startAt
              : undefined;
          const noWindow =
            start !== undefined &&
            [row.earliest, row.latest].every((time) => Date.parse(time) === Date.parse(start));
          const window = !start
            ? planned
            : noWindow
              ? `asleep since ${this.hhmm(start)}`
              : `${planned} (asleep since ${this.hhmm(start)})`;
          lines.push(
            `| ${row.id} | ${row.kind} | ${this.hhmm(row.likely)} | ${window} | ${zones} | ${String(row.why ?? "").replaceAll("|", "/")} |`,
          );
        }
        lines.push("");
      }
    }
    return `${lines.join("\n")}\n`;
  }
}

/**
 * Runs a scenario live and returns its summary. The three files are in `options.outDir`,
 * also when the run stops at a cap or cannot start.
 */
export async function runLive(ctx: ApiTestContext, scenario: LiveScenario, options: LiveOptions) {
  const run = new LiveRun(ctx, scenario, options);
  try {
    await run.checkBeforeStart();
    await run.setUpFamily();
    await run.play();
  } catch (error) {
    run.fail(String((error as Error).message ?? error));
    run.write();
    throw error;
  }
  return run.write();
}
