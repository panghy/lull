import { describe, expect, it } from "vitest";

import {
  FULL_TURNS,
  historyMessages,
  splitTurns,
  storable,
  turnAsText,
  VERBATIM_TURNS,
  type ChatRow,
} from "./store";

let seq = 0;
function chatRow(
  kind: ChatRow["kind"],
  content: Record<string, unknown>,
  at = "2026-12-08T15:00:00Z",
): ChatRow {
  seq += 1;
  return {
    id: `m${seq}`,
    babyId: "b",
    memberId: null,
    kind,
    visible: true,
    content,
    createdAt: new Date(at),
    seq,
  };
}

const call = (id: string, name: string, args: unknown) => ({
  id,
  type: "function",
  function: { name, arguments: JSON.stringify(args) },
});

describe("the stored thread as model messages", () => {
  const turn = [
    chatRow("parent", { text: "he napped 2:10 to 3:05" }, "2026-12-08T20:30:00Z"),
    chatRow("tool_call", {
      message: {
        role: "assistant",
        content: null,
        tool_calls: [
          call("c1", "log_event", { type: "sleep" }),
          call("c2", "reply", { text: "Logged." }),
        ],
      },
    }),
    chatRow("tool_result", { toolCallId: "c1", name: "log_event", content: '{"logged":true}' }),
    chatRow("tool_result", { toolCallId: "c2", name: "reply", content: '{"sent":true}' }),
    chatRow("work", { status: "fresh" }),
    chatRow("receipt", { text: "Logged nap 2:10–3:05", undo: { op: "delete", eventId: "e" } }),
    chatRow("model_text", { text: "Logged.", viaTool: true }),
  ];

  it("replays a turn in the chat format, with each tool result after its call", () => {
    expect(historyMessages(turn, "America/New_York")).toEqual([
      { role: "user", content: "Parent (15:30): he napped 2:10 to 3:05" },
      {
        role: "assistant",
        content: null,
        tool_calls: [
          call("c1", "log_event", { type: "sleep" }),
          call("c2", "reply", { text: "Logged." }),
        ],
      },
      { role: "tool", tool_call_id: "c1", content: '{"logged":true}' },
      { role: "tool", tool_call_id: "c2", content: '{"sent":true}' },
    ]);
  });

  it("replays plain replies, triggers and server checks, and skips lines the server wrote", () => {
    const rows = [
      chatRow("trigger", { text: "Cue at 15:00: grumpy." }, "2026-12-08T20:00:00Z"),
      chatRow("model_text", { text: "Noted." }),
      chatRow("parent", { text: "fever 38.5" }, "2026-12-08T20:05:00Z"),
      chatRow("model_text", { text: "Call your doctor.", safety: "doctor", byServer: true }),
      chatRow("model_text", { text: "I could not reach the model.", byServer: true }),
      chatRow("summary", { text: "old" }),
      chatRow("question", { text: "Hungry?", questionId: "q" }),
    ];

    // Single-turn thread: newest turn replays in full (trigger + plain reply).
    expect(historyMessages(rows.slice(0, 2), "America/New_York")).toEqual([
      { role: "user", content: "[15:00] Cue at 15:00: grumpy." },
      { role: "assistant", content: "Noted." },
    ]);

    // With a newer turn after it (FULL_TURNS = 1), the older trigger turn becomes a compact
    // record and the newest turn skips lines the server wrote.
    expect(historyMessages(rows, "America/New_York")).toEqual([
      { role: "user", content: '[15:00] Cue at 15:00: grumpy.\nLull then: said: "Noted."' },
      { role: "user", content: "Parent (15:05): fever 38.5" },
    ]);
  });

  it("keeps the last 40 turns, cut at a turn boundary: old ones as records, the newest in full", () => {
    const rows: ChatRow[] = [];
    for (let i = 1; i <= VERBATIM_TURNS + 5; i += 1) {
      rows.push(
        chatRow("parent", { text: `message ${i}` }),
        chatRow("model_text", { text: `answer ${i}` }),
      );
    }

    const messages = historyMessages(rows, "UTC");

    // 39 records of one message each, then 1 full turn of two messages.
    expect(FULL_TURNS).toBe(1);
    expect(messages).toHaveLength(VERBATIM_TURNS - FULL_TURNS + FULL_TURNS * 2);
    expect(messages[0]).toEqual({
      role: "user",
      content: 'Parent (15:00): message 6\nLull then: said: "answer 6"',
    });
    expect(messages.slice(-2)).toEqual([
      { role: "user", content: "Parent (15:00): message 45" },
      { role: "assistant", content: "answer 45" },
    ]);
  });

  it("replays an older turn as a record: what happened, what Lull did and said, no arguments", () => {
    const planArgs = {
      rows: [
        {
          id: "nap-2",
          kind: "nap",
          earliest: "2026-12-08T17:30:00Z",
          likely: "2026-12-08T17:45:00Z",
          latest: "2026-12-08T18:00:00Z",
          why: "A long explanation that must not be replayed.",
        },
        {
          id: "bedtime",
          kind: "bedtime",
          earliest: "2026-12-09T00:00:00Z",
          likely: "2026-12-09T00:15:00Z",
          latest: "2026-12-09T00:30:00Z",
          why: "Usual.",
        },
      ],
    };
    const old = [
      chatRow("trigger", { text: "Cue at 11:00: yawning." }, "2026-12-08T16:00:00Z"),
      chatRow("tool_call", {
        message: {
          role: "assistant",
          content: null,
          tool_calls: [
            call("a1", "get_profile", {}),
            call("a2", "update_plan", planArgs),
            call("a3", "set_sleep_gradient", {
              rowId: "nap-2",
              ladder: [{ fromMin: 0, effort: "real", steps: ["Pause"], then: "Up." }],
            }),
            call("a4", "set_profile_fact", { key: "target_bedtime", value: "19:15" }),
            call("a5", "show_decision", { text: "Wake him by 4:00?", actions: [] }),
            call("a6", "log_event", {
              type: "sleep",
              startAt: "2026-12-08T14:10:00Z",
              endAt: "2026-12-08T15:05:00Z",
            }),
            call("a7", "ask_question", {
              questions: [{ text: "Hungry?", options: ["Yes", "No"] }],
            }),
            call("a8", "update_plan", { rows: "refused" }),
            call("a9", "reply", { text: "Nap moved up." }),
          ],
        },
      }),
      chatRow("tool_result", { toolCallId: "a2", content: '{"saved":true}' }),
      chatRow("tool_result", { toolCallId: "a8", content: '{"error":"rows: bad","repair":"Fix"}' }),
      chatRow("trigger", { text: "Server check: out of bounds.", check: true }),
      chatRow("work", { status: "fresh" }),
      chatRow("model_text", { text: "Nap moved up.", viaTool: true }),
    ];
    const newer = [1, 2, 3].flatMap((i) => [chatRow("parent", { text: `later ${i}` })]);

    const [record] = historyMessages([...old, ...newer], "America/New_York");

    expect(record).toEqual({
      role: "user",
      content:
        "[11:00] Cue at 11:00: yawning.\n" +
        "Lull then: get_profile; update_plan (nap-2 12:45, bedtime 19:15); set_sleep_gradient nap-2; " +
        'set_profile_fact target_bedtime = "19:15"; show_decision "Wake him by 4:00?"; ' +
        'log_event sleep 9:10–10:05; ask_question "Hungry?"; said: "Nap moved up."',
    });
  });

  it("leaves tool calls out for a request without tools", () => {
    expect(historyMessages(turn, "America/New_York", false)).toEqual([
      { role: "user", content: "Parent (15:30): he napped 2:10 to 3:05" },
    ]);
  });

  it("groups rows into turns that start at a parent or trigger row", () => {
    const rows = [
      chatRow("model_text", { text: "orphan" }),
      chatRow("trigger", { text: "a" }),
      chatRow("tool_call", { message: { role: "assistant", content: null } }),
      chatRow("parent", { text: "b" }),
      chatRow("trigger", { text: "check", check: true }),
    ];

    expect(splitTurns(rows).map((group) => group.map((row) => row.kind))).toEqual([
      ["model_text"],
      ["trigger", "tool_call"],
      ["parent"],
      ["trigger"],
    ]);
    expect(splitTurns([])).toEqual([]);
  });

  it("writes a turn as plain text for the summary call: words and facts, not plan details", () => {
    const withFact = [
      ...turn.slice(0, 1),
      chatRow("tool_call", {
        message: {
          role: "assistant",
          content: null,
          tool_calls: [
            call("c3", "set_profile_fact", { key: "target_bedtime", value: "19:15" }),
            call("c4", "update_plan", { rows: [] }),
          ],
        },
      }),
      chatRow("receipt", { text: "Logged nap 2:10–3:05" }),
      chatRow("model_text", { text: "Bedtime noted." }),
    ];

    expect(turnAsText(withFact, "America/New_York")).toBe(
      [
        "Parent (15:30): he napped 2:10 to 3:05",
        'Lull: set_profile_fact {"key":"target_bedtime","value":"19:15"}',
        "Lull used: update_plan",
        "Lull changed the log: Logged nap 2:10–3:05",
        "Lull: Bedtime noted.",
      ].join("\n"),
    );
  });
});

describe("storable text", () => {
  it("takes out what Postgres cannot store, at any depth, and leaves the rest alone", () => {
    const value = {
      "ke\u0000y": ["a\u0000b", { deep: "half \ud83d pair", n: 1, ok: true, none: null }],
      fine: "Zzz 😴",
    };

    expect(storable(value)).toEqual({
      key: ["ab", { deep: "half � pair", n: 1, ok: true, none: null }],
      fine: "Zzz 😴",
    });
    expect(storable("plain")).toBe("plain");
    expect(storable(undefined)).toBeUndefined();
  });
});
