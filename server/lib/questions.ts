/**
 * Model questions (spec 5.3 "Model questions"): one open set per baby, one to three items
 * (three to six in onboarding), each answered or skipped. A set expires on its own.
 */
import { randomUUID } from "node:crypto";

import { and, desc, eq, isNull, lte } from "drizzle-orm";
import { z } from "zod";

import type { Db, Tx } from "./db/client";
import { baby, question, type DreamFeedPreference } from "./db/schema";
import { HttpError, notFound } from "./http";
import type { QuestionAnswer, QuestionItem } from "./planner/types";
import { isStorableText, UNSTORABLE_TEXT } from "./text";

export type QuestionRow = typeof question.$inferSelect;
type StoredAnswers = Record<string, { option?: string; text?: string; skipped: boolean }>;

/** A set outside onboarding goes away after 5 to 15 minutes; the model picks within that. */
export const MIN_EXPIRES_MIN = 5;
export const MAX_EXPIRES_MIN = 15;
export const MAX_QUESTIONS = 3;
export const ONBOARDING_MIN_QUESTIONS = 3;
export const ONBOARDING_MAX_QUESTIONS = 6;
/** An onboarding set waits for the parent for a day. */
export const ONBOARDING_EXPIRES_MIN = 24 * 60;

/** Stable item id given to the onboarding dream-feed preference question. */
export const DREAM_FEED_QUESTION_ID = "dream_feed_preference";
export const DREAM_FEED_OPTION_OPEN = "Open to it";
export const DREAM_FEED_OPTION_OFF = "No dream feed";
export const DREAM_FEED_OPTION_UNSURE = "Not sure yet";

