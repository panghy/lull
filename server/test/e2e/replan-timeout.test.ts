/**
 * Re-plan streaming, idle vs total timeout, route maxDuration, and compaction budget tests.
 */
import { desc, eq } from "drizzle-orm";
import { describe, expect, it, vi } from "vitest";

import { maxDuration as chatMaxDuration } from "@/app/api/chat/route";
import { maxDuration as eventItemMaxDuration } from "@/app/api/events/[id]/route";
import { maxDuration as eventsMaxDuration } from "@/app/api/events/route";
import { maxDuration as nudgeMaxDuration } from "@/app/api/jobs/nudge/route";
import { maxDuration as onboardingQuestionsMaxDuration } from "@/app/api/onboarding/questions/route";
import { maxDuration as planMaxDuration } from "@/app/api/plan/route";
import { maxDuration as answersMaxDuration } from "@/app/api/questions/[id]/answers/route";
import { maxDuration as syncMaxDuration } from "@/app/api/sync/route";
import { compactIfNeeded } from "@/lib/chat/compact";
import { COMPACT_SLACK_TURNS, VERBATIM_TURNS } from "@/lib/chat/store";
import { chatMessage, llmCall } from "@/lib/db/schema";
import { CHAT_TIMEOUT_MS, createOpenRouterClient, STREAM_IDLE_TIMEOUT_MS } from "@/lib/llm/openrouter";
import { LEASE_MS, readState } from "@/lib/planner/state";
import { SHIFTED_STATUS } from "@/lib/planner/turn";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

