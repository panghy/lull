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
import {
  RECEIPT_CLOCK,
  receiptInHourCycle,
  replyInHourCycle,
  type HourCycle,
} from "../hour-cycle";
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

/**
 * Where the words that triggered a doctor line were given (LUL-86): a chat message, an answer on Home, or an
 * onboarding answer. Stored as `content.origin` on the doctor row and sent as `safetyOrigin`; rows written
 * before LUL-86 have none.
 */
export const SAFETY_ORIGINS = ["home", "chat", "onboarding"] as const;
export type SafetyOrigin = (typeof SAFETY_ORIGINS)[number];

export function isSafetyOrigin(value: unknown): value is SafetyOrigin {
  return typeof value === "string" && (SAFETY_ORIGINS as readonly string[]).includes(value);
}

/** A chat row the way the app reads it (ios/API.md "ChatMessage"). */
export interface ChatMessageJson {
  id: string;
  kind: "parent" | "model" | "work" | "receipt" | "question";
  text: string;
  createdAt: string;
  undo?: unknown;
  question?: unknown;
  safety?: "doctor";
  /** On a doctor line only, when known: where its trigger was given (LUL-86). */
  safetyOrigin?: SafetyOrigin;
  suggestion?: string;
  /** Who sent it; on a parent row only, and only when the row has an author. */
  memberId?: string;
}

type QuestionRow = typeof question.$inferSelect;

function rowJson(
  row: ChatRow,
  questions: Map<string, QuestionRow>,
  now: Date,
  hourCycle: HourCycle | undefined,
): ChatMessageJson {
  const content = row.content as Record<string, unknown>;
  const base = { id: row.id, createdAt: row.createdAt.toISOString() };
  const text = typeof content.text === "string" ? content.text : "";
  switch (row.kind) {
    case "parent":
      return { ...base, kind: "parent", text, ...(row.memberId ? { memberId: row.memberId } : {}) };
    case "work":
      return { ...base, kind: "work", text: WORK_TEXT };
    case "receipt":
      // LUL-93: stored 24-hour (and marked so), sent in the app's hour cycle. An older
      // receipt is 12-hour with no AM/PM and stays as written.
      return {
        ...base,
        kind: "receipt",
        text: content.clock === RECEIPT_CLOCK ? receiptInHourCycle(text, hourCycle) : text,
        ...(content.undo ? { undo: content.undo } : {}),
      };
    case "question": {
      const set = questions.get(String(content.questionId));
      // Only a set that can still be answered carries its items.
      const open = set ? questionJson(set, now) : undefined;
      return { ...base, kind: "question", text, ...(open ? { question: open } : {}) };
    }
    default:
      // LUL-120: the reply is saved as the model wrote it; its times in the reading app's cycle.
      return {
        ...base,
        kind: "model",
        text: replyInHourCycle(text, hourCycle),
        ...(content.safety === "doctor" ? { safety: "doctor" as const } : {}),
        ...(content.safety === "doctor" && isSafetyOrigin(content.origin)
          ? { safetyOrigin: content.origin }
          : {}),
        ...(typeof content.suggestion === "string" && content.suggestion.length > 0
          ? { suggestion: content.suggestion }
          : {}),
      };
  }
}

/**
 * Turns stored rows into what the app shows. Hidden rows are left out. "Lull updated the
 * plan" rows with no parent message between them collapse into the last one; receipts stay,
 * with their times in `hourCycle` (12-hour when the app did not say: older builds; LUL-93),
 * and so do the model's replies (LUL-120).
 */
export async function toChatJson(
  db: Db | Tx,
  rows: ChatRow[],
  now: Date,
  hourCycle?: HourCycle,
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
    const message = rowJson(row, byId, now, hourCycle);
    if (message.kind === "parent") lastWork = -1;
    if (message.kind === "work") {
      if (lastWork !== -1) out.splice(lastWork, 1);
      lastWork = out.length;
    }
    out.push(message);
  }
  return out;
}

export async function listChat(
  db: Db,
  babyId: string,
  now: Date,
  hourCycle?: HourCycle,
): Promise<ChatMessageJson[]> {
  const rows = await db
    .select()
    .from(chatMessage)
    .where(and(eq(chatMessage.babyId, babyId), eq(chatMessage.visible, true)))
    .orderBy(desc(chatMessage.seq))
    .limit(VISIBLE_LIMIT);
  return toChatJson(db, rows, now, hourCycle);
}

