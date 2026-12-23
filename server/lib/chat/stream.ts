/**
 * Server-Sent Events (SSE) encoding and leak-safe incremental text release for streamed
 * `POST /api/chat` responses (`Accept: text/event-stream`).
 *
 * Text is buffered through a hold-back token gate and checked with the exact same guards
 * (`findInternalLeak`, `holdsNamePlaceholder`, `unsafeAdvice`) plus API/session secret key
 * checks before any `delta` leaves the server. A leaked id or key is never streamed.
 */
import {
  findInternalLeak,
  findRunawayTag,
  holdsNamePlaceholder,
  markupCutIndex,
  markupHoldIndex,
  stripParentMarkup,
  unsafeAdvice,
} from "../planner/guards";

import { replyInHourCycle, type HourCycle } from "../hour-cycle";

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

/** Initial SSE comment frame sent on stream open so HTTP 200 headers flush immediately. */
export const SSE_OPEN_FRAME = ": open\n\n";
/** Interval between SSE heartbeat comment frames while a streamed chat turn is running. */
export const SSE_HEARTBEAT_MS = 15_000;
/** Standard SSE comment frame ignored by SSE parsers, keeping proxies and URLSession alive. */
export const SSE_HEARTBEAT_FRAME = ": ping\n\n";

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
  /** Optional baby age in days for age-gated feeding safety rules. */
  ageDays?: number | null;
  /** The family's OpenRouter API key, so it can never be streamed even in part. */
  secretKey?: string;
  /** Maximum characters to emit (matches `turn.ts`'s 4,000-char stored reply cap). */
  maxChars?: number;
  /**
   * LUL-120: the app's 12/24-hour setting. The times of the text are streamed in it. The text is
   * cut to `maxChars` as the model wrote it, before its times are rewritten, as the saved reply
   * is (`runTurn`): what is sent can be a few characters longer than `maxChars`.
   */
  hourCycle?: HourCycle;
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
const SPACELESS_SCRIPT_RE =
  /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Thai}]/u;

/**
 * Cuts `text` to at most `budget` chars on a whitespace boundary (or, when no whitespace exists
 * in range, a safe CJK/Thai boundary for LUL-123) so a partial token is never emitted at `maxChars`.
 */
function cutAtSafeBoundary(text: string, budget: number): string {
  if (budget <= 0) return "";
  if (text.length <= budget) return text;
  // If the character right at `budget` is whitespace, the token ending at `budget` is complete.
  if (/\s/.test(text[budget]!)) return text.slice(0, budget);
  for (let i = budget - 1; i >= 0; i -= 1) {
    if (/\s/.test(text[i]!)) return text.slice(0, i + 1);
  }
  for (let i = budget - 1; i >= 0; i -= 1) {
    if (/[。、！？，；：｡､]/.test(text[i]!)) return text.slice(0, i + 1);
  }
  for (let cutPos = budget; cutPos > 0; cutPos -= 1) {
    const prevChar = text[cutPos - 1]!;
    // Matching on a single UTF-16 code unit guarantees a BMP CJK/Thai char (never a surrogate).
    if (!SPACELESS_SCRIPT_RE.test(prevChar)) continue;
    if (cutPos < text.length && /\p{M}/u.test(text[cutPos]!)) continue;
    return text.slice(0, cutPos);
  }
  return "";
}

/**
 * Classifies a line-start prefix against the accepted `Suggest:` marker variants
 * (`Suggest:`, `**Suggest:**`, `**Suggest**:`, `- Suggest:`, `* Suggest:`, `• Suggest:`,
 * `- **Suggest:**`, `- **Suggest**:`).
 */
const SUGGEST_MARKER_HEADS = ["suggest:", "**suggest:", "**suggest**:"] as const;

