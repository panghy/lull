/**
 * Extracting and validating the single optional follow-up prompt (`Suggest: …`) that the
 * model appends on a final line of chat replies.
 *
 * The marker line is always stripped from visible reply text (and held back during SSE
 * streaming by `StreamTextGate`). Only short, safe, leak-free, non-medical prompts pass;
 * otherwise callers fall back to `DEFAULT_CHAT_SUGGESTION`.
 */
import {
  cleanParentMarkup,
  findInternalLeak,
  holdsNamePlaceholder,
  NAME_PLACEHOLDER,
  writeBabyName,
  PLAN_ROW_ID_RE,
  unsafeAdvice,
} from "../planner/guards";

import { storable } from "./store";
import { hasSecretKeyLeak } from "./stream";

/**
 * Default fallback suggestions rotated deterministically per turn when the model omits or fails
 * validation. Index 0 is also used when a thread is empty.
 */
export const DEFAULT_CHAT_SUGGESTIONS = [
  "What can you do?",
  "How is today going?",
  "Log a feed for me",
] as const;

/** Sensible fallback suggestion when the thread is empty. */
export const DEFAULT_CHAT_SUGGESTION = DEFAULT_CHAT_SUGGESTIONS[0];

/** Deterministically picks a fallback suggestion for `seed` (typically the parent-turn index). */
export function defaultChatSuggestion(seed = 0): string {
  const n = Number.isFinite(seed) ? Math.abs(Math.trunc(seed)) : 0;
  return DEFAULT_CHAT_SUGGESTIONS[n % DEFAULT_CHAT_SUGGESTIONS.length]!;
}

const MAX_SUGGESTION_CHARS = 64;
const MAX_SUGGESTION_WORDS = 10;

const SUGGEST_LINE_RE =
  /^[ \t]*(?:[-•*][ \t]+)?(?:\*\*suggest(?::\*\*|\*\*:|:)|suggest:)[ \t]*(.*)$/i;

/** Reject medical dosing/medication/diagnosis questions as tappable suggestions. */
const MEDICAL_SUGGESTION_RE =
  /\b(?:tylenol|ibuprofen|paracetamol|acetaminophen|motrin|advil|calpol|nurofen|melatonin|benadryl|diphenhydramine|antibiotics?|medications?|medicines?|dosages?|doses?|diagnos(?:e|is)|prescri(?:be|ption)|suppositor(?:y|ies))\b/i;

export interface ExtractSuggestionOptions {
  babyName?: string | null;
  ageDays?: number | null;
  secretKey?: string;
}

export interface ExtractedChatReply {
  text: string;
  suggestion: string | null;
}

function unwrapCandidate(raw: string): string {
  let out = storable(raw).trim();
  // Strip a leading list bullet if the model formatted the line as "- …" or "• …".
  out = out.replace(/^[-•*]\s+/, "").trim();
  // Strip an unmatched trailing bold marker from lines formatted like `**Suggest: Log a bottle**`.
  if (out.endsWith("**") && !out.startsWith("**")) {
    out = out.slice(0, -2).trim();
  }
  // Unwrap simple matching markdown emphasis or surrounding quotes.
  for (let i = 0; i < 3; i += 1) {
    const before = out;
    if (out.length >= 4 && out.startsWith("**") && out.endsWith("**")) {
      out = out.slice(2, -2).trim();
    } else if (
      out.length >= 2 &&
      ((out.startsWith('"') && out.endsWith('"')) ||
        (out.startsWith("'") && out.endsWith("'")) ||
        (out.startsWith("“") && out.endsWith("”")) ||
        (out.startsWith("`") && out.endsWith("`")) ||
        (out.startsWith("*") && out.endsWith("*")))
    ) {
      out = out.slice(1, -1).trim();
    }
    if (out === before) break;
  }
  return out.replace(/\s+/g, " ").trim();
}

function sanitizeSuggestion(
  raw: string,
  options: ExtractSuggestionOptions,
): string | null {
  let cleaned = unwrapCandidate(raw);
  if (!cleaned) return null;

  // LUL-115: "<name>Milo</name>" reads "Milo", and a simple tag goes, before the name is put in.
  cleaned = cleanParentMarkup(cleaned);
  if (cleaned.includes(NAME_PLACEHOLDER)) {
    const name = options.babyName?.trim();
    if (!name) return null;
    cleaned = writeBabyName(cleaned, name);
  }
  if (holdsNamePlaceholder(cleaned)) return null;
  if (!/\p{L}|\p{N}/u.test(cleaned)) return null;
  if (cleaned.length > MAX_SUGGESTION_CHARS) return null;
  if (cleaned.split(/\s+/).length > MAX_SUGGESTION_WORDS) return null;

  if (findInternalLeak(cleaned) !== undefined) return null;
  if (PLAN_ROW_ID_RE.test(cleaned)) return null;
  if (hasSecretKeyLeak(cleaned, options.secretKey)) return null;
  if (unsafeAdvice(cleaned, options.babyName, options.ageDays) !== undefined) return null;
  if (MEDICAL_SUGGESTION_RE.test(cleaned)) return null;

  return cleaned;
}

/**
 * Strips all `Suggest:` lines from `rawText` and returns the trimmed visible body plus the
 * first validated suggestion (or `null` when missing, malformed, or blocked by leak/safety
 * checks).
 */
export function extractChatSuggestion(
  rawText: string,
  options: ExtractSuggestionOptions = {},
): ExtractedChatReply {
  const lines = rawText.split(/\r?\n/);
  const bodyLines: string[] = [];
  const candidates: string[] = [];

  for (const line of lines) {
    const match = SUGGEST_LINE_RE.exec(line);
    if (match) {
      candidates.push(match[1] ?? "");
    } else {
      bodyLines.push(line);
    }
  }

  const text = bodyLines.join("\n").trim();
  const suggestion =
    candidates.length > 0 ? sanitizeSuggestion(candidates[0]!, options) : null;
  return { text, suggestion };
}
