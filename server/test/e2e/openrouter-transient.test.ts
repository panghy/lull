/**
 * LUL-119: a passing OpenRouter failure is tried once more inside the turn, and never reads as
 * "pick another model".
 *
 * - A routing or provider failure sent as a 4xx ("No endpoints found", an upstream provider
 *   error) is passing: one retry after a short wait, for chat, plan and managed turns.
 * - When the retry fails too, the parent reads the calm line, not the model line.
 * - A lasting model error (an invalid model id) is not retried and keeps the model line.
 * - Retry-After is honoured, and skipped when it is longer than the cap.
 * - No retry after the caller cancelled, and none once answer text went to the client.
 * - The failed call's row holds the HTTP status and the error code, never the message.
 */
import { asc, eq } from "drizzle-orm";
import { describe, expect, it, vi } from "vitest";

import { llmCall, plannerState } from "@/lib/db/schema";
import {
  RETRY_AFTER_CAP_MS,
  TRANSIENT_RETRY_MAX_MS,
  TRANSIENT_RETRY_MIN_MS,
} from "@/lib/llm/openrouter";
import { CHAT_FAILED_TEXT, SHIFTED_STATUS } from "@/lib/planner/turn";

import { rawRequest, request, setupApi } from "../harness";
import { calls, say, type Step } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

