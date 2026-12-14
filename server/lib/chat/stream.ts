/**
 * Server-Sent Events (SSE) encoding and leak-safe incremental text release for streamed
 * `POST /api/chat` responses (`Accept: text/event-stream`).
 *
 * Text is buffered through a hold-back token gate and checked with the exact same guards
 * (`findInternalLeak`, `holdsNamePlaceholder`, `unsafeAdvice`) plus API/session secret key
 * checks before any `delta` leaves the server. A leaked id or key is never streamed.
 */
import { findInternalLeak, holdsNamePlaceholder, unsafeAdvice } from "../planner/guards";

import { storable } from "./store";

export type ChatStreamEvent<TTurn = unknown> =
  | { type: "delta"; text: string }
  | { type: "work"; text: string }
  | { type: "reset" }
  | { type: "done"; turn: TTurn }
  | { type: "error"; code: string; message: string };

/** Standard headers for an unbuffered SSE stream on Vercel / Next.js Node runtime. */
export const SSE_HEADERS: Record<string, string> = {
  "content-type": "text/event-stream; charset=utf-8",
  "cache-control": "no-cache, no-transform",
  connection: "keep-alive",
  "x-accel-buffering": "no",
};

/**
 * True when the request explicitly asks for `text/event-stream` in its `Accept` header
 * with a positive quality factor. Wildcard ranges, `application/json`, and missing headers
 * return `false` so older clients stay on the JSON response.
 */
export function acceptsEventStream(request: Request): boolean {
  const accept = request.headers.get("accept");
  if (!accept) return false;
  for (const part of accept.split(",")) {
    const [rawType, ...params] = part.split(";");
    if (rawType?.trim().toLowerCase() !== "text/event-stream") continue;
    let q = 1;
    for (const param of params) {
      const [key, value] = param.split("=").map((s) => s.trim().toLowerCase());
      if (key === "q" && value !== undefined) {
        const parsed = Number.parseFloat(value);
        if (Number.isFinite(parsed)) q = parsed;
      }
    }
    if (q > 0) return true;
  }
  return false;
}

/** Encodes one named SSE frame with a JSON-serialized `data:` payload. */
export function formatSseFrame(eventName: string, data: unknown): string {
  const safeName = eventName.replace(/[\r\n]+/g, "");
  const serialized = JSON.stringify(data);
  const dataLines = serialized
    .split(/\r?\n/)
    .map((line) => `data: ${line}`)
    .join("\n");
  return `event: ${safeName}\n${dataLines}\n\n`;
}

/** Encodes a typed `ChatStreamEvent` into its wire SSE frame. */
export function encodeSseEvent(event: ChatStreamEvent): string {
  switch (event.type) {
    case "delta":
      return formatSseFrame("delta", { text: event.text });
    case "work":
      return formatSseFrame("work", { text: event.text });
    case "reset":
      return formatSseFrame("reset", {});
    case "done":
      return formatSseFrame("done", { turn: event.turn });
    case "error":
      return formatSseFrame("error", { code: event.code, message: event.message });
  }
}

/** Matches OpenRouter / generic secret keys and Lull device/invite tokens. */
const SECRET_KEY_PATTERN =
  /\b(?:sk-or-[A-Za-z0-9_-]{6,}|sk-[A-Za-z0-9_-]{16,}|lull_(?:dt|inv)_[A-Za-z0-9_-]{8,})\b/i;

export function hasSecretKeyLeak(text: string, secretKey?: string): boolean {
  if (secretKey && secretKey.length > 0 && text.includes(secretKey)) return true;
  return SECRET_KEY_PATTERN.test(text);
}

export interface StreamTextGateOptions {
  babyName?: string | null;
  /** The family's OpenRouter API key, so it can never be streamed even in part. */
  secretKey?: string;
  /** Maximum characters to emit (matches `turn.ts`'s 4,000-char stored reply cap). */
  maxChars?: number;
}

export type TextGateOutput = { type: "delta"; text: string } | { type: "reset" };

export interface StreamTextGate {
  /** Feeds the next model text chunk and returns any safe `delta` or `reset` events to emit. */
  push(chunk: string): TextGateOutput[];
  /** Checks and flushes the final buffered tail at the end of a completion. */
  flush(): TextGateOutput[];
  /** Clears buffered/blocked state and emits `reset` if any deltas were previously emitted. */
  reset(): TextGateOutput[];
  readonly emittedText: string;
  readonly hasEmitted: boolean;
  readonly isBlocked: boolean;
}

const DEFAULT_MAX_CHARS = 4_000;

/**
 * Hold-back buffer that gates streamed reply text through Lull's leak and safety checks.
 *
 * Every whitespace-delimited token is held until a trailing whitespace character arrives (or
 * `flush()` is called at the end of the step) so an identifier, UUID, snake_case key,
 * `<name>` placeholder, or secret key split across chunks is checked in full before a single
 * character of it can be emitted. If any check trips after clean text was already streamed,
 * the gate blocks further emission for this step and emits `reset`.
 */
