/**
 * A refused tool call is logged as "planner tool refused" with its tool, field and value shape,
 * so a repair retry can be explained from the runtime logs. No value the model sent, and no
 * validator message, ever reaches the log.
 */
import { afterEach, describe, expect, it, vi, type MockInstance } from "vitest";

import { llmCall } from "@/lib/db/schema";
import type { RefusalLogLine } from "@/lib/planner/refusal-log";

import { request, setupApi } from "../harness";
import { calls, say, tool, type MockToolCall } from "../openrouter-mock";
import { at, utc } from "../planner-helpers";

const SENTINEL = "SENTINELzq7x";
/** A well-formed event id that is in no log; it doubles as a sentinel. */
const MISSING_EVENT = "5e171ae1-7a9c-4d2b-8e3f-0a1b2c3d4e5f";

const chat = (token: string, text: string) =>
  request("POST", "/api/chat", { token, body: { text } });
const cached = (...list: MockToolCall[]) => ({ ...calls(...list), usage: { cached_tokens: 0 } });

type ConsoleSpy = MockInstance<(...args: unknown[]) => void>;

/** Everything written to the console in the test, as one string. */
function consoleText(spies: ConsoleSpy[]): string {
  return JSON.stringify(spies.flatMap((spy) => spy.mock.calls));
}

describe("planner tool refused log", () => {
  const ctx = setupApi();
  let spies: ConsoleSpy[] = [];

  const spy = () => {
    const on = (method: "warn" | "info" | "error" | "log") =>
      vi.spyOn(console, method) as unknown as ConsoleSpy;
    const warn = on("warn");
    const info = on("info");
    spies = [warn, info, on("error"), on("log")];
    return { warn, info };
  };
  afterEach(() => {
    for (const s of spies) s.mockRestore();
    spies = [];
  });
  const refusals = (warn: ConsoleSpy) =>
    warn.mock.calls
      .filter(([message]) => message === "planner tool refused")
      .map(([, line]) => line as RefusalLogLine);

  it("logs a schema refusal with path, code and received type, then the repair, and no value", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:00"));
    const { warn, info } = spy();
    ctx.openrouter.script(
      cached(tool("log_event", { type: "sleep", startAt: `${SENTINEL}T09:00`, endAt: at("10:00") })),
      cached(tool("log_event", { type: "sleep", startAt: at("09:00"), endAt: at("10:00") })),
      say("Logged."),
    );

    await chat(session.token, "he napped 9 to 10");

    const lines = refusals(warn);
    expect(lines).toHaveLength(1);
    expect(lines[0]).toMatchObject({
      event: "tool_refused",
      step: 1,
      tool: "log_event",
      outcome: "repair",
      kind: "schema",
      issues: [expect.objectContaining({ path: "startAt", received: "string" })],
    });
    expect(typeof lines[0]!.turnId).toBe("string");
    expect(lines[0]).not.toHaveProperty("field");

    // The usage line carries what the checks said, so the tool shows without the database.
    const usage = info.mock.calls
      .filter(([message]) => message === "openrouter call usage")
      .map(([, line]) => line as { step: number; retryReason: string | null; validation: string });
    expect(usage.map((line) => [line.step, line.retryReason, line.validation])).toEqual([
      [1, null, "log_event: repair"],
      [2, "repair", "ok"],
    ]);

    expect(consoleText(spies)).not.toContain(SENTINEL);
  });

  it("logs a tool refusal with its field only, and a second failure as dropped", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:00"));
    const { warn } = spy();
    const bad = tool("delete_event", { eventId: MISSING_EVENT });
    ctx.openrouter.script(cached(bad), cached(bad), say("I could not find it."));

    await chat(session.token, "delete the last nap");

    const lines = refusals(warn);
    expect(lines.map((line) => [line.step, line.outcome, line.kind, line.field])).toEqual([
      [1, "repair", "tool", "eventId"],
      [2, "dropped", "tool", "eventId"],
    ]);
    for (const line of lines) expect(line).not.toHaveProperty("issues");
    const text = consoleText(spies);
    expect(text).not.toContain(MISSING_EVENT);
    expect(text).not.toContain("there is no event");
  });
  it("never logs a tool name the model made up; the database row keeps it", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:00"));
    const { info } = spy();
    const invented = `remind_${SENTINEL}_nap`;
    ctx.openrouter.script(
      cached(tool(invented, { when: SENTINEL })),
      say("Noted."),
    );

    await chat(session.token, "remind me about the nap");

    const usage = info.mock.calls
      .filter(([message]) => message === "openrouter call usage")
      .map(([, line]) => (line as { validation: string }).validation);
    expect(usage[0]).toBe("unknown_tool: unknown");
    expect(consoleText(spies)).not.toContain(SENTINEL);
    // The database keeps the name for the founder's own debugging; the model is told of it.
    const rows = await ctx.db.select({ validation: llmCall.validation }).from(llmCall);
    expect(rows.map((row) => row.validation)).toContain(`${invented}: unknown`);
    expect(ctx.openrouter.chats[1]!.last.content).toContain(invented);
  });
  it("logs nothing of a made-up tool name that holds '; ' or ': ', and stores it made safe", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:00"));
    const { info } = spy();
    const invented = `q; log_event: ${SENTINEL}; z`;
    ctx.openrouter.script(cached(tool(invented, {})), say("Noted."));

    await chat(session.token, "remind me about the nap");

    const usage = info.mock.calls
      .filter(([message]) => message === "openrouter call usage")
      .map(([, line]) => (line as { validation: string }).validation);
    expect(usage[0]).toBe("unknown_tool: unknown");
    expect(consoleText(spies)).not.toContain(SENTINEL);
    // The stored entry cannot split or pose as a tool of ours.
    const rows = await ctx.db.select({ validation: llmCall.validation }).from(llmCall);
    expect(rows.map((row) => row.validation)).toContain(`q__log_event__${SENTINEL}__z: unknown`);
  });
});