const MODEL = "anthropic/claude-sonnet-5.5";
const MODEL_LINE = "Pick another model in Settings";
const NAP = [row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap.")];
const NAP_REFRESHED = [row("nap-2", "nap", at("12:40"), at("12:55"), at("13:10"), "Refreshed nap.")];

/** OpenRouter's passing failures that arrive as a 4xx. */
const NO_ENDPOINTS: Step = { fail: 404, message: `No endpoints found for ${MODEL}.` };
const PROVIDER_ERROR: Step = {
  fail: 400,
  message: "Provider returned error",
  error: {
    metadata: {
      provider_name: "Anthropic",
      raw: '{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}',
    },
  },
};
/** A lasting one: the model id itself is wrong. */
const INVALID_MODEL: Step = { fail: 400, message: `${MODEL} is not a valid model ID` };

const chat = (token: string, text: string) =>
  request("POST", "/api/chat", { token, body: { text } });

interface ParsedSseEvent {
  event: string;
  data: any;
}

async function readAllSse(response: Response): Promise<ParsedSseEvent[]> {
  const frames = (await response.text()).split(/\r?\n\r?\n/).filter((chunk) => chunk.trim());
  const out: ParsedSseEvent[] = [];
  for (const frame of frames) {
    let name = "message";
    const data: string[] = [];
    for (const line of frame.split(/\r?\n/)) {
      if (line.startsWith(":")) continue;
      if (line.startsWith("event:")) name = line.slice("event:".length).trim();
      else if (line.startsWith("data:")) data.push(line.slice("data:".length).trimStart());
    }
    if (data.length > 0) out.push({ event: name, data: JSON.parse(data.join("\n")) });
  }
  return out;
}

describe("LUL-119: a passing OpenRouter failure is tried once more", () => {
  const ctx = setupApi();

  const callRows = (familyId: string) =>
    ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, familyId))
      .orderBy(asc(llmCall.createdAt), asc(llmCall.id));

  const texts = (res: { body: any }) => res.body.messages.map((m: any) => m.text ?? "").join(" ");

  async function withPlan(options: Parameters<typeof ctx.signInReady>[0] = {}) {
    const session = await ctx.signInReady(options);
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP, "Midday nap around 12:45."), reply("All set.")));
    const init = await push(session.token, [
      event("sleep", at("19:30", -1), {}, at("07:00")),
      event("sleep", at("09:30"), {}, at("10:30")),
    ]);
    expect(init.body.update.plan.status).toBe("fresh");
    return session;
  }

  it.each([
    ["404 no endpoints found", NO_ENDPOINTS, "unavailable:404:no_endpoints"],
    ["400 upstream provider error", PROVIDER_ERROR, "unavailable:400:provider_error"],
    ["503", { fail: 503 } as Step, "unavailable:503"],
  ])("chat: %s, then OK: one retry and the turn succeeds", async (_what, failure, outcome) => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(failure, say("He slept well."));

    const res = await chat(session.token, "how was his night?");

    expect(res.status).toBe(200);
    expect(res.body.messages).toMatchObject([{ kind: "model", text: "He slept well." }]);
    expect(texts(res)).not.toContain(MODEL_LINE);
    expect(texts(res)).not.toContain(CHAT_FAILED_TEXT);
    // Two calls to OpenRouter, with the same request, after one short wait.
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(ctx.openrouter.chats[1]!.body.messages).toEqual(ctx.openrouter.chats[0]!.body.messages);
    expect(ctx.retryWaits).toHaveLength(1);
    expect(ctx.retryWaits[0]).toBeGreaterThanOrEqual(TRANSIENT_RETRY_MIN_MS);
    expect(ctx.retryWaits[0]).toBeLessThanOrEqual(TRANSIENT_RETRY_MAX_MS);
    // Two rows of one turn: the failed call with its status and code, then the one that worked.
    const rows = await callRows(session.family.id);
    expect(rows.map((call) => call.outcome)).toEqual([outcome, "ok"]);
    expect(rows[0]!.turnId).toBe(rows[1]!.turnId);
    expect(rows.map((call) => call.step)).toEqual([1, 1]);
    expect(rows[1]!.createdAt.getTime()).toBeGreaterThanOrEqual(rows[0]!.createdAt.getTime());
  });

  it("chat: failing twice gives the calm line, not 'pick another model'", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(NO_ENDPOINTS, NO_ENDPOINTS);

    const res = await chat(session.token, "how was his night?");

    expect(res.status).toBe(200);
    expect(res.body.messages).toMatchObject([{ kind: "model", text: CHAT_FAILED_TEXT }]);
    expect(texts(res)).not.toContain(MODEL_LINE);
    expect(texts(res)).not.toContain("refused the request");
    // Neutral (App Store 3.1.1): no payment link, nothing about credit.
    expect(texts(res).toLowerCase()).not.toContain("openrouter.ai");
    expect(texts(res).toLowerCase()).not.toContain("credit");
    // At most two calls for one failure.
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(ctx.retryWaits).toHaveLength(1);
    expect((await callRows(session.family.id)).map((call) => call.outcome)).toEqual([
      "unavailable:404:no_endpoints",
      "unavailable:404:no_endpoints",
    ]);
  });

  it("chat: a 4xx that names nothing is tried once more, then gives the calm line", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script({ fail: 404 }, { fail: 404 });

    const res = await chat(session.token, "how was his night?");

    expect(res.body.messages).toMatchObject([{ kind: "model", text: CHAT_FAILED_TEXT }]);
    expect(texts(res)).not.toContain(MODEL_LINE);
    expect(ctx.openrouter.chats).toHaveLength(2);
  });

  it("chat: a lasting model error is not retried and keeps the model line", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(INVALID_MODEL);

    const res = await chat(session.token, "how was his night?");

    expect(res.status).toBe(200);
    expect(texts(res)).toContain(`OpenRouter refused the request for the model ${MODEL}.`);
    expect(texts(res)).toContain(MODEL_LINE);
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(ctx.retryWaits).toEqual([]);
    expect((await callRows(session.family.id)).map((call) => call.outcome)).toEqual([
      "rejected:400:invalid_model",
    ]);
  });

  it.each([
    [401, "OpenRouter no longer accepts your key", "invalid_key:401"],
    [402, "Your OpenRouter key has no remaining credit", "no_credit:402"],
  ])("chat: %i is not retried and keeps its own line", async (status, line, outcome) => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script({ fail: status });

    const res = await chat(session.token, "how was his night?");

    expect(texts(res)).toContain(line);
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(ctx.retryWaits).toEqual([]);
    expect((await callRows(session.family.id)).map((call) => call.outcome)).toEqual([outcome]);
  });

  it("chat: a moderation refusal (403) is not retried, and blames neither the key nor the model", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script({
      fail: 403,
      message: "Your chosen model requires moderation and your input was flagged",
      error: { metadata: { reasons: ["violence"], flagged_input: "how was his night?" } },
    });

    const res = await chat(session.token, "how was his night?");

    expect(res.body.messages).toMatchObject([{ kind: "model", text: CHAT_FAILED_TEXT }]);
    expect(texts(res)).not.toContain(MODEL_LINE);
    expect(texts(res)).not.toContain("your key");
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(ctx.retryWaits).toEqual([]);
    const rows = await callRows(session.family.id);
    expect(rows.map((call) => call.outcome)).toEqual(["rejected:403:moderation"]);
    // What OpenRouter flagged is the parent's words: never in the outcome.
    expect(rows[0]!.outcome).not.toContain("night");
  });

  it("plan: a passing failure, then OK: one retry and the plan is fresh", async () => {
    const session = await withPlan();
    ctx.setNow(utc("11:05"));
    ctx.openrouter.script(
      NO_ENDPOINTS,
      calls(plan(NAP_REFRESHED, "Refreshed after one retry."), reply("Done.")),
    );

    const pushed = await push(session.token, [event("cue", at("11:05"), { kind: "yawning" })]);

    expect(pushed.status).toBe(200);
    expect(pushed.body.update.plan.status).toBe("fresh");
    expect(pushed.body.update.statusLine).toBe("Refreshed after one retry.");
    expect(pushed.body.update.replanAt).toBeUndefined();
    expect(ctx.retryWaits).toHaveLength(1);
    const rows = (await callRows(session.family.id)).slice(-2);
    expect(rows.map((call) => [call.purpose, call.outcome])).toEqual([
      ["plan", "unavailable:404:no_endpoints"],
      ["plan", "ok"],
    ]);
    // Nothing is left waiting for the slow retry path.
    const [state] = await ctx.db.select().from(plannerState);
    expect(state!.planRetryCount).toBe(0);
    expect(state!.retryAfter).toBeNull();
  });

  it("plan: failing twice shifts the plan calmly and hands over to the existing backoff", async () => {
    const session = await withPlan();
    const before = ctx.openrouter.chats.length;
    ctx.setNow(utc("11:05"));
    ctx.openrouter.script(NO_ENDPOINTS, NO_ENDPOINTS);

    const pushed = await push(session.token, [event("cue", at("11:05"), { kind: "yawning" })]);

    expect(pushed.body.update.plan.status).toBe("shifted");
    expect(pushed.body.update.statusLine).toBe(SHIFTED_STATUS);
    expect(pushed.body.update.statusLine).not.toContain(MODEL_LINE);
    // Two calls in the turn, no third: the next try is the backoff's, later.
    expect(ctx.openrouter.chats).toHaveLength(before + 2);
    expect(ctx.retryWaits).toHaveLength(1);
    const [state] = await ctx.db.select().from(plannerState);
    expect(state!.planRetryCount).toBe(1);
    expect(state!.retryAfter).not.toBeNull();
    expect(pushed.body.update.replanAt).toBe(state!.retryAfter!.toISOString());
  });

  it("plan: a lasting model error is not retried, in the turn or by the backoff", async () => {
    const session = await withPlan();
    const before = ctx.openrouter.chats.length;
    ctx.setNow(utc("11:05"));
    ctx.openrouter.script(INVALID_MODEL);

    const pushed = await push(session.token, [event("cue", at("11:05"), { kind: "yawning" })]);

    expect(pushed.body.update.plan.status).toBe("shifted");
    expect(pushed.body.update.statusLine).toContain(MODEL_LINE);
    expect(ctx.openrouter.chats).toHaveLength(before + 1);
    expect(ctx.retryWaits).toEqual([]);
    const [state] = await ctx.db.select().from(plannerState);
    expect(state!.retryAfter).toBeNull();
  });

  it("managed: a passing failure is retried the same way, and Debug shows only the kind", async () => {
    const session = await ctx.signInReady({ tier: "standard", key: false });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(NO_ENDPOINTS, say("He slept well."));

    const res = await chat(session.token, "how was his night?");

    expect(res.body.messages).toMatchObject([{ kind: "model", text: "He slept well." }]);
    expect(ctx.openrouter.chats).toHaveLength(2);
    const rows = await callRows(session.family.id);
    expect(rows.map((call) => [call.billingMode, call.outcome])).toEqual([
      ["managed", "unavailable:404:no_endpoints"],
      ["managed", "ok"],
    ]);
    // A managed tier never reads vendor detail: the status and code stay in the database.
    const debug = await request("GET", "/api/debug/calls", { token: session.token });
    expect(debug.body.map((call: any) => call.outcome)).toEqual(["ok", "unavailable"]);

    // Failing twice, and a model refusal: the calm line both times, never OpenRouter's name.
    ctx.openrouter.script(NO_ENDPOINTS, NO_ENDPOINTS, INVALID_MODEL);
    await ctx.advance(1_000);
    const twice = await chat(session.token, "and now?");
    await ctx.advance(1_000);
    const refused = await chat(session.token, "still there?");
    for (const answer of [twice, refused]) {
      expect(texts(answer)).toContain(CHAT_FAILED_TEXT);
      expect(texts(answer).toLowerCase()).not.toContain("openrouter");
      expect(texts(answer)).not.toContain(MODEL_LINE);
    }
    expect(ctx.openrouter.pending()).toBe(0);
  });

  it("shows the status and code on the Debug screen for a BYOK family, grouped in one turn", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(NO_ENDPOINTS, say("He slept well."));
    await chat(session.token, "how was his night?");

    const callsRes = await request("GET", "/api/debug/calls", { token: session.token });
    expect(callsRes.status).toBe(200);
    expect(callsRes.body.map((call: any) => call.outcome)).toEqual([
      "ok",
      "unavailable:404:no_endpoints",
    ]);
    // The failure detail is still the short sanitized line it was.
    expect(callsRes.body[1].validation).toBe(`http 404: No endpoints found for ${MODEL}.`);

    const turns = await request("GET", "/api/debug/calls?group=turn", {
      token: session.token,
    });
    expect(turns.status).toBe(200);
    // The turn recovered on its retry: its outcome is its last call's, so it reads "ok". The
    // failed call is still in its list.
    expect(turns.body.turns[0]).toMatchObject({
      callCount: 2,
      label: "Chat · 2 model calls",
      outcome: "ok",
    });
    expect(turns.body.turns[0].calls.map((call: any) => call.outcome)).toEqual([
      "unavailable:404:no_endpoints",
      "ok",
    ]);

    // A turn that failed twice reads as its last call does.
    ctx.openrouter.script(NO_ENDPOINTS, { fail: 503 });
    await ctx.advance(1_000);
    await chat(session.token, "and now?");
    const after = await request("GET", "/api/debug/calls?group=turn", { token: session.token });
    expect(after.body.turns[0]).toMatchObject({ callCount: 2, outcome: "unavailable:503" });
  });

  it.each([
    ["that support tool use", "No endpoints found that support tool use.", "rejected:404:no_tool_endpoints"],
    [
      "matching the data policy",
      "No endpoints found matching your data policy (Paid model training).",
      "rejected:404:data_policy",
    ],
  ])("chat: no endpoints %s is lasting: no retry, the model line", async (_what, message, outcome) => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script({ fail: 404, message });

    const res = await chat(session.token, "how was his night?");

    expect(texts(res)).toContain(MODEL_LINE);
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(ctx.retryWaits).toEqual([]);
    expect((await callRows(session.family.id)).map((call) => call.outcome)).toEqual([outcome]);
  });

  it("a request over the model's context is lasting: no retry, no backoff, the calm line", async () => {
    const tooLong: Step = {
      fail: 400,
      message:
        "This endpoint's maximum context length is 200000 tokens. However, you requested about 250000 tokens.",
    };
    const session = await withPlan();
    const before = ctx.openrouter.chats.length;

    // A plan turn: one call, the plan is shifted calmly, and the backoff does not take it up.
    ctx.setNow(utc("11:05"));
    ctx.openrouter.script(tooLong);
    const pushed = await push(session.token, [event("cue", at("11:05"), { kind: "yawning" })]);
    expect(pushed.body.update.plan.status).toBe("shifted");
    expect(pushed.body.update.statusLine).toBe(SHIFTED_STATUS);
    expect(pushed.body.update.replanAt).toBeUndefined();
    const [state] = await ctx.db.select().from(plannerState);
    expect(state!.planRetryCount).toBe(0);
    expect(state!.retryAfter).toBeNull();

    // A chat turn: one call, the calm line, never the model line.
    await ctx.advance(60_000);
    ctx.openrouter.script(tooLong);
    const res = await chat(session.token, "how is today going?");
    expect(texts(res)).toContain(CHAT_FAILED_TEXT);
    expect(texts(res)).not.toContain(MODEL_LINE);

    expect(ctx.openrouter.chats).toHaveLength(before + 2);
    expect(ctx.retryWaits).toEqual([]);
    expect((await callRows(session.family.id)).slice(-2).map((call) => call.outcome)).toEqual([
      "rejected:400:context_length",
      "rejected:400:context_length",
    ]);
  });

  it("managed: a request over the model's context raises the ops alert and stays calm", async () => {
    const session = await ctx.signInReady({ tier: "standard", key: false });
    ctx.setNow(utc("10:00"));
    const alerts = vi.spyOn(console, "error").mockImplementation(() => undefined);
    try {
      ctx.openrouter.script({
        fail: 400,
        message: "This endpoint's maximum context length is 200000 tokens.",
      });
      const res = await chat(session.token, "how was his night?");

      expect(texts(res)).toContain(CHAT_FAILED_TEXT);
      expect(ctx.openrouter.chats).toHaveLength(1);
      expect(alerts.mock.calls).toContainEqual([
        "managed_llm_ops_alert",
        expect.objectContaining({ kind: "rejected", status: 400, code: "context_length" }),
      ]);
    } finally {
      alerts.mockRestore();
    }
  });

  it("honours Retry-After, and skips the retry when it is over the cap", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(
      { fail: 429, message: "Rate limit exceeded", headers: { "retry-after": "2" } },
      say("He slept well."),
    );

    const waited = await chat(session.token, "how was his night?");

    expect(waited.body.messages).toMatchObject([{ kind: "model", text: "He slept well." }]);
    expect(ctx.retryWaits).toEqual([2_000]);
    expect((await callRows(session.family.id)).map((call) => call.outcome)).toEqual([
      "unavailable:429",
      "ok",
    ]);

    // Longer than the cap: waiting would use the turn's time, so there is no retry at all.
    const tooLong = String(Math.ceil(RETRY_AFTER_CAP_MS / 1000) + 60);
    ctx.openrouter.script({
      fail: 429,
      message: "Rate limit exceeded",
      headers: { "retry-after": tooLong },
    });
    await ctx.advance(1_000);
    const skipped = await chat(session.token, "and now?");

    expect(skipped.body.messages).toMatchObject([{ kind: "model", text: CHAT_FAILED_TEXT }]);
    expect(ctx.retryWaits).toEqual([2_000]);
    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(ctx.openrouter.pending()).toBe(0);
  });

  it("does not retry after the caller cancelled (Undo while the retry was waiting)", async () => {
    const session = await withPlan();
    const before = ctx.openrouter.chats.length;
    ctx.setNow(utc("11:10"));
    const accidental = event("sleep", at("11:10"), {});
    let undoStatus = 0;
    ctx.openrouter.script(NO_ENDPOINTS);
    ctx.onRetryWait = async () => {
      ctx.setNow(new Date(Date.parse(utc("11:10")) + 2_000).toISOString());
      const del = await request("DELETE", `/api/events/${accidental.id}`, { token: session.token });
      undoStatus = del.status;
    };

    const pushed = await push(session.token, [accidental]);

    expect(pushed.status).toBe(200);
    expect(undoStatus).toBe(200);
    // Only the failed call was made: the cancelled turn asks OpenRouter nothing more.
    await ctx.advance(25_000);
    expect(ctx.openrouter.chats).toHaveLength(before + 1);
    expect(ctx.retryWaits).toHaveLength(1);
    expect((await callRows(session.family.id)).at(-1)!.outcome).toBe("unavailable:404:no_endpoints");
  });

  it("does not retry a call the caller cancelled while it ran", async () => {
    const session = await withPlan();
    const before = ctx.openrouter.chats.length;
    ctx.setNow(utc("11:10"));
    const accidental = event("sleep", at("11:10"), {});
    ctx.openrouter.script({
      ...calls(plan(NAP_REFRESHED, "Discarded."), reply("Discarded.")),
      during: async () => {
        ctx.setNow(new Date(Date.parse(utc("11:10")) + 2_000).toISOString());
        await request("DELETE", `/api/events/${accidental.id}`, { token: session.token });
      },
    });

    await push(session.token, [accidental]);

    await ctx.advance(25_000);
    expect(ctx.openrouter.chats).toHaveLength(before + 1);
    expect(ctx.retryWaits).toEqual([]);
    expect((await callRows(session.family.id)).at(-1)!.outcome).toBe("cancelled");
  });

  it("stream: does not retry once answer text went to the client", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));
    ctx.openrouter.script({
      text: "Starting to answer with enough text to cross the opening hold cap before failing ",
      chunks: ["Starting to answer with enough text to cross the opening ", "hold cap before failing "],
      streamError: { code: 502, message: "provider dropped" },
    });

    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "How is today looking?" },
    });

    const events = await readAllSse(raw);
    expect(events.some((e) => e.event === "delta")).toBe(true);
    expect(events.at(-2)!.event).toBe("reset");
    expect(events.at(-1)!.data.turn.messages).toMatchObject([
      { kind: "model", text: CHAT_FAILED_TEXT },
    ]);
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(ctx.retryWaits).toEqual([]);
    expect((await callRows(session.family.id)).map((call) => call.outcome)).toEqual([
      "unavailable:502",
    ]);
  });

  it("stream: retries when the call failed before any text went to the client", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));
    ctx.openrouter.script(
      { streamError: { code: 502, message: "provider dropped" } },
      { text: "Milo's next nap is around 4:15.", chunks: ["Milo's next nap ", "is around 4:15."] },
    );

    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "When is the next nap?" },
    });

    const events = await readAllSse(raw);
    expect(events.at(-1)!.event).toBe("done");
    expect(events.at(-1)!.data.turn.messages).toMatchObject([
      { kind: "model", text: "Milo's next nap is around 4:15." },
    ]);
    expect(
      events
        .filter((e) => e.event === "delta")
        .map((e) => e.data.text)
        .join(""),
    ).toBe("Milo's next nap is around 4:15.");
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(ctx.retryWaits).toHaveLength(1);
    expect((await callRows(session.family.id)).map((call) => call.outcome)).toEqual([
      "unavailable:502",
      "ok",
    ]);
  });
});
