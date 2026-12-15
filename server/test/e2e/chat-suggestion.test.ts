/**
 * End-to-end tests for one suggested follow-up prompt per chat reply (JSON, SSE, GET /chat),
 * leak/safety gating on suggestions, and default fallback.
 */
import { describe, expect, it } from "vitest";

import { DEFAULT_CHAT_SUGGESTION } from "@/lib/chat/suggestion";

import { rawRequest, request, setupApi } from "../harness";
import { calls, say, VALID_KEY } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

interface ParsedSse {
  event: string;
  data: any;
}

async function readAllSse(response: Response): Promise<ParsedSse[]> {
  const text = await response.text();
  const out: ParsedSse[] = [];
  for (const frame of text.split("\n\n")) {
    const trimmed = frame.trim();
    if (!trimmed || trimmed.startsWith(":")) continue;
    let name = "message";
    const dataLines: string[] = [];
    for (const line of trimmed.split("\n")) {
      if (line.startsWith("event:")) name = line.slice(6).trim();
      else if (line.startsWith("data:")) dataLines.push(line.slice(5).trim());
    }
    if (dataLines.length > 0) out.push({ event: name, data: JSON.parse(dataLines.join("\n")) });
  }
  return out;
}

describe("chat follow-up suggestions", () => {
  const ctx = setupApi();

  it("strips Suggest: during SSE streaming and returns suggestion in done, JSON, and GET /chat", async () => {
    const session = await ctx.signInReady({ sub: "suggest-sse-json" });
    ctx.setNow(utc("15:30"));

    // 1) Streamed SSE chat turn with Suggest: split across chunks.
    ctx.openrouter.script({
      text: "Milo's next nap is around 4:15.\nSuggest: Log a 120 ml bottle",
      chunks: [
        "Milo's next nap ",
        "is around 4:15.",
        "\n",
        "Sug",
        "gest",
        ": Log a ",
        "120 ml bottle",
      ],
    });
    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { accept: "text/event-stream" },
      body: { text: "When is his next nap?" },
    });
    expect(raw.status).toBe(200);
    const events = await readAllSse(raw);

    const streamedText = events
      .filter((e) => e.event === "delta")
      .map((e) => e.data.text)
      .join("");
    expect(streamedText).toBe("Milo's next nap is around 4:15.");
    expect(streamedText).not.toContain("Suggest");
    expect(events.some((e) => e.event === "reset")).toBe(false);

    const done = events.at(-1)!;
    expect(done.event).toBe("done");
    expect(done.data.turn.suggestion).toBe("Log a 120 ml bottle");
    expect(done.data.turn.messages).toMatchObject([
      {
        kind: "model",
        text: "Milo's next nap is around 4:15.",
        suggestion: "Log a 120 ml bottle",
      },
    ]);

    // Persisted on the reply row so GET /chat restores the latest suggestion.
    const thread = await request("GET", "/api/chat", { token: session.token });
    expect(thread.status).toBe(200);
    expect(thread.body.at(-1)).toMatchObject({
      kind: "model",
      text: "Milo's next nap is around 4:15.",
      suggestion: "Log a 120 ml bottle",
    });

    // 2) Non-streaming JSON POST /api/chat returns the exact same suggestion field.
    ctx.openrouter.script(
      say("The ring shows sleep and feed windows.\nSuggest: When should bedtime be?"),
    );
    const jsonRes = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "What does the ring show?" },
    });
    expect(jsonRes.status).toBe(200);
    expect(jsonRes.body.suggestion).toBe("When should bedtime be?");
    expect(jsonRes.body.messages).toMatchObject([
      {
        kind: "model",
        text: "The ring shows sleep and feed windows.",
        suggestion: "When should bedtime be?",
      },
    ]);
  });

  it("handles missing, malformed, multiple, leaky, and medical suggestions safely", async () => {
    const session = await ctx.signInReady({ sub: "suggest-edge-cases" });
    ctx.setNow(utc("15:30"));

    // Missing marker -> falls back to default.
    ctx.openrouter.script(say("Bedtime is around 7:30."));
    const missing = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "When is bedtime?" },
    });
    expect(missing.body.messages[0].text).toBe("Bedtime is around 7:30.");
    expect(missing.body.suggestion).toBe(DEFAULT_CHAT_SUGGESTION);

    // Multiple markers -> strips all and keeps the first.
    ctx.openrouter.script(
      say("Sounds good.\nSuggest: What does the ring show?\nSuggest: Log a diaper"),
    );
    const multi = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "Thanks" },
    });
    expect(multi.body.messages[0].text).toBe("Sounds good.");
    expect(multi.body.suggestion).toBe("What does the ring show?");

    // Malformed / empty marker -> stripped, falls back to default.
    ctx.openrouter.script(say("Noted.\nSuggest:   "));
    const malformed = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "Okay" },
    });
    expect(malformed.body.messages[0].text).toBe("Noted.");
    expect(malformed.body.suggestion).toBe(DEFAULT_CHAT_SUGGESTION);

    // Internal id leak in suggestion -> stripped, falls back to default without triggering rewrite.
    const callsBefore = ctx.openrouter.chats.length;
    ctx.openrouter.script(say("Nap is at 4:00.\nSuggest: Move nap-2 earlier?"));
    const leaky = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "Check nap" },
    });
    expect(ctx.openrouter.chats).toHaveLength(callsBefore + 1);
    expect(leaky.body.messages[0].text).toBe("Nap is at 4:00.");
    expect(leaky.body.suggestion).toBe(DEFAULT_CHAT_SUGGESTION);

    // Secret key leak in suggestion -> stripped, falls back to default.
    ctx.openrouter.script(say(`All set.\nSuggest: Use ${VALID_KEY}`));
    const secretLeaky = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "Key check" },
    });
    expect(secretLeaky.body.messages[0].text).toBe("All set.");
    expect(secretLeaky.body.suggestion).toBe(DEFAULT_CHAT_SUGGESTION);

    // Medical suggestion -> stripped, falls back to default.
    ctx.openrouter.script(say("Keep an eye on him.\nSuggest: What dose of Tylenol?"));
    const medical = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "He is fussy" },
    });
    expect(medical.body.messages[0].text).toBe("Keep an eye on him.");
    expect(medical.body.suggestion).toBe(DEFAULT_CHAT_SUGGESTION);
  });

  it("does not attach suggestions on re-plan turns and strips any stray Suggest: from statusLine", async () => {
    const session = await ctx.signInReady({ sub: "suggest-replan" });
    ctx.setNow(utc("11:00"));
    const nap = [row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap.")];
    ctx.openrouter.script(
      calls(plan(nap), reply("Nap around 12:45.\nSuggest: Log a 120 ml bottle")),
    );
    const res = await push(session.token, [
      event("sleep", at("19:30", -1), {}, at("07:00")),
      event("sleep", at("09:30"), {}, at("10:30")),
    ]);
    expect(res.body.update.statusLine).toBe("Nap around 12:45.");
    const thread = await request("GET", "/api/chat", { token: session.token });
    // Re-plan turn only has visible "work" row, no visible model suggestion row.
    expect(thread.body.every((m: any) => m.suggestion === undefined)).toBe(true);
  });
});
