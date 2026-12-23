/**
 * Server latency fixes:
 * 1. Stop wasted Step 3 `reply` calls on Plan turns when cumulative non-reply write actions
 *    across steps exceed 1 (e.g. Step 1 `update_plan` -> Step 2 `set_sleep_gradient`), while
 *    preserving all turn-loop guards (bounds-check handoff, per-step `acted > 0` on
 *    `answeredCorrection`, repair retries, `sawRead`, `chat`, and `onboarding_questions`).
 * 2. Log OpenRouter's top-level `provider` in structured server logs (`openrouter call usage`)
 *    without adding any DB column or exposing `provider` in `/api/debug/calls` (CISO Rule #3).
 */
import { eq } from "drizzle-orm";
import { describe, expect, it, vi } from "vitest";

import { compactIfNeeded } from "@/lib/chat/compact";
import { chatMessage, llmCall } from "@/lib/db/schema";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, gradient, plan, push, reply, row, utc } from "../planner-helpers";

const feedRow = (
  id: string,
  earliest: string,
  likely: string,
  latest: string,
  why: string,
  extra: Record<string, unknown> = {},
) => row(id, "feed", earliest, likely, latest, why, { method: "bottle", ...extra });

function planScenario() {
  const night = event("sleep", at("19:30", -1), { location: "crib" }, at("07:00"));
  const bottle = event("feed_bottle", at("07:15"), { milk: "formula", takenMl: 120 });
  const nap = event("sleep", at("08:57"), { location: "crib" });
  const rows = (opts: {
    feed2?: { earliest: string; likely: string; latest: string };
    feed3?: { earliest: string; likely: string; latest: string };
  } = {}) => {
    const feed2 = opts.feed2 ?? { earliest: at("09:40"), likely: at("09:45"), latest: at("10:00") };
    const feed3 = opts.feed3 ?? { earliest: at("11:15"), likely: at("11:30"), latest: at("11:45") };
    return [
      row("nap-1", "nap", at("08:45"), at("08:57"), at("09:15"), "Morning nap.", {
        sleepEventId: nap.id,
      }),
      feedRow("feed-2", feed2.earliest, feed2.likely, feed2.latest, "Feed when he wakes."),
      feedRow("feed-3", feed3.earliest, feed3.likely, feed3.latest, "Before the midday nap."),
      row("nap-2", "nap", at("11:50"), at("12:15"), at("12:30"), "Midday nap."),
      feedRow("feed-4", at("14:15"), at("14:30"), at("14:45"), "After the midday nap."),
      row("nap-3", "nap", at("15:15"), at("15:30"), at("15:45"), "Afternoon nap."),
      row("bedtime", "bedtime", at("18:45"), at("19:00"), at("19:15"), "Bedtime."),
      feedRow("feed-n1", at("23:15"), at("23:30"), at("23:59"), "Night feed."),
    ];
  };
  const nap1Zones = gradient("nap-1", {
    sleepEventId: nap.id,
    canWakeFrom: at("09:40"),
    mustWakeBy: at("10:30"),
  });
  return { events: [night, bottle, nap], napId: nap.id, rows, nap1Zones };
}

