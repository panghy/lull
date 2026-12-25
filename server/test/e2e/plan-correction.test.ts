/**
 * LUL-68: one plan turn, many model calls, and a targeted correction.
 *
 * The bounds check answers inside the tool result of the call that made the plan, with row
 * ids and local times. The model fixes only the named rows with edit_plan_rows (or resends
 * update_plan), once per turn. Every model call of a turn shares a turn id, and the usage
 * endpoint can group them.
 */
import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { event as eventTable, llmCall, plannerState, question } from "@/lib/db/schema";
import { messageText } from "@/lib/llm/cache";
import type { ChatMessage } from "@/lib/llm/openrouter";

import { request, setupApi } from "../harness";
import { calls, say, tool, type ChatCall, type Step } from "../openrouter-mock";
import { at, event, gradient, plan, push, reply, row, utc } from "../planner-helpers";

/** The tool result the server sent for the first call of `name` in a request's history. */
function toolResult(chat: ChatCall, name: string): string | undefined {
  const messages = chat.body.messages as ChatMessage[];
  for (const message of messages) {
    const call = message.tool_calls?.find((candidate) => candidate.function.name === name);
    if (!call) continue;
    const answer = messages.find(
      (candidate) => candidate.role === "tool" && candidate.tool_call_id === call.id,
    );
    return answer ? messageText(answer.content) : undefined;
  }
  return undefined;
}

/** Every tool result of every request, as text. */
function allToolResults(chats: ChatCall[]): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  for (const chat of chats) {
    for (const message of chat.body.messages as ChatMessage[]) {
      if (message.role !== "tool" || seen.has(message.tool_call_id ?? "")) continue;
      seen.add(message.tool_call_id ?? "");
      out.push(messageText(message.content));
    }
  }
  return out;
}

const feedRow = (
  id: string,
  earliest: string,
  likely: string,
  latest: string,
  why: string,
  extra: Record<string, unknown> = {},
) => row(id, "feed", earliest, likely, latest, why, { method: "bottle", ...extra });

/**
 * 9:00: Milo fell asleep at 8:57. The plan puts feed-2 at 9:10, inside the nap that just
 * started (can end from 9:40).
 */
function scenario() {
  const night = event("sleep", at("19:30", -1), { location: "crib" }, at("07:00"));
  const bottle = event("feed_bottle", at("07:15"), { milk: "formula", takenMl: 120 });
  const nap = event("sleep", at("08:57"), { location: "crib" });
  const rows = (feed2: { earliest: string; likely: string; latest: string }) => [
    row("nap-1", "nap", at("08:45"), at("08:57"), at("09:15"), "Morning nap.", {
      sleepEventId: nap.id,
    }),
    feedRow("feed-2", feed2.earliest, feed2.likely, feed2.latest, "Feed when he wakes."),
    feedRow("feed-3", at("11:15"), at("11:30"), at("11:45"), "Before the midday nap."),
    row("nap-2", "nap", at("11:50"), at("12:15"), at("12:30"), "Midday nap."),
    feedRow("feed-4", at("14:15"), at("14:30"), at("14:45"), "After the midday nap."),
    row("nap-3", "nap", at("15:15"), at("15:30"), at("15:45"), "Afternoon nap."),
    row("bedtime", "bedtime", at("18:45"), at("19:00"), at("19:15"), "Bedtime."),
    feedRow("feed-n1", at("23:15"), at("23:30"), at("23:59"), "Night feed."),
  ];
  const wrong = { earliest: at("09:00"), likely: at("09:10"), latest: at("09:20") };
  const fixed = { earliest: at("09:40"), likely: at("09:45"), latest: at("10:00") };
  const zones = gradient("nap-1", {
    sleepEventId: nap.id,
    canWakeFrom: at("09:40"),
    mustWakeBy: at("10:30"),
  });
  return {
    events: [night, bottle, nap],
    napId: nap.id,
    rows,
    wrong,
    fixed,
    zones,
    firstStep: {
      calls: [
        plan(rows(wrong), "Nap started. Feed at 9:10."),
        zones,
        reply("Milo is napping. Feed at 9:10."),
      ],
      usage: { prompt_tokens: 24_567, completion_tokens: 3_008, reasoning_tokens: 0, cost: 0.09 },
    } satisfies Step,
  };
}

/** The saved rows, comparable across families (the sleep event id differs). */
const comparable = (rows: any[], napId: string) =>
  JSON.stringify(rows).replaceAll(napId, "<nap>");