/* ------------------------------------------------------------------------------------------ */

/** The last turns the model sees word for word (LUL-13 Phase 1b: 20, reduced from 40). */
export const VERBATIM_TURNS = 20;
/** Compaction runs when this many turns are waiting beyond the verbatim ones. */
export const COMPACT_SLACK_TURNS = 10;
/**
 * Hard safety cap on uncompacted turns replayed to the model when compaction has been skipped
 * or failing (well above the >30 compaction trigger so turns 1..30 stay strictly append-only).
 */
export const MAX_UNCOMPACTED_TURNS = VERBATIM_TURNS + 2 * COMPACT_SLACK_TURNS;
/** The stored result of a read tool is cut to this length; the model can read again. */
export const STORED_RESULT_CHARS = 2_000;

const startsTurn = (row: ChatRow) =>
  row.kind === "parent" ||
  (row.kind === "trigger" && (row.content as Record<string, unknown>).check !== true);

/** Groups rows into turns: a parent or non-check trigger row and everything up to the next one. */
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

/**
 * The most recent stored parent message for this baby (never assistant/model rows), used by
 * LUL-94's 2-hour head-injury doctor-line check.
 */
export async function latestParentMessage(
  db: Db | Tx,
  babyId: string,
): Promise<{ text: string; createdAt: Date } | null> {
  const [row] = await db
    .select({ content: chatMessage.content, createdAt: chatMessage.createdAt })
    .from(chatMessage)
    .where(and(eq(chatMessage.babyId, babyId), eq(chatMessage.kind, "parent")))
    .orderBy(desc(chatMessage.seq))
    .limit(1);
  if (!row) return null;
  const content = row.content as Record<string, unknown> | null;
  const text = typeof content?.text === "string" ? content.text : "";
  return text.length > 0 ? { text, createdAt: row.createdAt } : null;
}

/** Plan-mutation tools whose full arguments & totals are superseded by live `currentPlan` on replay. */
const PLAN_REPLAY_TOOLS: ReadonlySet<string> = new Set([
  "update_plan",
  "edit_plan_rows",
  "set_sleep_gradient",
]);

function compactPlanCallArguments(name: string, rawArguments: string, timeZone: string): string {
  const summary = callInBrief(name, rawArguments, timeZone);
  try {
    const args = JSON.parse(rawArguments) as Record<string, unknown>;
    if (name === "set_sleep_gradient") {
      return JSON.stringify({
        summary,
        ...(typeof args.sleepEventId === "string" ? { sleepEventId: args.sleepEventId } : {}),
      });
    }
    return JSON.stringify({
      summary,
      ...(typeof args.statusLine === "string" ? { statusLine: cut(args.statusLine, 160) } : {}),
    });
  } catch {
    return JSON.stringify({ summary });
  }
}

function compactPlanResultContent(rawContent: string): string {
  try {
    const parsed = JSON.parse(rawContent) as Record<string, unknown>;
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return rawContent;
    // Always preserve error payloads and failed server bounds-check messages verbatim.
    if ("error" in parsed || parsed.check === "failed") return rawContent;
    return JSON.stringify({
      ...(parsed.saved !== undefined ? { saved: parsed.saved } : { saved: true }),
      ...(Array.isArray(parsed.rows) ? { rows: parsed.rows } : {}),
      ...(Array.isArray(parsed.changed) ? { changed: parsed.changed } : {}),
      ...(Array.isArray(parsed.removed) ? { removed: parsed.removed } : {}),
    });
  } catch {
    return rawContent;
  }
}

