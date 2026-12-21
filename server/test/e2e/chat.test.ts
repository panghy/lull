/**
 * Chat (spec 5.7): one conversation per baby, hidden work collapsed, receipts with Undo,
 * question sets and the teething check-in.
 */
import { asc, eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { COMPACT_SLACK_TURNS, VERBATIM_TURNS } from "@/lib/chat/store";
import {
  chatMessage,
  event as eventTable,
  llmCall,
  plannerState,
  profileFact,
  question,
} from "@/lib/db/schema";
import { messageText } from "@/lib/llm/cache";
import { CHAT_FAILED_TEXT } from "@/lib/planner/turn";

import { request, setupApi, TEST_MANAGED_CONFIG } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, plan, push, recorder, reply, row, utc } from "../planner-helpers";

const NAP = [row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap.")];
const chat = (token: string, text: string) =>
  request("POST", "/api/chat", { token, body: { text } });
const answer = (token: string, id: string, answers: unknown[]) =>
  request("POST", `/api/questions/${id}/answers`, { token, body: { answers } });

describe("chat", () => {
  const ctx = setupApi();

  it("logs a nap from free text with a receipt the parent can undo", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    const rec = recorder(ctx, "chat-logs-a-nap");
    ctx.setNow(utc("15:30"));
    ctx.openrouter.script(
      calls(
        tool("log_event", {
          type: "sleep",
          startAt: at("14:10"),
          endAt: at("15:05"),
          payload: { location: "stroller" },
        }),
      ),
      calls(
        plan([
          row(
            "nap-4",
            "nap",
            at("16:40"),
            at("16:55"),
            at("17:10"),
            "About 110 min after the stroller nap.",
          ),
        ]),
      ),
      say("Logged. Next nap around 4:55."),
    );

    const res = await rec.send("chat: he napped 2:10 to 3:05", "POST", "/api/chat", {
      token,
      body: { text: "he napped in the stroller from 2:10 to 3:05" },
    });

    expect(res.status).toBe(200);
    const [work, receipt, model] = res.body.messages;
    expect(res.body.messages.map((m: any) => m.kind)).toEqual(["work", "receipt", "model"]);
    expect(work.text).toBe("Lull updated the plan");
    expect(receipt.text).toBe("Logged nap 2:10–3:05 PM");
    expect(model.text).toBe("Logged. Next nap around 4:55.");
    // The event the model wrote: stored, marked as the model's, and sent with the turn.
    const [stored] = await ctx.db.select().from(eventTable).where(eq(eventTable.type, "sleep"));
    expect(stored).toMatchObject({
      source: "model",
      payload: { location: "stroller" },
      memberId: session.member.id,
    });
    expect(res.body.events).toMatchObject([
      {
        id: stored!.id,
        type: "sleep",
        startAt: utc("14:10"),
        endAt: utc("15:05"),
        source: "model",
      },
    ]);
    expect(receipt.undo).toEqual({ op: "delete", eventId: stored!.id });
    expect(res.body.update.plan.rows[0].likely).toBe(utc("16:55"));
    // The model saw the id of the event it logged, in the same turn.
    expect(JSON.parse(ctx.openrouter.chats[1]!.last.content!)).toEqual({
      logged: true,
      eventId: stored!.id,
    });

    // Undo goes through the events API, as the app does it; the model's own write is not news.
    ctx.setNow(utc("15:31"));
    ctx.openrouter.script(say("Removed. Back to the earlier plan."));
    const undone = await rec.send("undo the receipt", "DELETE", `/api/events/${stored!.id}`, {
      token,
    });
    expect(undone.body.event.deletedAt).not.toBeNull();
    expect(ctx.openrouter.chats.at(-1)!.last.content).toContain(
      "Removed from the log: nap 14:10–15:05.",
    );
    rec.finish();
  });

  it("refuses to log the same event twice, and a time in the future", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));
    const nap = { type: "sleep", startAt: at("14:10"), endAt: at("15:05") };
    ctx.openrouter.script(
      calls(tool("log_event", nap)),
      calls(
        tool("log_event", { ...nap, startAt: at("14:11") }),
        tool("log_event", { type: "sleep", startAt: at("18:00") }),
      ),
      say("It was already there."),
    );

    const res = await chat(session.token, "nap 2:10 to 3:05");

    const results = ctx.openrouter.chats[2]!.body.messages.slice(-2).map((m) =>
      JSON.parse(messageText(m.content)),
    );
    expect(results[0].error).toContain("This is already in the log as event");
    expect(results[1].error).toBe("startAt: is in the future. Log only what has happened.");
    expect(await ctx.db.select().from(eventTable)).toHaveLength(1);
    expect(res.body.messages.filter((m: any) => m.kind === "receipt")).toHaveLength(1);
  });

  it("shows the old value in the receipt of an edit and of a delete", async () => {
    const session = await ctx.signInReady({
      toolManifest: ["edit_event@1", "delete_event@1", "reply@1"],
    });
    const token = session.token;
    ctx.setNow(utc("15:30"));
    const nap = event("sleep", at("14:10"), {}, at("14:50"));
    const diaper = event("diaper", at("15:00"), { kind: "wet" });
    await push(token, [nap, diaper]);

    ctx.openrouter.script(
      calls(
        tool("edit_event", { eventId: nap.id, endAt: at("15:05") }),
        tool("delete_event", { eventId: diaper.id }),
      ),
      say("Done."),
    );
    const res = await chat(token, "the nap ended 3:05, and delete the diaper");

    expect(res.body.messages.map((m: any) => m.text)).toEqual([
      "Changed nap 2:10–3:05 PM (was nap 2:10–2:50 PM)",
      "Deleted wet diaper at 3:00 PM",
      "Done.",
    ]);
    expect(res.body.messages[0].undo).toMatchObject({
      op: "restore",
      event: { id: nap.id, endAt: utc("14:50") },
    });
    expect(res.body.messages[1].undo).toMatchObject({
      op: "restore",
      event: { id: diaper.id, deletedAt: null },
    });
    expect(res.body.events.map((e: any) => [e.id, e.deletedAt !== null]).sort()).toEqual(
      [
        [nap.id, false],
        [diaper.id, true],
      ].sort(),
    );
    // "restore" sends the old event back through the events API.
    const restored = await push(token, [
      { ...res.body.messages[1].undo.event, updatedAt: undefined },
    ]);
    expect(restored.body.results[0]).toMatchObject({
      status: "updated",
      event: { deletedAt: null },
    });
  });

  it("tells the model when an event it wants to change does not exist", async () => {
    const session = await ctx.signInReady();
    const other = await ctx.signInReady({ sub: "apple-sub-2", key: false });
    ctx.setNow(utc("15:30"));
    const theirs = event("sleep", at("14:10"), {}, at("14:50"));
    await push(other.token, [theirs]);

    ctx.openrouter.script(
      calls(tool("delete_event", { eventId: theirs.id })),
      say("I could not find it."),
    );
    await chat(session.token, "delete the nap");

    expect(JSON.parse(ctx.openrouter.chats.at(-1)!.last.content!).error).toBe(
      `eventId: there is no event ${theirs.id} in the log`,
    );
    const [kept] = await ctx.db.select().from(eventTable).where(eq(eventTable.id, theirs.id));
    expect(kept!.deletedAt).toBeNull();
  });

  it("keeps one thread: hidden work collapses, receipts and replies stay", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    const nap1 = [row("nap-1", "nap", at("09:40"), at("09:50"), at("10:00"), "First nap.")];
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(calls(plan(nap1), reply("First nap around 9:50.")));
    await push(token, [event("sleep", at("19:30", -1), {}, at("07:00"))]);
    ctx.setNow(utc("09:30"));
    ctx.openrouter.script(calls(plan(nap1), reply("Still 9:50.")));
    await push(token, [event("cue", at("09:30"), { kind: "yawning" })]);
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(
      calls(
        tool("log_event", { type: "diaper", startAt: at("09:50"), payload: { kind: "dirty" } }),
      ),
      say("Logged."),
    );
    await chat(token, "dirty diaper at 9:50");
    ctx.setNow(utc("10:30"));
    ctx.openrouter.script(calls(plan(NAP), reply("Unchanged.")));
    await push(token, [event("sleep", at("09:50"), {}, at("10:30"))]);

    const thread = await request("GET", "/api/chat", { token });

    expect(thread.status).toBe(200);
    // A day with two re-plans and no chat between them shows one row, with the last time.
    expect(thread.body.map((m: any) => [m.kind, m.text, m.createdAt])).toEqual([
      ["work", "Lull updated the plan", utc("09:30")],
      ["parent", "dirty diaper at 9:50", utc("10:00")],
      ["receipt", "Logged dirty diaper at 9:50 AM", utc("10:00")],
      ["model", "Logged.", utc("10:00")],
      ["work", "Lull updated the plan", utc("10:30")],
    ]);
    // The planner's own lines after an event go to the status card, not into the chat.
    expect(JSON.stringify(thread.body)).not.toContain("Still 9:50.");
    // The stored thread keeps everything, in order, for the model.
    const kinds = (await ctx.db.select().from(chatMessage).orderBy(asc(chatMessage.seq))).map(
      (m) => m.kind,
    );
    expect(kinds).toEqual([
      "trigger",
      "tool_call",
      "tool_result",
      "tool_result",
      "work",
      "model_text",
      "trigger",
      "tool_call",
      "tool_result",
      "tool_result",
      "work",
      "model_text",
      "parent",
      "tool_call",
      "tool_result",
      "receipt",
      "model_text",
      "trigger",
      "tool_call",
      "tool_result",
      "tool_result",
      "work",
      "model_text",
    ]);
  });

  it("sends the model the earlier turns, so the morning still matters in the afternoon", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("07:10"));
    ctx.openrouter.script(
      calls(tool("set_profile_fact", { key: "rough_night", value: true })),
      say("Sorry to hear. I will go gently today."),
    );
    await chat(token, "he had a rough night");

    ctx.setNow(utc("15:00"));
    ctx.openrouter.script(say("Noted."));
    await push(token, [event("cue", at("15:00"), { kind: "grumpy" })]);

    const messages = ctx.openrouter.chats[2]!.body.messages;
    expect(messages.map((m) => m.role)).toEqual([
      "system",
      "system",
      "user",
      "assistant",
      "tool",
      "assistant",
      "user",
    ]);
    expect(messageText(messages[2]!.content)).toBe("Parent (7:10): he had a rough night");
    expect(messages[3]!.tool_calls!.map((c) => c.function.name)).toEqual(["set_profile_fact"]);
    expect(messages[4]).toMatchObject({
      role: "tool",
      tool_call_id: messages[3]!.tool_calls![0]!.id,
    });
    expect(messages[5]?.role).toBe("assistant");
    expect(messageText(messages[5]!.content)).toBe("Sorry to hear. I will go gently today.");
    // Only the newest turn carries the context; old turns are short.
    expect(
      messages.filter((m) => messageText(m.content).startsWith("Context (JSON):")),
    ).toHaveLength(1);
    expect(messageText(messages.at(-1)!.content)).toContain("Trigger: Cue at 15:00: grumpy.");
  });

  it("answers with a short line when the model cannot be reached, and keeps the message", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:00"));
    // LUL-119: an outage outlasts the one quick retry of the turn.
    ctx.openrouter.script({ fail: 502 }, { fail: 502 });

    const res = await chat(session.token, "how was his night?");

    expect(res.status).toBe(200);
    expect(res.body.messages).toMatchObject([{ kind: "model", text: CHAT_FAILED_TEXT }]);
    // The line the server wrote is not replayed to the model as its own words.
    ctx.openrouter.script(say("He slept well."));
    await chat(session.token, "and now?");
    const replayed = ctx.openrouter.chats.at(-1)!.body.messages.map((m) => messageText(m.content));
    expect(replayed).toContain("Parent (10:00): how was his night?");
    expect(replayed).not.toContain(CHAT_FAILED_TEXT);
  });

  it("answers 409 without a key and stores nothing", async () => {
    const session = await ctx.signInReady({ key: false });

    const res = await chat(session.token, "hello");

    expect(res.status).toBe(409);
    expect(res.body.error.code).toBe("no_key");
    expect(await ctx.db.select().from(chatMessage)).toEqual([]);
  });

  it("refuses an empty message, and one of another family stays unseen", async () => {
    const session = await ctx.signInReady();
    const other = await ctx.signInReady({ sub: "apple-sub-2" });
    ctx.openrouter.script(say("Hi."));
    await chat(session.token, "our secret");

    expect((await chat(session.token, "   ")).status).toBe(400);
    expect((await request("GET", "/api/chat", { token: other.token })).body).toEqual([]);
    expect((await request("GET", "/api/chat")).status).toBe(401);
  });

  it("summarizes with the model the family plans with, when the first recommended one is gone", async () => {
    // Review of #26, N8: a family that never chose a model.
    ctx.useDeps({
      managedConfig: {
        ...TEST_MANAGED_CONFIG,
        thresholds: { ...TEST_MANAGED_CONFIG.thresholds, chatBurstHourlyCap: 200, chatBurstDailyCap: 200 },
      },
    });
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.openrouter.models = ctx.openrouter.models.filter(
      (model) => model.id !== "anthropic/claude-sonnet-5.5",
    );
    await ctx.advance(25 * 3_600_000);
    await request("GET", "/api/settings", { token });
    ctx.openrouter.respond = () => say("ok");
    for (let i = 1; i <= VERBATIM_TURNS + COMPACT_SLACK_TURNS + 1; i += 1) {
      await ctx.advance(60_000);
      await chat(token, `message ${i}`);
    }
    await ctx.runDeferred();

    const compact = ctx.openrouter.chats.filter((call) =>
      messageText(call.body.messages[0]!.content).startsWith("Summarize"),
    );
    expect(compact.map((call) => call.body.model)).toEqual(["google/gemini-3.8-flash"]);
  }, 60_000);

  it("folds old turns into a rolling summary and keeps the last 40 word for word", async () => {
    ctx.useDeps({
      managedConfig: {
        ...TEST_MANAGED_CONFIG,
        thresholds: { ...TEST_MANAGED_CONFIG.thresholds, chatBurstHourlyCap: 200, chatBurstDailyCap: 200 },
      },
    });
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("08:00"));
    ctx.openrouter.respond = (call) =>
      messageText(call.body.messages[0]!.content).startsWith("Summarize the older part")
        ? say("He likes the pacifier. Bedtime is 7:15. The parent wants fewer questions.")
        : say(`ok ${call.body.messages.filter((m) => m.role === "user").length}`);
    const turns = VERBATIM_TURNS + COMPACT_SLACK_TURNS + 1;
    for (let i = 1; i <= turns; i += 1) {
      await ctx.advance(60_000);
      await chat(token, `message ${i}`);
    }
    // Compaction runs after the answer is sent.
    await ctx.runDeferred();

    // The 51st turn triggered one extra call with the purpose "compact"...
    const compact = ctx.openrouter.chats.filter((call) =>
      messageText(call.body.messages[0]!.content).startsWith("Summarize"),
    );
    expect(compact).toHaveLength(1);
    expect(compact[0]!.tools).toEqual([]);
    expect(compact[0]!.last.content).toContain("Parent (8:01): message 1");
    expect(compact[0]!.last.content).toContain("message 11");
    expect(compact[0]!.last.content).not.toContain("message 12");
    const purposes = (await ctx.db.select().from(llmCall)).map((call) => call.purpose);
    expect(purposes.filter((purpose) => purpose === "compact")).toHaveLength(1);
    const [state] = await ctx.db.select().from(plannerState);
    expect(state!.summary).toContain("He likes the pacifier.");

    // ...and the next call carries the summary and the last 40 turns, not the folded ones.
    await ctx.advance(60_000);
    await chat(token, "one more");
    const next = ctx.openrouter.chats.at(-1)!.body.messages;
    expect(next[2]?.role).toBe("system");
    expect(messageText(next[2]!.content)).toBe(
      "Summary of the earlier conversation:\nHe likes the pacifier. Bedtime is 7:15. The parent wants fewer questions.",
    );
    const parents = next.filter(
      (m) => m.role === "user" && messageText(m.content).startsWith("Parent ("),
    );
    expect(parents).toHaveLength(VERBATIM_TURNS);
    expect(messageText(parents[0]!.content)).toContain("message 12");
    // The thread the parent sees is untouched.
    const thread = await request("GET", "/api/chat", { token });
    expect(thread.body.filter((m: any) => m.kind === "parent")).toHaveLength(turns + 1);
  }, 60_000);

  it("runs compaction at the lowest supported reasoning effort (none when optional, low when mandatory)", async () => {
    const { compactIfNeeded } = await import("@/lib/chat/compact");
    const { chatMessage } = await import("@/lib/db/schema");
    const seedTurns = async (babyId: string) => {
      const rows = [];
      for (let i = 0; i <= VERBATIM_TURNS + COMPACT_SLACK_TURNS + 1; i += 1) {
        const atTime = new Date(Date.parse(utc("08:00")) + i * 60_000);
        rows.push(
          {
            babyId,
            kind: "parent" as const,
            visible: true,
            content: { text: `msg ${i}` },
            createdAt: atTime,
          },
          {
            babyId,
            kind: "model_text" as const,
            visible: true,
            content: { text: `reply ${i}` },
            createdAt: atTime,
          },
        );
      }
      await ctx.db.insert(chatMessage).values(rows);
    };

    // 1) Optional-reasoning model (reasoningMandatory = false) even when family uses "high":
    //    compaction sends reasoning: { effort: "none" } and logs reasoning = "off".
    const optionalSession = await ctx.signInReady({ sub: "compact-optional" });
    await request("PATCH", "/api/settings", {
      token: optionalSession.token,
      body: { model: "anthropic/claude-sonnet-5.5", reasoning: "high" },
    });
    await seedTurns(optionalSession.baby.id);
    ctx.openrouter.script(say("Compact summary (optional reasoning)."));
    expect(await compactIfNeeded(optionalSession.family.id, optionalSession.baby.id)).toBe(true);
    expect(ctx.openrouter.chats.at(-1)!.body.reasoning).toEqual({ effort: "none" });
    const optionalCalls = await request("GET", "/api/debug/calls", { token: optionalSession.token });
    expect(optionalCalls.body[0]).toMatchObject({ purpose: "compact", reasoning: "off" });

    // 2) Mandatory-reasoning model (reasoningMandatory = true) with family reasoning "high":
    //    compaction sends reasoning: { effort: "low" } and logs reasoning = "low".
    const mandatorySession = await ctx.signInReady({ sub: "compact-mandatory" });
    await request("GET", "/api/models", { token: mandatorySession.token });
    await request("PATCH", "/api/settings", {
      token: mandatorySession.token,
      body: { model: "test/must-reason", reasoning: "high" },
    });
    await seedTurns(mandatorySession.baby.id);
    ctx.openrouter.script(say("Compact summary (mandatory reasoning)."));
    expect(await compactIfNeeded(mandatorySession.family.id, mandatorySession.baby.id)).toBe(true);
    expect(ctx.openrouter.chats.at(-1)!.body.reasoning).toEqual({ effort: "low" });
    const mandatoryCalls = await request("GET", "/api/debug/calls", {
      token: mandatorySession.token,
    });
    expect(mandatoryCalls.body[0]).toMatchObject({ purpose: "compact", reasoning: "low" });
  });

  it("keeps the newest parent chat answer and tool results in full after a re-plan trigger turn", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    const longAnswer =
      "Step 1: dim the lights and pause two minutes. Step 2: rest a calm hand on his chest. " +
      "Step 3: pick up only if crying escalates, soothe until drowsy, then set him back down awake. " +
      "Step 4: once breathing slows, step back quietly without restarting the routine. " +
      "Step 5: if he is still wide awake after twenty minutes, take a short reset in low light.";
    expect(longAnswer.length).toBeGreaterThan(300);

    // 1. Parent asks a chat question; Lull reads events and gives a long (>300-char) answer.
    ctx.openrouter.script(calls(tool("get_events", { hours: 24 })), say(longAnswer));
    const first = await chat(token, "Walk me through the bedtime steps.");
    expect(first.status).toBe(200);

    // 2. A cue event triggers a re-plan turn (the newest turn is now a trigger turn).
    await ctx.advance(5 * 60_000);
    ctx.openrouter.script(calls(plan(NAP, "Midday nap around 12:45."), reply("Plan updated.")));
    await push(token, [event("cue", at("11:05"), { kind: "yawning" })]);

    // 3. Parent follows up; the model request still sees the full chat answer and tool results.
    await ctx.advance(5 * 60_000);
    ctx.openrouter.script(say("Step 3 means picking up only when crying climbs."));
    const followup = await chat(token, "What did you mean by step 3?");
    expect(followup.status).toBe(200);

    const messages = ctx.openrouter.chats.at(-1)!.body.messages;
    expect(messages).toContainEqual({ role: "assistant", content: longAnswer });
    const getEventsCall = messages
      .flatMap((m) => m.tool_calls ?? [])
      .find((c) => c.function.name === "get_events");
    expect(getEventsCall).toBeDefined();
    expect(messages.some((m) => m.role === "tool" && m.tool_call_id === getEventsCall!.id)).toBe(
      true,
    );
  });
});