describe("Plan turn cumulative action stopping", () => {
  const ctx = setupApi();

  it("stops cleanly at 2 LLM calls for Step 1 update_plan -> Step 2 set_sleep_gradient and preserves Step 1 statusLine", async () => {
    const s = planScenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      calls(plan(s.rows(), "Morning nap started; next feed around 9:45.")),
      calls(s.nap1Zones),
    );

    const res = await push(session.token, s.events);

    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(res.body.update.plan.status).toBe("fresh");
    const nap1 = res.body.update.plan.rows.find((r: { id: string }) => r.id === "nap-1");
    expect(nap1.gradient).toMatchObject({
      canWakeFrom: utc("09:40"),
      mustWakeBy: utc("10:30"),
    });
    expect(res.body.update.statusLine).toBe("Morning nap started; next feed around 9:45.");
  });

  it("still allows Step 3 reply when Step 1 update_plan omitted statusLine so Home does not lose its status line", async () => {
    const s = planScenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      calls(plan(s.rows())),
      calls(s.nap1Zones),
      calls(reply("Morning nap started; feed around 9:45 AM.")),
    );

    const res = await push(session.token, s.events);

    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(res.body.update.statusLine).toBe("Morning nap started; feed around 9:45 AM.");
  });

  it("treats Step 2 set_sleep_gradient triggering a bounds check as a finished step so Step 3 edit_plan_rows stops without reply", async () => {
    const s = planScenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    // feed-3 at 12:50 is valid after Step 1 update_plan, then fails bounds once Step 2 sets nap-2 canWakeFrom 13:15.
    ctx.openrouter.script(
      calls(
        plan(
          s.rows({ feed3: { earliest: at("12:45"), likely: at("12:50"), latest: at("13:00") } }),
          "Nap started.",
        ),
      ),
      calls(gradient("nap-2", { idealDown: at("12:15"), canWakeFrom: at("13:15") })),
      calls(
        tool("edit_plan_rows", {
          edits: [{ rowId: "feed-3", earliest: at("13:15"), likely: at("13:30"), latest: at("13:45") }],
        }),
      ),
    );

    const res = await push(session.token, s.events);

    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(res.body.update.plan.status).toBe("fresh");
    const feed3 = res.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-3");
    expect(feed3.likely).toBe(utc("13:30"));
  });

  it("keeps answeredCorrection per-step (acted > 0) so a bounds-correction step that only reads still continues", async () => {
    const s = planScenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      calls(
        plan(
          s.rows({ feed3: { earliest: at("12:45"), likely: at("12:50"), latest: at("13:00") } }),
          "Nap started.",
        ),
      ),
      calls(gradient("nap-2", { idealDown: at("12:15"), canWakeFrom: at("13:15") })),
      // Step 3 only reads profile (acted === 0): must NOT finish yet.
      calls(tool("get_profile", {})),
      calls(
        tool("edit_plan_rows", {
          edits: [{ rowId: "feed-3", earliest: at("13:15"), likely: at("13:30"), latest: at("13:45") }],
          statusLine: "Nap started; midday feed moved to 1:30 PM.",
        }),
      ),
    );

    const res = await push(session.token, s.events);

    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(4);
    expect(ctx.openrouter.pending()).toBe(0);
    const feed3 = res.body.update.plan.rows.find((r: { id: string }) => r.id === "feed-3");
    expect(feed3.likely).toBe(utc("13:30"));
    expect(res.body.update.statusLine).toBe("Nap started; midday feed moved to 1:30 PM.");
  });

  it("continues after a Step 1 bounds correction on a single-action step, then stops cleanly after Step 3 set_sleep_gradient without Step 4 reply", async () => {
    const s = planScenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    const wrongFeed2 = { earliest: at("09:00"), likely: at("09:10"), latest: at("09:20") };
    const fixedFeed2 = { earliest: at("09:40"), likely: at("09:45"), latest: at("10:00") };
    ctx.openrouter.script(
      // Step 1: single write fails bounds check -> correctionFromFinishedStep is false.
      calls(plan(s.rows({ feed2: wrongFeed2 }))),
      // Step 2: fixes feed-2 with statusLine -> must continue to Step 3 for zones.
      calls(
        tool("edit_plan_rows", {
          edits: [{ rowId: "feed-2", ...fixedFeed2 }],
          statusLine: "Morning nap started; feed after wake at 9:45 AM.",
        }),
      ),
      // Step 3: adds zones -> cumulative completed non-correction actions reach 2 with statusLine -> stops without Step 4 reply.
      calls(s.nap1Zones),
    );

    const res = await push(session.token, s.events);

    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(ctx.openrouter.pending()).toBe(0);
    const nap1 = res.body.update.plan.rows.find((r: { id: string }) => r.id === "nap-1");
    expect(nap1.gradient).toMatchObject({ canWakeFrom: utc("09:40"), mustWakeBy: utc("10:30") });
    expect(res.body.update.statusLine).toBe("Morning nap started; feed after wake at 9:45 AM.");
  });

  it("preserves repair retries even when totalActed > 1 and stops cleanly once a repaired second write succeeds", async () => {
    const s = planScenario();
    const session1 = await ctx.signInReady({ sub: "repair-two-step" });
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      // Step 1: update_plan succeeds (acted=1) + set_sleep_gradient fails schema repair.
      calls(
        plan(s.rows(), "Morning nap in progress."),
        tool("set_sleep_gradient", { rowId: "feed-2", canWakeFrom: at("09:40") }),
      ),
      // Step 2: repaired set_sleep_gradient succeeds -> totalActed=2 -> stops without Step 3 reply.
      calls(s.nap1Zones),
    );

    const res1 = await push(session1.token, s.events);

    expect(res1.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(res1.body.update.statusLine).toBe("Morning nap in progress.");

    // Also when Step 1 already has 2 successful writes + 1 refused write, wantsRepair still forces Step 2.
    ctx.openrouter.chats.length = 0;
    const s2 = planScenario();
    const session2 = await ctx.signInReady({ sub: "repair-after-two-writes" });
    ctx.openrouter.script(
      calls(
        plan(s2.rows(), "Nap started."),
        tool("show_decision", {
          text: "Wake Milo by 10:30 to protect the midday nap.",
          actions: [
            { label: "Waking now", choice: "waking_now" },
            { label: "Let sleep", choice: "let_sleep" },
          ],
          rowId: "nap-1",
          point: "should_wake_by",
          deadline: at("10:30"),
        }),
        tool("set_sleep_gradient", { rowId: "feed-2", canWakeFrom: at("09:40") }),
      ),
      calls(s2.nap1Zones),
    );

    const res2 = await push(session2.token, s2.events);

    expect(res2.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(ctx.openrouter.pending()).toBe(0);
    const nap1 = res2.body.update.plan.rows.find((r: { id: string }) => r.id === "nap-1");
    expect(nap1.gradient).toMatchObject({ canWakeFrom: utc("09:40"), mustWakeBy: utc("10:30") });
  });

  it("never drops read-tool output when sawRead is true on a step with totalActed > 1", async () => {
    const s = planScenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      calls(plan(s.rows(), "Initial nap status.")),
      // Step 2 brings totalActed to 2 with statusLine already set, AND calls a read tool: mustContinue must stay true.
      calls(s.nap1Zones, tool("get_profile", {})),
      calls(
        tool("edit_plan_rows", {
          edits: [{ rowId: "feed-2", earliest: at("09:45"), likely: at("09:50"), latest: at("10:05") }],
          statusLine: "Morning nap started; feed around 9:50 AM.",
        }),
      ),
    );

    const res = await push(session.token, s.events);

    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(ctx.openrouter.pending()).toBe(0);
    const step3ToolOutputs = ctx.openrouter.chats[2]!.body.messages
      .filter((m) => m.role === "tool")
      .map((m) => String(m.content));
    expect(step3ToolOutputs.some((content) => content.includes('"name":"Milo"'))).toBe(true);
    expect(res.body.update.statusLine).toBe("Morning nap started; feed around 9:50 AM.");
  });

  it("still continues chat turns to a reply after multiple write actions across steps", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    const morningNap = [row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap.")];
    ctx.openrouter.script(
      calls(tool("log_event", { type: "diaper", startAt: at("10:50"), payload: { kind: "wet" } })),
      calls(plan(morningNap)),
      say("Logged the wet diaper and refreshed today's plan.\nSuggest: How is today going?"),
    );

    const res = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "Wet diaper at 10:50 and please update today's plan" },
    });

    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(res.body.update.plan.status).toBe("fresh");
    expect(res.body.messages.at(-1).text).toBe("Logged the wet diaper and refreshed today's plan.");
  });

  it("still completes onboarding_questions via ask_question across a repair retry", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    const questions = [
      { text: "How does Milo usually fall asleep?", options: ["In crib", "Rocked"] },
      { text: "How many naps a day right now?", options: ["3 naps", "4 naps"] },
      { text: "What time is bedtime?", options: ["7:00 PM", "8:00 PM"] },
    ];
    ctx.openrouter.script(
      // Invalid onboarding question count (< 3) triggers repair.
      calls(tool("ask_question", { questions: [questions[0]] })),
      calls(tool("ask_question", { questions })),
    );

    const res = await request("POST", "/api/onboarding/questions", {
      token: session.token,
      body: {},
    });

    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(res.body.question.items).toHaveLength(3);
  });
});