/** One stored row as a message for the model, or undefined for rows the model does not need. */
function modelMessage(
  row: ChatRow,
  timeZone: string,
  planCallIds?: Set<string>,
): ModelMessage | undefined {
  const content = row.content as Record<string, unknown>;
  const at = clock(row.createdAt, timeZone);
  switch (row.kind) {
    case "parent":
      return { role: "user", content: `Parent (${at}): ${String(content.text ?? "")}` };
    case "trigger":
      return { role: "user", content: `[${at}] ${String(content.text ?? "")}` };
    case "tool_call": {
      const msg = content.message as ModelMessage;
      if (!msg.tool_calls || msg.tool_calls.length === 0) return msg;
      let compactedAny = false;
      const tool_calls = msg.tool_calls.map((tc) => {
        if (!PLAN_REPLAY_TOOLS.has(tc.function.name)) return tc;
        compactedAny = true;
        planCallIds?.add(tc.id);
        return {
          ...tc,
          function: {
            ...tc.function,
            arguments: compactPlanCallArguments(tc.function.name, tc.function.arguments, timeZone),
          },
        };
      });
      return compactedAny ? { ...msg, tool_calls } : msg;
    }
    case "tool_result": {
      const toolCallId = String(content.toolCallId ?? "");
      const toolName = typeof content.name === "string" ? content.name : "";
      const raw = String(content.content ?? "");
      const isPlanResult =
        PLAN_REPLAY_TOOLS.has(toolName) || (planCallIds?.has(toolCallId) ?? false);
      return {
        role: "tool",
        tool_call_id: toolCallId,
        content: isPlanResult ? compactPlanResultContent(raw) : raw,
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

/** The newest turn keeps its tool calls and results; older ones are replayed as a short record. */
export const FULL_TURNS = 1;
const RECORD_TEXT_CHARS = 300;

const cut = (text: string, max = RECORD_TEXT_CHARS) =>
  text.length > max ? `${text.slice(0, max)}…` : text;

/** One tool call in a few words: what it was about, not its arguments. */
function callInBrief(name: string, rawArguments: string, timeZone: string): string {
  let args: Record<string, any>;
  try {
    args = JSON.parse(rawArguments) as Record<string, any>;
  } catch {
    return name;
  }
  const at = (iso: unknown) => (typeof iso === "string" ? clock(new Date(iso), timeZone) : "?");
  switch (name) {
    case "update_plan":
      return `update_plan (${(Array.isArray(args.rows) ? args.rows : [])
        .map((row: any) => `${row.id} ${at(row.likely)}`)
        .join(", ")})`;
    case "edit_plan_rows":
      return `edit_plan_rows (${(Array.isArray(args.edits) ? args.edits : [])
        .map((edit: any) =>
          edit.remove === true ? `${edit.rowId} removed` : `${edit.rowId} ${at(edit.likely ?? edit.earliest)}`,
        )
        .join(", ")})`;
    case "set_sleep_gradient":
      return `set_sleep_gradient ${args.rowId}`;
    case "show_decision":
      return `show_decision "${cut(String(args.text ?? ""), 120)}"`;
    case "ask_question":
      return `ask_question ${(Array.isArray(args.questions) ? args.questions : [])
        .map((item: any) => `"${cut(String(item.text ?? ""), 100)}"`)
        .join(" ")}`;
    case "set_profile_fact":
      return `set_profile_fact ${args.key} = ${cut(JSON.stringify(args.value ?? null), 120)}`;
    case "log_event":
      return `log_event ${args.type} ${at(args.startAt)}${args.endAt ? `–${at(args.endAt)}` : ""}`;
    case "edit_event":
    case "delete_event":
      return `${name} ${args.eventId}`;
    default:
      return name;
  }
}

/**
 * An older turn as one short record: what started it, what Lull did and what Lull said. The
 * plan of that moment is not repeated: the current plan is in the context, and the arguments
 * of every old `update_plan` would be most of the request.
 */
function recordOfTurn(turn: ChatRow[], timeZone: string): ModelMessage | undefined {
  const refused = new Set<string>();
  for (const row of turn) {
    if (row.kind !== "tool_result") continue;
    const content = row.content as Record<string, unknown>;
    if (String(content.content ?? "").startsWith('{"error"'))
      refused.add(String(content.toolCallId));
  }
  let opening: string | undefined;
  const did: string[] = [];
  let said: string | undefined;
  for (const row of turn) {
    const content = row.content as Record<string, unknown>;
    const at = clock(row.createdAt, timeZone);
    if (row.kind === "parent")
      opening ??= `Parent (${at}): ${cut(String(content.text ?? ""), 600)}`;
    else if (row.kind === "trigger" && content.check !== true) {
      opening ??= `[${at}] ${cut(String(content.text ?? ""), 600)}`;
    } else if (row.kind === "tool_call") {
      for (const call of (content.message as ModelMessage).tool_calls ?? []) {
        if (refused.has(call.id)) continue;
        if (call.function.name === "reply") {
          try {
            said = String((JSON.parse(call.function.arguments) as { text?: unknown }).text ?? "");
          } catch {
            // A reply that could not be read was refused anyway.
          }
        } else did.push(callInBrief(call.function.name, call.function.arguments, timeZone));
      }
    } else if (row.kind === "model_text" && content.byServer !== true && content.viaTool !== true) {
      said = String(content.text ?? "");
    }
  }
  if (opening === undefined && did.length === 0 && said === undefined) return undefined;
  const then = [...did, ...(said ? [`said: "${cut(said)}"`] : [])];
  return {
    role: "user",
    content: [
      opening ?? "(earlier)",
      ...(then.length > 0 ? [`Lull then: ${then.join("; ")}`] : []),
    ].join("\n"),
  };
}

const hasReply = (turn: ChatRow[]) =>
  turn.some(
    (row) =>
      row.kind === "tool_call" ||
      (row.kind === "model_text" && (row.content as Record<string, unknown>).byServer !== true),
  );

/**
 * The stored turns since the last compaction summary as messages for the model. All turns
 * since `summaryThroughSeq` stay append-only (cut only when compaction runs after
 * `VERBATIM_TURNS + COMPACT_SLACK_TURNS`), so the older record prefix never shifts and
 * invalidates prompt-cache breakpoints between turns 20 and 30.
 *
 * The newest `FULL_TURNS` plus the newest parent-initiated chat turn with a model reply stay
 * in full (with tool calls and results), while older turns are replayed as one short record
 * each (`recordOfTurn`). Without that, a day of re-plans makes every request carry every old
 * plan.
 *
 * A request without tools cannot carry earlier tool calls (providers refuse that), so those
 * are left out then.
 */
export interface HistoryWithBoundary {
  messages: ModelMessage[];
  /**
   * Number of leading messages produced from all turns strictly before the rolling `FULL_TURNS`
   * tail (`index < Math.max(0, turns.length - FULL_TURNS)`), including older compacted record
   * turns and any older pinned full parent-initiated chat turn before the tail. This leading
   * slice stays byte-identical across consecutive plan turns (and during the next parent chat
   * turn before its reply is stored) until a newer replied parent turn replaces the pinned turn
   * or compaction runs.
   */
  stablePrefixCount: number;
}

export function historyMessagesWithBoundary(
  rows: ChatRow[],
  timeZone: string,
  withTools = true,
): HistoryWithBoundary {
  const turns = splitTurns(rows).slice(-MAX_UNCOMPACTED_TURNS);
  const tailFullStart = Math.max(0, turns.length - FULL_TURNS);
  const fullIndices = new Set<number>();
  for (let i = tailFullStart; i < turns.length; i += 1) {
    fullIndices.add(i);
  }
  for (let i = turns.length - 1; i >= 0; i -= 1) {
    const turn = turns[i]!;
    if (turn[0]?.kind === "parent" && hasReply(turn)) {
      fullIndices.add(i);
      break;
    }
  }
  const messages: ModelMessage[] = [];
  let stablePrefixCount = 0;
  for (let index = 0; index < turns.length; index += 1) {
    const turn = turns[index]!;
    if (fullIndices.has(index)) {
      const planCallIds = new Set<string>();
      for (const row of turn) {
        if (!withTools && (row.kind === "tool_call" || row.kind === "tool_result")) continue;
        const msg = modelMessage(row, timeZone, planCallIds);
        if (msg) {
          messages.push(msg);
          if (index < tailFullStart) stablePrefixCount += 1;
        }
      }
    } else {
      const record = recordOfTurn(turn, timeZone);
      if (record) {
        messages.push(record);
        if (index < tailFullStart) stablePrefixCount += 1;
      }
    }
  }
  return { messages, stablePrefixCount };
}

export function historyMessages(
  rows: ChatRow[],
  timeZone: string,
  withTools = true,
): ModelMessage[] {
  return historyMessagesWithBoundary(rows, timeZone, withTools).messages;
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
