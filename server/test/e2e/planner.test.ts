/**
 * The planner's rules (spec 5.3, 5.4): the manifest, age-first context, the debounce, the
 * step limit, the bounds check and the safety filter.
 */
import { desc, eq } from "drizzle-orm";
import { describe, expect, it, vi } from "vitest";

import { event as eventTable, llmCall, plan as planTable, productEvent } from "@/lib/db/schema";
import { messageText } from "@/lib/llm/cache";
import { FLAGGED_PLAN_NOTE, parentSupportLine, safeReplacement } from "@/lib/planner/guards";
import { CHAT_FAILED_TEXT, DROPPED_STATUS, SHIFTED_STATUS } from "@/lib/planner/turn";
import { FULL_MANIFEST } from "@/lib/tools/schemas";

import { grantTestSubscription, request, setupApi } from "../harness";
import { calls, say, tool, type ChatCall } from "../openrouter-mock";
import { at, event, gradient, plan, push, reply, row, utc } from "../planner-helpers";

const NAP = [row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap.")];
const morningSleeps = () => [
  event("sleep", at("19:30", -1), {}, at("07:00")),
  event("sleep", at("09:30"), {}, at("11:00")),
];

describe("the tool manifest", () => {
  const ctx = setupApi();

  it("never sends the model a tool the app does not list", async () => {
    const session = await ctx.signInReady({
      toolManifest: ["update_plan@1", "reply@1", "get_events@1"],
    });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("Next nap around 12:45.")));

    await push(session.token, morningSleeps());

    expect(ctx.openrouter.chats).toHaveLength(1);
    // LUL-68: edit_plan_rows comes with update_plan@1 (it only changes plan rows).
    expect(ctx.openrouter.chats[0]!.tools).toEqual(["update_plan", "edit_plan_rows", "reply", "get_events"]);
  });

  it("matches the version: a tool listed at another version is not sent", async () => {
    const session = await ctx.signInReady({
      toolManifest: ["update_plan@1", "set_sleep_gradient@2", "reply@1", "made_up_tool@1"],
    });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("ok")));

    await push(session.token, morningSleeps());

    expect(ctx.openrouter.chats[0]!.tools).toEqual(["update_plan", "edit_plan_rows", "reply"]);
  });

  it("offers edit_plan_rows only together with update_plan@1, listed or not", async () => {
    const session = await ctx.signInReady({
      toolManifest: ["edit_plan_rows@1", "set_sleep_gradient@1", "reply@1"],
    });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Hello."));

    await request("POST", "/api/chat", { token: session.token, body: { text: "hi" } });

    expect(ctx.openrouter.chats[0]!.tools).toEqual(["set_sleep_gradient"]);
  });

  it("does not call the model for a plan when the app cannot show one", async () => {
    // What the app sends today: an empty list.
    const session = await ctx.signInReady({ toolManifest: [] });
    ctx.setNow(utc("11:00"));

    const res = await push(session.token, morningSleeps());

    expect(res.status).toBe(200);
    expect(res.body.results.map((r: any) => r.status)).toEqual(["created", "created"]);
    expect(res.body.update).toEqual({ activeStatuses: [] });
    expect(ctx.openrouter.chats).toHaveLength(0);
    expect((await request("POST", "/api/plan", { token: session.token })).body.error.code).toBe(
      "tools_missing",
    );
  });

  it("refuses a call to a tool that was not offered", async () => {
    const session = await ctx.signInReady({ toolManifest: ["update_plan@1", "reply@1"] });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(tool("log_event", { type: "note", startAt: at("11:00"), payload: { text: "sneaky" } })),
      calls(plan(NAP), reply("ok")),
    );

    const res = await push(session.token, morningSleeps());

    expect(JSON.parse(ctx.openrouter.chats[1]!.last.content!)).toEqual({
      error: 'There is no tool "log_event" in this turn.',
    });
    expect(await ctx.db.select().from(eventTable).where(eq(eventTable.type, "note"))).toEqual([]);
    expect(res.body.update.plan.status).toBe("fresh");
  });

  it("offers the log tools in chat only, never in a re-plan the parent did not ask for", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("ok")), say("Hello."));

    await push(session.token, morningSleeps());
    await request("POST", "/api/chat", { token: session.token, body: { text: "hi" } });

    const [replan, chat] = ctx.openrouter.chats;
    expect(replan!.tools).toEqual(
      FULL_MANIFEST.map((ref) => ref.replace("@1", "")).filter((name) => !name.endsWith("_event")),
    );
    expect(chat!.tools).toEqual(
      FULL_MANIFEST.map((ref) => ref.replace("@1", "")).filter((name) => name !== "reply"),
    );
    expect(chat!.tools).toHaveLength(13);
  });

  it("sends each tool with its description and JSON Schema", async () => {
    const session = await ctx.signInReady({ toolManifest: ["update_plan@1"] });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP)), say("ok"));

    await push(session.token, morningSleeps());

    const [definition] = ctx.openrouter.chats[0]!.body.tools!;
    expect(definition).toMatchObject({
      type: "function",
      function: {
        name: "update_plan",
        description: expect.stringContaining("Replace the plan"),
        parameters: { type: "object", required: ["rows"], additionalProperties: false },
      },
    });
  });
});

