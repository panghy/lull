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
import { LEASE_MS } from "@/lib/planner/state";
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

    const slowClient = createOpenRouterClient({
      fetch: async (url, init) => {
        if (!url.endsWith("/chat/completions")) return ctx.openrouter.fetch(url, init);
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
      await vi.advanceTimersByTimeAsync(CHAT_TIMEOUT_MS + 5_000);
      const capRes = await capPromise;
      expect(capRes.status).toBe(200);
      expect(capRes.body.plan.status).toBe("shifted");

      // 4) Real 503 upstream error keeps outcome "unavailable" with validation null.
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
      expect(debug.body.slice(0, 4).map((c: any) => [c.outcome, c.validation])).toEqual([
        ["unavailable", null],
        ["timeout", "total_timeout"],
        ["timeout", "idle_timeout"],
        ["ok", "ok"],
      ]);
      expect(vi.getTimerCount()).toBe(0);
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
    ctx.openrouter.script({ fail: 503 });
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
    expect(afterFailure.map((c) => c.purpose)).toEqual(["plan"]);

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
});