describe("OpenRouter provider structured logging and CISO Rule #3", () => {
  const ctx = setupApi();

  it("logs OpenRouter provider (or null when absent) in openrouter call usage and never exposes provider in /api/debug/calls or llm_call", async () => {
    const infoSpy = vi.spyOn(console, "info").mockImplementation(() => {});
    try {
      const byok = await ctx.signInReady({ sub: "prov-log-byok", tier: "byok" });
      const managed = await ctx.signInReady({ sub: "prov-log-managed", tier: "standard", key: false });
      ctx.setNow(utc("10:00"));

      ctx.openrouter.script(
        {
          text: "First answer.\nSuggest: How is today going?",
          provider: "  ProviderOne  ",
          usage: {
            prompt_tokens: 3_000,
            completion_tokens: 90,
            cached_tokens: 1_800,
            cache_write_tokens: 200,
            cost: 0.002,
          },
        },
        {
          text: "Second answer.\nSuggest: Log a feed for me",
          usage: {
            prompt_tokens: 3_200,
            completion_tokens: 80,
            cached_tokens: 2_000,
            cache_write_tokens: 0,
            cost: 0.0021,
          },
        },
        {
          text: "Managed answer.\nSuggest: When is the next nap?",
          provider: "ProviderManaged",
          usage: {
            prompt_tokens: 2_800,
            completion_tokens: 70,
            cached_tokens: 1_500,
            cache_write_tokens: 100,
            cost: 0.0018,
          },
        },
      );

      await request("POST", "/api/chat", { token: byok.token, body: { text: "Check provider 1" } });
      await request("POST", "/api/chat", { token: byok.token, body: { text: "Check provider 2" } });
      await request("POST", "/api/chat", {
        token: managed.token,
        body: { text: "Check managed provider" },
      });

      const usageLogs = infoSpy.mock.calls.filter(([msg]) => msg === "openrouter call usage");
      expect(usageLogs).toHaveLength(3);
      expect(usageLogs[0]![1]).toMatchObject({
        purpose: "chat",
        provider: "ProviderOne",
        cachedTokens: 1_800,
      });
      expect(usageLogs[1]![1]).toMatchObject({
        purpose: "chat",
        provider: null,
        cachedTokens: 2_000,
      });
      expect(usageLogs[2]![1]).toMatchObject({
        purpose: "chat",
        provider: "ProviderManaged",
        cachedTokens: 1_500,
      });

      // Strict CISO Rule #3: /api/debug/calls (flat and grouped, BYOK and managed) must NEVER expose provider.
      for (const token of [byok.token, managed.token]) {
        const flat = await request("GET", "/api/debug/calls", { token });
        expect(flat.status).toBe(200);
        expect(flat.body.length).toBeGreaterThan(0);
        for (const call of flat.body as Record<string, unknown>[]) {
          expect("provider" in call).toBe(false);
        }
        expect(JSON.stringify(flat.body)).not.toContain("ProviderOne");
        expect(JSON.stringify(flat.body)).not.toContain("ProviderManaged");

        const grouped = await request("GET", "/api/debug/calls?group=turn", { token });
        expect(grouped.status).toBe(200);
        expect(grouped.body.turns.length).toBeGreaterThan(0);
        for (const turn of grouped.body.turns as { calls: Record<string, unknown>[] }[]) {
          expect("provider" in turn).toBe(false);
          for (const call of turn.calls) {
            expect("provider" in call).toBe(false);
          }
        }
        expect(JSON.stringify(grouped.body)).not.toContain("ProviderOne");
        expect(JSON.stringify(grouped.body)).not.toContain("ProviderManaged");
      }

      const dbRows = await ctx.db
        .select()
        .from(llmCall)
        .where(eq(llmCall.familyId, managed.family.id));
      expect(dbRows).toHaveLength(1);
      expect("provider" in (dbRows[0] as Record<string, unknown>)).toBe(false);
    } finally {
      infoSpy.mockRestore();
    }
  });

  it("logs OpenRouter provider in openrouter call usage during conversation compaction", async () => {
    const infoSpy = vi.spyOn(console, "info").mockImplementation(() => {});
    try {
      const session = await ctx.signInReady({ sub: "prov-log-compact" });
      ctx.setNow(utc("08:00"));
      const seedRows = [];
      for (let i = 1; i <= 52; i += 1) {
        const ts = new Date(Date.parse(utc("08:00")) + i * 60_000);
        seedRows.push(
          {
            babyId: session.baby.id,
            kind: "parent" as const,
            visible: true,
            content: { text: `parent ${i}` },
            createdAt: ts,
          },
          {
            babyId: session.baby.id,
            kind: "model_text" as const,
            visible: true,
            content: { text: `reply ${i}` },
            createdAt: ts,
          },
        );
      }
      await ctx.db.insert(chatMessage).values(seedRows);

      ctx.openrouter.script({
        text: "Rolled-up summary of earlier turns.",
        provider: "ProviderCompact",
        usage: {
          prompt_tokens: 4_500,
          completion_tokens: 180,
          cached_tokens: 900,
          cache_write_tokens: 0,
          cost: 0.0015,
        },
      });

      expect(await compactIfNeeded(session.family.id, session.baby.id)).toBe(true);

      const usageLogs = infoSpy.mock.calls.filter(([msg]) => msg === "openrouter call usage");
      expect(usageLogs).toHaveLength(1);
      expect(usageLogs[0]![1]).toMatchObject({
        purpose: "compact",
        provider: "ProviderCompact",
        cachedTokens: 900,
      });
    } finally {
      infoSpy.mockRestore();
    }
  });
});