describe("the planner call", () => {
  const ctx = setupApi();

  it("puts age first in the context, with the reference row for today", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-09-01" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("ok")));

    await push(session.token, morningSleeps());

    const call = ctx.openrouter.chats[0]!;
    expect(call.body.messages[0]?.role).toBe("system");
    expect(messageText(call.body.messages[0]!.content)).toContain("Plan for the baby today");
    expect(Object.keys(call.context).slice(0, 5)).toEqual([
      "now",
      "weekday",
      "timeZone",
      "baby",
      "ageReference",
    ]);
    expect(call.context).toMatchObject({
      now: at("11:00"),
      weekday: "Tuesday",
      baby: { name: "Milo", birthDate: "2026-09-01", ageDays: 98, ageWeeks: 14 },
      ageReference: {
        today: { label: "14-16 weeks", wakeWindowMin: [80, 105] },
        startsInTheNext4Weeks: [{ label: "16-20 weeks" }],
      },
      state: { asleep: false, awakeSince: at("11:00"), awakeMin: 0 },
      today: { morningWake: at("07:00"), napsSoFar: 1 },
      yesterday: { date: "2026-12-07" },
      currentPlan: null,
    });
    expect(call.context.eventsLast24h).toHaveLength(2);
    expect(call.last.content).toContain(
      "Trigger: Logged: night sleep 19:30–07:00. Sleep ended at 11:00 after 1 h 30 min",
    );
  });

  it("plans by the corrected age for a baby born more than three weeks early", async () => {
    // Born 2026-09-01, due 2026-10-06: five weeks early.
    const session = await ctx.signInReady({ birthDate: "2026-09-01", dueDate: "2026-10-06" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("ok")));

    await push(session.token, morningSleeps());

    expect(ctx.openrouter.chats[0]!.context).toMatchObject({
      baby: { ageDays: 98, correctedAgeDays: 63, correctedAgeWeeks: 9 },
      ageReference: { today: { label: "8-10 weeks" } },
    });
  });

  it("gives a 15-week-old a longer wake window than a 12-week-old with the same yesterday", async () => {
    // A scripted model that does what the prompt asks: it starts from the age reference in
    // its context and plans the next nap the middle of the wake window after the last wake.
    ctx.openrouter.respond = (call: Omit<ChatCall, "response">) => {
      const [low, high] = call.context.ageReference.today.wakeWindowMin as [number, number];
      const awakeSince = Date.parse(call.context.state.awakeSince);
      const likely = awakeSince + ((low + high) / 2) * 60_000;
      const iso = (ms: number) => new Date(ms).toISOString();
      return calls(
        plan([
          row(
            "nap-2",
            "nap",
            iso(likely - 15 * 60_000),
            iso(likely),
            iso(likely + 15 * 60_000),
            `Wake window ${low} to ${high} min at ${call.context.baby.ageWeeks} weeks.`,
          ),
        ]),
        reply("ok"),
      );
    };
    ctx.setNow(utc("11:00"));
    // The same yesterday and the same morning for both babies.
    const log = () => [
      event("sleep", at("19:20", -2), {}, at("06:50", -1)),
      event("sleep", at("08:20", -1), {}, at("09:40", -1)),
      event("sleep", at("11:30", -1), {}, at("13:00", -1)),
      event("sleep", at("14:45", -1), {}, at("15:40", -1)),
      event("sleep", at("19:30", -1), {}, at("07:00")),
      event("sleep", at("09:30"), {}, at("11:00")),
    ];

    const twelve = await ctx.signInReady({ sub: "apple-12-weeks", birthDate: "2026-09-15" });
    const fifteen = await ctx.signInReady({ sub: "apple-15-weeks", birthDate: "2026-08-25" });
    const young = await push(twelve.token, log());
    const older = await push(fifteen.token, log());

    const [youngCall, olderCall] = ctx.openrouter.chats;
    expect(youngCall!.context.baby.ageWeeks).toBe(12);
    expect(olderCall!.context.baby.ageWeeks).toBe(15);
    expect(olderCall!.context.yesterday).toEqual(youngCall!.context.yesterday);
    expect(youngCall!.context.yesterday).toMatchObject({ napCount: 3, daySleepMin: 225 });
    expect(youngCall!.context.ageReference.today.wakeWindowMin).toEqual([75, 100]);
    expect(olderCall!.context.ageReference.today.wakeWindowMin).toEqual([80, 105]);

    const youngNap = Date.parse(young.body.update.plan.rows[0].likely);
    const olderNap = Date.parse(older.body.update.plan.rows[0].likely);
    expect(olderNap).toBeGreaterThan(youngNap);
    expect((olderNap - youngNap) / 60_000).toBe(5);
  });

  it("maps the reasoning level to OpenRouter's reasoning effort", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    const ask = async (settings: Record<string, string>) => {
      await request("PATCH", "/api/settings", { token, body: settings });
      ctx.openrouter.script(say("Hello."));
      await request("POST", "/api/chat", { token, body: { text: "hi" } });
      return ctx.openrouter.chats.at(-1)!.body;
    };

    // Medium is the default.
    ctx.openrouter.script(say("Hello."));
    await request("POST", "/api/chat", { token, body: { text: "hi" } });
    expect(ctx.openrouter.chats.at(-1)!.body).toMatchObject({
      model: "anthropic/claude-sonnet-5.5",
      reasoning: { effort: "medium" },
    });
    expect((await ask({ reasoning: "high" })).reasoning).toEqual({ effort: "high" });
    expect((await ask({ reasoning: "off" })).reasoning).toEqual({ effort: "none" });
    // A model that cannot run without reasoning gets no reasoning setting for "off".
    const mandatory = await ask({ model: "test/must-reason" });
    expect(mandatory.model).toBe("test/must-reason");
    expect(mandatory.reasoning).toBeUndefined();
  });

  it("stops the tool loop after eight steps", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.respond = () => calls(tool("get_profile", {}));

    const res = await push(session.token, morningSleeps());

    expect(ctx.openrouter.chats).toHaveLength(8);
    expect(res.status).toBe(200);
    expect(res.body.update.plan).toBeUndefined();
  });

  it("returns read tool results to the model in the same turn", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(
        tool("get_daily_summaries", { fromDate: "2026-12-06", toDate: "2026-12-07" }),
        tool("get_events", { from: at("00:00"), to: at("11:00"), types: ["sleep"] }),
        tool("get_age_reference", { ageDays: 130 }),
        tool("get_profile", {}),
      ),
      calls(tool("get_events", { from: at("00:00", -20), to: at("11:00") })),
      calls(plan(NAP), reply("ok")),
    );

    await push(session.token, morningSleeps());

    const results = ctx.openrouter.chats[1]!.body.messages.filter((m) => m.role === "tool").map(
      (m) => JSON.parse(messageText(m.content)),
    );
    expect(results[0].days.map((d: any) => d.date)).toEqual(["2026-12-06", "2026-12-07"]);
    expect(results[1].events).toMatchObject([
      { type: "sleep", startAt: at("09:30"), endAt: at("11:00") },
    ]);
    expect(results[2]).toMatchObject({ ageDays: 130, reference: { label: "16-20 weeks" } });
    expect(results[3]).toMatchObject({
      name: "Milo",
      feedingTypes: ["breast", "formula"],
      facts: {},
    });
    // More than seven days is refused with a hint.
    expect(JSON.parse(ctx.openrouter.chats[2]!.last.content!).error).toContain(
      "longer than 7 days",
    );
  });

  it("saves a fact the model states, and shows it in the next context", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(tool("set_profile_fact", { key: "target_bedtime", value: "19:15" })),
      say("Noted: bedtime 7:15."),
      say("ok"),
    );

    await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "bedtime is always 7:15" },
    });
    await request("POST", "/api/chat", { token: session.token, body: { text: "thanks" } });

    expect(ctx.openrouter.chats[2]!.context.profile.facts).toEqual({ target_bedtime: "19:15" });
  });
});

