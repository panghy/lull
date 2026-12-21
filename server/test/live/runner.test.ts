/**
 * The live runner (test/live/runner.ts), checked without the real API: the scripted
 * OpenRouter stands in for `fetch`. This file is part of the normal test run; the run against
 * the real API is `prd-day.live.test.ts` (`pnpm live:prd-day`).
 */
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { messageText } from "@/lib/llm/cache";
import { CHAT_TIMEOUT_MS } from "@/lib/llm/openrouter";
import { request, setupApi } from "../harness";
import { calls, say, tool, VALID_KEY, type ChatCall, type Step } from "../openrouter-mock";

import { prdDay } from "./prd-day";
import {
  LiveSetupError,
  liveTimeoutMs,
  readLiveEnv,
  runLive,
  setupLiveApi,
  type LiveOptions,
} from "./runner";

const MINUTE = 60_000;

/**
 * A stand-in for a model that plans sensibly: from the context it gets, it sends a whole plan
 * with zones and a reply in one step, and it fixes the log when the parent asks in chat.
 */
function scriptedModel(call: Omit<ChatCall, "response">): Step {
  // After a refused call it plans again; after anything else it has nothing to add.
  if (call.last.role === "tool" && !String(call.last.content).includes('"repair"')) {
    return say("Done.");
  }
  const context = call.context;
  const offset = String(context.now).slice(-6);
  const now = Date.parse(context.now);
  const local = (date: string, clock: string) => Date.parse(`${date}T${clock}:00${offset}`);
  const iso = (ms: number) => new Date(ms).toISOString();
  const row = (id: string, kind: string, likely: number, extra: Record<string, unknown> = {}) => ({
    id,
    kind,
    earliest: iso(likely - 10 * MINUTE),
    likely: iso(likely),
    latest: iso(likely + 15 * MINUTE),
    why: `Planned from ${String(context.now).slice(11, 16)}.`,
    ...extra,
  });

  if (String(call.last.content).includes("Parent says:")) {
    const bottle = context.eventsLast24h.find((e: any) => e.type === "feed_bottle");
    return calls(
      tool("edit_event", { eventId: bottle.id, payload: { ...bottle.payload, takenMl: 130 } }),
    );
  }

  // The day runs from 5:00 to 5:00.
  const hour = Number(String(context.now).slice(11, 13));
  const today = String(context.now).slice(0, 10);
  const day = hour >= 5 ? today : iso(Date.parse(`${today}T00:00:00Z`) - 86_400_000).slice(0, 10);
  const nextDay = iso(Date.parse(`${day}T00:00:00Z`) + 86_400_000).slice(0, 10);
  const asleep = context.state.asleep === true;
  const since = asleep ? Date.parse(context.state.since) : undefined;
  const night =
    asleep &&
    (new Date(since! + Number(offset.slice(0, 3)) * 3_600_000).getUTCHours() >= 18 || hour < 5);
  const bedtime = local(day, "19:15");
  const rows: any[] = [];
  const zones: any[] = [];

  if (asleep && !night) {
    rows.push(row("nap-now", "nap", since!, { sleepEventId: context.state.sleepEventId }));
    zones.push(
      tool("set_sleep_gradient", {
        rowId: "nap-now",
        canWakeFrom: iso(since! + 40 * MINUTE),
        shouldWakeBy: iso(since! + 50 * MINUTE),
        mustWakeBy: iso(since! + 70 * MINUTE),
        ladder: [{ fromMin: 0, effort: "light", steps: ["Pacifier"], then: "Get him up." }],
      }),
    );
  }
  if (night || now >= bedtime - 30 * MINUTE) {
    rows.push(
      row("bedtime", "bedtime", night ? since! : Math.max(now, bedtime), {
        ...(night ? { sleepEventId: context.state.sleepEventId } : {}),
      }),
    );
    if (now < local(day, "22:30")) rows.push(row("dream-feed", "dream_feed", local(day, "22:30")));
    rows.push(row("nap-1", "nap", local(nextDay, "08:15")));
  } else {
    const awakeSince = context.state.awakeSince ? Date.parse(context.state.awakeSince) : now;
    let next = asleep ? since! + 155 * MINUTE : awakeSince + 95 * MINUTE;
    for (let n = 1; next < local(day, "18:30"); n += 1, next += 160 * MINUTE) {
      rows.push(row(`nap-next-${n}`, "nap", next));
      if (n === 1) {
        zones.push(
          tool("set_sleep_gradient", {
            rowId: "nap-next-1",
            idealDown: iso(next - 5 * MINUTE),
            mustDownBy: iso(next + 15 * MINUTE),
          }),
        );
      }
    }
    rows.push(row("bedtime", "bedtime", bedtime));
    rows.push(row("dream-feed", "dream_feed", local(day, "22:30")));
  }
  rows.sort((a, b) => Date.parse(a.likely) - Date.parse(b.likely));
  return calls(tool("update_plan", { rows }), ...zones, tool("reply", { text: "Planned." }));
}

