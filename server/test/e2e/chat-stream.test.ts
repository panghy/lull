/**
 * Streaming chat (`POST /api/chat` with `Accept: text/event-stream`):
 * deltas, work lines, reset on tool calls / retries, leak gating, authoritative `done`
 * matching non-streaming `POST /api/chat`, and client disconnect still completing and saving.
 */
import { eq } from "drizzle-orm";
import { describe, expect, it, vi } from "vitest";

import { event as eventTable, llmCall } from "@/lib/db/schema";
import { WORK_TEXT } from "@/lib/chat/store";
import { CHAT_FAILED_TEXT } from "@/lib/planner/turn";

import { rawRequest, request, setupApi } from "../harness";
import { calls, tool } from "../openrouter-mock";
import { at, plan, reply, row, utc } from "../planner-helpers";

interface ParsedSseEvent {
  event: string;
  data: any;
}

function parseSse(raw: string): ParsedSseEvent[] {
  const frames = raw.split(/\r?\n\r?\n/).filter((chunk) => chunk.trim().length > 0);
  const out: ParsedSseEvent[] = [];
  for (const frame of frames) {
    let event = "message";
    const dataLines: string[] = [];
    for (const line of frame.split(/\r?\n/)) {
      if (line.startsWith(":")) continue;
      if (line.startsWith("event:")) event = line.slice("event:".length).trim();
      else if (line.startsWith("data:")) dataLines.push(line.slice("data:".length).trimStart());
    }
    if (dataLines.length > 0) {
      out.push({ event, data: JSON.parse(dataLines.join("\n")) });
    }
  }
  return out;
}

async function readAllSse(response: Response): Promise<ParsedSseEvent[]> {
  return parseSse(await response.text());
}

/** Strips generated UUIDs so a streamed `done.turn` can be compared directly against JSON. */
function normalizeTurn(turn: any) {
  return {
    messages: turn.messages.map((m: any) => ({
      kind: m.kind,
      text: m.text,
      createdAt: m.createdAt,
      ...(m.safety ? { safety: m.safety } : {}),
      ...(m.undo
        ? {
            undo:
              m.undo.op === "delete"
                ? { op: "delete", hasEventId: typeof m.undo.eventId === "string" }
                : m.undo,
          }
        : {}),
    })),
    update: {
      ...turn.update,
      plan: turn.update?.plan ? { ...turn.update.plan, id: "<plan-id>" } : turn.update?.plan,
    },
    ...(turn.events
      ? {
          events: turn.events.map((ev: any) => ({
            type: ev.type,
            startAt: ev.startAt,
            endAt: ev.endAt,
            payload: ev.payload,
            source: ev.source,
          })),
        }
      : {}),
  };
}