function classifySuggestLinePrefix(rawPrefix: string): "match" | "prefix" | "no" {
  let s = rawPrefix.replace(/^[ \t]+/, "").toLowerCase();
  if (s.length === 0) return "prefix";

  // Optional bullet prefix (`- `, `• `, `* `). A lone `*` may still become `**Suggest:`.
  if (s === "-" || s === "•" || s === "*") return "prefix";
  if (/^[-•*][ \t]+/.test(s)) {
    s = s.replace(/^[-•*][ \t]+/, "");
    if (s.length === 0) return "prefix";
  }

  for (const head of SUGGEST_MARKER_HEADS) {
    if (s.startsWith(head)) return "match";
  }
  for (const head of SUGGEST_MARKER_HEADS) {
    if (head.startsWith(s)) return "prefix";
  }
  return "no";
}

/** A held-back piece longer than this is read for a leak before more of it is waited for. */
const MAX_HELD_BEFORE_LEAK_CHECK = 256;
/**
 * LUL-122: minimum look-back window into already-emitted text for incremental per-release
 * safety/leak checks. Larger than `OPEN_TAG_MAX` (256), UUIDs (36), internal keys, and the
 * longest span of any `unsafeAdvice` rule.
 */
const SAFETY_LOOKBACK_CHARS = 320;
/**
 * Maximum backward scan to preserve the start of an active sentence/clause (e.g. a leading
 * negation like "Never put ...") without reverting to quadratic full-text scans.
 */
const MAX_CLAUSE_LOOKBACK_CHARS = 1_024;

/**
 * Computes the incremental window (`emitted` suffix + `addition`) checked on each release.
 * Always covers at least `minLookback` chars of `emitted`, preferring a hard clause boundary
 * within `MAX_CLAUSE_LOOKBACK_CHARS` so long negated clauses keep their negation prefix.
 * ASCII punctuation (`.`, `?`, `;`, `!`) only counts when followed by whitespace so URLs
 * (`https://example.com/help?babyId=123`) are never sliced mid-token.
 */
function incrementalCheckWindow(emitted: string, addition: string, minLookback: number): string {
  if (emitted.length <= minLookback) return emitted + addition;
  const target = emitted.length - minLookback;
  const scanFloor = Math.max(0, emitted.length - MAX_CLAUSE_LOOKBACK_CHARS);
  for (let i = target; i >= scanFloor; i -= 1) {
    const ch = emitted[i]!;
    if (ch === "\n" || ch === "。" || ch === "！" || ch === "？" || ch === "；") {
      return emitted.slice(i + 1) + addition;
    }
    if (
      (ch === "." || ch === "?" || ch === ";" || ch === "!") &&
      i + 1 < emitted.length &&
      /\s/.test(emitted[i + 1]!)
    ) {
      return emitted.slice(i + 1) + addition;
    }
  }
  if (emitted.length <= MAX_CLAUSE_LOOKBACK_CHARS) return emitted + addition;
  // No hard clause boundary in range: walk all the way back to whitespace (or a spaceless CJK/Thai
  // boundary) so long URLs/tokens (>64 chars) are never sliced mid-token.
  for (let i = target; i >= 0; i -= 1) {
    const ch = emitted[i]!;
    if (/\s/.test(ch) || SPACELESS_SCRIPT_RE.test(ch)) {
      return emitted.slice(i + 1) + addition;
    }
  }
  return emitted + addition;
}

/**
 * Hold-back buffer that gates streamed reply text through Lull's leak and safety checks.
 *
 * Every whitespace-delimited token is held until a trailing whitespace character arrives (or
 * `flush()` is called at the end of the step) so an identifier, UUID, snake_case key,
 * `<name>` placeholder, or secret key split across chunks is checked in full before a single
 * character of it can be emitted. A tag is held until it is whole, and then taken out as
 * `cleanParentMarkup` does ("<name>Milo</name>" streams as "Milo", LUL-115). If any check
 * trips after clean text was already streamed, the gate blocks further emission for this step
 * and emits `reset`.
 */
export function createStreamTextGate(options: StreamTextGateOptions = {}): StreamTextGate {
  const gate = createCheckedTextGate(options);
  return options.hourCycle ? timesInHourCycle(gate, options.hourCycle) : gate;
}

/**
 * A time is not sent until this many characters follow its first digit (or the reply ends):
 * what makes it a time, and which, is all in by then ("22:4" + "9", "3:45" + " A" + "M.",
 * "10:30 until 11:15" + " PM").
 */
