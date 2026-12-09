/**
 * The one conversation per baby (spec 5.7). The parent's chat and the planner's work share
 * it, so the model keeps context across the day.
 *
 * Rows of one turn are written together at the end of the turn, so a turn is never
 * interleaved with another.
 *
 * | kind        | written by                         | shown to the parent        |
 * |-------------|------------------------------------|----------------------------|
 * | parent      | a chat message or an answer        | yes                        |
 * | trigger     | the server (event, hard limit)     | no                         |
 * | tool_call   | the model's step, as it sent it    | no                         |
 * | tool_result | the server's answer to one call    | no                         |
 * | work        | the server, when a plan was saved  | "Lull updated the plan"    |
 * | receipt     | a write tool                       | yes, small, with Undo      |
 * | question    | ask_question                       | yes                        |
 * | model_text  | the model's reply                  | in chat turns only         |
 * | summary     | compaction                         | no                         |
 */
import { and, asc, desc, eq, gt, inArray } from "drizzle-orm";

import type { Db, Tx } from "../db/client";
import { chatMessage, question } from "../db/schema";
import type { ChatMessage as ModelMessage } from "../llm/openrouter";
import { questionJson } from "../questions";
import { clock } from "../time";

export type ChatRow = typeof chatMessage.$inferSelect;
export type ChatKind = ChatRow["kind"];

export const WORK_TEXT = "Lull updated the plan";

export interface NewChatRow {
  kind: ChatKind;
  visible: boolean;
  content: Record<string, unknown>;
  memberId?: string | null;
}

/**
 * Postgres cannot store a NUL character or half of a surrogate pair in jsonb, and a model can
 * write either. They are taken out, so a turn is never lost to one odd character.
 */
export function storable<T>(value: T): T {
  if (typeof value === "string") {
    return value.replaceAll("\u0000", "").toWellFormed() as T;
  }
  if (Array.isArray(value)) return value.map((item) => storable(item)) as T;
  if (value && typeof value === "object") {
    return Object.fromEntries(
      Object.entries(value).map(([key, item]) => [storable(key), storable(item)]),
    ) as T;
  }
  return value;
}

export async function insertChatRows(
  tx: Db | Tx,
  babyId: string,
  rows: NewChatRow[],
  now: Date,
): Promise<ChatRow[]> {
  if (rows.length === 0) return [];
  return tx
    .insert(chatMessage)
    .values(
      rows.map((row) => ({
        babyId,
        memberId: row.memberId ?? null,
        kind: row.kind,
        visible: row.visible,
        content: storable(row.content),
        createdAt: now,
      })),
    )
    .returning();
}

/** How many of the last visible rows `GET /api/chat` returns. */
const VISIBLE_LIMIT = 300;

/** A chat row the way the app reads it (ios/API.md "ChatMessage"). */
export interface ChatMessageJson {
  id: string;
  kind: "parent" | "model" | "work" | "receipt" | "question";
  text: string;
  createdAt: string;
  undo?: unknown;
  question?: unknown;
  safety?: "doctor";
}

type QuestionRow = typeof question.$inferSelect;

function rowJson(row: ChatRow, questions: Map<string, QuestionRow>, now: Date): ChatMessageJson {
  const content = row.content as Record<string, unknown>;
  const base = { id: row.id, createdAt: row.createdAt.toISOString() };
  const text = typeof content.text === "string" ? content.text : "";
  switch (row.kind) {
    case "parent":
      return { ...base, kind: "parent", text };
    case "work":
      return { ...base, kind: "work", text: WORK_TEXT };
    case "receipt":
      return { ...base, kind: "receipt", text, ...(content.undo ? { undo: content.undo } : {}) };
    case "question": {
      const set = questions.get(String(content.questionId));
      // Only a set that can still be answered carries its items.
      const open = set ? questionJson(set, now) : undefined;
      return { ...base, kind: "question", text, ...(open ? { question: open } : {}) };
    }
    default:
      return {
        ...base,
        kind: "model",
        text,
        ...(content.safety === "doctor" ? { safety: "doctor" as const } : {}),
      };
  }
}

/**
 * Turns stored rows into what the app shows. Hidden rows are left out. "Lull updated the
 * plan" rows with no parent message between them collapse into the last one; receipts stay.
 */
export async function toChatJson(
  db: Db | Tx,
  rows: ChatRow[],
  now: Date,
): Promise<ChatMessageJson[]> {
  const visible = rows.filter((row) => row.visible).sort((a, b) => a.seq - b.seq);
  const ids = visible
    .filter((row) => row.kind === "question")
    .map((row) => String((row.content as { questionId?: unknown }).questionId));
  const sets = ids.length ? await db.select().from(question).where(inArray(question.id, ids)) : [];
  const byId = new Map(sets.map((set) => [set.id, set]));

  const out: ChatMessageJson[] = [];
  let lastWork = -1;
  for (const row of visible) {
    const message = rowJson(row, byId, now);
    if (message.kind === "parent") lastWork = -1;
    if (message.kind === "work") {
      if (lastWork !== -1) out.splice(lastWork, 1);
      lastWork = out.length;
    }
    out.push(message);
  }
  return out;
}