describe("POST /api/chat streaming (SSE)", () => {
  const ctx = setupApi();

  it("leaves POST /api/chat without Accept: text/event-stream unchanged (non-streaming JSON)", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));
    ctx.openrouter.script({ text: "Milo's next nap is around 4:15." });

    const res = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "When is the next nap?" },
    });

    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toContain("application/json");
    expect(res.body.messages.map((m: any) => ({ kind: m.kind, text: m.text }))).toEqual([
      { kind: "model", text: "Milo's next nap is around 4:15." },
    ]);
    // OpenRouter is streamed even on JSON responses so slow-but-progressing models succeed.
    expect(ctx.openrouter.chats[0]!.body.stream).toBe(true);
  });

  it("streams deltas (never reasoning) and emits done equal to the non-streaming turn", async () => {
    // Run the exact same scenario in two separate families: one JSON, one SSE.
    const jsonSession = await ctx.signInReady({ sub: "apple-json" });
    const sseSession = await ctx.signInReady({ sub: "apple-sse" });
    ctx.setNow(utc("15:30"));

    const replyText = "Milo's next nap should be around 4:15. Watch for cues from 4:00.";
    ctx.openrouter.script({ text: replyText });
    const plain = await request("POST", "/api/chat", {
      token: jsonSession.token,
      body: { text: "When is the next nap?" },
    });

    ctx.openrouter.script({
      text: replyText,
      reasoning: "Internal chain of thought with sleepId 550e8400-e29b-41d4-a716-446655440000.",
      chunks: ["Milo's ", "next nap ", "should be around 4:15. ", "Watch for cues from 4:00."],
    });
    const raw = await rawRequest("POST", "/api/chat", {
      token: sseSession.token,
      headers: { accept: "text/event-stream" },
      body: { text: "When is the next nap?" },
    });

    expect(raw.status).toBe(200);
    expect(raw.headers.get("content-type")).toBe("text/event-stream; charset=utf-8");

    const rawText = await raw.text();
    // Immediate `: open` comment frame flushes HTTP 200 SSE headers before the first model token.
    expect(rawText.startsWith(": open\n\n")).toBe(true);
    const events = parseSse(rawText);
    expect(ctx.openrouter.chats[1]!.body.stream).toBe(true);
    // Pure Q&A chat turn stays 1 LLM call and does not offer the reply tool.
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(ctx.openrouter.chats[0]!.tools).not.toContain("reply");
    expect(ctx.openrouter.chats[1]!.tools).not.toContain("reply");
    const deltas = events.filter((e) => e.event === "delta").map((e) => e.data.text);
    expect(deltas.length).toBeGreaterThan(1);
    expect(deltas.join("")).toBe(replyText);
    expect(deltas.join("")).not.toContain("chain of thought");
    expect(events.some((e) => e.event === "reset")).toBe(false);

    const done = events.at(-1)!;
    expect(done.event).toBe("done");
    expect(normalizeTurn(done.data.turn)).toEqual(normalizeTurn(plain.body));
  });

  it("holds short split-packet preamble text before a tool call (zero flash/reset), and still resets if a long preamble crosses the release cap", async () => {
    const jsonSession = await ctx.signInReady({ sub: "apple-tool-json" });
    const sseSession = await ctx.signInReady({ sub: "apple-tool-sse" });
    const longPreambleSession = await ctx.signInReady({ sub: "apple-tool-long" });
    ctx.setNow(utc("15:30"));

    const napCall = tool("log_event", {
      type: "sleep",
      startAt: at("14:10"),
      endAt: at("15:05"),
      payload: { location: "stroller" },
    });
    const planCall = plan([
      row(
        "nap-4",
        "nap",
        at("16:40"),
        at("16:55"),
        at("17:10"),
        "About 110 min after the stroller nap.",
      ),
    ]);
    const finalReply = "Logged the stroller nap. Milo's next nap is around 4:55.";

    // Non-streaming baseline
    ctx.openrouter.script(
      calls(napCall),
      { calls: [planCall] },
      { text: finalReply },
    );
    const baseline = await request("POST", "/api/chat", {
      token: jsonSession.token,
      body: { text: "he napped in the stroller from 2:10 to 3:05" },
    });

    // 1) Short split-packet preamble ("Let me log that for you. ") across separate read batches
    //    before log_event: held by the opening grace window -> zero flash, zero reset!
    ctx.openrouter.script(
      {
        text: "Let me log that for you. ",
        chunks: ["Let me ", "log that ", "for you. "],
        onChunk: async () => {
          await new Promise((resolve) => setTimeout(resolve, 10));
        },
        calls: [napCall],
      },
      { calls: [planCall] },
      {
        text: finalReply,
        chunks: ["Logged the stroller nap. ", "Milo's next nap is around 4:55."],
      },
    );

    const raw = await rawRequest("POST", "/api/chat", {
      token: sseSession.token,
      headers: { accept: "text/event-stream" },
      body: { text: "he napped in the stroller from 2:10 to 3:05" },
    });

    expect(raw.status).toBe(200);
    const events = await readAllSse(raw);
    expect(events.some((e) => e.event === "reset")).toBe(false);
    const workIdx = events.findIndex((e) => e.event === "work");
    const firstDeltaIdx = events.findIndex((e) => e.event === "delta");
    const doneIdx = events.findIndex((e) => e.event === "done");
    expect(workIdx).toBeGreaterThanOrEqual(0);
    expect(firstDeltaIdx).toBeGreaterThan(workIdx);
    expect(events[workIdx]!.data).toEqual({ text: WORK_TEXT });
    expect(doneIdx).toBe(events.length - 1);

    const finalDeltas = events
      .filter((e) => e.event === "delta")
      .map((e) => e.data.text);
    expect(finalDeltas.join("")).toBe(finalReply);
    expect(finalDeltas.join("")).not.toContain("Let me");

    const doneTurn = events[doneIdx]!.data.turn;
    expect(normalizeTurn(doneTurn)).toEqual(normalizeTurn(baseline.body));
    expect(doneTurn.update.plan.logRev).toBeGreaterThanOrEqual(doneTurn.events[0].rev);

    // 2) Safety net: if a model writes a long preamble (> release cap) before calling a tool,
    //    it still resets cleanly before tool work + final reply.
    const longPreamble =
      "Let me take a look at Milo's afternoon naps and log that stroller nap right away. ";
    ctx.openrouter.script(
      {
        text: longPreamble,
        chunks: [
          "Let me take a look at Milo's afternoon naps ",
          "and log that stroller nap right away. ",
        ],
        onChunk: async () => {
          await new Promise((resolve) => setTimeout(resolve, 10));
        },
        calls: [napCall],
      },
      { calls: [planCall] },
      {
        text: finalReply,
        chunks: ["Logged the stroller nap. ", "Milo's next nap is around 4:55."],
      },
    );

    const longRaw = await rawRequest("POST", "/api/chat", {
      token: longPreambleSession.token,
      headers: { accept: "text/event-stream" },
      body: { text: "he napped in the stroller from 2:10 to 3:05" },
    });
    expect(longRaw.status).toBe(200);
    const longEvents = await readAllSse(longRaw);
    const longNames = longEvents.map((e) => e.event);
    const resetIdx = longNames.indexOf("reset");
    expect(resetIdx).toBeGreaterThan(0);
    expect(longNames.slice(0, resetIdx)).toContain("delta");
    expect(longNames.indexOf("work")).toBeGreaterThan(resetIdx);
    const afterReset = longEvents
      .slice(resetIdx + 1)
      .filter((e) => e.event === "delta")
      .map((e) => e.data.text)
      .join("");
    expect(afterReset).toBe(finalReply);
  });

  it("holds co-located text when a step also calls tools so nothing flashes or resets before the final reply", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));

    const planCall = plan([
      row("nap-4", "nap", at("16:40"), at("16:55"), at("17:10"), "Mid-afternoon nap."),
    ]);
    const finalReply = "Updated. Milo's next nap is around 4:55.";

    ctx.openrouter.script(
      {
        text: "Let me update the plan for you.",
        calls: [planCall],
        combinedTextAndCalls: true,
      },
      {
        text: finalReply,
        chunks: ["Updated. ", "Milo's ", "next nap is around 4:55."],
      },
    );

    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "Refresh the plan" },
    });

    expect(raw.status).toBe(200);
    const events = await readAllSse(raw);
    expect(events.some((e) => e.event === "reset")).toBe(false);
    const deltas = events.filter((e) => e.event === "delta").map((e) => e.data.text);
    expect(deltas.join("")).toBe(finalReply);
    expect(deltas.join("")).not.toContain("Let me update");
    expect(events).toContainEqual({ event: "work", data: { text: WORK_TEXT } });
    expect(events.at(-1)!.event).toBe("done");
  });

  it("streams plain-text chat replies incrementally even when tool calls arrive in one atomic chunk (Gemini), without offering reply", async () => {
    const jsonSession = await ctx.signInReady({ sub: "apple-gemini-json" });
    const sseSession = await ctx.signInReady({ sub: "apple-gemini-sse" });
    ctx.setNow(utc("15:30"));

    const planCall = plan([
      row("nap-4", "nap", at("16:40"), at("16:55"), at("17:10"), "Mid-afternoon nap."),
    ]);
    const finalReply = "Updated. Milo's next nap is around 4:55.";

    // Non-streaming baseline: tool step, then plain assistant text reply.
    ctx.openrouter.script(
      { calls: [planCall], atomicToolCalls: true },
      { text: finalReply },
    );
    const baseline = await request("POST", "/api/chat", {
      token: jsonSession.token,
      body: { text: "Can you refresh the plan?" },
    });
    expect(baseline.status).toBe(200);
    expect(ctx.openrouter.chats[0]!.tools).not.toContain("reply");

    // Streaming with atomicToolCalls (Gemini sends tool-call JSON in 1 chunk, plain text token-by-token).
    ctx.openrouter.script(
      { calls: [planCall], atomicToolCalls: true },
      {
        text: finalReply,
        chunks: ["Updated. ", "Milo's ", "next nap ", "is around 4:55."],
      },
    );

    const raw = await rawRequest("POST", "/api/chat", {
      token: sseSession.token,
      headers: { accept: "text/event-stream" },
      body: { text: "Can you refresh the plan?" },
    });

    expect(raw.status).toBe(200);
    const events = await readAllSse(raw);
    const workIdx = events.findIndex((e) => e.event === "work");
    const firstDeltaIdx = events.findIndex((e) => e.event === "delta");
    expect(workIdx).toBeGreaterThanOrEqual(0);
    expect(firstDeltaIdx).toBeGreaterThan(workIdx);
    const deltas = events.filter((e) => e.event === "delta").map((e) => e.data.text);
    expect(deltas.length).toBeGreaterThan(1);
    expect(deltas.join("")).toBe(finalReply);
    expect(events).toContainEqual({ event: "work", data: { text: WORK_TEXT } });
    expect(events.some((e) => e.event === "reset")).toBe(false);
    expect(events.at(-1)!.event).toBe("done");
    expect(normalizeTurn(events.at(-1)!.data.turn)).toEqual(normalizeTurn(baseline.body));
  });

  it("retries an out-of-bounds plan after the tool step before the plain-text reply streams (no reset)", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));

    const badPlan = plan([
      row("nap-4", "nap", at("16:40"), at("16:55"), at("17:10"), "Mid-afternoon nap."),
      // Out-of-bounds: regular feed placed strictly inside planned nap-4.
      row("feed-1", "feed", at("16:55"), at("17:05"), at("17:15"), "Feed inside nap."),
    ]);
    const fixedPlan = plan([
      row("nap-4", "nap", at("16:40"), at("16:55"), at("17:10"), "Mid-afternoon nap."),
      row("feed-1", "feed", at("17:30"), at("17:45"), at("18:00"), "Post-nap feed."),
    ]);
    const finalReply = "Updated the plan. Nap around 4:55, then feed around 5:45.";

    // Step 1: out-of-bounds update_plan -> server triggers bounds retry immediately BEFORE Step 3's reply.
    // Step 2: fixed update_plan.
    // Step 3: plain-text reply streams cleanly with zero resets.
    ctx.openrouter.script(
      { calls: [badPlan], atomicToolCalls: true },
      { calls: [fixedPlan], atomicToolCalls: true },
      {
        text: finalReply,
        chunks: ["Updated the plan. ", "Nap around 4:55, ", "then feed around 5:45."],
      },
    );

    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "Refresh the plan please" },
    });

    expect(raw.status).toBe(200);
    const events = await readAllSse(raw);
    expect(ctx.openrouter.chats).toHaveLength(3);
    // LUL-68: the objection is the update_plan tool result, before the reply streams.
    expect(ctx.openrouter.chats[1]!.last.role).toBe("tool");
    expect(String(ctx.openrouter.chats[1]!.last.content)).toContain(
      "Server check: feed-1 at 17:05 falls inside nap-4",
    );
    expect(events.some((e) => e.event === "reset")).toBe(false);
    const deltas = events.filter((e) => e.event === "delta").map((e) => e.data.text);
    expect(deltas.length).toBeGreaterThan(1);
    expect(deltas.join("")).toBe(finalReply);
    expect(events.at(-1)!.event).toBe("done");
    expect(events.at(-1)!.data.turn.update.plan.status).toBe("fresh");
  });

  it("never streams leaked ids or keys, resets prefix, and streams the clean retry", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));

    const leakedUuid = "550e8400-e29b-41d4-a716-446655440000";
    ctx.openrouter.script(
      {
        text: `Logged sleep ${leakedUuid} with sleepId ok.`,
        chunks: ["Logged sleep ", "550e8400", "-e29b-41d4-", "a716-446655440000", " with sleepId ok."],
      },
      {
        text: "Logged the nap. Next nap is around 4:15.",
        chunks: ["Logged the nap. ", "Next nap is around 4:15."],
      },
    );

    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "Log his nap please" },
    });

    const events = await readAllSse(raw);
    const allDeltas = events
      .filter((e) => e.event === "delta")
      .map((e) => e.data.text)
      .join("");
    expect(allDeltas).not.toContain("550e8400");
    expect(allDeltas).not.toContain(leakedUuid);
    expect(allDeltas).not.toContain("sleepId");

    const resetIdx = events.findIndex((e) => e.event === "reset");
    expect(resetIdx).toBeGreaterThan(0);
    const afterReset = events
      .slice(resetIdx + 1)
      .filter((e) => e.event === "delta")
      .map((e) => e.data.text)
      .join("");
    expect(afterReset).toBe("Logged the nap. Next nap is around 4:15.");
    expect(events.at(-1)!.event).toBe("done");
    expect(events.at(-1)!.data.turn.messages.at(-1).text).toBe(
      "Logged the nap. Next nap is around 4:15.",
    );
  });

  it("streams a name the model wrapped in <name>…</name> clean, with no reset and no retry (LUL-115)", async () => {
    const session = await ctx.signInReady({ name: "Milo", pronoun: "he" });
    ctx.setNow(utc("15:30"));

    ctx.openrouter.script({
      text: "<name>Milo</name> is stirring at 35 minutes. <b>Wait</b> a little.",
      chunks: ["<na", "me>Milo</na", "me> is", " stirring at 35 minutes. <b>Wa", "it</b> a little."],
    });

    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "How is he doing?" },
    });

    const events = await readAllSse(raw);
    const shown = "Milo is stirring at 35 minutes. Wait a little.";
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(events.some((e) => e.event === "reset")).toBe(false);
    expect(
      events
        .filter((e) => e.event === "delta")
        .map((e) => e.data.text)
        .join(""),
    ).toBe(shown);
    const done = events.at(-1)!;
    expect(done.event).toBe("done");
    expect(done.data.turn.messages.map((m: any) => m.text)).toEqual([shown]);
    expect(JSON.stringify(done.data)).not.toMatch(/<\/?(name|b)>/i);
  });

  it("blocks unsafe advice from streaming, resets any prefix, and emits safe replacement in done", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));

    ctx.openrouter.script({
      text: "Try putting Milo on his tummy to sleep.",
      chunks: ["Try putting ", "Milo ", "on his ", "tummy ", "to sleep."],
    });

    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "How should I put him down?" },
    });

    const events = await readAllSse(raw);
    const allDeltas = events
      .filter((e) => e.event === "delta")
      .map((e) => e.data.text)
      .join("");
    expect(allDeltas).not.toContain("tummy");
    expect(events.some((e) => e.event === "reset")).toBe(true);
    const done = events.at(-1)!;
    expect(done.event).toBe("done");
    expect(done.data.turn.messages.at(-1).text).not.toContain("tummy");
  });

  it("still completes and saves the turn when the client disconnects mid-stream", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));

    let releaseSecondChunk!: () => void;
    const secondChunkGate = new Promise<void>((resolve) => {
      releaseSecondChunk = resolve;
    });
    let firstChunkSent!: () => void;
    const firstChunkReady = new Promise<void>((resolve) => {
      firstChunkSent = resolve;
    });

    ctx.openrouter.script(
      calls(
        tool("log_event", {
          type: "sleep",
          startAt: at("14:10"),
          endAt: at("15:05"),
          payload: { location: "crib" },
        }),
      ),
      {
        text: "Saved the crib nap. Next nap around 4:55.",
        chunks: ["Saved the crib nap. ", "Next nap around 4:55."],
        onChunk: async (index) => {
          if (index === 0) firstChunkSent();
          if (index === 1) await secondChunkGate;
        },
      },
    );

    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "He napped in the crib 2:10 to 3:05" },
    });
    expect(raw.status).toBe(200);

    const reader = raw.body!.getReader();
    const decoder = new TextDecoder();
    const firstRead = await reader.read();
    expect(firstRead.done).toBe(false);
    expect(decoder.decode(firstRead.value)).toBe(": open\n\n");

    await firstChunkReady;
    let sawDelta = false;
    while (!sawDelta) {
      const nextRead = await reader.read();
      expect(nextRead.done).toBe(false);
      if (decoder.decode(nextRead.value).includes("event: delta")) sawDelta = true;
    }

    // Client disconnects mid-stream.
    await reader.cancel();
    // Let OpenRouter finish streaming the rest of the turn.
    releaseSecondChunk();

    // Wait briefly for the detached turn to commit to PGlite.
    let savedMessages: any[] = [];
    for (let i = 0; i < 40; i += 1) {
      const chatRes = await request("GET", "/api/chat", { token: session.token });
      savedMessages = chatRes.body;
      if (savedMessages.some((m) => m.kind === "model")) break;
      await new Promise((resolve) => setTimeout(resolve, 10));
    }

    expect(savedMessages.map((m) => m.kind)).toEqual(["parent", "receipt", "model"]);
    expect(savedMessages[2].text).toBe("Saved the crib nap. Next nap around 4:55.");
    const sleeps = await ctx.db.select().from(eventTable).where(eq(eventTable.type, "sleep"));
    expect(sleeps).toHaveLength(1);
    expect(sleeps[0]!.payload).toEqual({ location: "crib" });
  });

  it("returns standard HTTP JSON errors before opening the stream for 401, 400, 409 no_key, and 404 baby_not_found", async () => {
    const unauth = await rawRequest("POST", "/api/chat", {
      headers: { accept: "text/event-stream" },
      body: { text: "hi" },
    });
    expect(unauth.status).toBe(401);
    expect(unauth.headers.get("content-type")).toContain("application/json");

    const noKeySession = await ctx.signInReady({ key: false });
    const noKey = await rawRequest("POST", "/api/chat", {
      token: noKeySession.token,
      headers: { accept: "text/event-stream" },
      body: { text: "hi" },
    });
    expect(noKey.status).toBe(409);
    expect((await noKey.json()).error.code).toBe("no_key");

    const missingBaby = await rawRequest("POST", "/api/chat", {
      token: noKeySession.token,
      headers: {
        accept: "text/event-stream",
        "x-lull-baby": "00000000-0000-0000-0000-000000000000",
      },
      body: { text: "hi" },
    });
    expect(missingBaby.status).toBe(404);
    expect((await missingBaby.json()).error.code).toBe("baby_not_found");
  });

  it("handles OpenRouter failure gracefully and emits done with the server failure message", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));
    // LUL-119: an outage outlasts the one quick retry of the turn.
    ctx.openrouter.script({ fail: 503, message: "service unavailable" }, { fail: 503, message: "service unavailable" });

    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "How is today looking?" },
    });

    expect(raw.status).toBe(200);
    const events = await readAllSse(raw);
    expect(events.map((e) => e.event)).toEqual(["done"]);
    expect(events[0]!.data.turn.messages).toMatchObject([
      { kind: "model", text: CHAT_FAILED_TEXT },
    ]);
  });

  it("emits reset and done when OpenRouter fails mid-stream after sending partial text", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));
    ctx.openrouter.script({
      text: "Starting to answer with enough text to cross the opening hold cap before failing ",
      chunks: [
        "Starting to answer with enough text to cross the opening ",
        "hold cap before failing ",
      ],
      streamError: { code: 502, message: "provider dropped" },
    });

    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "How is today looking?" },
    });

    expect(raw.status).toBe(200);
    const events = await readAllSse(raw);
    expect(events.some((e) => e.event === "delta")).toBe(true);
    expect(events.at(-2)!.event).toBe("reset");
    expect(events.at(-1)!.event).toBe("done");
    expect(events.at(-1)!.data.turn.messages).toMatchObject([
      { kind: "model", text: CHAT_FAILED_TEXT },
    ]);
  });

  it("enforces X-Lull-Baby scoping and multi-baby 409 app_update_required on streamed chat", async () => {
    const session = await ctx.signInReady();
    const second = await request("POST", "/api/babies", {
      token: session.token,
      body: { name: "Mia", pronoun: "she", birthDate: "2026-10-01", feedingTypes: ["breast"] },
    });
    expect(second.status).toBe(201);
    const miaId = second.body.baby.id;

    // Header-less write with 2 babies is refused before opening SSE.
    const refused = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "When is her nap?" },
    });
    expect(refused.status).toBe(409);
    expect((await refused.json()).error.code).toBe("app_update_required");

    // With X-Lull-Baby, streams and saves only to Mia's thread.
    ctx.setNow(utc("15:30"));
    ctx.openrouter.script({
      text: "Mia's next nap is around 4:00.",
      chunks: ["Mia's ", "next nap is around 4:00."],
    });
    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream", "x-lull-baby": miaId },
      body: { text: "When is Mia's nap?" },
    });
    expect(raw.status).toBe(200);
    const events = await readAllSse(raw);
    expect(events.at(-1)!.event).toBe("done");
    expect(events.at(-1)!.data.turn.messages[0].text).toBe("Mia's next nap is around 4:00.");

    const miaChat = await request("GET", "/api/chat", {
      token: session.token,
      headers: { "x-lull-baby": miaId },
    });
    const miloChat = await request("GET", "/api/chat", {
      token: session.token,
      headers: { "x-lull-baby": session.baby.id },
    });
    expect(miaChat.body.map((m: any) => m.kind)).toEqual(["parent", "model"]);
    expect(miloChat.body).toEqual([]);
  });

  it("emits an SSE error event if an unexpected failure happens after the stream starts", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));
    ctx.useDeps({
      openrouter: {
        ...ctx.openrouter,
        chat: async () => {
          throw new Error("unexpected boom");
        },
        keyInfo: async () => ({ label: null, limitRemainingUsd: null, isFreeTier: false }),
        creditsLeftUsd: async () => null,
        models: async () => [],
      },
    });

    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "Hello" },
    });

    expect(raw.status).toBe(200);
    const events = await readAllSse(raw);
    expect(events).toEqual([
      {
        event: "error",
        data: { code: "internal", message: "Something went wrong." },
      },
    ]);
  });

  it("sends : ping heartbeats every 15 s while the turn runs and clears the timer on finish", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));

    let releaseTurn!: () => void;
    const turnGate = new Promise<void>((resolve) => {
      releaseTurn = resolve;
    });
    let modelStarted!: () => void;
    const modelReady = new Promise<void>((resolve) => {
      modelStarted = resolve;
    });

    ctx.openrouter.script({
      text: "All done.",
      chunks: ["All ", "done."],
      during: async () => {
        modelStarted();
        await turnGate;
      },
    });

    vi.useFakeTimers({ toFake: ["setInterval", "clearInterval"] });
    try {
      const raw = await rawRequest("POST", "/api/chat", {
        token: session.token,
        headers: { accept: "text/event-stream" },
        body: { text: "How is today?" },
      });
      expect(raw.status).toBe(200);

      await modelReady;
      await vi.advanceTimersByTimeAsync(15_000);
      await vi.advanceTimersByTimeAsync(15_000);
      releaseTurn();

      const bodyText = await raw.text();
      const pings = bodyText.match(/^: ping$/gm) ?? [];
      expect(pings.length).toBeGreaterThanOrEqual(2);
      expect(parseSse(bodyText).at(-1)?.event).toBe("done");
      expect(vi.getTimerCount()).toBe(0);
    } finally {
      vi.useRealTimers();
    }
  });

  it("records usage and cost on llm_call in stream mode", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));
    ctx.openrouter.script({
      text: "Next nap around 4:15.",
      chunks: ["Next nap ", "around 4:15."],
      usage: {
        prompt_tokens: 2345,
        completion_tokens: 321,
        reasoning_tokens: 88,
        cost: 0.0075,
      },
    });

    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "When is the next nap?" },
    });
    expect(raw.status).toBe(200);
    const events = await readAllSse(raw);
    expect(events.at(-1)?.event).toBe("done");

    const callsInDb = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id));
    expect(callsInDb).toHaveLength(1);
    expect(callsInDb[0]).toMatchObject({
      purpose: "chat",
      outcome: "ok",
      promptTokens: 2345,
      completionTokens: 321,
      reasoningTokens: 88,
      costUsd: "0.007500",
    });
    expect(callsInDb[0]!.generationId).toMatch(/^gen-/);
  });
});