const TIME_SETTLE_CHARS = 48;
/** How many earlier places are tried for the end of a release when the first one is not safe. */
const MAX_CUT_TRIES = 4;

/**
 * LUL-120: `gate` with the times of its text in `cycle` (`replyInHourCycle`). Text with no
 * number in it goes out as it comes. From a number on, the text waits until the number is
 * settled, so no part of a time is sent before the whole of it is known. All the text sent is
 * the start of the whole reply rewritten at once: nothing is lost or sent twice, and
 * `emittedText` after `flush()` is `replyInHourCycle` of what `gate` let through (with the
 * space at its end, if any, put back after).
 */
function timesInHourCycle(gate: StreamTextGate, cycle: HourCycle): StreamTextGate {
  // What `gate` released, as the model wrote it, and what was sent of it, rewritten.
  let raw = "";
  let emitted = "";
  let emittedAny = false;
  const rewrite = (text: string) => replyInHourCycle(text, cycle);

  const clear = (): TextGateOutput[] => {
    raw = "";
    emitted = "";
    if (!emittedAny) return [];
    emittedAny = false;
    return [{ type: "reset" }];
  };

  /** The rewritten text that can be sent now: up to the first number that is not settled. */
  const settled = (whole: string): string | undefined => {
    const starts = [...raw.matchAll(/\d[\d:]*/g)].map((match) => match.index);
    const open = starts.find((start) => raw.length - start < TIME_SETTLE_CHARS) ?? raw.length;
    // A cut is safe when the two sides read the same apart as together (not inside a range
    // like "10:30 until 11:15 PM"). If not, an earlier number is tried.
    const cuts = [open, ...starts.filter((start) => start < open).reverse()];
    for (const cut of cuts.slice(0, MAX_CUT_TRIES)) {
      const head = rewrite(raw.slice(0, cut));
      // Nothing new at this cut. An earlier cut gives a shorter text still in all but odd
      // cases, and it is checked like any other, so the search goes on to its end.
      if (head.length <= emitted.length) continue;
      if (head.startsWith(emitted) && head + rewrite(raw.slice(cut)) === whole) return head;
    }
    return undefined;
  };

  const take = (events: TextGateOutput[], final: boolean): TextGateOutput[] => {
    const out: TextGateOutput[] = [];
    for (const event of events) {
      if (event.type === "reset") out.push(...clear());
      else raw += event.text;
    }
    // At the end the times are read with no space after the text, as in the saved reply, which
    // has none (`runTurn`): there "7 a.m." keeps its dot as the end of the sentence. The space
    // is still sent, as it may have been already.
    const body = final ? raw.trimEnd() : raw;
    const whole = rewrite(body) + raw.slice(body.length);
    const ready = final ? whole : settled(whole);
    if (ready === undefined || ready === emitted) return out;
    // Only at the end, and not expected: text already sent that the whole reply does not start
    // with. The client starts again and gets all of it.
    if (!ready.startsWith(emitted)) {
      const kept = raw;
      out.push(...clear());
      raw = kept;
    }
    out.push({ type: "delta", text: ready.slice(emitted.length) });
    emitted = ready;
    emittedAny = true;
    return out;
  };

  return {
    get emittedText() {
      return emitted;
    },
    get hasEmitted() {
      return emittedAny;
    },
    get isBlocked() {
      return gate.isBlocked;
    },
    push: (chunk) => take(gate.push(chunk), false),
    flush: () => take(gate.flush(), true),
    reset() {
      gate.reset();
      return clear();
    },
  };
}