const DREAM_FEED_QUESTION_PATTERN = /\bdream[\s-]*feed\b/i;
const DIRECT_NEGATION_PATTERN =
  /\b(?:not|no|don'?t|do not|never|prefer not to|rather not)\s+(?:(?:do|have|need|give|try)\s+)?(?:open\b|want\b|(?:a\s+|any\s+)?dream[\s-]*feeds?\b)/;
const OPEN_SIGNAL_PATTERN = /^(?:open to it|open|yes\b)|\bopen to\b/;
const OFF_SIGNAL_PATTERN =
  /^(?:no dream feed|off|no\b)|\b(?:not open|never|prefer not|rather not)\b/;

/**
 * Deterministically maps an answer to the onboarding dream-feed question to `baby.dreamFeed`:
 * `"open"`, `"off"`, or `undefined` (for "Not sure yet", skipped, or unclear/mixed answers).
 */
export function mapDreamFeedAnswer(answer: {
  option?: string | null;
  text?: string | null;
  skipped?: boolean;
}): DreamFeedPreference | undefined {
  if (answer.skipped) return undefined;
  const raw = (answer.option ?? answer.text ?? "").trim().toLowerCase();
  if (!raw) return undefined;
  if (DIRECT_NEGATION_PATTERN.test(raw)) return "off";
  const hasOpen = OPEN_SIGNAL_PATTERN.test(raw);
  const hasOff = OFF_SIGNAL_PATTERN.test(raw);
  if (hasOpen && hasOff) return undefined;
  if (hasOff) return "off";
  if (hasOpen) return "open";
  return undefined;
}

export function clampExpiry(minutes: number | undefined): number {
  if (minutes === undefined || !Number.isFinite(minutes)) return MAX_EXPIRES_MIN;
  return Math.min(MAX_EXPIRES_MIN, Math.max(MIN_EXPIRES_MIN, Math.round(minutes)));
}

const itemsOf = (row: QuestionRow) => row.questions as QuestionItem[];
const answersOf = (row: QuestionRow) => (row.answers ?? {}) as StoredAnswers;

export function isOpen(row: QuestionRow, now: Date): boolean {
  return row.status === "open" && row.expiresAt.getTime() > now.getTime();
}

/** The set as the app reads it: only the items still waiting. Undefined when it is closed. */
export function questionJson(row: QuestionRow, now: Date) {
  if (!isOpen(row, now)) return undefined;
  const answered = answersOf(row);
  const items = itemsOf(row).filter((item) => answered[item.id] === undefined);
  if (items.length === 0) return undefined;
  return {
    id: row.id,
    items,
    askedAt: row.askedAt.toISOString(),
    expiresAt: row.expiresAt.toISOString(),
  };
}

/** The baby's open set, if any. Sets past their time are marked expired on the way. */
export async function openQuestion(
  db: Db | Tx,
  babyId: string,
  now: Date,
): Promise<QuestionRow | undefined> {
  await db
    .update(question)
    .set({ status: "expired" })
    .where(
      and(eq(question.babyId, babyId), eq(question.status, "open"), lte(question.expiresAt, now)),
    );
  const [row] = await db
    .select()
    .from(question)
    .where(and(eq(question.babyId, babyId), eq(question.status, "open")))
    .orderBy(desc(question.askedAt))
    .limit(1);
  return row;
}

/** Opens a new set. Only one set is open per baby: a new one replaces the old one. */
export async function createQuestionSet(
  tx: Db | Tx,
  babyId: string,
  questions: { text: string; options: string[]; allowText?: boolean }[],
  purpose: QuestionRow["purpose"],
  expiresInMin: number,
  now: Date,
): Promise<QuestionRow> {
  await tx
    .update(question)
    .set({ status: "replaced" })
    .where(and(eq(question.babyId, babyId), eq(question.status, "open")));
  let taggedDreamFeed = false;
  const items: QuestionItem[] = questions.map((item) => {
    const isDreamFeed =
      purpose === "onboarding" && !taggedDreamFeed && DREAM_FEED_QUESTION_PATTERN.test(item.text);
    if (isDreamFeed) taggedDreamFeed = true;
    return {
      id: isDreamFeed ? DREAM_FEED_QUESTION_ID : randomUUID(),
      text: item.text,
      options: item.options,
      allowText: item.allowText ?? false,
    };
  });
  const [row] = await tx
    .insert(question)
    .values({
      babyId,
      questions: items,
      purpose,
      askedAt: now,
      expiresAt: new Date(now.getTime() + expiresInMin * 60_000),
      status: "open",
      answers: {},
    })
    .returning();
  return row!;
}

const answerText = z.string().trim().min(1).max(500).refine(isStorableText, UNSTORABLE_TEXT);

export const answersBodySchema = z.strictObject({
  answers: z
    .array(
      z.object({
        itemId: z.string().min(1).max(64),
        option: answerText.nullish(),
        text: answerText.nullish(),
        skipped: z.boolean().optional(),
      }),
    )
    .min(1)
    .max(ONBOARDING_MAX_QUESTIONS),
});

export interface AnswerOutcome {
  set: QuestionRow;
  /** Every item is answered or skipped. */
  done: boolean;
  /** At least one item of the set has a real answer. */
  anyAnswered: boolean;
  /** The answers of this request, for the conversation: "Question? -> Answer". */
  lines: string[];
  /** Set when answering the onboarding dream-feed item updated `baby.dreamFeed`. */
  dreamFeedUpdated?: DreamFeedPreference;
}

/**
 * Stores answers and skips for a set of the caller's baby. Items left out stay open. An item
 * that already has an answer keeps it (a second tap changes nothing).
 */
export async function applyAnswers(
  db: Db,
  babyId: string,
  setId: string,
  answers: QuestionAnswer[],
  memberId: string,
  now: Date,
): Promise<AnswerOutcome> {
  return db.transaction(async (tx) => {
    const [row] = await tx
      .select()
      .from(question)
      .where(and(eq(question.id, setId), eq(question.babyId, babyId)))
      .for("update")
      .limit(1);
    if (!row) throw notFound("There is no such question.");
    if (!isOpen(row, now)) {
      if (row.status === "open") {
        await tx.update(question).set({ status: "expired" }).where(eq(question.id, row.id));
      }
      throw new HttpError(409, "question_closed", "This question is no longer open.");
    }

    const items = itemsOf(row);
    const stored = { ...answersOf(row) };
    const lines: string[] = [];
    let mappedDreamFeed: DreamFeedPreference | undefined;
    for (const answer of answers) {
      const item = items.find((candidate) => candidate.id === answer.itemId);
      if (!item)
        throw new HttpError(
          400,
          "invalid_request",
          `answers: no item ${answer.itemId} in this question`,
        );
      if (stored[item.id] !== undefined) continue;
      const option = answer.option ?? undefined;
      const text = answer.text ?? undefined;
      if (option !== undefined && !item.options.includes(option)) {
        throw new HttpError(
          400,
          "invalid_request",
          `answers: "${option}" is not an option of that item`,
        );
      }
      const skipped = answer.skipped === true || (option === undefined && text === undefined);
      stored[item.id] = skipped
        ? { skipped: true }
        : { ...(option ? { option } : {}), ...(text ? { text } : {}), skipped: false };
      if (row.purpose === "onboarding" && item.id === DREAM_FEED_QUESTION_ID) {
        const mapped = mapDreamFeedAnswer({ option, text, skipped });
        if (mapped !== undefined) mappedDreamFeed = mapped;
      }
      const said = skipped ? "(no answer)" : [option, text].filter(Boolean).join(" - ");
      lines.push(`${item.text} -> ${said}`);
    }

    let dreamFeedUpdated: DreamFeedPreference | undefined;
    if (mappedDreamFeed !== undefined) {
      const [updatedBaby] = await tx
        .update(baby)
        .set({ dreamFeed: mappedDreamFeed })
        .where(and(eq(baby.id, babyId), isNull(baby.dreamFeed)))
        .returning({ id: baby.id });
      if (updatedBaby) dreamFeedUpdated = mappedDreamFeed;
    }

    const done = items.every((item) => stored[item.id] !== undefined);
    const [updated] = await tx
      .update(question)
      .set({ answers: stored, answeredBy: memberId, ...(done ? { status: "done" as const } : {}) })
      .where(eq(question.id, row.id))
      .returning();
    return {
      set: updated!,
      done,
      anyAnswered: Object.values(stored).some((answer) => !answer.skipped),
      lines,
      ...(dreamFeedUpdated !== undefined ? { dreamFeedUpdated } : {}),
    };
  });
}

/** Every question and its answer, for the model: "Question? -> Answer". */
export function answeredLines(row: QuestionRow): string[] {
  const stored = answersOf(row);
  return itemsOf(row).map((item) => {
    const answer = stored[item.id];
    const said =
      !answer || answer.skipped
        ? "(no answer)"
        : [answer.option, answer.text].filter(Boolean).join(" - ");
    return `${item.text} -> ${said}`;
  });
}