export function createStreamTextGate(options: StreamTextGateOptions = {}): StreamTextGate {
  const maxChars = options.maxChars ?? DEFAULT_MAX_CHARS;
  let emitted = "";
  let pending = "";
  let blocked = false;
  let emittedAny = false;

  const isDisallowed = (candidate: string): boolean =>
    findInternalLeak(candidate) !== undefined ||
    hasSecretKeyLeak(candidate, options.secretKey) ||
    holdsNamePlaceholder(candidate) ||
    unsafeAdvice(candidate, options.babyName) !== undefined;

  const trip = (): TextGateOutput[] => {
    blocked = true;
    pending = "";
    if (!emittedAny) {
      emitted = "";
      return [];
    }
    emitted = "";
    emittedAny = false;
    return [{ type: "reset" }];
  };

  return {
    get emittedText() {
      return emitted;
    },
    get hasEmitted() {
      return emittedAny;
    },
    get isBlocked() {
      return blocked;
    },

    push(chunk: string): TextGateOutput[] {
      if (blocked || chunk.length === 0) return [];
      pending += storable(chunk);
      if (emitted.length === 0) {
        pending = pending.trimStart();
        if (pending.length === 0) return [];
      }

      // Find the last whitespace character so any incomplete trailing token stays buffered.
      let lastWs = -1;
      for (let i = pending.length - 1; i >= 0; i -= 1) {
        if (/\s/.test(pending[i]!)) {
          lastWs = i;
          break;
        }
      }
      if (lastWs === -1) return [];

      let releasable = pending.slice(0, lastWs + 1);
      const remainder = pending.slice(lastWs + 1);
      if (emitted.length >= maxChars) {
        pending = "";
        return [];
      }
      if (emitted.length + releasable.length > maxChars) {
        releasable = releasable.slice(0, maxChars - emitted.length);
      }

      const candidate = emitted + releasable;
      if (isDisallowed(candidate)) return trip();

      emitted = candidate;
      pending = remainder;
      emittedAny = true;
      return [{ type: "delta", text: releasable }];
    },

    flush(): TextGateOutput[] {
      if (blocked) {
        pending = "";
        return [];
      }
      let tail = pending.trimEnd();
      if (emitted.length === 0) tail = tail.trimStart();
      pending = "";
      if (tail.length === 0) return [];
      if (emitted.length >= maxChars) return [];
      if (emitted.length + tail.length > maxChars) {
        tail = tail.slice(0, maxChars - emitted.length);
      }

      const candidate = emitted + tail;
      if (isDisallowed(candidate)) return trip();

      emitted = candidate;
      emittedAny = true;
      return [{ type: "delta", text: tail }];
    },

    reset(): TextGateOutput[] {
      pending = "";
      blocked = false;
      emitted = "";
      if (!emittedAny) return [];
      emittedAny = false;
      return [{ type: "reset" }];
    },
  };
}

type ExtractorState =
  | "scan"
  | "in_key_or_string"
  | "after_target_key"
  | "after_colon"
  | "in_value"
  | "done";

/**
 * Incrementally decodes a single top-level string field (e.g. `"text"` in `reply({"text":"…"})`)
 * from chunked JSON tool-call arguments.
 */
export class JsonStringFieldExtractor {
  private state: ExtractorState = "scan";
  private depth = 0;
  private currentString = "";
  private isCapturingKey = false;
  private escaped = false;
  private unicodeBuf: string | null = null;

  constructor(private readonly fieldName: string) {}

  push(chunk: string): string {
    if (this.state === "done" || chunk.length === 0) return "";
    let out = "";

    for (let i = 0; i < chunk.length; i += 1) {
      const ch = chunk[i]!;
      if (this.state === "done") break;

      if (this.state === "scan") {
        if (ch === "{") {
          this.depth += 1;
        } else if (ch === "}") {
          this.depth = Math.max(0, this.depth - 1);
        } else if (ch === '"') {
          this.state = "in_key_or_string";
          this.isCapturingKey = this.depth === 1;
          this.currentString = "";
          this.escaped = false;
          this.unicodeBuf = null;
        }
        continue;
      }

      if (this.state === "in_key_or_string") {
        const decoded = this.readStringChar(ch);
        if (decoded === null) continue;
        if (decoded === "END") {
          this.state =
            this.isCapturingKey && this.currentString === this.fieldName
              ? "after_target_key"
              : "scan";
          this.currentString = "";
          continue;
        }
        if (this.isCapturingKey) this.currentString += decoded;
        continue;
      }

      if (this.state === "after_target_key") {
        if (/\s/.test(ch)) continue;
        if (ch === ":") {
          this.state = "after_colon";
        } else {
          this.state = "scan";
          if (ch === "{") this.depth += 1;
          else if (ch === "}") this.depth = Math.max(0, this.depth - 1);
        }
        continue;
      }

      if (this.state === "after_colon") {
        if (/\s/.test(ch)) continue;
        if (ch === '"') {
          this.state = "in_value";
          this.escaped = false;
          this.unicodeBuf = null;
        } else {
          this.state = "done";
        }
        continue;
      }

      if (this.state === "in_value") {
        const decoded = this.readStringChar(ch);
        if (decoded === null) continue;
        if (decoded === "END") {
          this.state = "done";
          break;
        }
        out += decoded;
      }
    }

    return out;
  }

  /** Returns decoded text, `"END"` on closing quote, or `null` while mid-escape. */
  private readStringChar(ch: string): string | "END" | null {
    if (this.unicodeBuf !== null) {
      this.unicodeBuf += ch;
      if (this.unicodeBuf.length < 4) return null;
      const code = Number.parseInt(this.unicodeBuf, 16);
      this.unicodeBuf = null;
      return Number.isNaN(code) ? "" : String.fromCharCode(code);
    }
    if (this.escaped) {
      this.escaped = false;
      switch (ch) {
        case '"':
          return '"';
        case "\\":
          return "\\";
        case "/":
          return "/";
        case "b":
          return "\b";
        case "f":
          return "\f";
        case "n":
          return "\n";
        case "r":
          return "\r";
        case "t":
          return "\t";
        case "u":
          this.unicodeBuf = "";
          return null;
        default:
          return ch;
      }
    }
    if (ch === "\\") {
      this.escaped = true;
      return null;
    }
    if (ch === '"') return "END";
    return ch;
  }
}