describe("the live runner", () => {
  const ctx = setupApi();
  let outDir: string;

  beforeEach(() => {
    outDir = mkdtempSync(path.join(tmpdir(), "lull-live-"));
    ctx.openrouter.respond = scriptedModel;
  });
  afterEach(() => rmSync(outDir, { recursive: true, force: true }));

  const options = (changes: Partial<LiveOptions> = {}): LiveOptions => ({
    key: VALID_KEY,
    model: "anthropic/claude-sonnet-5.5",
    reasoning: "medium",
    outDir,
    maxCalls: 40,
    maxUsd: 2,
    profile: "onboarded",
    fetch: (input, init) => ctx.openrouter.fetch(input, init),
    log: () => {},
    ...changes,
  });
  const read = (name: string) => readFileSync(path.join(outDir, name), "utf8");
  const json = (name: string) => JSON.parse(read(name));

  it("plays the PRD day and writes a transcript, a timeline and a summary", async () => {
    const summary = await runLive(ctx, prdDay, options());

    expect(summary).toMatchObject({
      scenario: "prd-day",
      model: "anthropic/claude-sonnet-5.5",
      reasoning: "medium",
      result: "completed",
      limits: { maxCalls: 40, maxUsd: 2 },
    });
    // Every planned step ran: none was cut off by a cap.
    expect(summary.steps.planned).toBe(prdDay.plannedSteps);
    expect(summary.steps.run + summary.steps.skipped).toBe(prdDay.plannedSteps);
    expect(summary.steps.skipped).toBe(0);
    // The chat turn fixes an amount and says so: no re-plan follows it to say it again.
    expect(summary.steps.deferred).toBe(0);

    // The window of a row is when the sleep was planned to start. The first nap had no row
    // before he fell asleep, so there is no window to show; the night had one.
    const windows = read("timeline.md");
    expect(windows).toContain("| asleep since 15:10 |");
    expect(windows).not.toContain("15:10–15:10");
    expect(windows).toMatch(/\| \d\d:\d\d–\d\d:\d\d \(asleep since 19:15\) \|/);

    // The night the plan holds: day until 19:15, night until the morning wake-up.
    const steps = json("transcript.json").steps;
    const nightAt = (what: string) =>
      steps.find((step: any) => step.what === what).observations.night;
    expect(nightAt("cue: yawning at 16:50")).toBe("none");
    expect(nightAt("asleep for the night at 19:15")).toBe("open since 19:15");
    expect(nightAt("night feed at 03:40")).toBe("open since 19:15");
    expect(nightAt("morning wake at 06:45")).toBe("19:15 to 06:45");
    expect(windows).toContain("Night: open since 19:15");
    expect(windows).toContain("Night: 19:15 to 06:45");

    // The numbers are those of the calls that really went out.
    const sent = ctx.openrouter.chats;
    expect(summary.modelCalls).toMatchObject({ total: sent.length, ok: sent.length, failed: {} });
    expect(sent.length).toBeGreaterThanOrEqual(12);
    expect(summary.costUsd.total).toBeCloseTo(sent.length * 0.0039, 6);
    expect(summary.costUsd.estimatedCalls).toBe(0);
    expect(summary.tokens).toEqual({
      prompt: sent.length * 1200,
      completion: sent.length * 150,
      reasoning: sent.length * 40,
    });
    expect(summary.latencyMs.max).toBeGreaterThanOrEqual(summary.latencyMs.median);
    expect(summary.toolCalls.byTool.update_plan!.calls).toBeGreaterThanOrEqual(10);
    expect(summary.toolCalls.byTool.edit_event).toEqual({ calls: 1, repairs: 0, drops: 0 });
    expect(summary.toolCalls).toMatchObject({ repairs: 0, drops: 0, unknown: 0 });
    expect(summary.plans.fresh).toBeGreaterThanOrEqual(10);
    expect(summary.plans).toMatchObject({ shifted: 0, flagged: 0 });

    // The three files are there and agree with each other.
    expect(json("summary.json")).toEqual(JSON.parse(JSON.stringify(summary)));
    const transcript = json("transcript.json");
    expect(transcript.calls).toHaveLength(sent.length);
    expect(transcript.systemPrompt).toContain("You are Lull");
    expect(Object.keys(transcript.toolDefinitions)).toContain("update_plan");
    const first = transcript.calls[0];
    expect(first).toMatchObject({
      n: 1,
      step: 1,
      request: { model: "anthropic/claude-sonnet-5.5", reasoning: { effort: "medium" } },
      response: { status: 200, id: "gen-1", finishReason: "tool_calls" },
      costUsd: 0.0039,
      costEstimated: false,
      server: { outcome: "ok", validation: "ok" },
    });
    expect(first.request.tools).toContain("update_plan");
    expect(first.request.messages.at(-1).content).toContain("Sleep started at 15:10");
    expect(first.response.message.tool_calls.map((c: any) => c.function.name)).toEqual([
      "update_plan",
      "set_sleep_gradient",
      "set_sleep_gradient",
      "reply",
    ]);
    expect(first.latencyMs).toBeGreaterThanOrEqual(0);
    // The onboarding facts were in the model's context.
    expect(first.request.messages.at(-1).content).toContain('"dream_feed"');

    const timeline = read("timeline.md");
    expect(timeline).toContain("# Live run: prd-day");
    expect(timeline).toContain("asleep at 15:10, with the morning's log");
    expect(timeline).toContain("| nap-now | nap | 15:10 |");
    expect(timeline).toContain("Changed bottle 130 ml at 13:05 (was bottle 120 ml at 13:05)");
    expect(timeline).toContain("morning wake at 06:45");
  });

  it("returns the exact summary written to summary.json even if Date.now crosses a second boundary", async () => {
    const base = Date.now();
    let ticks = 0;
    const nowSpy = vi.spyOn(Date, "now").mockImplementation(() => {
      ticks += 1;
      return base + ticks * 1_000;
    });
    try {
      const summary = await runLive(ctx, prdDay, options({ maxCalls: 1 }));
      expect(json("summary.json")).toEqual(JSON.parse(JSON.stringify(summary)));
    } finally {
      nowSpy.mockRestore();
    }
  });

  it("never writes the key, and does not print it", async () => {
    const lines: string[] = [];
    await runLive(ctx, prdDay, options({ log: (line) => lines.push(line) }));

    for (const name of ["transcript.json", "timeline.md", "summary.json"]) {
      expect(read(name), name).not.toContain(VALID_KEY);
      expect(read(name), name).not.toContain(VALID_KEY.slice(0, 24));
    }
    expect(lines.join("\n")).not.toContain(VALID_KEY.slice(0, 24));
    expect(lines.length).toBeGreaterThan(10);
    // The key went to OpenRouter in the Authorization header only.
    expect(ctx.openrouter.chats.every((call) => call.key === VALID_KEY)).toBe(true);
    expect(JSON.stringify(ctx.openrouter.chats.map((call) => call.body))).not.toContain(VALID_KEY);
  });

  it("fires a hard-limit re-plan at the time the model's own plan gives", async () => {
    const summary = await runLive(ctx, prdDay, options());

    // The scripted model plans "should wake" 50 min after 15:10, and a dream feed at 22:30.
    const steps = json("transcript.json").steps;
    const wake = steps.find((step: any) => step.what.startsWith("hard limit: should wake"));
    expect(wake).toMatchObject({ kind: "server", clock: "2026-12-08T21:00:00.000Z" });
    expect(wake.modelCalls).toBe(1);
    const sent = ctx.openrouter.chats.map((call) => String(call.last.content));
    expect(sent.some((text) => text.includes("the should-wake time of nap-now has come"))).toBe(
      true,
    );
    expect(sent.some((text) => text.includes("the dream feed time of dream-feed has come"))).toBe(
      true,
    );
    // The decision the parent then takes names that prompt.
    const decided = steps.find((step: any) => step.what === "waking now at 16:02");
    expect(decided.request.body.events[0].payload).toMatchObject({
      choice: "waking_now",
      promptId: "nap-now:should_wake_by",
    });
    expect(summary.steps.skipped).toBe(0);
  });

  it("skips a hard-limit re-plan, with a note, when the model's plan has no such time", async () => {
    // A model that never sets zones and plans no dream feed.
    ctx.openrouter.respond = (call) => {
      const step = scriptedModel(call);
      if (!("calls" in step) || !step.calls) return step;
      return {
        calls: step.calls
          .filter((item) => item.name !== "set_sleep_gradient")
          .map((item) =>
            item.name === "update_plan"
              ? tool("update_plan", {
                  rows: (item.args as any).rows.filter((r: any) => r.kind !== "dream_feed"),
                })
              : item,
          ),
      };
    };

    const summary = await runLive(ctx, prdDay, options());

    expect(summary.result).toBe("completed");
    expect(summary.steps.skipped).toBe(3);
    const skipped = json("transcript.json").steps.filter((step: any) => step.kind === "skipped");
    expect(skipped.map((step: any) => step.why)).toEqual([
      "The plan's row for the sleep in progress has no should-wake time.",
      "No hard-limit re-plan ran, so no push went out.",
      "The plan has no dream feed row.",
    ]);
    expect(read("timeline.md")).toContain("Skipped: The plan has no dream feed row.");
  });

  it.each([
    [60, "The plan's time (16:10) is after the parent's next action at 16:02."],
    [25, "The plan's time (15:35) had already passed at 15:45."],
  ])(
    "skips the hard-limit re-plan when the plan's should-wake time is %i min after he fell asleep",
    async (minutes, why) => {
      ctx.openrouter.respond = (call) => {
        const step = scriptedModel(call);
        if (!("calls" in step) || !step.calls) return step;
        const since = Date.parse(call.context.state.since ?? call.context.now);
        return {
          calls: step.calls.map((item) =>
            item.name === "set_sleep_gradient" && (item.args as any).rowId === "nap-now"
              ? tool("set_sleep_gradient", {
                  rowId: "nap-now",
                  shouldWakeBy: new Date(since + minutes * MINUTE).toISOString(),
                  mustWakeBy: new Date(since + (minutes + 20) * MINUTE).toISOString(),
                })
              : item,
          ),
        };
      };

      await runLive(ctx, prdDay, options());

      const steps = json("transcript.json").steps;
      expect(steps.find((step: any) => step.what === "hard limit: should wake")).toMatchObject({
        kind: "skipped",
        why,
      });
      // A prompt that never went out is not answered: the parent only logs that he is awake.
      const awake = steps.find((step: any) => step.what === "waking now at 16:02");
      expect(awake.request.body.events.map((e: any) => e.type)).toEqual(["sleep"]);
    },
  );

  it("stops at the call cap: no further model call is sent", async () => {
    const summary = await runLive(ctx, prdDay, options({ maxCalls: 3 }));

    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(summary.result).toBe("stopped: call cap (3 model calls)");
    expect(summary.modelCalls.total).toBe(3);
    expect(summary.steps.run).toBeLessThan(prdDay.plannedSteps);
    // What was done is on disk.
    expect(json("summary.json").result).toBe("stopped: call cap (3 model calls)");
    expect(json("transcript.json").calls).toHaveLength(3);
    expect(read("timeline.md")).toContain("Stopped: call cap (3 model calls)");
  });

  it("stops at the cost cap, counted from the usage of each answer", async () => {
    // Each scripted answer costs $0.0039: the third one passes one cent.
    const summary = await runLive(ctx, prdDay, options({ maxUsd: 0.01 }));

    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(summary.result).toBe("stopped: cost cap ($0.01)");
    expect(summary.costUsd.total).toBeCloseTo(0.0117, 6);
  });

  it("does not send a call that would pass the cap inside a turn", async () => {
    // A model that only ever reads: every turn would take eight calls.
    ctx.openrouter.respond = () => calls(tool("get_profile", {}));

    const summary = await runLive(ctx, prdDay, options({ maxCalls: 5 }));

    expect(ctx.openrouter.chats).toHaveLength(5);
    // The server tries a call that failed in passing once more (LUL-119): the cap refuses both.
    expect(summary.modelCalls).toMatchObject({ total: 5, refusedByCap: 2 });
    expect(summary.steps.run).toBe(1);
  });

  it("estimates the cost from the model's prices when an answer has none", async () => {
    ctx.openrouter.respond = (call) => ({ ...scriptedModel(call), usage: { cost: null } }) as Step;

    const summary = await runLive(ctx, prdDay, options({ maxCalls: 2 }));

    // 1200 x 0.000002 + 150 x 0.00001 per call
    expect(summary.costUsd).toMatchObject({ estimatedCalls: 2 });
    expect(summary.costUsd.total).toBeCloseTo(2 * 0.0039, 6);
    expect(json("transcript.json").calls[0]).toMatchObject({ costEstimated: true });
  });

  it("counts an answer without usage by its size, so the cost cap holds", async () => {
    // A provider that reports neither a cost nor tokens.
    const withoutUsage = async (input: string, init: RequestInit) => {
      const response = await ctx.openrouter.fetch(input, init);
      if (!input.endsWith("/chat/completions")) return response;
      const contentType = response.headers.get("content-type") ?? "";
      if (contentType.includes("text/event-stream")) {
        const text = await response.text();
        const stripped = text
          .split("\n\n")
          .filter((frame) => !frame.includes('"usage"'))
          .join("\n\n");
        return new Response(stripped, {
          status: response.status,
          headers: { "content-type": contentType },
        });
      }
      const { usage: _usage, ...body } = (await response.json()) as Record<string, unknown>;
      return new Response(JSON.stringify(body), { status: response.status });
    };

    const summary = await runLive(ctx, prdDay, options({ fetch: withoutUsage, maxUsd: 0.05 }));

    const transcript = json("transcript.json");
    expect(transcript.calls[0]).toMatchObject({ costEstimated: true });
    // About 20,000 characters go out per call: several thousand tokens at $2 per million.
    expect(transcript.calls[0].costUsd).toBeGreaterThan(0.005);
    expect(transcript.calls[0].costUsd).toBeLessThan(0.05);
    expect(summary.result).toBe("stopped: cost cap ($0.05)");
    expect(summary.costUsd.estimatedCalls).toBe(summary.modelCalls.total);
    expect(summary.notes).toContain(
      `${summary.modelCalls.total} model calls reported no cost: they are counted by an estimate ` +
        "from the model's list prices.",
    );
  });

  it("counts a call that timed out, which the provider may still charge", async () => {
    ctx.openrouter.respond = () => ({ fail: "timeout" });

    const summary = await runLive(ctx, prdDay, options({ maxUsd: 0.02 }));

    // One call of this size with an assumed answer of 1,000 tokens passes two cents.
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(summary.result).toBe("stopped: cost cap ($0.02)");
    expect(summary.costUsd).toMatchObject({ estimatedCalls: 1 });
    expect(summary.costUsd.total).toBeGreaterThan(0.02);
    expect(json("transcript.json").calls[0]).toMatchObject({
      costEstimated: true,
      error: { kind: "timeout" },
    });
  });

  it("assumes a price for a model the list gives none for, and says so", async () => {
    ctx.openrouter.models.push({ id: "test/unpriced", prompt: "n/a", completion: "n/a" });
    ctx.openrouter.respond = (call) => ({ ...scriptedModel(call), usage: { cost: null } }) as Step;

    const summary = await runLive(ctx, prdDay, options({ model: "test/unpriced", maxCalls: 1 }));

    // 1200 tokens in at $5 per million, 150 out at $25 per million.
    expect(summary.costUsd.total).toBeCloseTo(1200 * 5e-6 + 150 * 25e-6, 6);
    expect(summary.notes).toContain(
      "OpenRouter lists no price for test/unpriced: calls without a reported cost are counted " +
        "at $5 per million tokens in and $25 per million out.",
    );
  });

  it("counts repairs, drops and failed calls", async () => {
    let n = 0;
    ctx.openrouter.respond = (call) => {
      n += 1;
      // The first plan is sent with its times out of order, then corrected.
      if (n === 1) {
        const good = scriptedModel(call) as { calls: any[] };
        const rows = (good.calls[0].args as any).rows.map((r: any) => ({
          ...r,
          earliest: r.latest,
        }));
        return calls(tool("update_plan", { rows: [{ ...rows[0], latest: rows[0].likely }] }));
      }
      // The fifth call is the re-plan after the stir (calls 3 and 4 are the chat edit + reply): OpenRouter is down for it.
      if (n === 5) return { fail: 503 };
      return scriptedModel(call);
    };

    const summary = await runLive(ctx, prdDay, options({ maxCalls: 5 }));

    expect(summary.toolCalls).toMatchObject({ repairs: 1, drops: 0 });
    expect(summary.toolCalls.byTool.update_plan!.repairs).toBe(1);
    expect(summary.modelCalls).toMatchObject({ total: 5, ok: 4, failed: { unavailable: 1 } });
    const transcript = json("transcript.json");
    expect(transcript.calls[0].server.validation).toBe("update_plan: repair");
    expect(transcript.calls[4]).toMatchObject({
      response: { status: 503 },
      // The summary counts by kind; the row keeps the HTTP status too (LUL-119).
      error: { kind: "unavailable" },
      server: { outcome: "unavailable:503" },
    });
    expect(transcript.steps.find((step: any) => step.what === "stirring at 15:45")).toMatchObject({
      modelCalls: 1,
      plan: { status: "shifted" },
    });
    // OpenRouter does not charge for a request it answers with an error.
    expect(transcript.calls[4]).toMatchObject({ costUsd: 0, costEstimated: false });
    // An outage during the run shows as a shifted plan.
    expect(summary.plans.shifted).toBe(1);
  });

  it("plays the day for the baby of the PRD, a he, and counts a text the safety filter replaced", async () => {
    let n = 0;
    ctx.openrouter.respond = (call) => {
      n += 1;
      // The second call is the chat turn: the model answers with advice Lull never gives.
      return n === 2 ? say("Add a pillow so he sleeps longer.") : scriptedModel(call);
    };

    const summary = await runLive(ctx, prdDay, options({ maxCalls: 2 }));

    const transcript = json("transcript.json");
    expect(transcript.systemPrompt).not.toContain("Milo");
    const namingMsg = transcript.calls[0].request.messages[1];
    expect(namingMsg.role).toBe("system");
    const namingText = messageText(namingMsg.content);
    expect(namingText).toContain('{"name":"Milo","pronoun":"he"}');
    expect(namingText).toContain('and then only "he" (he, him, his)');
    expect(summary.safety.textsReplacedByTheSafetyFilter).toBe(1);
    expect(read("timeline.md")).toContain(
      "- Lull, in chat: I can't advise on medicines, feeding safety, or how Milo is positioned or bedded for sleep.",
    );
    expect(read("timeline.md")).not.toContain("pillow");
  });

  it("stops after three failed model calls in a row, and says what OpenRouter answered", async () => {
    // A request OpenRouter refuses, for example a tool schema the provider does not take. It
    // names no model, so the server takes it for a passing failure (LUL-119): "unavailable".
    ctx.openrouter.respond = () => ({ fail: 400, message: "tools.0: unsupported schema keyword" });

    const summary = await runLive(ctx, prdDay, options());

    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(summary.result).toBe("stopped: 3 model calls in a row failed");
    expect(summary.modelCalls).toMatchObject({ total: 3, ok: 0, failed: { unavailable: 3 } });
    expect(summary.errors[0]).toEqual({
      call: 1,
      step: 1,
      status: 400,
      kind: "unavailable",
      message: "tools.0: unsupported schema keyword",
    });
    expect(read("timeline.md")).toContain(
      "- Call 1 (step 1): unavailable. tools.0: unsupported schema keyword",
    );
  });

  it("goes on after a single failed call between good ones", async () => {
    let n = 0;
    ctx.openrouter.respond = (call) => ((n += 1) % 4 === 2 ? { fail: 503 } : scriptedModel(call));
    const again = await runLive(ctx, prdDay, options({ maxCalls: 9 }));
    expect(again.result).toBe("stopped: call cap (9 model calls)");
  });

  it("fails fast, before any model call, for a key OpenRouter refuses", async () => {
    const wrong = "sk-or-v1-wrong-00000000000000000000000000000000";
    const failure = await runLive(ctx, prdDay, options({ key: wrong })).catch((error) => error);

    expect(failure).toBeInstanceOf(LiveSetupError);
    expect(failure.message).toBe(
      "OpenRouter does not accept the key in OPENROUTER_API_KEY. No model call was made.",
    );
    expect(ctx.openrouter.chats).toHaveLength(0);
    expect(json("summary.json")).toMatchObject({
      result: `failed before the first model call: ${failure.message}`,
      modelCalls: { total: 0 },
    });
    expect(read("summary.json")).not.toContain(wrong);
  });

  it("fails fast when OpenRouter cannot be reached, when the key has no credit, and for a model it cannot use", async () => {
    const attempt = async (changes: Partial<LiveOptions>) =>
      (await runLive(ctx, prdDay, options(changes)).catch((error) => error)) as Error;

    expect((await attempt({ model: "nobody/no-such-model" })).message).toBe(
      "OpenRouter has no model with the id nobody/no-such-model. No model call was made.",
    );
    expect((await attempt({ model: "test/no-tools" })).message).toBe(
      "The model test/no-tools cannot call tools, so the planner cannot use it. No model call was made.",
    );
    ctx.openrouter.keys.set(VALID_KEY, { limitRemaining: 0 });
    expect((await attempt({})).message).toBe(
      "The key in OPENROUTER_API_KEY has no credit left ($0.00). No model call was made.",
    );
    ctx.openrouter.lookupsFail = "network";
    expect((await attempt({})).message).toBe(
      "OpenRouter could not be reached to check the key (unavailable). No model call was made.",
    );
    expect(ctx.openrouter.chats).toHaveLength(0);
  });

  it("notes a key whose credit is below the cost cap, and still runs", async () => {
    ctx.openrouter.keys.set(VALID_KEY, { limitRemaining: 0.5 });

    const summary = await runLive(ctx, prdDay, options({ maxCalls: 1 }));

    expect(summary.key).toMatchObject({ creditLeftUsdBefore: 0.5 });
    expect(summary.notes).toContain(
      "The key has $0.50 of credit left, less than the cost cap of $2.00.",
    );
  });

  it("sets the family up through the server's own routes", async () => {
    await runLive(ctx, prdDay, options({ maxCalls: 1, reasoning: "low" }));

    // The key is stored sealed and shown masked, as for any family.
    const session = await ctx.signIn("live-run");
    const settings = await request("GET", "/api/settings", { token: session.token });
    expect(settings.body).toMatchObject({
      keyMasked: "sk-or-…abcd",
      model: "anthropic/claude-sonnet-5.5",
      reasoning: "low",
    });
    expect(ctx.openrouter.chats[0]!.body.reasoning).toEqual({ effort: "low" });
  });
});

