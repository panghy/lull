import { describe, expect, it } from "vitest";

import {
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

    expect(historyMessages(rows, "America/New_York")).toEqual([
      { role: "user", content: "[15:00] Cue at 15:00: grumpy." },
      { role: "assistant", content: "Noted." },
      { role: "user", content: "Parent (15:05): fever 38.5" },
    ]);
  });

  it("keeps only the last 40 turns, cut at a turn boundary", () => {
    const rows: ChatRow[] = [];
    for (let i = 1; i <= VERBATIM_TURNS + 5; i += 1) {
      rows.push(
        chatRow("parent", { text: `message ${i}` }),
        chatRow("model_text", { text: `answer ${i}` }),
      );
    }

    const messages = historyMessages(rows, "UTC");

    expect(messages).toHaveLength(VERBATIM_TURNS * 2);
    expect(messages[0]!.content).toContain("message 6");
    expect(messages[0]!.role).toBe("user");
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