describe("model questions", () => {
  const ctx = setupApi();
  const hungry = { text: "Is he still hungry?", options: ["Yes", "No", "Not sure"] };
  const night = { text: "How was last night?", options: ["Good", "Rough"], allowText: true };

  async function ask(questions: unknown[], expiresInMin?: number, sub = "apple-sub-1") {
    const session = await ctx.signInReady({ sub });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(
      calls(
        tool("ask_question", {
          questions,
          ...(expiresInMin === undefined ? {} : { expiresInMin }),
        }),
        reply("Two quick questions."),
      ),
    );
    const res = await push(session.token, [event("cue", at("10:00"), { kind: "hungry" })]);
    return { session, res, set: res.body.update.question };
  }

  it("opens a question set with an expiry the model picked", async () => {
    const { res, set } = await ask([hungry, night], 5);

    expect(set).toEqual({
      id: expect.any(String),
      items: [
        {
          id: expect.any(String),
          text: "Is he still hungry?",
          options: ["Yes", "No", "Not sure"],
          allowText: false,
        },
        {
          id: expect.any(String),
          text: "How was last night?",
          options: ["Good", "Rough"],
          allowText: true,
        },
      ],
      askedAt: utc("10:00"),
      expiresAt: utc("10:05"),
    });
    expect(res.body.update.statusLine).toBe("Two quick questions.");
  });

  it("defaults expiry to 15 minutes and rejects expiresInMin outside 5 to 15 for repair", async () => {
    expect((await ask([hungry], undefined, "family-c")).set.expiresAt).toBe(utc("10:15"));

    const session = await ctx.signInReady({ sub: "family-d" });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(
      calls(tool("ask_question", { questions: [hungry], expiresInMin: 4 })),
      calls(tool("ask_question", { questions: [hungry], expiresInMin: 5 }), reply("One question.")),
    );
    const res = await push(session.token, [event("cue", at("10:00"), { kind: "hungry" })]);
    expect(JSON.parse(ctx.openrouter.chats.at(-1)!.last.content!)).toMatchObject({
      error: expect.stringContaining("expiresInMin"),
      repair: "Fix exactly this and send the call once more.",
    });
    expect(res.body.update.question.expiresAt).toBe(utc("10:05"));
  });

  it("rejects more than three questions and asks the model to cut it down", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(
      calls(tool("ask_question", { questions: [hungry, night, hungry, night] })),
      calls(tool("ask_question", { questions: [hungry] }), reply("One question.")),
    );

    const res = await push(session.token, [event("cue", at("10:00"), { kind: "hungry" })]);

    expect(JSON.parse(ctx.openrouter.chats[1]!.last.content!)).toEqual({
      error: "questions: ask at most 3 questions in one call, not 4. Cut it down.",
      repair: "Fix exactly this and send the call once more.",
    });
    expect(res.body.update.question.items).toHaveLength(1);
  });

  it("stores answers one at a time and tells the model when the set is done", async () => {
    const { session, set } = await ask([hungry, night]);
    const token = session.token;

    // The first answer: the set stays open with the other item. No model call yet.
    ctx.setNow(utc("10:01"));
    const first = await answer(token, set.id, [
      { itemId: set.items[0].id, option: "Yes", skipped: false },
    ]);
    expect(first.status).toBe(200);
    expect(first.body.messages).toEqual([]);
    expect(first.body.update.question).toMatchObject({
      id: set.id,
      items: [{ id: set.items[1].id }],
    });
    expect(ctx.openrouter.chats).toHaveLength(1);

    // The second answer, as free text: the set is done, and the model re-plans with both.
    ctx.setNow(utc("10:02"));
    ctx.openrouter.script(calls(plan(NAP)), say("Feed first. The nap moves to 12:45."));
    const second = await answer(token, set.id, [
      { itemId: set.items[1].id, text: "up three times", skipped: false },
    ]);
    expect(second.body.update.question).toBeUndefined();
    expect(second.body.messages.map((m: any) => [m.kind, m.text])).toEqual([
      ["work", "Lull updated the plan"],
      ["model", "Feed first. The nap moves to 12:45."],
    ]);
    // The turn starts with the answer that finished the set, and names every answer of it.
    const opening = ctx.openrouter.chats[1]!.last.content!;
    expect(opening).toContain("Parent says: How was last night? -> up three times");
    expect(opening).toContain(
      "All answers of this set:\nIs he still hungry? -> Yes\nHow was last night? -> up three times",
    );
    // The first answer is in the conversation as its own parent turn.
    expect(
      ctx.openrouter.chats[1]!.body.messages.map((m) => messageText(m.content)),
    ).toContain("Parent (10:01): Is he still hungry? -> Yes");
    const [row] = await ctx.db.select().from(question);
    expect(row).toMatchObject({ status: "done", answeredBy: session.member.id });
  });

  it("does not call the model when every question was skipped", async () => {
    const { session, set } = await ask([hungry, night]);

    const res = await answer(
      session.token,
      set.id,
      set.items.map((item: any) => ({ itemId: item.id, skipped: true })),
    );

    expect(res.status).toBe(200);
    expect(res.body.update.question).toBeUndefined();
    expect(ctx.openrouter.chats).toHaveLength(1);
  });

  it("keeps the first answer when an item is answered twice", async () => {
    const { session, set } = await ask([hungry, night]);
    await answer(session.token, set.id, [
      { itemId: set.items[0].id, option: "Yes", skipped: false },
    ]);

    await answer(session.token, set.id, [
      { itemId: set.items[0].id, option: "No", skipped: false },
    ]);

    const [row] = await ctx.db.select().from(question);
    expect((row!.answers as any)[set.items[0].id]).toEqual({ option: "Yes", skipped: false });
  });

  it("refuses an answer that is not an option, and an unknown item", async () => {
    const { session, set } = await ask([hungry]);

    const wrong = await answer(session.token, set.id, [
      { itemId: set.items[0].id, option: "Maybe", skipped: false },
    ]);
    const unknown = await answer(session.token, set.id, [
      { itemId: "nope", option: "Yes", skipped: false },
    ]);

    expect(wrong.status).toBe(400);
    expect(unknown.status).toBe(400);
  });

  it("lets an expired set disappear without a sound", async () => {
    const { session, set } = await ask([hungry], 5);

    ctx.setNow(utc("10:06"));
    const pulled = await request("GET", "/api/plan", { token: session.token });
    const late = await answer(session.token, set.id, [
      { itemId: set.items[0].id, option: "Yes", skipped: false },
    ]);

    expect(pulled.body.question).toBeUndefined();
    expect(late.status).toBe(409);
    expect(late.body).toMatchObject({
      error: { code: "question_closed" },
      update: { activeStatuses: [] },
    });
    expect((await ctx.db.select().from(question))[0]!.status).toBe("expired");
  });

  it("keeps one open set per baby: a new set replaces the old one", async () => {
    const { session, set } = await ask([hungry]);
    ctx.setNow(utc("10:05"));
    ctx.openrouter.script(
      calls(tool("ask_question", { questions: [night] }), reply("Another question.")),
    );

    const res = await push(session.token, [event("cue", at("10:05"), { kind: "grumpy" })]);

    expect(res.body.update.question.items[0].text).toBe("How was last night?");
    const sets = await ctx.db.select().from(question).orderBy(asc(question.askedAt));
    expect(sets.map((row) => row.status)).toEqual(["replaced", "open"]);
    expect(
      (await answer(session.token, set.id, [{ itemId: set.items[0].id, skipped: true }])).status,
    ).toBe(409);
  });

  it("answers 404 for a set of another family", async () => {
    const { set } = await ask([hungry]);
    const other = await ctx.signInReady({ sub: "apple-sub-2" });

    const res = await answer(other.token, set.id, [
      { itemId: set.items[0].id, option: "Yes", skipped: false },
    ]);

    expect(res.status).toBe(404);
  });

  it("runs the teething check-in: questions, a status with the answers, a looser plan", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    const rec = recorder(ctx, "teething-check-in");
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(
      calls(
        tool("ask_question", {
          questions: [
            {
              text: "What signs are you seeing?",
              options: ["Drooling", "Chewing hands", "Swollen gums", "Waking more"],
              allowText: true,
            },
            {
              text: "Does it affect naps, nights or feeds yet?",
              options: ["Naps", "Nights", "Feeds", "Not yet"],
            },
          ],
          expiresInMin: 15,
        }),
      ),
      say("Two quick questions about the teething."),
    );
    const started = await rec.send("chat: I think he's teething", "POST", "/api/chat", {
      token,
      body: { text: "I think he's teething" },
    });
    const set = started.body.update.question;
    expect(started.body.messages.map((m: any) => m.kind)).toEqual(["question", "model"]);
    expect(started.body.messages[0]).toMatchObject({
      text: "What signs are you seeing?",
      question: { id: set.id },
    });

    ctx.setNow(utc("10:02"));
    ctx.openrouter.script(
      calls(
        tool("log_event", {
          type: "status",
          startAt: at("10:02"),
          payload: { kind: "teething", details: { signs: "Drooling", affects: "Naps" } },
        }),
        plan(
          [
            row(
              "nap-2",
              "nap",
              at("12:15"),
              at("12:45"),
              at("13:15"),
              "Teething: naps may run short, so the window is wider.",
            ),
          ],
          "Teething: naps may run short today.",
        ),
      ),
      say("Logged. I widened the nap windows for today."),
    );
    const done = await rec.send(
      "answers to the teething questions",
      "POST",
      `/api/questions/${set.id}/answers`,
      {
        token,
        body: {
          answers: [
            { itemId: set.items[0].id, option: "Drooling", skipped: false },
            { itemId: set.items[1].id, option: "Naps", skipped: false },
          ],
        },
      },
    );

    expect(done.body.messages.map((m: any) => [m.kind, m.text])).toEqual([
      ["work", "Lull updated the plan"],
      ["receipt", "Logged teething status from 10:02 AM"],
      ["model", "Logged. I widened the nap windows for today."],
    ]);
    expect(done.body.update).toMatchObject({
      activeStatuses: ["teething"],
      statusLine: "Teething: naps may run short today.",
      plan: { status: "fresh" },
    });
    expect(done.body.events).toMatchObject([
      { type: "status", payload: { kind: "teething", details: { signs: "Drooling" } } },
    ]);
    // The answered set no longer shows as a card in the thread.
    const thread = await request("GET", "/api/chat", { token });
    expect(thread.body.find((m: any) => m.kind === "question").question).toBeUndefined();
    rec.finish();
  });
});