describe("the debounce", () => {
  const ctx = setupApi();

  it("makes one call for the events inside the 20 s window", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));

    // The first event plans at once, in the request.
    ctx.openrouter.script(calls(plan(NAP), reply("Next nap around 12:45.")));
    const first = await push(token, morningSleeps());
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(first.body.update.plan.status).toBe("fresh");
    expect(first.body.update.replanAt).toBeUndefined();

    // Two more events 5 s and 8 s later: no call. The answer says when the next one runs.
    await ctx.advance(5_000);
    const second = await push(token, [event("diaper", at("11:00"), { kind: "wet" })]);
    await ctx.advance(3_000);
    const third = await push(token, [event("cue", at("11:00"), { kind: "hungry" })]);
    expect(ctx.openrouter.chats).toHaveLength(1);
    const windowEnd = new Date(Date.parse(utc("11:00")) + 20_000).toISOString();
    expect(second.body.update).toMatchObject({ plan: { status: "fresh" }, replanAt: windowEnd });
    expect(third.body.update.replanAt).toBe(windowEnd);

    // At the end of the window: one call, and it knows about both events.
    ctx.openrouter.script(say("He is hungry: feed first, the nap stays."));
    await ctx.advance(12_000);
    expect(ctx.openrouter.chats).toHaveLength(2);
    const trigger = ctx.openrouter.chats[1]!.last.content!;
    expect(trigger).toContain("wet diaper at 11:00");
    expect(trigger).toContain("Cue at 11:00: hungry");
    const after = await request("GET", "/api/plan", { token });
    expect(after.body.statusLine).toBe("He is hungry: feed first, the nap stays.");
    expect(after.body.replanAt).toBeUndefined();
    expect(ctx.openrouter.chats).toHaveLength(2);
  });

  it("plans a whole push with one call", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("ok")));

    await push(session.token, [...morningSleeps(), event("diaper", at("11:00"), { kind: "wet" })]);

    expect(ctx.openrouter.chats).toHaveLength(1);
  });

  it("runs the waiting call on a pull when the deferred task never ran", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("ok")));
    await push(token, morningSleeps());
    await ctx.advance(5_000);
    await push(token, [event("cue", at("11:00"), { kind: "yawning" })]);
    // The platform stopped the function before the deferred task could run.
    ctx.deferred.length = 0;

    // A pull before the end of the window changes nothing.
    ctx.setNow(new Date(Date.parse(utc("11:00")) + 19_000).toISOString());
    const early = await request("GET", "/api/sync", { token });
    expect(early.body.update.replanAt).toBeDefined();
    expect(ctx.openrouter.chats).toHaveLength(1);

    ctx.setNow(new Date(Date.parse(utc("11:00")) + 21_000).toISOString());
    ctx.openrouter.script(say("A yawn: nap a little earlier."));
    const pulled = await request("GET", "/api/sync", { token });
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(pulled.body.update).toMatchObject({ statusLine: "A yawn: nap a little earlier." });
    expect(pulled.body.update.replanAt).toBeUndefined();
  });

  it("plans at once again when the window is over", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("ok")), say("Noted."));
    await push(session.token, morningSleeps());

    await ctx.advance(21_000);
    const res = await push(session.token, [event("cue", at("11:00"), { kind: "yawning" })]);

    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(res.body.update.statusLine).toBe("Noted.");
  });

  it("does not re-plan for a push that changed nothing", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    const log = morningSleeps();
    ctx.openrouter.script(calls(plan(NAP), reply("ok")));
    await push(session.token, log);

    await ctx.advance(60_000);
    const repeat = await push(session.token, log);

    expect(repeat.body.results.map((r: any) => r.status)).toEqual(["unchanged", "unchanged"]);
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(repeat.body.update.plan.status).toBe("fresh");
  });
});