const NAP = [row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap.")];

describe("re-plan streaming, idle/total timeouts, and compaction budget", () => {
  const ctx = setupApi();

  it("raises route maxDuration (>= 120 s) and keeps CHAT_TIMEOUT_MS and LEASE_MS aligned", () => {
    for (const dur of [
      planMaxDuration,
      syncMaxDuration,
      nudgeMaxDuration,
      chatMaxDuration,
      eventsMaxDuration,
      eventItemMaxDuration,
      onboardingQuestionsMaxDuration,
      answersMaxDuration,
    ]) {
      expect(dur).toBeGreaterThanOrEqual(120);
    }
    expect(STREAM_IDLE_TIMEOUT_MS).toBe(20_000);
    expect(CHAT_TIMEOUT_MS).toBeGreaterThanOrEqual(80_000);
    expect(CHAT_TIMEOUT_MS).toBeLessThanOrEqual(planMaxDuration * 1_000 - 15_000);
    expect(LEASE_MS).toBeGreaterThanOrEqual(CHAT_TIMEOUT_MS);
  });

  it("streams plan, event re-plan, onboarding questions, and compact calls to OpenRouter", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));

    ctx.openrouter.script(
      calls(plan(NAP), reply("Nap around 12:45.")),
      calls(
        tool("ask_question", {
          questions: [
            { text: "Wake time?", options: ["6:30", "7:30"] },
            { text: "Bedtime?", options: ["7:00", "8:00"] },
            { text: "Open to a dream feed?", options: ["Open to it", "No dream feed"] },
          ],
        }),
      ),
      calls(plan(NAP), reply("Refreshed.")),
    );

    const pushed = await push(session.token, [
      event("sleep", at("19:30", -1), {}, at("07:00")),
      event("sleep", at("09:30"), {}, at("11:00")),
    ]);
    expect(pushed.status).toBe(200);
    expect(ctx.openrouter.chats[0]!.body.stream).toBe(true);

    const onboard = await request("POST", "/api/onboarding/questions", {
      token: session.token,
      body: {},
    });
    expect(onboard.status).toBe(200);
    expect(ctx.openrouter.chats[1]!.body.stream).toBe(true);

    const manual = await request("POST", "/api/plan", {
      token: session.token,
      body: { reason: "manual" },
    });
    expect(manual.status).toBe(200);
    expect(ctx.openrouter.chats[2]!.body.stream).toBe(true);
  });

  it("succeeds on a 45 s slow chunked plan stream with steady bytes, and aborts on 25 s silence recording idle_timeout", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));

    // Seed an initial plan so a later timeout produces a shifted fallback plan.
    ctx.openrouter.script(calls(plan(NAP), reply("Initial plan.")));
    await push(session.token, [
      event("sleep", at("19:30", -1), {}, at("07:00")),
      event("sleep", at("09:30"), {}, at("11:00")),
    ]);

    const encoder = new TextEncoder();
    let mode: "steady45s" | "silent25s" | "capExceeded" | "http503" = "steady45s";
    let fetchCount = 0;
    const fetchWaiters = new Map<number, () => void>();
    const waitForFetch = (n: number) =>
      fetchCount >= n
        ? Promise.resolve()
        : new Promise<void>((resolve) => {
            fetchWaiters.set(n, resolve);
          });

    const slowClient = createOpenRouterClient({
      fetch: async (url, init) => {
        if (!url.endsWith("/chat/completions")) return ctx.openrouter.fetch(url, init);
        fetchCount += 1;
        fetchWaiters.get(fetchCount)?.();
        fetchWaiters.delete(fetchCount);
        if (mode === "http503") {
          return new Response(
            JSON.stringify({ error: { code: 503, message: "provider down" } }),
            { status: 503, headers: { "content-type": "application/json" } },
          );
        }
        const planArgs = JSON.stringify({
          rows: [
            {
              id: "nap-2",
              kind: "nap",
              earliest: at("12:35"),
              likely: at("12:50"),
              latest: at("13:05"),
              why: "Fresh after slow stream.",
            },
          ],
          statusLine: "Fresh after 45 s stream.",
        });
        const body = new ReadableStream<Uint8Array>({
          start(c) {
            if (mode === "silent25s") {
              c.enqueue(encoder.encode(": OPENROUTER PROCESSING\n\n"));
              init.signal?.addEventListener("abort", () => {
                try {
                  c.error(new DOMException("Aborted", "AbortError"));
                } catch {}
              });
              return;
            }
            let elapsed = 0;
            const timer = setInterval(() => {
              elapsed += 5_000;
              if (mode === "capExceeded" || elapsed < 45_000) {
                c.enqueue(encoder.encode(": OPENROUTER PROCESSING\n\n"));
                return;
              }
              clearInterval(timer);
              c.enqueue(
                encoder.encode(
                  `data: ${JSON.stringify({
                    id: "gen-slow-ok",
                    model: "google/gemini-4-neon",
                    choices: [
                      {
                        delta: {
                          role: "assistant",
                          tool_calls: [
                            {
                              index: 0,
                              id: "call_slow_1",
                              type: "function",
                              function: { name: "update_plan", arguments: planArgs },
                            },
                            {
                              index: 1,
                              id: "call_slow_2",
                              type: "function",
                              function: {
                                name: "reply",
                                arguments: JSON.stringify({ text: "Fresh after 45 s stream." }),
                              },
                            },
                          ],
                        },
                      },
                    ],
                  })}\n\n`,
                ),
              );
              c.enqueue(
                encoder.encode(
                  'data: {"id":"gen-slow-ok","model":"google/gemini-4-neon","choices":[{"delta":{},"finish_reason":"tool_calls"}]}\n\n',
                ),
              );
              c.enqueue(
                encoder.encode(
                  'data: {"id":"gen-slow-ok","model":"google/gemini-4-neon","choices":[],"usage":{"prompt_tokens":2000,"completion_tokens":120,"cost":0.004}}\n\n',
                ),
              );
              c.enqueue(encoder.encode("data: [DONE]\n\n"));
              c.close();
            }, 5_000);
            init.signal?.addEventListener("abort", () => {
              clearInterval(timer);
              try {
                c.error(new DOMException("Aborted", "AbortError"));
              } catch {}
            });
          },
        });
        return new Response(body, {
          status: 200,
          headers: { "content-type": "text/event-stream; charset=utf-8" },
        });
      },
    });
    ctx.useDeps({ openrouter: slowClient });

    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "setInterval", "clearInterval"] });
    try {
      // 1) 45 s total with steady bytes every 5 s -> succeeds with fresh plan!
      ctx.setNow(utc("11:05"));
      mode = "steady45s";
      const okPromise = request("POST", "/api/plan", {
        token: session.token,
        body: { reason: "manual" },
      });
      await waitForFetch(1);
      await vi.advanceTimersByTimeAsync(46_000);
      const okRes = await okPromise;
      expect(okRes.status).toBe(200);
      expect(okRes.body.plan.status).toBe("fresh");
      expect(okRes.body.plan.rows[0].likely).toBe(utc("12:50"));
      expect(okRes.body.statusLine).toBe("Fresh after 45 s stream.");

      // 2) 25 s silence -> aborts at 20 s idle timeout, saves shifted fallback, logs idle_timeout.
      ctx.setNow(utc("11:10"));
      mode = "silent25s";
      const idlePromise = request("POST", "/api/plan", {
        token: session.token,
        body: { reason: "manual" },
      });
      await waitForFetch(2);
      await vi.advanceTimersByTimeAsync(25_000);
      const idleRes = await idlePromise;
      expect(idleRes.status).toBe(200);
      expect(idleRes.body.plan.status).toBe("shifted");
      expect(idleRes.body.statusLine).toBe(SHIFTED_STATUS);

      // 3) Steady keepalives past total cap -> aborts at CHAT_TIMEOUT_MS, logs total_timeout.
      ctx.setNow(utc("11:15"));
      mode = "capExceeded";
      const capPromise = request("POST", "/api/plan", {
        token: session.token,
        body: { reason: "manual" },
      });
      await waitForFetch(3);
      await vi.advanceTimersByTimeAsync(CHAT_TIMEOUT_MS + 5_000);
      const capRes = await capPromise;
      expect(capRes.status).toBe(200);
      expect(capRes.body.plan.status).toBe("shifted");

      // 4) Real 503 upstream error keeps outcome "unavailable" with formatted HTTP status + reason.
      ctx.setNow(utc("11:20"));
      mode = "http503";
      const downRes = await request("POST", "/api/plan", {
        token: session.token,
        body: { reason: "manual" },
      });
      expect(downRes.status).toBe(200);
      expect(downRes.body.plan.status).toBe("shifted");

      const debug = await request("GET", "/api/debug/calls", { token: session.token });
      expect(debug.status).toBe(200);
      // The 503 is two calls: the failed one and its one quick retry (LUL-119).
      expect(debug.body.slice(0, 5).map((c: any) => [c.outcome, c.validation])).toEqual([
        ["unavailable:503", "http 503: provider down"],
        ["unavailable:503", "http 503: provider down"],
        ["timeout", "total_timeout"],
        ["timeout", "idle_timeout"],
        ["ok", "ok"],
      ]);
    } finally {
      vi.useRealTimers();
    }
  });

  it("skips compaction after a failed turn or while a re-plan is pending, and runs it once a healthy turn settles", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("08:00"));

    // Seed enough chat turns (> VERBATIM_TURNS + COMPACT_SLACK_TURNS) so compaction is eligible.
    const rows = [];
    for (let i = 0; i <= VERBATIM_TURNS + COMPACT_SLACK_TURNS + 1; i += 1) {
      const atTime = new Date(Date.parse(utc("08:00")) + i * 60_000);
      rows.push(
        {
          babyId: session.baby.id,
          kind: "parent" as const,
          visible: true,
          content: { text: `msg ${i}` },
          createdAt: atTime,
        },
        {
          babyId: session.baby.id,
          kind: "model_text" as const,
          visible: true,
          content: { text: `reply ${i}` },
          createdAt: atTime,
        },
      );
    }
    await ctx.db.insert(chatMessage).values(rows);
    ctx.setNow(utc("11:00"));

    // 1) Failed plan turn: afterTurn must NOT fire compaction when the model failed.
    // LUL-119: an outage outlasts the one quick retry of the turn.
    ctx.openrouter.script({ fail: 503 }, { fail: 503 });
    const failedPlan = await request("POST", "/api/plan", {
      token: session.token,
      body: { reason: "manual" },
    });
    expect(failedPlan.status).toBe(200);
    await ctx.runDeferred();
    const afterFailure = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id))
      .orderBy(desc(llmCall.createdAt));
    expect(afterFailure.map((c) => c.purpose)).toEqual(["plan", "plan"]);

    // 2) Healthy turn with a pending re-plan (chat logs a sleep without updating plan):
    //    defers compaction so the pending re-plan gets the budget; compactIfNeeded also bails
    //    while pendingSince is set.
    ctx.setNow(utc("11:05"));
    ctx.openrouter.script(
      calls(tool("log_event", { type: "sleep", startAt: at("10:50"), endAt: at("11:00") })),
      say("Logged that nap."),
    );
    const loggedChat = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "He napped 10:50 to 11:00" },
    });
    expect(loggedChat.status).toBe(200);
    expect(loggedChat.body.update.replanAt).toBeDefined();
    expect(await compactIfNeeded(session.family.id, session.baby.id)).toBe(false);

    // 3) Once the pending re-plan runs and succeeds with nothing else pending, compaction runs!
    ctx.openrouter.script(
      calls(plan(NAP), reply("Updated after the nap.")),
      say("Summary of earlier chat turns."),
    );
    await ctx.advance(25_000);
    await ctx.runDeferred();
    const allCalls = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id));
    expect(allCalls.filter((c) => c.purpose === "compact")).toHaveLength(1);
    expect(ctx.openrouter.chats.at(-1)!.body.stream).toBe(true);
  });

  it("leaves pending_since intact after a 90 s first turn when insufficient route budget remains, and caps a trailing re-plan inside 120 s", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));

    // Seed an initial plan.
    ctx.openrouter.script(calls(plan(NAP), reply("Initial plan.")));
    await push(session.token, [
      event("sleep", at("19:30", -1), {}, at("07:00")),
      event("sleep", at("09:30"), {}, at("11:00")),
    ]);

    const encoder = new TextEncoder();
    let callCount = 0;
    let firstTurnDurationMs = 90_000;
    let secondTurnDurationMs = 20_000;
    const callElapsedDurations: number[] = [];
    const callWaiters = new Map<number, () => void>();
    const waitForCall = (n: number) =>
      callCount >= n
        ? Promise.resolve()
        : new Promise<void>((resolve) => {
            callWaiters.set(n, resolve);
          });

    const timedClient = createOpenRouterClient({
      fetch: async (url, init) => {
        if (!url.endsWith("/chat/completions")) return ctx.openrouter.fetch(url, init);
        callCount += 1;
        const callIndex = callCount;
        callWaiters.get(callIndex)?.();
        callWaiters.delete(callIndex);
        const targetMs = callIndex === 1 ? firstTurnDurationMs : secondTurnDurationMs;
        const started = performance.now();
        const planArgs = JSON.stringify({
          rows: [
            {
              id: "nap-2",
              kind: "nap",
              earliest: at("12:40"),
              likely: at("12:55"),
              latest: at("13:10"),
              why: `Completed call ${callIndex}.`,
            },
            {
              id: "feed-1",
              kind: "feed",
              earliest: at("14:00"),
              likely: at("14:15"),
              latest: at("14:35"),
              why: "Next bottle after nap.",
            },
          ],
          statusLine: `Fresh from call ${callIndex}.`,
        });

        const body = new ReadableStream<Uint8Array>({
          start(c) {
            let elapsed = 0;
            const timer = setInterval(() => {
              elapsed += 5_000;
              if (elapsed < targetMs) {
                c.enqueue(encoder.encode(": OPENROUTER PROCESSING\n\n"));
                return;
              }
              clearInterval(timer);
              callElapsedDurations.push(Math.round(performance.now() - started));
              c.enqueue(
                encoder.encode(
                  `data: ${JSON.stringify({
                    id: `gen-timed-${callIndex}`,
                    model: "google/gemini-4-neon",
                    choices: [
                      {
                        delta: {
                          role: "assistant",
                          tool_calls: [
                            {
                              index: 0,
                              id: `call_t_${callIndex}_0`,
                              type: "function",
                              function: { name: "update_plan", arguments: planArgs },
                            },
                            {
                              index: 1,
                              id: `call_t_${callIndex}_1`,
                              type: "function",
                              function: {
                                name: "reply",
                                arguments: JSON.stringify({ text: `Fresh from call ${callIndex}.` }),
                              },
                            },
                          ],
                        },
                      },
                    ],
                  })}\n\n`,
                ),
              );
              c.enqueue(
                encoder.encode(
                  `data: {"id":"gen-timed-${callIndex}","model":"google/gemini-4-neon","choices":[{"delta":{},"finish_reason":"tool_calls"}]}\n\n`,
                ),
              );
              c.enqueue(
                encoder.encode(
                  `data: {"id":"gen-timed-${callIndex}","model":"google/gemini-4-neon","choices":[],"usage":{"prompt_tokens":1000,"completion_tokens":80,"cost":0.002}}\n\n`,
                ),
              );
              c.enqueue(encoder.encode("data: [DONE]\n\n"));
              c.close();
            }, 5_000);
            init.signal?.addEventListener("abort", () => {
              clearInterval(timer);
              callElapsedDurations.push(Math.round(performance.now() - started));
              try {
                c.error(new DOMException("Aborted", "AbortError"));
              } catch {}
            });
          },
        });
        return new Response(body, {
          status: 200,
          headers: { "content-type": "text/event-stream; charset=utf-8" },
        });
      },
    });
    ctx.useDeps({ openrouter: timedClient });

    vi.useFakeTimers({
      toFake: ["setTimeout", "clearTimeout", "setInterval", "clearInterval", "performance"],
    });
    try {
      const plusSec = (baseHhmm: string, seconds: number) =>
        new Date(Date.parse(utc(baseHhmm)) + seconds * 1_000).toISOString();

      // Case A: First turn hits the 90 s cap while a second event arrives and marks pending.
      // Only 30 s remain in the 120 s route (20 s after the 10 s safety margin, < 30 s min):
      // the trailing re-plan must NOT claim, leaving pending_since + pending_event_ids intact
      // and leaseUntil null so the next /api/sync picks it up with a fresh route budget.
      ctx.setNow(utc("11:05"));
      firstTurnDurationMs = 95_000; // exceeds 90 s cap -> times out at 90 s
      const req1Start = performance.now();
      const firstPushPromise = push(session.token, [
        event("feed_bottle", at("11:04"), { offeredMl: 120, takenMl: 120 }),
      ]);
      await waitForCall(1);
      await vi.advanceTimersByTimeAsync(5_000);
      ctx.setNow(plusSec("11:05", 5));
      const secondEv = event("feed_bottle", at("11:05"), { offeredMl: 120, takenMl: 120 });
      await push(session.token, [secondEv]);

      // Advance to 89 s, move baby clock past the 20 s debounce so pending is due on unwind, then hit 90 s cap.
      await vi.advanceTimersByTimeAsync(84_000);
      ctx.setNow(plusSec("11:05", 90));
      await vi.advanceTimersByTimeAsync(2_000);
      const firstPushRes = await firstPushPromise;
      const req1TotalMs = performance.now() - req1Start;

      expect(firstPushRes.status).toBe(200);
      expect(req1TotalMs).toBeLessThan(120_000);
      // Even after running any deferred tasks from request 1, no second call should be claimed.
      await ctx.runDeferred();
      expect(callCount).toBe(1);

      const stateAfterReq1 = await readState(ctx.db, session.baby.id);
      expect(stateAfterReq1?.pendingSince).not.toBeNull();
      expect(stateAfterReq1?.pendingEventIds).toContain(secondEv.id);
      expect(stateAfterReq1?.leaseUntil).toBeNull();

      // Next /api/sync has a fresh 120 s route budget, so it claims and completes the pending re-plan.
      secondTurnDurationMs = 15_000;
      const syncPromise = request("GET", "/api/sync", { token: session.token });
      await waitForCall(2);
      await vi.advanceTimersByTimeAsync(16_000);
      const syncRes = await syncPromise;
      expect(syncRes.status).toBe(200);
      expect(callCount).toBe(2);
      expect(syncRes.body.update.plan.status).toBe("fresh");
      expect(syncRes.body.update.statusLine).toBe("Fresh from call 2.");

      const stateAfterSync = await readState(ctx.db, session.baby.id);
      expect(stateAfterSync?.pendingSince).toBeNull();
      expect(stateAfterSync?.leaseUntil).toBeNull();

      // Case B: First turn takes 60 s while a second event arrives and becomes due:
      // 60 s remain on the route -> trailing re-plan gets a capped ~50 s budget (60 - 10 s),
      // so even if the trailing model call hangs past 50 s, it aborts and finishes within 120 s.
      callCount = 0;
      callWaiters.clear();
      callElapsedDurations.length = 0;
      firstTurnDurationMs = 60_000;
      secondTurnDurationMs = 80_000; // would exceed 120 s total if uncapped!
      ctx.setNow(utc("11:10"));

      const req2Start = performance.now();
      const secondPushPromise = push(session.token, [
        event("feed_bottle", at("11:09"), { offeredMl: 125, takenMl: 125 }),
      ]);
      await waitForCall(1);
      await vi.advanceTimersByTimeAsync(5_000);
      ctx.setNow(plusSec("11:10", 5));
      await push(session.token, [
        event("feed_bottle", at("11:10"), { offeredMl: 130, takenMl: 130 }),
      ]);
      // Advance baby clock past debounce so the trailing re-plan is due as soon as turn 1 ends.
      ctx.setNow(plusSec("11:10", 65));
      // Advance remaining 55.5 s so turn 1 finishes at 60 s and the due trailing re-plan starts call 2.
      await vi.advanceTimersByTimeAsync(55_500);
      await waitForCall(2);
      // Advance 52 s so call 2 hits its capped ~50 s budget (60 s remaining - 10 s margin).
      await vi.advanceTimersByTimeAsync(52_000);
      const secondPushRes = await secondPushPromise;
      const req2TotalMs = performance.now() - req2Start;

      expect(secondPushRes.status).toBe(200);
      expect(callCount).toBe(2);
      expect(req2TotalMs).toBeLessThan(120_000);
      // Second call was capped to remaining route budget minus 10 s (~50 s), not 90 s.
      expect(callElapsedDurations[1]).toBeLessThanOrEqual(52_000);
      const stateAfterReq2 = await readState(ctx.db, session.baby.id);
      expect(stateAfterReq2?.leaseUntil).toBeNull();
    } finally {
      vi.useRealTimers();
    }
  });

  it("logs HTTP status and sanitized error detail on 503, 429, 400 failures in plan, chat, and compact", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:00"));
    const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    try {
      // 1) Plan 503 -> unavailable + "http 503: ..."
      // LUL-119: an outage outlasts the one quick retry of the turn.
      ctx.openrouter.script(
        { fail: 503, message: "upstream overloaded" },
        { fail: 503, message: "upstream overloaded" },
      );
      await request("POST", "/api/plan", { token: session.token, body: { reason: "manual" } });

      // 2) Chat 429 -> unavailable + "http 429: ..."
      ctx.setNow(utc("10:05"));
      // LUL-119: an outage outlasts the one quick retry of the turn.
      ctx.openrouter.script(
        { fail: 429, message: "Rate limit exceeded" },
        { fail: 429, message: "Rate limit exceeded" },
      );
      await request("POST", "/api/chat", { token: session.token, body: { text: "How is today?" } });

      // 3) Chat 400 that names no model -> unavailable + "http 400: ..." (and warn includes
      //    status + detail). LUL-119: it is tried once more, and is not a model problem.
      ctx.setNow(utc("10:06"));
      ctx.openrouter.script(
        { fail: 400, message: "bad model parameter" },
        { fail: 400, message: "bad model parameter" },
      );
      await request("POST", "/api/chat", { token: session.token, body: { text: "Any updates?" } });

      // 4) Compact 503 -> unavailable + "http 503: ..." (after a healthy plan clears pending retry).
      const seedRows = [];
      for (let i = 0; i <= VERBATIM_TURNS + COMPACT_SLACK_TURNS + 1; i += 1) {
        const atTime = new Date(Date.parse(utc("08:00")) + i * 60_000);
        seedRows.push(
          {
            babyId: session.baby.id,
            kind: "parent" as const,
            visible: true,
            content: { text: `msg ${i}` },
            createdAt: atTime,
          },
          {
            babyId: session.baby.id,
            kind: "model_text" as const,
            visible: true,
            content: { text: `reply ${i}` },
            createdAt: new Date(atTime.getTime() + 1_000),
          },
        );
      }
      await ctx.db.insert(chatMessage).values(seedRows);
      ctx.setNow(utc("10:10"));
      ctx.openrouter.script(
        calls(plan(NAP), reply("Plan back online.")),
        { fail: 503, message: "compact provider error" },
      );
      await request("POST", "/api/plan", { token: session.token, body: { reason: "manual" } });
      ctx.setNow(utc("10:11"));
      await ctx.runDeferred();

      const debug = await request("GET", "/api/debug/calls", { token: session.token });
      expect(debug.status).toBe(200);
      expect(
        debug.body.slice(0, 8).map((c: any) => [c.purpose, c.outcome, c.validation]),
      ).toEqual([
        // Each failed turn is two calls: the failed one and its one quick retry (LUL-119).
        // Compaction is background work and is not retried.
        ["compact", "unavailable:503", "http 503: compact provider error"],
        ["plan", "ok", "ok"],
        ["chat", "unavailable:400", "http 400: bad model parameter"],
        ["chat", "unavailable:400", "http 400: bad model parameter"],
        ["chat", "unavailable:429", "http 429: Rate limit exceeded"],
        ["chat", "unavailable:429", "http 429: Rate limit exceeded"],
        ["plan", "unavailable:503", "http 503: upstream overloaded"],
        ["plan", "unavailable:503", "http 503: upstream overloaded"],
      ]);

      const failureWarns = warnSpy.mock.calls
        .filter(([msg]) => msg === "openrouter call failed")
        .map(([, payload]) => payload);
      expect(failureWarns).toEqual(
        expect.arrayContaining([
          expect.objectContaining({
            purpose: "plan",
            kind: "unavailable",
            status: 503,
            detail: "http 503: upstream overloaded",
          }),
          expect.objectContaining({
            purpose: "chat",
            kind: "unavailable",
            status: 429,
            detail: "http 429: Rate limit exceeded",
          }),
          expect.objectContaining({
            purpose: "chat",
            kind: "unavailable",
            status: 400,
            detail: "http 400: bad model parameter",
          }),
          expect.objectContaining({
            purpose: "compact",
            kind: "unavailable",
            status: 503,
            detail: "http 503: compact provider error",
          }),
        ]),
      );
    } finally {
      warnSpy.mockRestore();
    }
  });
});