describe("onboarding questions", () => {
  const ctx = setupApi();
  const six = [
    {
      text: "When does he usually wake up?",
      options: ["Before 6:30", "6:30 to 7:30", "After 7:30"],
    },
    { text: "When is bedtime?", options: ["Before 7", "7 to 8", "After 8"], allowText: true },
    { text: "How many naps does he take?", options: ["3", "4", "5 or more"] },
    { text: "Where does he nap?", options: ["Crib", "On me", "Stroller", "It varies"] },
    { text: "Do you do a dream feed?", options: ["Yes", "No"] },
    { text: "When do you go to bed?", options: ["Before 10", "10 to 11", "After 11"] },
  ];
  const first = (token: string) =>
    request("POST", "/api/onboarding/questions", { token, body: {} });

  it("asks three to six questions in one call, and only with ask_question", async () => {
    const session = await ctx.signInReady();
    ctx.openrouter.script(calls(tool("ask_question", { questions: six })));

    const res = await first(session.token);

    expect(res.status).toBe(200);
    expect(res.body.question.items).toHaveLength(6);
    // The set waits a day for the parent.
    expect(Date.parse(res.body.question.expiresAt) - Date.parse(res.body.question.askedAt)).toBe(
      24 * 3_600_000,
    );
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(ctx.openrouter.chats[0]!.tools).toEqual(["ask_question"]);
    expect(ctx.openrouter.chats[0]!.last.content).toContain(
      "Ask the parent three to six short questions",
    );
    expect(ctx.openrouter.chats[0]!.context.baby).toMatchObject({ name: "Milo", ageWeeks: 14 });
    const [logged] = await ctx.db.select().from(llmCall);
    expect(logged).toMatchObject({ purpose: "onboarding", toolCalls: ["ask_question"] });
    // These questions are not part of the baby's chat thread.
    expect((await request("GET", "/api/chat", { token: session.token })).body).toEqual([]);
  });

  it("returns the same set without a model call when asked again", async () => {
    const session = await ctx.signInReady();
    ctx.openrouter.script(calls(tool("ask_question", { questions: six.slice(0, 3) })));
    const one = await first(session.token);

    const two = await first(session.token);

    expect(two.body).toEqual(one.body);
    expect(ctx.openrouter.chats).toHaveLength(1);
  });

  it("asks the model to repair a set with too few questions", async () => {
    const session = await ctx.signInReady();
    ctx.openrouter.script(
      calls(tool("ask_question", { questions: six.slice(0, 2) })),
      calls(tool("ask_question", { questions: six.slice(0, 4) })),
    );

    const res = await first(session.token);

    expect(JSON.parse(ctx.openrouter.chats[1]!.last.content!).error).toBe(
      "questions: ask 3 to 6 questions here, not 2",
    );
    expect(res.body.question.items).toHaveLength(4);
  });

  it("answers 503 when the model fails, so the app skips the questions", async () => {
    const session = await ctx.signInReady();
    // LUL-119: an outage outlasts the one quick retry of the turn.
    ctx.openrouter.script({ fail: 500 }, { fail: 500 });

    const res = await first(session.token);

    expect(res.status).toBe(503);
    expect(res.body.error.code).toBe("model_unavailable");
  });

  it("answers 409 without a key, without the birth date or without the tool", async () => {
    const noKey = await ctx.signInReady({ key: false });
    const noTool = await ctx.signInReady({ sub: "apple-sub-2", toolManifest: ["update_plan@1"] });

    expect((await first(noKey.token)).body.error.code).toBe("no_key");
    expect((await first(noTool.token)).body.error.code).toBe("tools_missing");
    expect(ctx.openrouter.chats).toHaveLength(0);
  });

  it("saves each answer as a profile fact, and makes no plan yet", async () => {
    const session = await ctx.signInReady();
    ctx.openrouter.script(calls(tool("ask_question", { questions: six.slice(0, 3) })));
    const { question: set } = (await first(session.token)).body;

    ctx.openrouter.script(
      calls(
        tool("set_profile_fact", { key: "usual_wake_time", value: "6:30 to 7:30" }),
        tool("set_profile_fact", { key: "target_bedtime", value: "19:15" }),
        reply("Thanks. Now tell me what happened today."),
      ),
    );
    const res = await answer(session.token, set.id, [
      { itemId: set.items[0].id, option: "6:30 to 7:30", skipped: false },
      { itemId: set.items[1].id, text: "around 7:15", skipped: false },
      { itemId: set.items[2].id, skipped: true },
    ]);

    expect(res.status).toBe(200);
    const turn = ctx.openrouter.chats[1]!;
    expect(turn.tools).toEqual(["set_profile_fact", "reply"]);
    expect(turn.last.content).toContain("How many naps does he take? -> (no answer)");
    const facts = await ctx.db.select().from(profileFact).orderBy(asc(profileFact.key));
    expect(facts.map((fact) => [fact.key, fact.value, fact.source])).toEqual([
      ["target_bedtime", "19:15", "onboarding"],
      ["usual_wake_time", "6:30 to 7:30", "onboarding"],
    ]);
    expect(res.body.update.plan).toBeUndefined();
    expect(res.body.messages.map((m: any) => m.text)).toEqual([
      "Thanks. Now tell me what happened today.",
    ]);
  });
});