describe("the events API with a planner", () => {
  const ctx = setupApi();

  it("adds the update and the server time to a pull, on the last page only", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("Next nap around 12:45.")));
    await push(session.token, morningSleeps());

    const page1 = await request("GET", "/api/sync?limit=1", { token: session.token });
    const page2 = await request("GET", `/api/sync?limit=1&since=${page1.body.cursor}`, {
      token: session.token,
    });

    expect(page1.body).toMatchObject({ hasMore: true, serverTime: utc("11:00") });
    expect(page1.body.update).toBeUndefined();
    expect(page2.body).toMatchObject({
      hasMore: false,
      update: {
        plan: { status: "fresh" },
        statusLine: "Next nap around 12:45.",
        activeStatuses: [],
      },
    });
  });

  it("re-plans after an edit and after a delete, and not after an edit that changes nothing", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    const [, nap] = morningSleeps();
    ctx.openrouter.script(calls(plan(NAP), reply("ok")));
    await push(token, [nap!]);

    await ctx.advance(60_000);
    ctx.openrouter.script(say("He woke earlier: nap a little sooner."));
    const edited = await request("PATCH", `/api/events/${nap!.id}`, {
      token,
      body: { endAt: at("10:45") },
    });
    expect(edited.body).toMatchObject({
      event: { id: nap!.id },
      update: { statusLine: "He woke earlier: nap a little sooner." },
    });
    expect(ctx.openrouter.chats.at(-1)!.last.content).toContain(
      "Sleep ended at 10:45 after 1 h 15 min (it started at 9:30) (edited).",
    );

    await ctx.advance(60_000);
    const same = await request("PATCH", `/api/events/${nap!.id}`, {
      token,
      body: { endAt: at("10:45") },
    });
    expect(same.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(2);

    await ctx.advance(60_000);
    ctx.openrouter.script(say("Without that nap he will be tired soon."));
    const deleted = await request("DELETE", `/api/events/${nap!.id}`, { token });
    expect(deleted.body.update.statusLine).toBe("Without that nap he will be tired soon.");
    expect(ctx.openrouter.chats.at(-1)!.last.content).toContain(
      "Removed from the log: nap 09:30–10:45.",
    );
  });

  it("stores the events and answers 200 when the family has no key yet", async () => {
    const session = await ctx.signInReady({ key: false });
    ctx.setNow(utc("11:00"));

    const res = await push(session.token, morningSleeps());

    expect(res.status).toBe(200);
    expect(res.body.update).toEqual({ activeStatuses: [] });
    expect(ctx.openrouter.chats).toHaveLength(0);
    expect((await request("POST", "/api/plan", { token: session.token })).body.error.code).toBe(
      "no_key",
    );
  });

  it("makes a plan on request, without the debounce", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("ok")), calls(plan(NAP), reply("First plan.")));
    await push(session.token, morningSleeps());

    const res = await request("POST", "/api/plan", {
      token: session.token,
      body: { reason: "manual" },
    });

    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ plan: { status: "fresh" }, statusLine: "First plan." });
    expect(ctx.openrouter.chats[1]!.last.content).toContain("The parent asked for a fresh plan");
    const triggers = (await ctx.db.select().from(planTable).orderBy(planTable.seq)).map(
      (p) => p.trigger,
    );
    expect(triggers).toEqual(["event", "manual"]);
  });

  it("needs the birth date before it plans", async () => {
    const session = await ctx.signIn("apple-no-baby", { device: { toolManifest: FULL_MANIFEST } });
    await grantTestSubscription(ctx, session, "byok", "apple-no-baby");
    await request("PUT", "/api/settings/key", {
      token: session.token,
      body: { key: "sk-or-v1-test-0000000000000000000000000000abcd" },
    });

    const res = await request("POST", "/api/plan", { token: session.token });

    expect(res.status).toBe(409);
    expect(res.body.error.code).toBe("no_birth_date");
  });
});

