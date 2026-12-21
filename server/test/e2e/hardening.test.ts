/**
 * What must not break the app: a planner failure after a stored event, odd characters from
 * the model, two requests at the same moment, and a thread that grows.
 */
import { asc, eq } from "drizzle-orm";
import { describe, expect, it, vi } from "vitest";

import { STORED_RESULT_CHARS } from "@/lib/chat/store";
import { chatMessage, event as eventTable, plan as planTable } from "@/lib/db/schema";
import { getDeps } from "@/lib/deps";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

const NAP = [row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap.")];
const morningSleeps = () => [
  event("sleep", at("19:30", -1), {}, at("07:00")),
  event("sleep", at("09:30"), {}, at("11:00")),
];

describe("hardening", () => {
  const ctx = setupApi();

  it("stores the events and answers 200 when the planner itself breaks", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    ctx.useDeps({
      openrouter: {
        ...getDeps().openrouter,
        chat: () => {
          throw new TypeError("a bug in the planner");
        },
      },
    });

    const res = await push(session.token, morningSleeps());

    expect(res.status).toBe(200);
    expect(res.body.results.map((r: any) => r.status)).toEqual(["created", "created"]);
    // The turn left a planner state with no line: an explicit null (LUL-82).
    expect(res.body.update).toEqual({ statusLine: null, activeStatuses: [] });
    expect(log).toHaveBeenCalledWith(
      "the planner failed after an event write",
      expect.any(TypeError),
    );
    expect(await ctx.db.select().from(eventTable)).toHaveLength(2);
    // The lease is free again: the next event plans as usual.
    log.mockRestore();
    ctx.useDeps({});
    await ctx.advance(21_000);
    ctx.openrouter.script(calls(plan(NAP), reply("ok")));
    const next = await push(session.token, [event("cue", at("11:00"), { kind: "yawning" })]);
    expect(next.body.update.plan.status).toBe("fresh");
  });

  it("survives characters from the model that the database cannot store", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    const broken = plan([
      row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday\u0000 nap."),
    ]);
    ctx.openrouter.script(calls(broken), calls(plan(NAP)), say("Next nap around 12:45."));

    const res = await push(session.token, morningSleeps());

    expect(res.status).toBe(200);
    expect(JSON.parse(ctx.openrouter.chats[1]!.last.content!).error).toContain(
      "a character that cannot be stored",
    );
    expect(res.body.update.plan.status).toBe("fresh");
    // The whole turn is in the thread, the refused step included.
    const kinds = (await ctx.db.select().from(chatMessage).orderBy(asc(chatMessage.seq))).map(
      (m) => m.kind,
    );
    expect(kinds).toEqual([
      "trigger",
      "tool_call",
      "tool_result",
      "tool_call",
      "tool_result",
      "work",
      "model_text",
    ]);

    // Plain text with such characters is stored and shown without them.
    await ctx.advance(60_000);
    ctx.openrouter.script(say("Next nap\u0000 around 12:45 \ud83d."));
    const said = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "when?" },
    });
    expect(said.status).toBe(200);
    expect(said.body.messages.map((m: any) => m.text)).toEqual(["Next nap around 12:45 \ufffd."]);
  });

  it("re-plans when the parent changes an event the model logged", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("15:30"));
    ctx.openrouter.script(
      calls(tool("log_event", { type: "sleep", startAt: at("14:10"), endAt: at("15:05") })),
      say("Logged."),
    );
    const turn = await request("POST", "/api/chat", { token, body: { text: "nap 2:10 to 3:05" } });
    const logged = turn.body.events[0];

    // The chat turn changed the log without a plan, so one re-plan follows at the end of the
    // debounce window.
    ctx.openrouter.script(say("Planned around the nap."));
    await ctx.advance(60_000);
    expect(ctx.openrouter.chats).toHaveLength(3);
    await ctx.advance(60_000);
    ctx.openrouter.script(say("A shorter nap then."));
    const edited = await request("PATCH", `/api/events/${logged.id}`, {
      token,
      body: { endAt: at("14:50") },
    });

    expect(edited.body.update.statusLine).toBe("A shorter nap then.");
    expect(edited.body.event).toMatchObject({ source: "model", endAt: utc("14:50") });
  });

  it("makes one call when two pushes arrive at the same moment", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("ok")));
    await push(token, morningSleeps());
    await ctx.advance(60_000);

    // On a real Postgres these run at once (CI runs this file on one); only one may start a call.
    ctx.openrouter.script(say("Noted."));
    const answers = await Promise.all([
      push(token, [event("diaper", at("11:01"), { kind: "wet" })]),
      push(token, [event("cue", at("11:01"), { kind: "hungry" })]),
      push(token, [event("note", at("11:01"), { text: "grandma is visiting" })]),
    ]);

    expect(answers.map((res) => res.status)).toEqual([200, 200, 200]);
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(await ctx.db.select().from(eventTable)).toHaveLength(5);
    // The pushes that lost the race share one call at the end of the window. On a database
    // that runs them one after the other, the first call may have seen them all.
    ctx.openrouter.respond = () => say("All logged.");
    await ctx.advance(20_000);
    expect(ctx.openrouter.chats.length).toBeLessThanOrEqual(3);
    const settled = await request("GET", "/api/plan", { token });
    expect(settled.body.replanAt).toBeUndefined();
    expect(await ctx.db.select().from(planTable)).toHaveLength(1);
  });

  it("keeps what a read tool returned short in the stored thread", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    const many = Array.from({ length: 60 }, (_, i) =>
      event("note", at("08:00"), { text: `note ${i} ${"x".repeat(80)}` }),
    );
    await request("POST", "/api/events", {
      token: (await ctx.signInReady({ key: false, sub: "other" })).token,
      body: { events: [event("note", at("08:00"), { text: "theirs" })] },
    });
    ctx.openrouter.script(
      calls(plan(NAP), reply("ok")),
      calls(tool("get_events", { from: at("00:00"), to: at("11:00") })),
      say("That is a lot of notes."),
    );
    await push(session.token, many);
    await ctx.advance(21_000);
    await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "what did I note?" },
    });

    // The model got the whole result in the turn...
    const live = ctx.openrouter.chats.at(-1)!.last.content!;
    expect(JSON.parse(live).events).toHaveLength(60);
    expect(live).not.toContain("theirs");
    // ...and the thread keeps a short form of it.
    const results = await ctx.db
      .select()
      .from(chatMessage)
      .where(eq(chatMessage.kind, "tool_result"))
      .orderBy(asc(chatMessage.seq));
    const stored = String((results.at(-1)!.content as any).content);
    expect(stored.length).toBeLessThan(STORED_RESULT_CHARS + 60);
    expect(stored).toContain("(cut; read again if needed)");
  });

  it("leaves earlier tool calls out of a request that has no tools", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("Next nap around 12:45.")));
    await push(token, morningSleeps());

    // The app is replaced by a build that lists no tools.
    await request("PATCH", "/api/device", { token, body: { toolManifest: [] } });
    ctx.openrouter.script(say("Hello."));
    const res = await request("POST", "/api/chat", { token, body: { text: "hi" } });

    const body = ctx.openrouter.chats.at(-1)!.body;
    expect(body.tools).toBeUndefined();
    expect(body.messages.map((m) => m.role)).toEqual(["system", "system", "user", "user"]);
    expect(body.messages.some((m) => m.tool_calls !== undefined)).toBe(false);
    expect(res.body.messages.map((m: any) => m.text)).toEqual(["Hello."]);
  });

  it("answers 401, not a planner error, once the account is gone", async () => {
    const session = await ctx.signInReady();
    await request("DELETE", "/api/account", { token: session.token });

    for (const [method, path] of [
      ["GET", "/api/plan"],
      ["POST", "/api/plan"],
      ["GET", "/api/chat"],
      ["GET", "/api/settings"],
    ] as const) {
      expect((await request(method, path, { token: session.token })).status, path).toBe(401);
    }
  });
});