describe("the settings of a live run", () => {
  const base = { OPENROUTER_API_KEY: "sk-or-v1-something-long-enough-0000" };

  it("has defaults for everything but the key", () => {
    expect(readLiveEnv(base)).toEqual({
      key: "sk-or-v1-something-long-enough-0000",
      model: "anthropic/claude-sonnet-5.5",
      reasoning: "medium",
      outDir: path.resolve(
        import.meta.dirname,
        "../../test-artifacts/live/anthropic-claude-sonnet-5.5-medium",
      ),
      maxCalls: 40,
      maxUsd: 2,
      profile: "onboarded",
    });
  });

  it("reads every setting", () => {
    expect(
      readLiveEnv({
        OPENROUTER_API_KEY: "  sk-or-v1-something-long-enough-0000\n",
        LIVE_MODEL: "google/gemini-3.8-flash",
        LIVE_REASONING: "off",
        LIVE_OUT: "/tmp/somewhere",
        LIVE_MAX_CALLS: "12",
        LIVE_MAX_USD: "0.5",
        LIVE_PROFILE: "empty",
        LIVE_BASE_URL: "http://127.0.0.1:9999/api/v1",
      }),
    ).toEqual({
      key: "sk-or-v1-something-long-enough-0000",
      model: "google/gemini-3.8-flash",
      reasoning: "off",
      outDir: "/tmp/somewhere",
      maxCalls: 12,
      maxUsd: 0.5,
      profile: "empty",
      baseUrl: "http://127.0.0.1:9999/api/v1",
    });
  });

  it.each([
    [{}, "Set OPENROUTER_API_KEY to an OpenRouter key. It is read from the environment only."],
    [
      { ...base, LIVE_REASONING: "extreme" },
      "LIVE_REASONING must be one of off, low, medium, high.",
    ],
    [{ ...base, LIVE_MAX_CALLS: "0" }, "LIVE_MAX_CALLS must be a whole number from 1 to 500."],
    [{ ...base, LIVE_MAX_CALLS: "many" }, "LIVE_MAX_CALLS must be a whole number from 1 to 500."],
    [{ ...base, LIVE_MAX_USD: "-1" }, "LIVE_MAX_USD must be a number above 0 and at most 50."],
    [{ ...base, LIVE_PROFILE: "full" }, "LIVE_PROFILE must be onboarded or empty."],
    [
      { ...base, TEST_DATABASE_URL: "postgres://postgres@localhost:5432/postgres" },
      "Unset TEST_DATABASE_URL: a live run uses its own in-process database, never a shared one.",
    ],
  ])("refuses %j", (env, message) => {
    expect(() => readLiveEnv(env)).toThrow(new LiveSetupError(message));
  });

  it("refuses a shared database where a live test sets itself up", () => {
    // Review of #10, O4: every live test starts with setupLiveApi, so none can forget it.
    expect(() =>
      setupLiveApi({ TEST_DATABASE_URL: "postgres://postgres@localhost/postgres" }),
    ).toThrow(
      "Unset TEST_DATABASE_URL: a live run uses its own in-process database, never a shared one.",
    );
  });

  it("gives the test enough time for every call the cap allows", () => {
    // Each call may take up to CHAT_TIMEOUT_MS; five minutes are for everything else.
    expect(liveTimeoutMs({})).toBe(40 * CHAT_TIMEOUT_MS + 5 * 60_000);
    expect(liveTimeoutMs({ LIVE_MAX_CALLS: "100" })).toBe(100 * CHAT_TIMEOUT_MS + 5 * 60_000);
    expect(liveTimeoutMs({ LIVE_MAX_CALLS: "many" })).toBe(40 * CHAT_TIMEOUT_MS + 5 * 60_000);
  });

  it("never puts the key in an error", () => {
    const env = { OPENROUTER_API_KEY: "sk-or-v1-secret-secret-secret-0000", LIVE_REASONING: "x" };
    expect(() => readLiveEnv(env)).toThrow(/^(?!.*secret)/);
  });
});