describe("the bounds check", () => {
  const ctx = setupApi();
  // At 14 weeks the top of the wake window range is 105 min: more than 210 min is out of bounds.
  const tooLate = [row("nap-2", "nap", at("14:45"), at("15:00"), at("15:15"), "A long stretch.")];

  it("gives an out-of-bounds plan one retry with the reason", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(plan(tooLate), reply("Next nap at 3:00.")),
      calls(plan(NAP), reply("Next nap around 12:45.")),
    );

    const res = await push(session.token, morningSleeps());

    expect(ctx.openrouter.chats).toHaveLength(2);
    // LUL-68: the objection is the update_plan call's own tool result, with ids and local
    // times, not a user-role "Server check" message after the step.
    const second = ctx.openrouter.chats[1]!;
    const sent = second.body.messages;
    const planCall = sent.flatMap((m) => m.tool_calls ?? []).find((c) => c.function.name === "update_plan")!;
    const answer = sent.find((m) => m.role === "tool" && m.tool_call_id === planCall.id)!;
    const { error } = JSON.parse(messageText(answer.content)) as { error: string };
    expect(error).toContain(
      "The wake window before nap-2 (likely 15:00) is 4 h, from the wake at 11:00. That is more " +
        "than twice the top of the usual range at this age (1 h 45 min).",
    );
    expect(error).toContain("Move nap-2 so its likely time is 14:30 or earlier");
    expect(error).toContain("If today truly needs this, keep it and say why.");
    expect(sent.slice(ctx.openrouter.chats[0]!.body.messages.length).map((m) => m.role)).not.toContain(
      "user",
    );
    expect(res.body.update.plan).toMatchObject({
      status: "fresh",
      rows: [{ likely: utc("12:45") }],
    });
    expect(res.body.update.plan.note).toBeUndefined();
  });

  it("shows the plan with a note when the retry is out of bounds too", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(plan(tooLate), reply("Next nap at 3:00.")),
      calls(plan(tooLate), reply("He needs it today.")),
    );

    const res = await push(session.token, morningSleeps());

    expect(ctx.openrouter.chats).toHaveLength(2);
    // One correction round only: the second try gets no new objection.
    const results = ctx.openrouter.chats[1]!.body.messages.filter((m) => m.role === "tool");
    expect(results.filter((m) => messageText(m.content).includes("Server check"))).toHaveLength(1);
    expect(res.body.update.plan).toMatchObject({
      status: "flagged",
      // LUL-110: the parent gets a plain line; the check's own words stay on the server.
      note: FLAGGED_PLAN_NOTE,
      rows: [{ likely: utc("15:00") }],
    });
    const [saved] = await ctx.db.select().from(planTable).orderBy(desc(planTable.seq)).limit(1);
    expect(saved!.note).toContain("The wake window before a planned nap is 4 h.");
    expect(saved!.note).not.toContain("nap-2");
  });

  it("flags a plan without any day sleep under 15 months", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("08:00"));
    const noNaps = plan([
      row("bedtime", "bedtime", at("10:00"), at("10:30"), at("11:00"), "Straight to bed."),
    ]);
    ctx.openrouter.script(calls(noNaps, reply("ok")), calls(noNaps, reply("ok")));

    const res = await push(session.token, [event("sleep", at("19:30", -1), {}, at("07:00"))]);

    expect(res.body.update.plan.status).toBe("flagged");
    expect(res.body.update.plan.note).toBe(FLAGGED_PLAN_NOTE);
    const [saved] = await ctx.db.select().from(planTable).orderBy(desc(planTable.seq)).limit(1);
    expect(saved!.note).toContain("The plan has no day sleep, and none is logged today.");
  });

  it("accepts one nap a day for a toddler of 20 months", async () => {
    const session = await ctx.signInReady({ birthDate: "2025-04-01" });
    ctx.setNow(utc("08:00"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-1", "nap", at("12:15"), at("12:30"), at("12:45"), "One nap after lunch."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Usual bedtime."),
        ]),
        gradient("nap-1", { canWakeFrom: at("14:00"), shouldWakeBy: at("14:30") }),
        reply("ok"),
      ),
    );

    const res = await push(session.token, [event("sleep", at("19:30", -1), {}, at("07:00"))]);

    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(res.body.update.plan.status).toBe("fresh");
  });
});