function createCheckedTextGate(options: StreamTextGateOptions): StreamTextGate {
  const maxChars = options.maxChars ?? DEFAULT_MAX_CHARS;
  const minLookback = Math.max(SAFETY_LOOKBACK_CHARS, (options.secretKey?.length ?? 0) + 32);
  let emitted = "";
  let pending = "";
  let lastHeldLeakCheckLen = 0;
  let blocked = false;
  let capped = false;
  let emittedAny = false;

  // Incremental line-start filter that holds back trailing line breaks and any prefix of
  // `Suggest:` so the follow-up suggestion marker line is never emitted even partially.
  let atLineStart = true;
  let inSuggestLine = false;
  let pendingBreaks = "";
  let linePrefix = "";
  let hasBody = false;

  const resetLineFilter = () => {
    atLineStart = true;
    inSuggestLine = false;
    pendingBreaks = "";
    linePrefix = "";
    hasBody = false;
  };

  const filterVisibleChunk = (raw: string): string => {
    let out = "";
    for (let i = 0; i < raw.length; i += 1) {
      const ch = raw[i]!;
      if (inSuggestLine) {
        if (ch === "\n") {
          inSuggestLine = false;
          atLineStart = true;
          linePrefix = "";
        }
        continue;
      }
      if (atLineStart) {
        if (ch === "\n" || ch === "\r") {
          if (linePrefix.length > 0) {
            const state = classifySuggestLinePrefix(linePrefix);
            const trimmed = linePrefix.replace(/^[ \t]+/, "");
            if (state === "match") {
              linePrefix = "";
            } else if (trimmed.length === 0) {
              pendingBreaks += linePrefix + ch;
              linePrefix = "";
            } else {
              out += (hasBody ? pendingBreaks : "") + linePrefix;
              hasBody = true;
              pendingBreaks = ch;
              linePrefix = "";
            }
          } else {
            pendingBreaks += ch;
          }
          continue;
        }
        linePrefix += ch;
        const state = classifySuggestLinePrefix(linePrefix);
        if (state === "match") {
          inSuggestLine = true;
          linePrefix = "";
        } else if (state === "no") {
          atLineStart = false;
          out += (hasBody ? pendingBreaks : "") + linePrefix;
          hasBody = true;
          pendingBreaks = "";
          linePrefix = "";
        }
        continue;
      }
      if (ch === "\n" || ch === "\r") {
        atLineStart = true;
        pendingBreaks += ch;
      } else {
        out += ch;
      }
    }
    return out;
  };

  const flushLineFilter = (): string => {
    let out = "";
    if (!inSuggestLine && atLineStart && linePrefix.length > 0) {
      const trimmed = linePrefix.replace(/^[ \t]+/, "");
      if (trimmed.length > 0 && classifySuggestLinePrefix(linePrefix) !== "match") {
        out = (hasBody ? pendingBreaks : "") + linePrefix;
      }
    }
    resetLineFilter();
    return out;
  };

  const isDisallowed = (candidate: string): boolean =>
    findInternalLeak(candidate) !== undefined ||
    hasSecretKeyLeak(candidate, options.secretKey) ||
    holdsNamePlaceholder(candidate) ||
    unsafeAdvice(candidate, options.babyName, options.ageDays) !== undefined;

  const trip = (): TextGateOutput[] => {
    blocked = true;
    pending = "";
    lastHeldLeakCheckLen = 0;
    resetLineFilter();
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
      if (blocked || capped || chunk.length === 0) return [];
      const visible = filterVisibleChunk(storable(chunk));
      if (visible.length === 0) return [];
      pending += visible;
      if (emitted.length === 0) {
        pending = pending.trimStart();
        if (pending.length === 0) return [];
      }

      // Cut after the last whitespace character so any incomplete trailing token stays
      // buffered. LUL-115: a tag ("<na", "<name>Milo</na", '<a href="x">') stays whole, with
      // the spaces inside it, until it can be cleaned or checked.
      // A tag that never closes is not waited for without end: it is a leak as it is.
      if (findRunawayTag(pending) !== undefined) return trip();
      const lastWs = markupCutIndex(pending) - 1;
      if (lastWs === -1) {
        // Nothing to release yet. A long piece with no space outside its tags is checked once
        // per `MAX_HELD_BEFORE_LEAK_CHECK` new chars so a whole tag in it ("x<a b=1 c>y")
        // trips without scanning on every character push.
        if (pending.length - lastHeldLeakCheckLen >= MAX_HELD_BEFORE_LEAK_CHECK) {
          lastHeldLeakCheckLen = pending.length;
          if (
            findInternalLeak(stripParentMarkup(pending.slice(0, markupHoldIndex(pending)))) !==
            undefined
          ) {
            return trip();
          }
        }
        return [];
      }

      let fullReleasable = stripParentMarkup(pending.slice(0, lastWs + 1));
      const remainder = pending.slice(lastWs + 1);
      if (emitted.length === 0) fullReleasable = fullReleasable.trimStart();
      if (fullReleasable.length === 0) {
        pending = remainder;
        lastHeldLeakCheckLen = 0;
        return [];
      }

      // LUL-122: incremental check over the look-back window + newly releasable text (before
      // applying maxChars so a disallowed token straddling the cap is caught). `flush()` keeps
      // the full-text `isDisallowed(emitted + tail)` backstop.
      if (isDisallowed(incrementalCheckWindow(emitted, fullReleasable, minLookback))) return trip();

      const budget = maxChars - emitted.length;
      if (budget <= 0) {
        if (isDisallowed(emitted)) return trip();
        capped = true;
        pending = "";
        lastHeldLeakCheckLen = 0;
        return [];
      }
      if (fullReleasable.length > budget) {
        const safeSlice = cutAtSafeBoundary(fullReleasable, budget);
        // Full-text backstop before capping so capped streams never skip full-text validation.
        if (isDisallowed(emitted + safeSlice)) return trip();
        capped = true;
        pending = "";
        lastHeldLeakCheckLen = 0;
        if (safeSlice.length === 0) return [];
        emitted += safeSlice;
        emittedAny = true;
        return [{ type: "delta", text: safeSlice }];
      }

      emitted += fullReleasable;
      pending = remainder;
      lastHeldLeakCheckLen = 0;
      emittedAny = true;
      return [{ type: "delta", text: fullReleasable }];
    },

    flush(): TextGateOutput[] {
      if (blocked || capped) {
        pending = "";
        lastHeldLeakCheckLen = 0;
        resetLineFilter();
        return [];
      }
      pending += flushLineFilter();
      let tail = stripParentMarkup(pending).trimEnd();
      if (emitted.length === 0) tail = tail.trimStart();
      pending = "";
      lastHeldLeakCheckLen = 0;
      if (emitted.length === 0 && tail.length === 0) return [];

      // Full-text backstop always runs in flush(), even when push() already released all text
      // (tail.length === 0), catching clauses longer than MAX_CLAUSE_LOOKBACK_CHARS.
      if (isDisallowed(emitted + tail)) return trip();
      if (tail.length === 0) return [];

      const budget = maxChars - emitted.length;
      if (budget <= 0) {
        capped = true;
        return [];
      }
      if (tail.length > budget) {
        capped = true;
        tail = cutAtSafeBoundary(tail, budget);
        if (tail.length === 0) return [];
      }

      emitted += tail;
      emittedAny = true;
      return [{ type: "delta", text: tail }];
    },

    reset(): TextGateOutput[] {
      pending = "";
      lastHeldLeakCheckLen = 0;
      resetLineFilter();
      blocked = false;
      capped = false;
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
  /** Trailing UTF-16 high surrogate held until its low surrogate arrives in the next chunk. */
  private pendingHighSurrogate = "";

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
          this.pendingHighSurrogate = "";
        } else {
          this.state = "done";
        }
        continue;
      }

      if (this.state === "in_value") {
        const decoded = this.readStringChar(ch);
        if (decoded === null) continue;
        if (decoded === "END") {
          if (this.pendingHighSurrogate) {
            out += this.pendingHighSurrogate;
            this.pendingHighSurrogate = "";
          }
          this.state = "done";
          break;
        }
        if (decoded.length === 0) continue;
        const code = decoded.charCodeAt(0);
        if (this.pendingHighSurrogate) {
          if (code >= 0xdc00 && code <= 0xdfff) {
            out += this.pendingHighSurrogate + decoded;
            this.pendingHighSurrogate = "";
            continue;
          }
          out += this.pendingHighSurrogate;
          this.pendingHighSurrogate = "";
        }
        if (code >= 0xd800 && code <= 0xdbff) {
          this.pendingHighSurrogate = decoded;
        } else {
          out += decoded;
        }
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