describe("LUL-68: the bounds check answers in the tool result", () => {
  const ctx = setupApi();

  async function cleanRun() {
    const s = scenario();
    const session = await ctx.signInReady({ sub: "apple-clean" });
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(calls(plan(s.rows(s.fixed)), s.zones, reply("Milo is napping.")));
    const res = await push(session.token, s.events);
    expect(res.body.update.plan.status).toBe("fresh");
    return comparable(res.body.update.plan.rows, s.napId);
  }

  it.each([
    ["edit_plan_rows moves only feed-2", "edit"],
    ["update_plan resends the whole plan", "resend"],
  ] as const)("1/2. feed inside the nap that just started: %s", async (_label, how) => {
    const clean = await cleanRun();
    ctx.openrouter.chats.length = 0;

    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    const second: Step =
      how === "edit"
        ? {
            calls: [tool("edit_plan_rows", { edits: [{ rowId: "feed-2", ...s.fixed }] })],
            usage: { prompt_tokens: 27_885, completion_tokens: 220, reasoning_tokens: 0, cost: 0.016 },
          }
        : calls(plan(s.rows(s.fixed)));
    ctx.openrouter.script(s.firstStep, second);

    const res = await push(session.token, s.events);

    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(2);
    const answer = JSON.parse(toolResult(ctx.openrouter.chats[1]!, "update_plan")!);
    // Review 3: the check is added to what update_plan returned, never put in its place.
    expect(answer).toMatchObject({ saved: true, check: "failed" });
    expect(answer.totals).toBeDefined();
    const error = answer.error as string;
    expect(error).toContain("feed-2 at 9:10");
    expect(error).toContain("nap-1, which started at 8:57");
    expect(error).toContain("can end from 9:40");
    expect(error).toContain("Move feed-2 to 9:40 or later");
    expect(error).toContain("edit_plan_rows");
    expect(error).toContain("Change nothing else.");

    // No user-role check message: the objection is the tool's answer.
    const messages = ctx.openrouter.chats[1]!.body.messages as ChatMessage[];
    const firstLength = ctx.openrouter.chats[0]!.body.messages.length;
    expect(messages.slice(firstLength).map((m) => m.role)).not.toContain("user");
    expect(JSON.stringify(messages)).not.toContain("Server check: the plan is out of bounds");

    // The plan is the clean plan, row for row.
    expect(res.body.update.plan.status).toBe("fresh");
    expect(comparable(res.body.update.plan.rows, s.napId)).toBe(clean);

    const logged = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id))
      .orderBy(llmCall.createdAt);
    expect(logged).toHaveLength(2);
    expect(logged[0]!.turnId).toBeTruthy();
    expect(logged[1]!.turnId).toBe(logged[0]!.turnId);
    expect(logged.map((call) => [call.step, call.retryReason])).toEqual([
      [1, null],
      [2, "bounds"],
    ]);
    expect(logged[0]!.validation).toContain("bounds: feed_inside_nap");
    for (const call of logged) expect(call.validation ?? "").not.toContain("feed_dropped");
    // Each call is stamped with its own start, so the second is never before the first.
    expect(logged[1]!.createdAt.getTime()).toBeGreaterThanOrEqual(logged[0]!.createdAt.getTime());
  });

  it("3. a correction that is still wrong drops the feed on save, after exactly one round", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      s.firstStep,
      calls(
        tool("edit_plan_rows", {
          edits: [{ rowId: "feed-2", earliest: at("09:15"), likely: at("09:20"), latest: at("09:30") }],
        }),
      ),
    );

    const res = await push(session.token, s.events);

    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(allToolResults(ctx.openrouter.chats).filter((r) => r.includes("Server check"))).toHaveLength(1);
    expect(res.body.update.plan.status).toBe("fresh");
    const ids = res.body.update.plan.rows.map((r: { id: string }) => r.id);
    expect(ids).not.toContain("feed-2");
    expect(ids).toContain("feed-3");
    const logged = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id))
      .orderBy(llmCall.createdAt);
    expect(logged).toHaveLength(2);
    expect(logged.at(-1)!.validation).toContain("feed_dropped");
    expect(logged.at(-1)!.validation).toContain("feed-2");
  });

  it("5. missing predicted feeds are reported in the same tool error", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    const sleepsOnly = s.rows(s.fixed).filter((r) => r.kind !== "feed");
    ctx.openrouter.script(
      calls(plan(sleepsOnly), s.zones, reply("Milo is napping.")),
      calls(plan(s.rows(s.fixed))),
    );

    const res = await push(session.token, s.events);

    expect(ctx.openrouter.chats).toHaveLength(2);
    const error = JSON.parse(toolResult(ctx.openrouter.chats[1]!, "update_plan")!).error as string;
    expect(error).toMatch(/no predicted milk feed/i);
    expect(error).toContain("update_plan");
    const messages = ctx.openrouter.chats[1]!.body.messages as ChatMessage[];
    expect(
      messages.slice(ctx.openrouter.chats[0]!.body.messages.length).map((m) => m.role),
    ).not.toContain("user");
    expect(res.body.update.plan.rows.map((r: { id: string }) => r.id)).toContain("feed-2");
  });

  it("6. the correction call keeps the first call's prompt as its exact prefix", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      s.firstStep,
      calls(tool("edit_plan_rows", { edits: [{ rowId: "feed-2", ...s.fixed }] })),
    );

    await push(session.token, s.events);

    const [first, second] = ctx.openrouter.chats;
    const prefix = first!.body.messages;
    // messages[0..historyEnd] and the opening are untouched, cache breakpoints included.
    expect(second!.body.messages.slice(0, prefix.length)).toEqual(prefix);
    // What follows is only the model's own step and the tool results.
    expect(second!.body.messages.slice(prefix.length).map((m) => m.role)).toEqual([
      "assistant",
      "tool",
      "tool",
      "tool",
    ]);
    expect(second!.body.tools).toEqual(first!.body.tools);
  });

  it("7a. after a correction the status line comes from the new reply", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      s.firstStep,
      calls(
        tool("edit_plan_rows", { edits: [{ rowId: "feed-2", ...s.fixed }] }),
        reply("Milo is napping. Feed around 9:45 when he wakes."),
      ),
    );

    const res = await push(session.token, s.events);

    expect(ctx.openrouter.chats).toHaveLength(2);
    const error = JSON.parse(toolResult(ctx.openrouter.chats[1]!, "update_plan")!).error as string;
    expect(error).toContain("send reply again");
    expect(res.body.update.statusLine).toBe("Milo is napping. Feed around 9:45 when he wakes.");
  });

  it("7b. after a correction without a new reply the stale status line is cleared", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    // An earlier status line from another turn must not survive either.
    await ctx.db
      .insert(plannerState)
      .values({ babyId: session.baby.id, statusLine: "An older line." })
      .onConflictDoUpdate({ target: plannerState.babyId, set: { statusLine: "An older line." } });
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      s.firstStep,
      calls(tool("edit_plan_rows", { edits: [{ rowId: "feed-2", ...s.fixed }] })),
    );

    const res = await push(session.token, s.events);

    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(res.body.update.statusLine ?? null).toBeNull();
    const [state] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, session.baby.id));
    expect(state!.statusLine).toBeNull();
  });

  it("8. edit_plan_rows re-checks the rows it edits, and leaves the others alone", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(calls(plan(s.rows(s.fixed)), s.zones, reply("Milo is napping.")));
    const first = await push(session.token, s.events);
    const before = first.body.update.plan.rows as any[];

    // A chat turn edits the plan in force: it moves feed-3 into the nap that started at 8:57
    // and removes feed-n1.
    ctx.setNow(utc("09:05"));
    ctx.openrouter.script(
      calls(
        tool("edit_plan_rows", {
          edits: [
            { rowId: "feed-3", earliest: at("09:10"), likely: at("09:15"), latest: at("09:20") },
            { rowId: "feed-n1", remove: true },
          ],
        }),
      ),
      calls(
        tool("edit_plan_rows", {
          edits: [{ rowId: "feed-3", earliest: at("11:15"), likely: at("11:30"), latest: at("11:45") }],
        }),
      ),
      say("Done."),
    );
    await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "Drop the night feed and give the next bottle earlier." },
    });

    expect(ctx.openrouter.chats.length).toBe(4);
    const error = JSON.parse(toolResult(ctx.openrouter.chats[2]!, "edit_plan_rows")!).error as string;
    expect(error).toContain("feed-3 at 9:15");
    const after = (await request("GET", "/api/plan", { token: session.token })).body.plan.rows as any[];
    expect(after.map((r) => r.id)).toEqual(before.map((r) => r.id).filter((id) => id !== "feed-n1"));
    for (const saved of after) {
      expect(JSON.stringify(saved)).toBe(JSON.stringify(before.find((r) => r.id === saved.id)));
    }
  });

  it("8b. edit_plan_rows refuses an unknown row and lists the rows", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(calls(plan(s.rows(s.fixed)), s.zones, reply("Milo is napping.")));
    await push(session.token, s.events);

    ctx.setNow(utc("09:05"));
    ctx.openrouter.script(
      calls(tool("edit_plan_rows", { edits: [{ rowId: "feed-9", remove: true }] })),
      say("Nothing to change."),
    );
    await request("POST", "/api/chat", { token: session.token, body: { text: "Drop feed 9." } });

    const answer = JSON.parse(toolResult(ctx.openrouter.chats.at(-1)!, "edit_plan_rows")!);
    expect(answer.error).toContain('no row "feed-9"');
    expect(answer.error).toContain("nap-1, feed-2, feed-3");
  });

  it("review 1: a correction of a step that was not finished keeps the turn going for zones and reply", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      calls(plan(s.rows(s.wrong))),
      calls(tool("edit_plan_rows", { edits: [{ rowId: "feed-2", ...s.fixed }] })),
      calls(s.zones, reply("Milo is napping. Feed around 9:45.")),
    );

    const res = await push(session.token, s.events);

    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(ctx.openrouter.pending()).toBe(0);
    const nap1 = res.body.update.plan.rows.find((r: { id: string }) => r.id === "nap-1");
    expect(nap1.gradient).toMatchObject({ canWakeFrom: utc("09:40"), mustWakeBy: utc("10:30") });
    expect(res.body.update.statusLine).toBe("Milo is napping. Feed around 9:45.");
    const logged = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id))
      .orderBy(llmCall.createdAt);
    expect(logged.map((call) => call.retryReason)).toEqual([null, "bounds", null]);
  });

  it("review 2: edit_plan_rows ties the sleep logged in the same turn before it edits", async () => {
    const night = event("sleep", at("19:30", -1), { location: "crib" }, at("07:00"));
    const bottle = event("feed_bottle", at("07:15"), { milk: "formula", takenMl: 120 });
    const session = await ctx.signInReady();
    ctx.setNow(utc("08:30"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-1", "nap", at("08:45"), at("09:00"), at("09:15"), "Morning nap."),
          feedRow("feed-2", at("09:45"), at("10:00"), at("10:15"), "Feed when he wakes."),
          feedRow("feed-3", at("11:15"), at("11:30"), at("11:45"), "Before the midday nap."),
          row("nap-2", "nap", at("11:50"), at("12:15"), at("12:30"), "Midday nap."),
          feedRow("feed-4", at("14:15"), at("14:30"), at("14:45"), "After the midday nap."),
          row("nap-3", "nap", at("15:15"), at("15:30"), at("15:45"), "Afternoon nap."),
          row("bedtime", "bedtime", at("18:45"), at("19:00"), at("19:15"), "Bedtime."),
          feedRow("feed-n1", at("23:15"), at("23:30"), at("23:59"), "Night feed."),
        ]),
        gradient("nap-1", {
          cueFrom: at("08:40"),
          idealDown: at("09:00"),
          mustDownBy: at("09:15"),
          canWakeFrom: at("09:40"),
          mustWakeBy: at("10:30"),
        }),
        reply("Nap around 9:00."),
      ),
    );
    await push(session.token, [night, bottle]);

    ctx.setNow(utc("09:02"));
    ctx.openrouter.script(
      calls(
        tool("log_event", { type: "sleep", startAt: at("09:00"), payload: { location: "crib" } }),
        tool("edit_plan_rows", {
          edits: [{ rowId: "feed-2", earliest: at("10:00"), likely: at("10:15"), latest: at("10:30") }],
        }),
        tool("edit_plan_rows", { edits: [{ rowId: "nap-1", likely: at("09:05") }] }),
      ),
      calls(tool("edit_plan_rows", { edits: [{ rowId: "nap-1", remove: true }] })),
      say("He's asleep. Feed around 10:15."),
    );
    await request("POST", "/api/chat", { token: session.token, body: { text: "He fell asleep at 9." } });

    const results = allToolResults(ctx.openrouter.chats.slice(1)).filter((r) =>
      r.includes("sleep in progress"),
    );
    expect(results).toHaveLength(2);
    const [sleep] = await ctx.db.select().from(eventTable).where(eq(eventTable.startAt, new Date(utc("09:00"))));
    const rows = (await request("GET", "/api/plan", { token: session.token })).body.plan.rows as any[];
    const nap1 = rows.find((r) => r.id === "nap-1");
    expect(nap1.sleepEventId).toBe(sleep!.id);
    expect(nap1.gradient.cueFrom).toBeUndefined();
    expect(nap1.gradient.idealDown).toBeUndefined();
    expect(nap1.gradient.mustDownBy).toBeUndefined();
    expect(nap1.gradient.canWakeFrom).toBe(utc("09:40"));
    expect(rows.find((r) => r.id === "feed-2").likely).toBe(utc("10:15"));
  });

  it("review 3: a check raised by set_sleep_gradient keeps that call's own result", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    const moved = (likely: string, earliest: string, latest: string) =>
      s.rows(s.fixed).map((r) => (r.id === "feed-3" ? { ...r, earliest, likely, latest } : r));
    ctx.openrouter.script(
      // feed-3 at 12:50 is clear of nap-2 (12:15 + 30 min) until its wake zone is set.
      calls(plan(moved(at("12:50"), at("12:45"), at("13:00")))),
      calls(gradient("nap-2", { idealDown: at("12:15"), canWakeFrom: at("13:15") })),
      calls(
        tool("edit_plan_rows", {
          edits: [{ rowId: "feed-3", earliest: at("13:15"), likely: at("13:30"), latest: at("13:45") }],
        }),
        reply("Milo is napping."),
      ),
    );

    await push(session.token, s.events);

    expect(ctx.openrouter.chats).toHaveLength(3);
    const answer = JSON.parse(toolResult(ctx.openrouter.chats[2]!, "set_sleep_gradient")!);
    expect(answer).toMatchObject({ saved: true, check: "failed" });
    expect(answer.error).toContain("feed-3 at 12:50 falls inside nap-2");
  });

  it("LUL-177: Step-1 edit_plan_rows on purpose: 'plan' completes without a repair retry and persists statusLine", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(calls(plan(s.rows(s.fixed)), s.zones, reply("Milo is napping.")));
    await push(session.token, s.events);

    ctx.openrouter.chats.length = 0;
    ctx.setNow(utc("09:05"));
    ctx.openrouter.script(
      calls(
        tool("edit_plan_rows", {
          edits: [{ rowId: "feed-3", earliest: at("11:00"), likely: at("11:10"), latest: at("11:20") }],
          statusLine: "Milo is napping. Midday feed around 11:10 AM.",
        }),
        reply("Moved midday feed to 11:10 AM."),
      ),
    );
    const res = await push(session.token, [event("cue", at("09:04"), { kind: "yawning" })]);

    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(res.body.update.plan.status).toBe("fresh");
    expect(res.body.update.statusLine).toBe("Milo is napping. Midday feed around 11:10 AM.");
    const rows = (await request("GET", "/api/plan", { token: session.token })).body.plan.rows as any[];
    expect(rows.find((r) => r.id === "feed-3").likely).toBe(utc("11:10"));
    expect((await savedState(session.baby.id)).statusLine).toBe(
      "Milo is napping. Midday feed around 11:10 AM.",
    );

    const logged = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id))
      .orderBy(llmCall.createdAt);
    expect(logged.at(-1)).toMatchObject({ step: 1, retryReason: null, validation: "ok" });
  });

  it("LUL-177: Step-1 edit_plan_rows moving a nap 40 minutes later while leaving the next nap untouched triggers bounds correction", async () => {
    const night = event("sleep", at("19:30", -1), { location: "crib" }, at("07:00"));
    const bottle = event("feed_bottle", at("07:15"), { milk: "formula", takenMl: 120 });
    const morningNap = event("sleep", at("08:50"), { location: "crib" }, at("09:30"));
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:00"));
    const initialRows = [
      row("nap-2", "nap", at("12:25"), at("12:40"), at("12:55"), "Midday nap."),
      feedRow("feed-3", at("13:25"), at("13:30"), at("13:45"), "After midday nap."),
      row("nap-3", "nap", at("15:15"), at("15:30"), at("15:45"), "Afternoon nap."),
      row("bedtime", "bedtime", at("18:45"), at("19:00"), at("19:15"), "Bedtime."),
      feedRow("feed-n1", at("23:15"), at("23:30"), at("23:59"), "Night feed."),
    ];
    ctx.openrouter.script(
      calls(
        plan(initialRows, "Next nap around 12:40 PM."),
        gradient("nap-2", {
          cueFrom: at("12:30"),
          idealDown: at("12:40"),
          mustDownBy: at("12:55"),
          canWakeFrom: at("13:20"),
          shouldWakeBy: at("13:40"),
        }),
        reply("Midday nap around 12:40 PM."),
      ),
    );
    const seeded = await push(session.token, [night, bottle, morningNap]);
    expect(seeded.body.update.plan.status).toBe("fresh");

    // Step-1 edit_plan_rows moves nap-2 40 minutes later (12:40 -> 13:20) and leaves feed-3 & nap-3 untouched.
    // Wake window from 09:30 to 13:20 is 230 min (> 210 min limit) AND feed-3 (13:30) now lands inside nap-2 (13:20–14:00).
    ctx.openrouter.chats.length = 0;
    ctx.setNow(utc("10:05"));
    ctx.openrouter.script(
      calls(
        tool("edit_plan_rows", {
          edits: [{ rowId: "nap-2", earliest: at("13:05"), likely: at("13:20"), latest: at("13:35") }],
          statusLine: "Midday nap pushed to 1:20 PM.",
        }),
        reply("Pushed midday nap to 1:20 PM."),
      ),
      calls(
        tool("edit_plan_rows", {
          edits: [
            { rowId: "nap-2", earliest: at("12:40"), likely: at("12:55"), latest: at("13:10") },
            { rowId: "feed-3", earliest: at("13:45"), likely: at("14:00"), latest: at("14:15") },
          ],
          statusLine: "Midday nap around 12:55 PM; feed at 2:00 PM.",
        }),
      ),
    );
    const res = await push(session.token, [event("cue", at("10:04"), { kind: "rubbing_eyes" })]);

    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(ctx.openrouter.pending()).toBe(0);
    const check = JSON.parse(toolResult(ctx.openrouter.chats[1]!, "edit_plan_rows")!);
    expect(check).toMatchObject({ saved: true, check: "failed" });
    expect(check.error).toContain("nap-2");
    expect(check.error).toContain("feed-3");
    expect(res.body.update.plan.status).toBe("fresh");
    expect(res.body.update.statusLine).toBe("Midday nap around 12:55 PM; feed at 2:00 PM.");
    const savedRows = res.body.update.plan.rows as any[];
    expect(savedRows.find((r) => r.id === "nap-2").likely).toBe(utc("12:55"));
    expect(savedRows.find((r) => r.id === "feed-3").likely).toBe(utc("14:00"));
    expect(savedRows.find((r) => r.id === "nap-3").likely).toBe(utc("15:30"));

    const logged = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id))
      .orderBy(llmCall.createdAt);
    const turnCalls = logged.slice(-2);
    expect(turnCalls.map((c) => [c.step, c.retryReason])).toEqual([
      [1, null],
      [2, "bounds"],
    ]);
    expect(turnCalls[0]!.validation).toContain("bounds:");
    expect(turnCalls[0]!.validation).toContain("wake_window");
    expect(turnCalls[0]!.validation).toContain("feed_inside_nap");
    expect(turnCalls[0]!.validation).not.toContain("repair");
  });

  it("LUL-177: Step-1 edit_plan_rows on purpose: 'plan' runs end-of-step missing-feed check", async () => {
    const night = event("sleep", at("19:30", -1), { location: "crib" }, at("07:00"));
    const bottle = event("feed_bottle", at("07:15"), { milk: "formula", takenMl: 120 });
    const nap = event("sleep", at("08:57"), { location: "crib" });
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    const initialRows = [
      row("nap-1", "nap", at("08:45"), at("08:57"), at("09:15"), "Morning nap.", {
        sleepEventId: nap.id,
      }),
      feedRow("feed-2", at("09:40"), at("09:45"), at("10:00"), "Feed when he wakes."),
      row("nap-2", "nap", at("11:50"), at("12:15"), at("12:30"), "Midday nap."),
      row("nap-3", "nap", at("15:15"), at("15:30"), at("15:45"), "Afternoon nap."),
      row("bedtime", "bedtime", at("18:45"), at("19:00"), at("19:15"), "Bedtime."),
    ];
    const zones = gradient("nap-1", {
      sleepEventId: nap.id,
      canWakeFrom: at("09:40"),
      mustWakeBy: at("10:30"),
    });
    ctx.openrouter.script(calls(plan(initialRows, "Milo is napping."), zones, reply("Milo is napping.")));
    const seeded = await push(session.token, [night, bottle, nap]);
    expect(seeded.body.update.plan.status).toBe("fresh");

    ctx.openrouter.chats.length = 0;
    ctx.setNow(utc("09:05"));
    ctx.openrouter.script(
      calls(
        tool("edit_plan_rows", {
          edits: [{ rowId: "feed-2", remove: true }],
          statusLine: "Milo is napping.",
        }),
        reply("Removed feed."),
      ),
      calls(plan(initialRows, "Milo is napping. Feed around 9:45 AM.")),
    );
    const res = await push(session.token, [event("cue", at("09:04"), { kind: "yawning" })]);

    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(2);
    const check = JSON.parse(toolResult(ctx.openrouter.chats[1]!, "edit_plan_rows")!);
    expect(check).toMatchObject({ saved: true, check: "failed" });
    expect(check.error).toMatch(/no predicted milk feed/i);
    expect(res.body.update.plan.status).toBe("fresh");
    expect(res.body.update.plan.rows.map((r: { id: string }) => r.id)).toContain("feed-2");
    expect(res.body.update.statusLine).toBe("Milo is napping. Feed around 9:45 AM.");

    const logged = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id))
      .orderBy(llmCall.createdAt);
    expect(logged.slice(-2).map((c) => [c.step, c.retryReason])).toEqual([
      [1, null],
      [2, "bounds"],
    ]);
    expect(logged.at(-2)!.validation).toBe("bounds: missing_feeds");
  });

  it("LUL-177: malformed Step-1 edit_plan_rows marks planAttempted consistently and triggers shifted fallback", async () => {
    const night = event("sleep", at("19:30", -1), { location: "crib" }, at("07:00"));
    const nap1 = event("sleep", at("09:00"), { location: "crib" }, at("09:45"));
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    const initialRows = [
      row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap."),
      row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
      row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
    ];
    ctx.openrouter.script(
      calls(
        plan(initialRows, "Next nap around 12:45 PM."),
        gradient("nap-2", { idealDown: at("12:40"), mustDownBy: at("13:00") }),
        reply("Next nap around 12:45 PM."),
      ),
    );
    const first = await push(session.token, [night, nap1]);
    expect(first.body.update.plan.status).toBe("fresh");

    // He falls asleep at 12:57 (17 min after 12:40 idealDown). The model sends schema-invalid
    // edit_plan_rows ({ edits: [] }) twice so parseArguments rejects it before editPlanRows runs.
    ctx.openrouter.chats.length = 0;
    ctx.setNow(utc("12:57"));
    const malformed = tool("edit_plan_rows", { edits: [] });
    ctx.openrouter.script(calls(malformed), calls(malformed), calls(reply("Could not update.")));
    const nap2 = event("sleep", at("12:57"), { location: "crib" });
    const second = await push(session.token, [nap2]);

    expect(second.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(second.body.update.plan.status).toBe("shifted");
    const savedNap2 = second.body.update.plan.rows.find((r: { id: string }) => r.id === "nap-2");
    expect(savedNap2).toMatchObject({ likely: utc("13:02"), sleepEventId: nap2.id });
    const logged = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id))
      .orderBy(llmCall.createdAt);
    expect(logged.slice(-3).map((c) => c.validation)).toEqual([
      "edit_plan_rows: repair",
      "edit_plan_rows: dropped",
      "ok",
    ]);
  });

  const card = tool("show_decision", {
    text: "Wake Milo by 9:40 to keep the midday nap on time.",
    actions: [
      { label: "Waking now", choice: "waking_now" },
      { label: "Let sleep", choice: "let_sleep" },
    ],
    rowId: "nap-1",
    point: "should_wake_by",
    deadline: at("10:30"),
  });
  const ask = tool("ask_question", {
    questions: [{ text: "Did Milo finish his bottle?", options: ["Yes", "No"] }],
  });

  /** A card about the row the check flags in the scenario (feed-2, inside the nap). */
  const feedCard = tool("show_decision", {
    text: "Feed Milo as soon as he wakes.",
    actions: [
      { label: "Feeding", choice: "feeding" },
      { label: "Skip", choice: "skip" },
    ],
    rowId: "feed-2",
  });
  const DROP_NOTICE =
    "Your decision card was not kept because it refers to feed-2; send it again if it still " +
    "applies after your fix.";
  const savedState = async (babyId: string) =>
    (await ctx.db.select().from(plannerState).where(eq(plannerState.babyId, babyId)))[0]!;

  it("review 6a: a card and a question that do not refer to the flagged row survive a correction that ends early", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      { calls: [...s.firstStep.calls, card, ask] },
      calls(tool("edit_plan_rows", { edits: [{ rowId: "feed-2", ...s.fixed }] })),
    );

    await push(session.token, s.events);

    // The step that answered the correction ended the turn (the first step had finished it).
    expect(ctx.openrouter.chats).toHaveLength(2);
    const check = JSON.parse(toolResult(ctx.openrouter.chats[1]!, "update_plan")!);
    expect(check.check).toBe("failed");
    expect(check.error).not.toMatch(/not kept/);
    expect(JSON.parse(toolResult(ctx.openrouter.chats[1]!, "show_decision")!)).toEqual({ shown: true });
    expect((await savedState(session.baby.id)).decision).toMatchObject({ id: "nap-1:should_wake_by" });
    expect(await ctx.db.select().from(question).where(eq(question.babyId, session.baby.id))).toHaveLength(1);
  });

  it("review 6b: a card about the flagged row is dropped, the model is told, and a resent card is kept", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      { calls: [...s.firstStep.calls, feedCard] },
      calls(tool("edit_plan_rows", { edits: [{ rowId: "feed-2", ...s.fixed }] }), feedCard),
    );

    await push(session.token, s.events);

    expect(ctx.openrouter.chats).toHaveLength(2);
    const check = JSON.parse(toolResult(ctx.openrouter.chats[1]!, "update_plan")!);
    expect(check.error).toContain(DROP_NOTICE);
    const shown = JSON.parse(toolResult(ctx.openrouter.chats[1]!, "show_decision")!);
    expect(shown).toMatchObject({ shown: true, kept: false });
    expect(shown.note).toContain(DROP_NOTICE);
    expect((await savedState(session.baby.id)).decision).toMatchObject({ rowId: "feed-2" });
  });

  it("review 6c: a dropped card that is not sent again is not saved", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      { calls: [...s.firstStep.calls, feedCard] },
      calls(tool("edit_plan_rows", { edits: [{ rowId: "feed-2", ...s.fixed }] })),
    );

    await push(session.token, s.events);

    expect(ctx.openrouter.chats).toHaveLength(2);
    expect((await savedState(session.baby.id)).decision).toBeNull();
  });

  it.each([
    ["keeps a card about another row", "other"],
    ["drops a card about the flagged row, and says so", "flagged"],
  ] as const)("review 6d: a chat turn %s", async (_name, which) => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(calls(plan(s.rows(s.fixed)), s.zones, reply("Milo is napping.")));
    await push(session.token, s.events);

    ctx.setNow(utc("09:02"));
    ctx.openrouter.chats.length = 0;
    ctx.openrouter.script(
      calls(
        tool("edit_plan_rows", { edits: [{ rowId: "feed-2", ...s.wrong }] }),
        which === "other" ? card : feedCard,
      ),
      calls(tool("edit_plan_rows", { edits: [{ rowId: "feed-2", ...s.fixed }] })),
      say("Feed stays after the nap."),
    );
    const res = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "Can we feed him at 9:10?" },
    });
    expect(res.status).toBe(200);

    expect(ctx.openrouter.chats.length).toBeGreaterThanOrEqual(2);
    const check = JSON.parse(toolResult(ctx.openrouter.chats[1]!, "edit_plan_rows")!);
    expect(check.check).toBe("failed");
    const shown = JSON.parse(toolResult(ctx.openrouter.chats[1]!, "show_decision")!);
    const state = await savedState(session.baby.id);
    if (which === "other") {
      expect(check.error).not.toMatch(/not kept/);
      expect(shown).toEqual({ shown: true });
      expect(state.decision).toMatchObject({ id: "nap-1:should_wake_by" });
    } else {
      expect(check.error).toContain(DROP_NOTICE);
      expect(shown.note).toContain(DROP_NOTICE);
      expect(state.decision).toBeNull();
    }
  });

  it("10. a normal push makes exactly one model call, logged with its turn", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(calls(plan(s.rows(s.fixed)), s.zones, reply("Milo is napping.")));

    await push(session.token, s.events);

    const logged = await ctx.db.select().from(llmCall).where(eq(llmCall.familyId, session.family.id));
    expect(logged).toHaveLength(1);
    expect(logged[0]).toMatchObject({ step: 1, retryReason: null });
    expect(logged[0]!.turnId).toMatch(/^[0-9a-f-]{36}$/);
  });
});