export async function listChat(db: Db, babyId: string, now: Date): Promise<ChatMessageJson[]> {
  const rows = await db
    .select()
    .from(chatMessage)
    .where(and(eq(chatMessage.babyId, babyId), eq(chatMessage.visible, true)))
    .orderBy(desc(chatMessage.seq))
    .limit(VISIBLE_LIMIT);
  return toChatJson(db, rows, now);
}

/* ------------------------------------------------------------------------------------------ */

/** The last turns the model sees word for word (spec 5.7: about 40). */
export const VERBATIM_TURNS = 40;
/** Compaction runs when this many turns are waiting beyond the verbatim ones. */
export const COMPACT_SLACK_TURNS = 10;
/** The stored result of a read tool is cut to this length; the model can read again. */
export const STORED_RESULT_CHARS = 2_000;

const startsTurn = (row: ChatRow) => row.kind === "parent" || row.kind === "trigger";

/** Groups rows into turns: a parent or trigger row and everything up to the next one. */
export function splitTurns(rows: ChatRow[]): ChatRow[][] {
  const turns: ChatRow[][] = [];
  for (const row of rows) {
    if (startsTurn(row) || turns.length === 0) turns.push([row]);
    else turns.at(-1)!.push(row);
  }
  return turns;
}

/** The rows after the rolling summary, oldest first. */
export async function rowsAfter(db: Db | Tx, babyId: string, seq: number): Promise<ChatRow[]> {
  return db
    .select()
    .from(chatMessage)
    .where(and(eq(chatMessage.babyId, babyId), gt(chatMessage.seq, seq)))
    .orderBy(asc(chatMessage.seq));
}

/** One stored row as a message for the model, or undefined for rows the model does not need. */
function modelMessage(row: ChatRow, timeZone: string): ModelMessage | undefined {
  const content = row.content as Record<string, unknown>;
  const at = clock(row.createdAt, timeZone);
  switch (row.kind) {
    case "parent":
      return { role: "user", content: `Parent (${at}): ${String(content.text ?? "")}` };
    case "trigger":
      return { role: "user", content: `[${at}] ${String(content.text ?? "")}` };
    case "tool_call":
      return content.message as ModelMessage;
    case "tool_result": {
      return {
        role: "tool",
        tool_call_id: String(content.toolCallId ?? ""),
        content: String(content.content ?? ""),
      };
    }
    case "model_text":
      // A line the server wrote in the model's place is not the model's own words, and a
      // line sent with the reply tool is in that tool call already.
      return content.byServer === true || content.viaTool === true
        ? undefined
        : { role: "assistant", content: String(content.text ?? "") };
    default:
      return undefined;
  }
}

/**
 * The stored turns as messages for the model: the last `VERBATIM_TURNS`, word for word.
 * A request without tools cannot carry earlier tool calls (providers refuse that), so those
 * are left out then.
 */
export function historyMessages(
  rows: ChatRow[],
  timeZone: string,
  withTools = true,
): ModelMessage[] {
  return splitTurns(rows)
    .slice(-VERBATIM_TURNS)
    .flat()
    .filter((row) => withTools || (row.kind !== "tool_call" && row.kind !== "tool_result"))
    .map((row) => modelMessage(row, timeZone))
    .filter((message): message is ModelMessage => message !== undefined);
}

/** A turn as plain text, for the compaction call. */
export function turnAsText(turn: ChatRow[], timeZone: string): string {
  const lines: string[] = [];
  for (const row of turn) {
    const content = row.content as Record<string, unknown>;
    const at = clock(row.createdAt, timeZone);
    if (row.kind === "parent") lines.push(`Parent (${at}): ${String(content.text)}`);
    else if (row.kind === "trigger") lines.push(`Server (${at}): ${String(content.text)}`);
    else if (row.kind === "model_text") lines.push(`Lull: ${String(content.text)}`);
    else if (row.kind === "receipt") lines.push(`Lull changed the log: ${String(content.text)}`);
    else if (row.kind === "tool_call") {
      const calls = (content.message as ModelMessage).tool_calls ?? [];
      const facts = calls
        .filter(
          (call) =>
            call.function.name === "set_profile_fact" || call.function.name === "ask_question",
        )
        .map((call) => `${call.function.name} ${call.function.arguments}`);
      const others = calls
        .map((call) => call.function.name)
        .filter((name) => name !== "set_profile_fact" && name !== "ask_question");
      if (facts.length > 0) lines.push(`Lull: ${facts.join("; ")}`);
      if (others.length > 0) lines.push(`Lull used: ${others.join(", ")}`);
    }
  }
  return lines.join("\n");
}