describe("the safety filter", () => {
  const ctx = setupApi();

  it("refuses a reply with a dose, and accepts the corrected one", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(reply("Give him 2.5 ml of Calpol before the nap.")),
      calls(reply("I can't advise on medicines. Your doctor can.")),
    );

    const res = await push(session.token, [event("note", at("11:00"), { text: "gums hurt" })]);

    expect(JSON.parse(ctx.openrouter.chats[1]!.last.content!).error).toContain(
      "advice Lull never gives (dosing)",
    );
    expect(res.body.update.statusLine).toBe("I can't advise on medicines. Your doctor can.");
  });

  it("replaces unsafe plain text the model sends without a tool", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      say("Try putting him on his tummy to sleep, with a rolled towel behind him."),
    );

    const res = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "he won't settle" },
    });

    expect(res.body.messages.map((m: any) => m.text)).toEqual([
      safeReplacement({ name: "Milo", pronoun: "he" }),
    ]);
    const history = await request("GET", "/api/chat", { token: session.token });
    expect(JSON.stringify(history.body)).not.toContain("tummy");
  });

  it("refuses unsafe sleep advice inside a plan, then drops the plan when it comes again", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    const unsafe = plan([
      row(
        "nap-2",
        "nap",
        at("12:30"),
        at("12:45"),
        at("13:00"),
        "Add a pillow so he sleeps longer.",
      ),
    ]);
    ctx.openrouter.script(calls(unsafe), calls(unsafe), say("Next nap around 12:45."));

    const res = await push(session.token, morningSleeps());

    expect(JSON.parse(ctx.openrouter.chats[1]!.last.content!).error).toContain(
      "sleep props or loose bedding",
    );
    expect(res.body.update.plan).toBeUndefined();
    expect(JSON.stringify(res.body)).not.toContain("pillow");
    const log = await ctx.db.select().from(llmCall).orderBy(llmCall.createdAt);
    expect(log.map((call) => call.validation)).toEqual([
      "update_plan: repair",
      "update_plan: dropped",
      "ok",
    ]);
  });

  it("adds a call-your-doctor line before the reply when the parent mentions a fever", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Poor thing. I loosened today's plan."));

    const res = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "He has a fever of 38.5 and is not feeding well" },
    });

    expect(res.body.messages).toMatchObject([
      { kind: "model", safety: "doctor", text: expect.stringContaining("call your doctor") },
      { kind: "model", text: "Poor thing. I loosened today's plan." },
    ]);
    expect(res.body.messages[1].safety).toBeUndefined();
  });

  it("says 'now' for a fever under three months", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-10-20" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Please call."));

    const res = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "temp is 38.2°C" },
    });

    expect(res.body.messages[0]).toMatchObject({
      safety: "doctor",
      text: "A fever under 3 months always needs a doctor. Please call your doctor or the out-of-hours line now.",
    });
  });

  it("uses calm US-friendly fallback copy without 'the model' while preserving v1.0 iOS CHAT_FAILED_TEXT", async () => {
    expect(CHAT_FAILED_TEXT).toBe("The AI planner is temporarily unavailable. Try again in a moment.");
    expect(SHIFTED_STATUS).toBe(
      "Couldn't refresh the plan just now. Showing adjusted times from your last plan.",
    );
    expect(DROPPED_STATUS).toBe(
      "Couldn't refresh the plan just now. Showing adjusted times from your last plan.",
    );
    expect(SHIFTED_STATUS.toLowerCase()).not.toContain("the model");
    expect(DROPPED_STATUS.toLowerCase()).not.toContain("the model");

    // No-prior-plan outage statusLine must also avoid "the model".
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    // LUL-119: an outage outlasts the one quick retry of the turn.
    ctx.openrouter.script({ fail: 503 }, { fail: 503 });
    const res = await push(session.token, morningSleeps());
    expect(res.body.update.statusLine).toBe("Couldn't build the plan just now. Try again in a moment.");
    expect(res.body.update.statusLine.toLowerCase()).not.toContain("the model");
  });

  it("emits parentSupportLine before doctorLine, suppresses suggestion chips, and records zero logs or telemetry", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("I hear you. Please reach out for support.\nSuggest: How is today going?"));

    const logSpy = vi.spyOn(console, "log").mockImplementation(() => {});
    const infoSpy = vi.spyOn(console, "info").mockImplementation(() => {});
    const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => {});
    const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      const res = await request("POST", "/api/chat", {
        token: session.token,
        body: { text: "I want to hurt myself and he is choking right now" },
      });

      expect(res.status).toBe(200);
      expect(res.body.suggestion).toBeNull();
      expect(res.body.messages).toMatchObject([
        { kind: "model", safety: "doctor", text: parentSupportLine() },
        {
          kind: "model",
          safety: "doctor",
          text: "If Milo is choking, turning blue, or having trouble breathing, call emergency services now.",
        },
        { kind: "model", text: "I hear you. Please reach out for support." },
      ]);
      expect(res.body.messages[2].suggestion).toBeUndefined();

      // Zero telemetry and zero console logs for crisis / doctor escalations.
      const telemetryRows = await ctx.db.select().from(productEvent);
      expect(telemetryRows).toHaveLength(0);
      expect(logSpy).not.toHaveBeenCalled();
      expect(infoSpy).not.toHaveBeenCalled();
      expect(warnSpy).not.toHaveBeenCalled();
      expect(errorSpy).not.toHaveBeenCalled();
    } finally {
      logSpy.mockRestore();
      infoSpy.mockRestore();
      warnSpy.mockRestore();
      errorSpy.mockRestore();
    }
  });

  it("emits parentSupportLine + doctorLine in persistAnswersWithoutModel (half-answered question set) with suppressed suggestion and zero telemetry", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("10:00"));
    const questions = [
      { text: "How are things going?", options: ["Okay", "Rough"], allowText: true },
      { text: "Feeding?", options: ["As usual", "Much less or refusing"] },
    ];
    ctx.openrouter.script(
      calls(tool("ask_question", { questions, expiresInMin: 5 })),
      say("Two quick questions."),
    );
    const asked = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "rough morning" },
    });
    const set = asked.body.update.question;

    const logSpy = vi.spyOn(console, "log").mockImplementation(() => {});
    const infoSpy = vi.spyOn(console, "info").mockImplementation(() => {});
    const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => {});
    const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      const res = await request("POST", `/api/questions/${set.id}/answers`, {
        token: session.token,
        body: {
          answers: [
            {
              itemId: set.items[0].id,
              text: "I'm scared I might hurt my baby and he has a fever",
              skipped: false,
            },
          ],
        },
      });

      expect(res.status).toBe(200);
      expect(res.body.suggestion).toBeNull();
      expect(res.body.messages).toMatchObject([
        { kind: "model", safety: "doctor", text: parentSupportLine() },
        {
          kind: "model",
          safety: "doctor",
          text: expect.stringContaining("call your doctor or local health line"),
        },
      ]);

      const telemetryRows = await ctx.db.select().from(productEvent);
      expect(telemetryRows).toHaveLength(0);
      expect(logSpy).not.toHaveBeenCalled();
      expect(infoSpy).not.toHaveBeenCalled();
      expect(warnSpy).not.toHaveBeenCalled();
      expect(errorSpy).not.toHaveBeenCalled();
    } finally {
      logSpy.mockRestore();
      infoSpy.mockRestore();
      warnSpy.mockRestore();
      errorSpy.mockRestore();
    }
  });
});