describe("LUL-68: the usage endpoint groups model calls per turn", () => {
  const ctx = setupApi();

  it("9. groups a turn's calls and sums their tokens, cost and time; the flat list stays", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      s.firstStep,
      {
        calls: [tool("edit_plan_rows", { edits: [{ rowId: "feed-2", ...s.fixed }] })],
        usage: { prompt_tokens: 27_885, completion_tokens: 220, reasoning_tokens: 0, cost: 0.016 },
      },
    );
    await push(session.token, s.events);
    ctx.setNow(utc("09:30"));
    ctx.openrouter.script(calls(reply("ok")));
    await push(session.token, [event("cue", at("09:29"), { kind: "yawning" })]);

    // A call from 31 days ago is outside the grouped list's window (review 8).
    await ctx.db.insert(llmCall).values({
      familyId: session.family.id,
      purpose: "plan",
      model: "anthropic/claude-sonnet-5.5",
      turnId: "00000000-0000-4000-8000-000000000031",
      step: 1,
      createdAt: new Date(Date.parse(utc("09:30")) - 31 * 86_400_000),
    });

    // Old builds: the flat list, newest first, each row now naming its turn.
    const flat = await request("GET", "/api/debug/calls", { token: session.token });
    expect(flat.status).toBe(200);
    expect(Array.isArray(flat.body)).toBe(true);
    expect(flat.body).toHaveLength(4);
    const correction = flat.body.filter((c: any) => c.turnId === flat.body[1].turnId);
    expect(correction.map((c: any) => [c.step, c.retryReason]).sort()).toEqual([
      [1, null],
      [2, "bounds"],
    ]);

    const grouped = await request("GET", "/api/debug/calls?group=turn", { token: session.token });
    expect(grouped.status).toBe(200);
    expect(grouped.body.turns).toHaveLength(2);
    const [latest, fixed] = grouped.body.turns;
    expect(latest).toMatchObject({ purpose: "plan", callCount: 1, label: "Plan" });
    expect(fixed).toMatchObject({
      turnId: correction[0].turnId,
      purpose: "plan",
      callCount: 2,
      retryReasons: ["bounds"],
      label: "Plan · 2 model calls (correction: feed inside nap)",
    });
    const sum = (key: string) => correction.reduce((total: number, c: any) => total + c[key], 0);
    expect(fixed.promptTokens).toBe(sum("promptTokens"));
    expect(fixed.completionTokens).toBe(sum("completionTokens"));
    expect(fixed.totalTokens).toBe(sum("totalTokens"));
    expect(fixed.latencyMs).toBe(sum("latencyMs"));
    expect(fixed.costUsd).toBeCloseTo(0.106, 6);
    expect(fixed.calls.map((c: any) => c.step)).toEqual([1, 2]);
    expect(fixed.createdAt).toBe(fixed.calls[0].createdAt);
  });
});
