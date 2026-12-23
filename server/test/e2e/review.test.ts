/**
 * Regression tests for the findings of the review of PR #6. Each `describe` names the finding.
 */
import { randomUUID } from "node:crypto";

import { asc, eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import {
  chatMessage,
  event as eventTable,
  llmCall,
  plan as planTable,
  profileFact,
} from "@/lib/db/schema";

import { messageText } from "@/lib/llm/cache";
import { LEASE_MS, markPending, readState } from "@/lib/planner/state";
import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, gradient, plan, push, reply, row, utc } from "../planner-helpers";

const NAP = [row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap.")];
const FED = [...NAP, row("feed-1", "feed", at("13:30"), at("13:45"), at("14:00"), "Next bottle.")];
const morningSleeps = () => [
  event("sleep", at("19:30", -1), {}, at("07:00")),
  event("sleep", at("09:30"), {}, at("11:00")),
];
const chat = (token: string, text: string) =>
  request("POST", "/api/chat", { token, body: { text } });
const answer = (token: string, id: string, answers: unknown[]) =>
  request("POST", `/api/questions/${id}/answers`, { token, body: { answers } });
const bytes = (value: unknown) => Buffer.byteLength(JSON.stringify(value));

describe("B1: an unfinished question set", () => {
  const ctx = setupApi();
  const unwell = [
    {
      text: "What is his temperature?",
      options: ["None", "Under 38 °C", "38 °C or higher", "Not checked"],
    },
    { text: "How is he feeding?", options: ["As usual", "A bit less", "Much less or refusing"] },
  ];

  /** A seven-week-old; the parent says he is unwell and the model asks two questions. */
  async function asked() {
    const session = await ctx.signInReady({ birthDate: "2026-10-20" });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(
      calls(tool("ask_question", { questions: unwell, expiresInMin: 5 })),
      say("Two quick questions."),
    );
    const started = await chat(session.token, "I think he is unwell");
    return { session, token: session.token as string, set: started.body.update.question };
  }

  it("shows the doctor line at once for a danger answer, though the set is not finished", async () => {
    const { token, set } = await asked();

    ctx.setNow(utc("10:01"));
    const res = await answer(token, set.id, [
      { itemId: set.items[0].id, option: "38 °C or higher", skipped: false },
    ]);

    expect(res.status).toBe(200);
    // Under three months, 38 °C or higher always shows the card (spec 5.7.1).
    expect(res.body.messages).toMatchObject([
      {
        kind: "model",
        safety: "doctor",
        text: "A fever under 3 months always needs a doctor. Please call your doctor or the out-of-hours line now.",
      },
    ]);
    // No model call was needed for it, and the other question is still open.
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(res.body.update.question.items.map((item: any) => item.text)).toEqual([
      "How is he feeding?",
    ]);
    const thread = await request("GET", "/api/chat", { token });
    expect(thread.body.slice(-2).map((m: any) => [m.kind, m.text.slice(0, 44)])).toEqual([
      ["parent", "What is his temperature? -> 38 °C or higher"],
      ["model", "A fever under 3 months always needs a doctor"],
    ]);
  });

  it("gives the model the answers of a set that expired unfinished", async () => {
    const { token, set } = await asked();
    ctx.setNow(utc("10:01"));
    await answer(token, set.id, [
      { itemId: set.items[0].id, option: "38 °C or higher", skipped: false },
    ]);

    // The parent puts the phone down. The set expires; the next event calls the model.
    ctx.setNow(utc("10:30"));
    ctx.openrouter.script(say("He is unwell: I keep today loose."));
    const later = await push(token, [event("cue", at("10:30"), { kind: "grumpy" })]);

    expect(later.body.update.question).toBeUndefined();
    const sent = ctx.openrouter.chats.at(-1)!.body.messages.map((m) => messageText(m.content));
    expect(sent).toContain("Parent (10:01): What is his temperature? -> 38 °C or higher");
  });

  it("does not show the doctor line for a harmless answer, and shows it once for a set answered in two steps", async () => {
    const { token, set } = await asked();

    ctx.setNow(utc("10:01"));
    const first = await answer(token, set.id, [
      { itemId: set.items[0].id, option: "None", skipped: false },
    ]);
    expect(first.body.messages).toEqual([]);

    // The second answer finishes the set: one model turn, with both answers.
    ctx.setNow(utc("10:02"));
    ctx.openrouter.script(say("Keep offering feeds. Call your doctor if it goes on."));
    const second = await answer(token, set.id, [
      { itemId: set.items[1].id, option: "Much less or refusing", skipped: false },
    ]);
    expect(second.body.messages.map((m: any) => [m.kind, m.safety ?? null])).toEqual([
      ["model", "doctor"],
      ["model", null],
    ]);
    const turn = ctx.openrouter.chats.at(-1)!;
    expect(turn.last.content).toContain("What is his temperature? -> None");
    expect(turn.last.content).toContain("How is he feeding? -> Much less or refusing");
    // Each answer is one parent row; nothing is stored twice.
    const parents = (await ctx.db.select().from(chatMessage).orderBy(asc(chatMessage.seq)))
      .filter((m) => m.kind === "parent")
      .map((m) => (m.content as any).text);
    expect(parents).toEqual([
      "I think he is unwell",
      "What is his temperature? -> None",
      "How is he feeding? -> Much less or refusing",
    ]);
  });

  it("keeps the answers and the doctor line when the family has no key any more", async () => {
    const { token, set } = await asked();
    ctx.useDeps({ secrets: undefined });

    ctx.setNow(utc("10:01"));
    const res = await answer(
      token,
      set.id,
      set.items.map((item: any, index: number) => ({
        itemId: item.id,
        option: index === 0 ? "38 °C or higher" : "As usual",
        skipped: false,
      })),
    );

    expect(res.status).toBe(200);
    expect(res.body.messages.map((m: any) => m.safety)).toEqual(["doctor"]);
    expect(ctx.openrouter.chats).toHaveLength(2);
  });
});

describe("S1: repair and drop are counted per call", () => {
  const ctx = setupApi();
  const napArgs = (start: string, end: string) => ({ type: "sleep", startAt: start, endAt: end });

  it("repairs two calls of one tool that fail in the same step, and logs both", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:00"));
    // Two times without an offset, then the same two calls corrected.
    ctx.openrouter.script(
      calls(
        tool("log_event", napArgs("2026-12-08T09:00:00", "2026-12-08T10:00:00")),
        tool("log_event", napArgs("2026-12-08T13:00:00", "2026-12-08T14:00:00")),
      ),
      calls(
        tool("log_event", napArgs(at("09:00"), at("10:00"))),
        tool("log_event", napArgs(at("13:00"), at("14:00"))),
      ),
      say("Logged both naps."),
    );

    const res = await chat(session.token, "he napped 9 to 10 and 1 to 2");

    const repairs = ctx.openrouter.chats[1]!.body.messages.slice(-2).map((m) =>
      JSON.parse(messageText(m.content)),
    );
    expect(repairs.map((r) => [r.repair !== undefined, r.dropped === true])).toEqual([
      [true, false],
      [true, false],
    ]);
    expect(await ctx.db.select().from(eventTable)).toHaveLength(2);
    expect(res.body.messages.map((m: any) => m.text)).toEqual([
      "Logged nap 9:00–10:00 AM",
      "Logged nap 1:00–2:00 PM",
      "Logged both naps.",
    ]);
  });

  it("drops only the call that fails twice; another call of the same tool goes through", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:00"));
    const bad = tool("log_event", napArgs("2026-12-08T09:00:00", "2026-12-08T10:00:00"));
    ctx.openrouter.script(
      calls(bad, tool("log_event", napArgs(at("13:00"), at("14:00")))),
      calls(bad),
      // After the drop the tool is still usable in this turn.
      calls(tool("log_event", napArgs(at("09:00"), at("10:00")))),
      say("Logged."),
    );

    await chat(session.token, "he napped 9 to 10 and 1 to 2");

    expect(JSON.parse(ctx.openrouter.chats[2]!.last.content!)).toMatchObject({ dropped: true });
    expect(await ctx.db.select().from(eventTable)).toHaveLength(2);
    const validation = (await ctx.db.select().from(llmCall).orderBy(llmCall.createdAt)).map(
      (call) => call.validation,
    );
    expect(validation).toEqual(["log_event: repair", "log_event: dropped", "ok", "ok"]);
  });

  it("gives a new call its own repair turn in the step where another call is dropped", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:00"));
    const badMorning = tool("log_event", napArgs("2026-12-08T09:00:00", "2026-12-08T10:00:00"));
    const badNoon = tool("log_event", napArgs("2026-12-08T13:00:00", "2026-12-08T14:00:00"));
    ctx.openrouter.script(
      calls(badMorning),
      // The first call fails a second time; the second call is new and fails for the first time.
      calls(badMorning, badNoon),
      calls(tool("log_event", napArgs(at("13:00"), at("14:00")))),
      say("Logged one nap."),
    );

    await chat(session.token, "he napped 9 to 10 and 1 to 2");

    const results = ctx.openrouter.chats[2]!.body.messages.slice(-2).map((m) =>
      JSON.parse(messageText(m.content)),
    );
    expect(results.map((r) => (r.dropped ? "dropped" : r.repair ? "repair" : "ok"))).toEqual([
      "dropped",
      "repair",
    ]);
    expect(await ctx.db.select().from(eventTable)).toHaveLength(1);
  });

  it("saves every fact of an onboarding answer turn when several calls need a repair", async () => {
    const session = await ctx.signInReady();
    const six = ["Wake-up?", "Bedtime?", "Naps?"].map((text) => ({ text, options: ["A", "B"] }));
    ctx.openrouter.script(calls(tool("ask_question", { questions: six })));
    const { question: set } = (
      await request("POST", "/api/onboarding/questions", { token: session.token, body: {} })
    ).body;

    // Keys in upper case fail the schema; the corrected calls all go through.
    const facts = (keys: string[]) =>
      keys.map((key) => tool("set_profile_fact", { key, value: "A" }));
    ctx.openrouter.script(
      calls(...facts(["Usual_Wake", "Target_Bedtime", "Naps_Per_Day"])),
      calls(...facts(["usual_wake", "target_bedtime", "naps_per_day"]), reply("Thanks.")),
    );
    await answer(
      session.token,
      set.id,
      set.items.map((item: any) => ({ itemId: item.id, option: "A", skipped: false })),
    );

    expect((await ctx.db.select().from(profileFact)).map((fact) => fact.key).sort()).toEqual([
      "naps_per_day",
      "target_bedtime",
      "usual_wake",
    ]);
  });
});

describe("S2: two turns at the same time", () => {
  const ctx = setupApi();

  it("never lets the plan of an older turn replace a newer one", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("Next nap around 12:45.")));
    await push(token, morningSleeps());

    // 12:57: "asleep" is pushed. While the model works on it, the parent writes that it was
    // a false alarm, and that chat turn saves its plan first.
    ctx.setNow(utc("12:57"));
    const nap = event("sleep", at("12:57"), {});
    const chatPlan = [
      row("nap-2", "nap", at("13:20"), at("13:30"), at("13:45"), "Not asleep yet."),
    ];
    ctx.openrouter.script({
      calls: [
        plan([row("nap-2", "nap", at("12:50"), at("12:57"), at("13:05"), "Asleep since 12:57.")]),
        reply("Asleep at 12:57."),
      ],
      during: async () => {
        ctx.openrouter.script(
          calls(tool("delete_event", { eventId: nap.id }), plan(chatPlan)),
          say("No nap yet then. Try again around 1:30."),
        );
        const answerToChat = await chat(token, "false alarm, he is awake");
        expect(answerToChat.body.update.plan.rows[0].likely).toBe(utc("13:30"));
      },
    });
    const pushed = await push(token, [nap]);

    // The event turn started from the older plan, so its plan is not saved.
    expect(pushed.status).toBe(200);
    expect(pushed.body.update.plan.rows[0]).toMatchObject({
      likely: utc("13:30"),
      why: "Not asleep yet.",
    });
    const plans = await ctx.db.select().from(planTable).orderBy(planTable.seq);
    expect(plans.map((row) => row.trigger)).toEqual(["event", "chat"]);
    // The status line of the turn that lost is not shown either, and one more call is due:
    // the state the older turn planned from has changed.
    expect(pushed.body.update.statusLine).not.toBe("Asleep at 12:57.");
    expect(pushed.body.update.replanAt).toBeDefined();
    ctx.openrouter.script(say("Awake. Nap around 1:30."));
    await ctx.advance(20_000);
    const settled = await request("GET", "/api/plan", { token });
    expect(settled.body).toMatchObject({ statusLine: "Awake. Nap around 1:30." });
    expect(settled.body.replanAt).toBeUndefined();
    expect(settled.body.plan.rows[0].likely).toBe(utc("13:30"));
  });
});

describe("S3: update_plan dropped for its schema", () => {
  const ctx = setupApi();

  it("falls back to the time-shift, and the plan is not marked fresh", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(
        plan([
          ...NAP,
          row("nap-3", "nap", at("15:45"), at("16:00"), at("16:15"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Usual bedtime."),
        ]),
        gradient("nap-2", { idealDown: at("12:40"), mustDownBy: at("13:00") }),
        reply("Next nap around 12:45."),
      ),
    );
    await push(session.token, morningSleeps());

    // 12:57 asleep. The model's plan misses a field, twice: it never reaches the tool's own rules.
    ctx.setNow(utc("12:57"));
    const broken = tool("update_plan", {
      rows: [{ id: "nap-2", kind: "nap", likely: at("12:57") }],
    });
    ctx.openrouter.script(calls(broken), calls(broken), say("I could not update the plan."));
    const nap = event("sleep", at("12:57"), {});
    const res = await push(session.token, [nap]);

    expect(JSON.parse(ctx.openrouter.chats[2]!.last.content!).error).toContain("rows.0.earliest");
    expect(JSON.parse(ctx.openrouter.chats[3]!.last.content!)).toMatchObject({ dropped: true });
    expect(res.body.update.plan.status).toBe("shifted");
    expect(res.body.update.plan.rows[0]).toMatchObject({
      likely: utc("13:02"),
      sleepEventId: nap.id,
    });
    expect(res.body.update.plan.rows.map((r: any) => r.likely).slice(1)).toEqual([
      utc("16:17"),
      utc("19:32"),
    ]);
  });
});

describe("S4: edits during an outage", () => {
  const ctx = setupApi();

  it("do not stack shifts: the plan is always shifted from the last plan the model made", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(
        plan([
          ...NAP,
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Usual bedtime."),
        ]),
        gradient("nap-2", {
          idealDown: at("12:45"),
          canWakeFrom: at("13:45"),
          shouldWakeBy: at("14:15"),
        }),
        reply("Next nap around 12:45."),
      ),
    );
    await push(token, morningSleeps());
    const likely = async () =>
      (await request("GET", "/api/plan", { token })).body.plan.rows.map((r: any) => r.likely);

    // OpenRouter is down from here on.
    ctx.openrouter.respond = () => ({ fail: 503 });
    ctx.setNow(utc("12:45"));
    const nap = event("sleep", at("12:45"), {});
    await push(token, [nap]);
    // He wakes 35 min past the wake zone: the later rows move by 35 min.
    ctx.setNow(utc("14:50"));
    await push(token, [{ ...nap, endAt: at("14:50") }]);
    expect(await likely()).toEqual([utc("12:45"), utc("16:20"), utc("19:50")]);

    // The parent sets the nap's location, then changes it again. Nothing moves.
    ctx.setNow(utc("14:52"));
    await request("PATCH", `/api/events/${nap.id}`, {
      token,
      body: { payload: { location: "crib" } },
    });
    expect(await likely()).toEqual([utc("12:45"), utc("16:20"), utc("19:50")]);
    ctx.setNow(utc("14:54"));
    await request("PATCH", `/api/events/${nap.id}`, {
      token,
      body: { payload: { location: "stroller" } },
    });
    expect(await likely()).toEqual([utc("12:45"), utc("16:20"), utc("19:50")]);

    // An event that is not a sleep keeps the shifted plan as it is.
    ctx.setNow(utc("15:10"));
    await push(token, [event("diaper", at("15:10"), { kind: "wet" })]);
    expect(await likely()).toEqual([utc("12:45"), utc("16:20"), utc("19:50")]);
    const statuses = (await ctx.db.select().from(planTable).orderBy(planTable.seq)).map(
      (p) => p.status,
    );
    expect(statuses.slice(1).every((status) => status === "shifted")).toBe(true);
  });
});

describe("S6: a key problem is not an outage", () => {
  const ctx = setupApi();

  async function withPlan() {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("Next nap around 12:45.")));
    await push(session.token, morningSleeps());
    await ctx.advance(60_000);
    return session.token as string;
  }

  it.each([
    [
      402,
      "credit",
      "Your OpenRouter key has no remaining credit. Check your key or enter a different one in Settings.",
    ],
    [401, "key", "OpenRouter no longer accepts your key"],
    [404, "model", "OpenRouter refused the request for the model anthropic/claude-sonnet-5.5"],
  ])("says what is wrong when OpenRouter answers %i (%s)", async (status, _what, line) => {
    const token = await withPlan();

    // LUL-119: the model line needs an error that names the model, not a bare 404.
    const failure = {
      fail: status,
      ...(status === 404 ? { message: "Model anthropic/claude-sonnet-5.5 not found" } : {}),
    };
    ctx.openrouter.script(failure);
    const pushed = await push(token, [event("cue", at("11:01"), { kind: "yawning" })]);
    await ctx.advance(60_000);
    ctx.openrouter.script(failure);
    const said = await chat(token, "how is today going?");

    // The plan is still shifted, and the lines name the problem and where to fix it.
    expect(pushed.body.update.plan.status).toBe("shifted");
    expect(pushed.body.update.statusLine).toContain(line);
    expect(pushed.body.update.statusLine).not.toContain("could not be reached");
    expect(said.body.messages.map((m: any) => m.text)).toEqual([expect.stringContaining(line)]);
    if (status === 402) {
      expect(pushed.body.update.statusLine.toLowerCase()).not.toContain("openrouter.ai");
      expect(said.body.messages[0].text.toLowerCase()).not.toContain("openrouter.ai");
    }
  });

  it("still shows calm shifted-plan copy for a real outage", async () => {
    const token = await withPlan();

    // LUL-119: an outage outlasts the one quick retry of the turn.
    ctx.openrouter.script({ fail: 503 }, { fail: 503 });
    const pushed = await push(token, [event("cue", at("11:01"), { kind: "yawning" })]);

    expect(pushed.body.update.statusLine).toBe(
      "Couldn't refresh the plan just now. Showing adjusted times from your last plan.",
    );
    expect(pushed.body.update.statusLine.toLowerCase()).not.toContain("the model");
  });
});

describe("S7: the replayed history stays small", () => {
  const ctx = setupApi();
  const longRows = (minute: number) =>
    ["nap-2", "nap-3", "nap-4", "bedtime"].map((id, index) =>
      row(
        id,
        id === "bedtime" ? "bedtime" : "nap",
        at(`${12 + index * 2}:${String(minute % 30).padStart(2, "0")}`),
        at(`${12 + index * 2}:${String(30 + (minute % 30)).padStart(2, "0")}`),
        at(`${13 + index * 2}:00`),
        `A long explanation of why this sleep sits where it does, number ${minute}, as models write it.`,
      ),
    );

  it("replays old turns as short records, and only the last turns with their tool calls", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    ctx.openrouter.respond = (call) => {
      const turn = ctx.openrouter.chats.length;
      return calls(
        plan(longRows(turn), `Status line of turn ${turn}.`),
        gradient("nap-2", { idealDown: at("12:20"), mustDownBy: at("13:00") }),
        tool("set_profile_fact", { key: `fact_${turn}`, value: `value ${turn}` }),
        reply(`Reply of turn ${turn}, answering: ${String(call.last.content).slice(-30)}`),
      );
    };
    await push(token, morningSleeps());
    for (let i = 1; i <= 40; i += 1) {
      await ctx.advance(60_000);
      await push(token, [event("cue", at("11:00"), { kind: i % 2 ? "yawning" : "grumpy" })]);
    }

    const requests = ctx.openrouter.chats.map((call) => call.body.messages);
    const last = requests.at(-1)!;
    // The reviewer measured 101 KB at the 40th call. It must stay far below that. (LUL-82: the
    // statusLine rule took the request just past 40 000 bytes; LUL-142: wakeWindows/feedGaps
    // totals and prompt bullet took it to ~40 900 bytes; LUL-137: feedingTypes/volume prompt
    // rules and bottleHistoryLast7d took it to ~41 500 bytes.)
    expect(bytes(last)).toBeLessThan(42_100);
    // Only the single newest turn still carries tool calls...
    const withCalls = last.filter((m) => m.tool_calls !== undefined);
    expect(withCalls).toHaveLength(1);
    // ...and an old turn is one short record: what happened, what Lull did and said.
    const old = last.find(
      (m) => m.role === "user" && messageText(m.content).includes("Cue at 11:00: yawning"),
    )!;
    const oldText = messageText(old.content);
    expect(oldText).toContain("Lull then:");
    expect(oldText).toContain("update_plan (nap-2");
    expect(oldText).toContain("set_profile_fact fact_");
    expect(oldText).toContain("Reply of turn");
    expect(oldText).not.toContain("A long explanation of why");
    expect(bytes(old)).toBeLessThan(700);
    // Every tool message still follows a call with its id.
    const ids = new Set(withCalls.flatMap((m) => m.tool_calls!.map((c) => c.id)));
    expect(last.filter((m) => m.role === "tool").every((m) => ids.has(m.tool_call_id!))).toBe(true);
  });
});

describe("optional findings", () => {
  const ctx = setupApi();

  it("O2: a re-plan that only read data goes on, and a chat turn still waits for the reply", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(tool("get_profile", {})),
      calls(plan(NAP), gradient("nap-2", { mustDownBy: at("13:00") })),
    );
    await push(session.token, morningSleeps());
    expect(ctx.openrouter.chats).toHaveLength(2);

    ctx.openrouter.script(
      calls(tool("set_profile_fact", { key: "target_bedtime", value: "19:15" })),
      say("Noted."),
    );
    const said = await chat(session.token, "bedtime is 7:15");
    expect(ctx.openrouter.chats).toHaveLength(4);
    expect(said.body.messages.map((m: any) => m.text)).toEqual(["Noted."]);
  });

  it("O3: a corrected plan is not flagged when the turn ends before the model's last word", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    const tooLate = [row("nap-2", "nap", at("14:45"), at("15:00"), at("15:15"), "A long stretch.")];
    // Out of bounds, then a good plan after a look at the profile; the closing call times out.
    ctx.openrouter.script(
      calls(plan(tooLate), reply("Next nap at 3:00.")),
      calls(plan(NAP), tool("get_profile", {})),
      { fail: "timeout" },
    );

    const res = await push(session.token, morningSleeps());

    expect(res.body.update.plan).toMatchObject({
      status: "fresh",
      rows: [{ likely: utc("12:45") }],
    });
    expect(res.body.update.plan.note).toBeUndefined();
  });

  // The exact race of O4 (an event between the turn's read and its claim) cannot be staged
  // from a test; the turn now claims before it reads. This covers the neighbouring case.
  it("O4: an event that arrives during a chat turn still gets its re-plan", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("ok")));
    await push(token, morningSleeps());

    // 5 s later a cue arrives inside the debounce window; then, during the chat turn's model
    // call, another one. Neither may be lost.
    await ctx.advance(5_000);
    await push(token, [event("cue", at("11:00"), { kind: "yawning" })]);
    ctx.openrouter.script({
      text: "Hello.",
      during: async () => {
        await push(token, [event("cue", at("11:00"), { kind: "hungry" })]);
      },
    });
    const said = await chat(token, "hi");

    // The chat turn read the yawn (it was stored before the turn began), not the hunger cue.
    expect(said.body.update.replanAt).toBeDefined();
    ctx.openrouter.script(say("He is hungry: feed first."));
    await ctx.advance(20_000);
    expect(ctx.openrouter.chats.at(-1)!.last.content).toContain("Cue at 11:00: hungry");
    expect((await request("GET", "/api/plan", { token })).body.statusLine).toBe(
      "He is hungry: feed first.",
    );
  });

  it("O4: a request the server refuses does not use up the debounce window", async () => {
    // Found by the real HTTP run after the O4 fix: a refused POST /api/plan had claimed the
    // call, so the first event after it was not planned at once.
    const session = await ctx.signInReady({ key: false });
    const token = session.token;
    ctx.setNow(utc("11:00"));
    expect((await request("POST", "/api/plan", { token })).body.error.code).toBe("no_key");
    expect((await chat(token, "hello")).body.error.code).toBe("no_key");
    await request("PUT", "/api/settings/key", {
      token,
      body: { key: "sk-or-v1-test-0000000000000000000000000000abcd" },
    });

    ctx.openrouter.script(calls(plan(NAP), reply("First plan.")));
    const pushed = await push(token, morningSleeps());

    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(pushed.body.update).toMatchObject({ plan: { status: "fresh" } });
    expect(pushed.body.update.replanAt).toBeUndefined();
  });

  it("O7: a chat turn that changed the log without a new plan is followed by one re-plan", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("15:30"));
    ctx.openrouter.script(
      calls(tool("log_event", { type: "sleep", startAt: at("14:10"), endAt: at("15:05") })),
      say("Logged."),
    );
    const said = await chat(token, "he napped 2:10 to 3:05");
    expect(said.body.update.replanAt).toBe(
      new Date(Date.parse(utc("15:30")) + 20_000).toISOString(),
    );

    ctx.openrouter.script(
      calls(plan([row("nap-4", "nap", at("16:40"), at("16:55"), at("17:10"), "After the nap.")])),
      say("Planned around the nap."),
    );
    await ctx.advance(20_000);

    expect(ctx.openrouter.chats).toHaveLength(4);
    expect(ctx.openrouter.chats[2]!.last.content).toContain("Logged: nap 14:10–15:05");
    const after = await request("GET", "/api/plan", { token });
    expect(after.body.plan.rows[0].likely).toBe(utc("16:55"));
    expect(after.body.replanAt).toBeUndefined();
  });

  it("O7: no extra re-plan when the chat turn updated the plan itself, or changed nothing", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:30"));
    ctx.openrouter.script(
      calls(
        tool("set_profile_fact", { key: "target_bedtime", value: "19:15" }),
        plan([
          row("nap-4", "nap", at("16:30"), at("16:45"), at("17:00"), "A short catnap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "As you said."),
        ]),
      ),
      say("Bedtime 7:15."),
      say("Hello."),
    );

    const withPlan = await chat(session.token, "bedtime is always 7:15");
    const plain = await chat(session.token, "thanks");

    expect(withPlan.body.update.plan.status).toBe("fresh");
    expect(withPlan.body.update.replanAt).toBeUndefined();
    expect(plain.body.update.replanAt).toBeUndefined();
    // Nothing but the folding of old chat turns is waiting to run.
    await ctx.advance(60_000);
    expect(ctx.openrouter.chats).toHaveLength(3);
  });

  it("O9: the first plan of onboarding is not made twice", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("First plan.")));
    // The app back-fills today, then asks for the first plan a moment later.
    await push(token, morningSleeps());
    await ctx.advance(2_000);

    const first = await request("POST", "/api/plan", { token, body: { reason: "onboarding" } });

    expect(first.status).toBe(200);
    expect(first.body).toMatchObject({ plan: { status: "fresh" }, statusLine: "First plan." });
    expect(ctx.openrouter.chats).toHaveLength(1);
    // Asked by hand it plans, and so does onboarding once the plan is not brand new.
    ctx.openrouter.script(calls(plan(NAP), reply("Again.")));
    const manual = await request("POST", "/api/plan", { token, body: { reason: "manual" } });
    expect(manual.body.statusLine).toBe("Again.");
    expect(ctx.openrouter.chats).toHaveLength(2);
    await ctx.advance(21_000);
    ctx.openrouter.script(calls(plan(NAP), reply("First plan, later.")));
    const later = await request("POST", "/api/plan", { token, body: { reason: "onboarding" } });
    expect(later.body.statusLine).toBe("First plan, later.");
    expect(ctx.openrouter.chats[2]!.last.content).toContain("This is the first plan for this baby");
  });
});

describe("re-review: N1, N2, N3", () => {
  const ctx = setupApi();
  const napArgs = (start: string, end: string) => ({ type: "sleep", startAt: start, endAt: end });

  it("N1: a model that sends one tool call per step still reaches the gradient and the reply", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(plan(NAP)),
      calls(gradient("nap-2", { idealDown: at("12:40"), mustDownBy: at("13:00") })),
      calls(reply("Next nap around 12:45.")),
    );

    const res = await push(session.token, morningSleeps());

    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(ctx.openrouter.pending()).toBe(0);
    expect(res.body.update.plan.rows[0].gradient).toMatchObject({
      idealDown: utc("12:40"),
      mustDownBy: utc("13:00"),
    });
    expect(res.body.update.statusLine).toBe("Next nap around 12:45.");
  });

  it("N1: a re-plan ends without a closing call when one step held the plan and its zones", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(plan(NAP, "Next nap around 12:45."), gradient("nap-2", { mustDownBy: at("13:00") })),
    );

    const res = await push(session.token, morningSleeps());

    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(res.body.update).toMatchObject({
      plan: { status: "fresh" },
      statusLine: "Next nap around 12:45.",
    });
  });

  it("N1: a single call that is followed by plain text ends the turn there", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP)), say("Next nap around 12:45."));

    const res = await push(session.token, morningSleeps());

    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(res.body.update).toMatchObject({
      plan: { status: "fresh" },
      statusLine: "Next nap around 12:45.",
    });
  });

  it("N2: a chat message inside the debounce window does not cancel the waiting re-plan", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("Next nap around 12:45.")));
    await push(token, morningSleeps());

    // 5 s: a cue arrives and waits for the end of the window. 8 s: the parent says thanks.
    await ctx.advance(5_000);
    const cue = await push(token, [event("cue", at("11:00"), { kind: "yawning" })]);
    expect(cue.body.update.replanAt).toBeDefined();
    await ctx.advance(3_000);
    ctx.openrouter.script(say("You're welcome."));
    const thanks = await chat(token, "thanks");

    // The cue still gets its re-plan: 20 s after the chat turn's call, as for any waiting event.
    expect(thanks.body.update.replanAt).toBe(
      new Date(Date.parse(utc("11:00")) + 28_000).toISOString(),
    );
    ctx.openrouter.script(say("A yawn: nap a little earlier."));
    await ctx.advance(20_000);
    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(ctx.openrouter.chats[2]!.last.content).toContain("Cue at 11:00: yawning");
    const after = await request("GET", "/api/plan", { token });
    expect(after.body.statusLine).toBe("A yawn: nap a little earlier.");
    expect(after.body.replanAt).toBeUndefined();
  });

  it("N2: an answers turn does not cancel the waiting re-plan either", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(
        plan(NAP),
        tool("ask_question", { questions: [{ text: "Is he hungry?", options: ["Yes", "No"] }] }),
        reply("One question."),
      ),
    );
    const first = await push(token, morningSleeps());
    const set = first.body.update.question;

    await ctx.advance(5_000);
    await push(token, [event("cue", at("11:00"), { kind: "yawning" })]);
    ctx.openrouter.script(say("Thanks."));
    const answered = await answer(token, set.id, [
      { itemId: set.items[0].id, option: "No", skipped: false },
    ]);

    expect(answered.body.update.replanAt).toBeDefined();
    ctx.openrouter.script(say("A yawn: nap a little earlier."));
    await ctx.advance(20_000);
    expect(ctx.openrouter.chats.at(-1)!.last.content).toContain("Cue at 11:00: yawning");
  });

  it.each([
    ["after", (good: any, bad: any) => [good, bad]],
    ["before", (good: any, bad: any) => [bad, good]],
  ])(
    "N3: a new call that fails %s a repaired call of the same tool succeeds gets its repair turn",
    async (_order, arrange) => {
      const session = await ctx.signInReady();
      ctx.setNow(utc("15:00"));
      const badMorning = tool("log_event", napArgs("2026-12-08T09:00:00", "2026-12-08T10:00:00"));
      const goodMorning = tool("log_event", napArgs(at("09:00"), at("10:00")));
      const badNoon = tool("log_event", napArgs("2026-12-08T13:00:00", "2026-12-08T14:00:00"));
      ctx.openrouter.script(
        calls(badMorning),
        // The repaired call goes through; the other call is new and fails for the first time.
        calls(...arrange(goodMorning, badNoon)),
        calls(tool("log_event", napArgs(at("13:00"), at("14:00")))),
        say("Logged both naps."),
      );

      await chat(session.token, "he napped 9 to 10 and 1 to 2");

      const results = ctx.openrouter.chats[2]!.body.messages.slice(-2)
        .map((m) => JSON.parse(messageText(m.content)))
        .map((r) => (r.dropped ? "dropped" : r.repair ? "repair" : "ok"));
      expect(results.sort()).toEqual(["ok", "repair"]);
      expect(await ctx.db.select().from(eventTable)).toHaveLength(2);
    },
  );
});

describe("iOS PR #7 review: replanAt while a planner call is running", () => {
  const ctx = setupApi();
  const at0 = Date.parse(utc("11:00"));
  const plus = (ms: number) => new Date(at0 + ms).toISOString();

  it("keeps replanAt in every update while the delayed call waits for the model", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("Next nap around 12:45.")));
    await push(token, morningSleeps());
    await ctx.advance(5_000);
    const cue = await push(token, [event("cue", at("11:00"), { kind: "yawning" })]);
    expect(cue.body.update.replanAt).toBe(plus(20_000));

    // 20 s: the delayed call starts and waits for the model. The app pulls 3 s after replanAt,
    // while that call is still out.
    const during: Record<string, any> = {};
    ctx.openrouter.script({
      calls: [
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "A yawn: a little earlier."),
        ]),
        reply("A yawn: nap a little earlier."),
      ],
      during: async () => {
        ctx.setNow(plus(23_000));
        during.plan = (await request("GET", "/api/plan", { token })).body;
        during.sync = (await request("GET", "/api/sync", { token })).body.update;
      },
    });
    await ctx.advance(15_000);

    // The old plan, and a replanAt shortly ahead: the app pulls again instead of stopping.
    expect(during.plan.plan.rows[0].likely).toBe(utc("12:45"));
    expect(during.plan.replanAt).toBe(plus(28_000));
    expect(during.sync.replanAt).toBe(plus(28_000));
    // No second model call was started by those pulls.
    expect(ctx.openrouter.chats).toHaveLength(2);

    // The call is done: the next pull has the new plan and no replanAt.
    const after = await request("GET", "/api/plan", { token });
    expect(after.body.plan.rows[0].likely).toBe(utc("12:30"));
    expect(after.body.statusLine).toBe("A yawn: nap a little earlier.");
    expect(after.body.replanAt).toBeUndefined();
  });

  it("reports replanAt while an event turn of another request is running", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    const during: Record<string, any> = {};
    ctx.openrouter.script({
      calls: [plan(NAP), reply("Next nap around 12:45.")],
      during: async () => {
        ctx.setNow(plus(2_000));
        during.plan = (await request("GET", "/api/plan", { token })).body;
      },
    });

    const pushed = await push(token, morningSleeps());

    expect(during.plan.plan).toBeUndefined();
    expect(during.plan.replanAt).toBe(plus(7_000));
    // The answer of the request that ran the call has the plan and nothing pending.
    expect(pushed.body.update.plan.status).toBe("fresh");
    expect(pushed.body.update.replanAt).toBeUndefined();
  });

  it("caps replanAt at the end of the lease, and drops it once the lease has run out", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    const during: Record<string, any> = {};
    ctx.openrouter.script({
      calls: [plan(NAP), reply("Next nap around 12:45.")],
      during: async () => {
        // A call that hangs: 2 s before the lease ends, replanAt is capped at the lease end.
        ctx.setNow(plus(LEASE_MS - 2_000));
        during.nearEnd = (await request("GET", "/api/plan", { token })).body;
        // 1 s past the lease, the function is taken to be dead: nothing is running any more.
        ctx.setNow(plus(LEASE_MS + 1_000));
        during.after = (await request("GET", "/api/plan", { token })).body;
      },
    });

    await push(token, morningSleeps());

    expect(during.nearEnd.replanAt).toBe(plus(LEASE_MS));
    expect(during.after.replanAt).toBeUndefined();
  });

  it("points at the running call when another re-plan is waiting behind it", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    const during: Record<string, any> = {};
    ctx.openrouter.script({
      calls: [plan(NAP), reply("Next nap around 12:45.")],
      during: async () => {
        // An event arrives while the first call runs: it waits for the end of the window.
        ctx.setNow(plus(2_000));
        during.pushed = (
          await push(token, [event("cue", at("11:00"), { kind: "yawning" })])
        ).body.update;
      },
    });

    await push(token, morningSleeps());

    // The sooner of the two: the running call ends first.
    expect(during.pushed.replanAt).toBe(plus(7_000));
    // Once it has ended, the waiting call is what is left.
    const after = await request("GET", "/api/plan", { token });
    expect(after.body.replanAt).toBe(plus(20_000));
    ctx.openrouter.script(say("A yawn noted."));
    await ctx.advance(18_000);
    expect((await request("GET", "/api/plan", { token })).body.replanAt).toBeUndefined();
  });

  // LUL-81 review round 2, must-fix 1: a quiet bottle answer sent while the bottle's own
  // re-plan runs. The running turn commits a plan with logRev under the answer's rev, so the
  // answering phone (barrier minRev = that rev) would never show it. The answer takes the
  // normal pending path instead, and the plan the app sees covers it.
  it("LUL-81: a quiet bottle answer during the bottle's own re-plan is covered by the plan", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    const given = { milk: "formula", offeredMl: 120, takenMl: 120 };
    const bottle = event("feed_bottle", at("10:40"), given, at("10:50"));
    const during: Record<string, any> = {};
    ctx.openrouter.script({
      calls: [plan(FED), reply("Next nap around 12:45.")],
      during: async () => {
        ctx.setNow(plus(2_000));
        during.patched = await request("PATCH", `/api/events/${bottle.id}`, {
          token,
          body: { payload: { ...given, followUp: "all" } },
        });
      },
    });
    await push(token, [...morningSleeps(), bottle]);
    expect(during.patched.status).toBe(200);
    const answerRev = during.patched.body.event.rev as number;

    // A follow-up turn covers the answer (or the quiet path advanced the plan past it).
    ctx.openrouter.script(calls(plan(FED), reply("Noted.")));
    await ctx.advance(25_000);
    const after = await request("GET", "/api/plan", { token });
    expect(after.body.plan.logRev).toBeGreaterThanOrEqual(answerRev);
    expect(after.body.replanAt).toBeUndefined();
  });

  // Must-fix 1, the other half: with nothing running or pending, a quiet answer makes no model
  // call and advances the plan's logRev to the answer in the same step (no app special case).
  it("LUL-81: a quiet bottle answer with nothing running advances plan.logRev, no model call", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    const given = { milk: "formula", offeredMl: 120, takenMl: 120 };
    const bottle = event("feed_bottle", at("10:40"), given, at("10:50"));
    ctx.openrouter.script(calls(plan(FED), reply("Next nap around 12:45.")));
    await push(token, [...morningSleeps(), bottle]);
    const callsBefore = ctx.openrouter.chats.length;

    ctx.setNow(utc("11:05"));
    const patched = await request("PATCH", `/api/events/${bottle.id}`, {
      token,
      body: { payload: { ...given, followUp: "all" } },
    });
    expect(patched.status).toBe(200);
    expect(patched.body.replanPending).toBe(false);
    expect(ctx.openrouter.chats.length).toBe(callsBefore);
    const after = await request("GET", "/api/plan", { token });
    expect(after.body.plan.logRev).toBeGreaterThanOrEqual(patched.body.event.rev);
  });

  // P&D: two phones answering under half for the same bottle in one sync window re-plan once.
  // The second answer lands while the first answer's re-plan runs: that turn covers both.
  it("LUL-81: a second phone's re-planning answer for the same bottle does not re-plan twice", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    const given = { milk: "formula", offeredMl: 120, takenMl: 120 };
    const bottle = event("feed_bottle", at("10:40"), given, at("10:50"));
    ctx.openrouter.script(calls(plan(FED), reply("Next nap around 12:45.")));
    await push(token, [...morningSleeps(), bottle]);

    ctx.setNow(utc("11:05"));
    const at1 = Date.parse(utc("11:05"));
    const during: Record<string, any> = {};
    ctx.openrouter.script({
      calls: [
        plan([NAP[0]!, row("feed-1", "feed", at("13:15"), at("13:30"), at("13:45"), "Fed less: sooner.")]),
        reply("Next feed a little sooner."),
      ],
      during: async () => {
        ctx.setNow(new Date(at1 + 2_000).toISOString());
        during.second = await request("PATCH", `/api/events/${bottle.id}`, {
          token,
          body: { payload: { ...given, takenMl: 50, followUp: "less" } },
        });
      },
    });
    const first = await request("PATCH", `/api/events/${bottle.id}`, {
      token,
      body: { payload: { ...given, takenMl: 40, followUp: "less" } },
    });
    expect(first.status).toBe(200);
    expect(during.second.status).toBe(200);
    const callsAfterFirst = ctx.openrouter.chats.length;

    await ctx.advance(25_000);
    expect(ctx.openrouter.chats.length).toBe(callsAfterFirst);
    const after = await request("GET", "/api/plan", { token });
    expect(after.body.plan.logRev).toBeGreaterThanOrEqual(during.second.body.event.rev);
    expect(after.body.plan.rows[1].likely).toBe(utc("13:30"));
    expect(after.body.replanAt).toBeUndefined();

    // And once that plan is in force, another repeat is quiet too.
    ctx.setNow(utc("11:10"));
    const third = await request("PATCH", `/api/events/${bottle.id}`, {
      token,
      body: { payload: { ...given, takenMl: 45, followUp: "less" } },
    });
    expect(third.body.replanPending).toBe(false);
    expect(ctx.openrouter.chats.length).toBe(callsAfterFirst);
    const latest = await request("GET", "/api/plan", { token });
    expect(latest.body.plan.logRev).toBeGreaterThanOrEqual(third.body.event.rev);
  });

  // LUL-81 review round 3, must-fix A: the app's event form (EventForm.payload) drops
  // `followUp` whenever the amounts change, so the server sees "followUp changed". That edit is a
  // new fact and must re-plan; only an answer, or its Undo, is quiet. Server-side, so it holds for
  // old builds and other phones.
  const formEdits: Array<[string, Record<string, unknown>, Record<string, unknown>]> = [
    ['"all" 120/120, edited to 200/200', { followUp: "all" }, { offeredMl: 200, takenMl: 200 }],
    ['"all" 120/120, edited to 70/120', { followUp: "all" }, { offeredMl: 120, takenMl: 70 }],
    ['"less" 60/120, edited to 100/120', { takenMl: 60, followUp: "less" }, { offeredMl: 120, takenMl: 100 }],
  ];
  it.each(formEdits)(
    "LUL-81: the event form editing an answered bottle (%s, followUp dropped) re-plans",
    async (_name, answer, edit) => {
      const session = await ctx.signInReady();
      const token = session.token;
      ctx.setNow(utc("11:00"));
      const given = { milk: "formula", offeredMl: 120, takenMl: 120 };
      const bottle = event("feed_bottle", at("10:40"), given, at("10:50"));
      ctx.openrouter.script(calls(plan(FED), reply("Next nap around 12:45.")));
      await push(token, [...morningSleeps(), bottle]);

      ctx.setNow(utc("11:05"));
      const answered = await request("PATCH", `/api/events/${bottle.id}`, {
        token,
        body: { payload: { ...given, ...answer } },
      });
      expect(answered.body.replanPending).toBe(false);
      const callsBefore = ctx.openrouter.chats.length;

      // The form's payload: the bottle's fields with the new amounts, and no followUp.
      ctx.setNow(utc("11:06"));
      ctx.openrouter.script(calls(plan(FED), reply("Plan updated.")));
      const edited = await request("PATCH", `/api/events/${bottle.id}`, {
        token,
        body: { payload: { milk: "formula", ...edit } },
      });
      expect(edited.status).toBe(200);
      expect(edited.body.event.payload.followUp).toBeUndefined();
      await ctx.advance(25_000);
      expect(ctx.openrouter.chats.length).toBeGreaterThan(callsBefore);
      const after = await request("GET", "/api/plan", { token });
      expect(after.body.plan.logRev).toBeGreaterThanOrEqual(edited.body.event.rev);
    },
  );

  it("LUL-81: the editor saving \"all\" with a raised Offered (150/150 on a 120 bottle) re-plans", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    const given = { milk: "formula", offeredMl: 120, takenMl: 120 };
    const bottle = event("feed_bottle", at("10:40"), given, at("10:50"));
    ctx.openrouter.script(calls(plan(FED), reply("Next nap around 12:45.")));
    await push(token, [...morningSleeps(), bottle]);
    const callsBefore = ctx.openrouter.chats.length;

    ctx.setNow(utc("11:05"));
    ctx.openrouter.script(calls(plan(FED), reply("Plan updated.")));
    const patched = await request("PATCH", `/api/events/${bottle.id}`, {
      token,
      body: { payload: { ...given, offeredMl: 150, takenMl: 150, followUp: "all" } },
    });
    expect(patched.status).toBe(200);
    await ctx.advance(25_000);
    expect(ctx.openrouter.chats.length).toBeGreaterThan(callsBefore);
    const after = await request("GET", "/api/plan", { token });
    expect(after.body.plan.logRev).toBeGreaterThanOrEqual(patched.body.event.rev);
  });

  // Review round 3, nit 2: "Took it all" tapped while the bottle's own re-plan runs is covered by
  // that turn: one model turn, no second one after it.
  it("LUL-81: Took it all during the bottle's own re-plan makes no second model call", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    const given = { milk: "formula", offeredMl: 120, takenMl: 120 };
    const bottle = event("feed_bottle", at("10:40"), given, at("10:50"));
    const during: Record<string, any> = {};
    ctx.openrouter.script({
      calls: [plan(FED), reply("Next nap around 12:45.")],
      during: async () => {
        ctx.setNow(plus(2_000));
        during.patched = await request("PATCH", `/api/events/${bottle.id}`, {
          token,
          body: { payload: { ...given, followUp: "all" } },
        });
      },
    });
    await push(token, [...morningSleeps(), bottle]);
    expect(during.patched.status).toBe(200);
    const callsAfterTurn = ctx.openrouter.chats.length;

    await ctx.advance(25_000);
    expect(ctx.openrouter.chats.length).toBe(callsAfterTurn);
    const after = await request("GET", "/api/plan", { token });
    expect(after.body.plan.logRev).toBeGreaterThanOrEqual(during.patched.body.event.rev);
    expect(after.body.replanAt).toBeUndefined();
  });

  it("LUL-101: absorbed bottle follow-up with past client updatedAt keeps an older restore wake", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    const given = { milk: "formula", offeredMl: 120, takenMl: 120 };
    const bottle = {
      ...event("feed_bottle", at("10:40"), given, at("10:50")),
      updatedAt: utc("10:50"),
    };
    ctx.openrouter.script(calls(plan(FED), reply("Next nap around 12:45.")));
    await push(token, [...morningSleeps(), bottle]);

    // Turn claims at server clock 11:05:00.
    ctx.setNow(utc("11:05"));
    const at1 = Date.parse(utc("11:05"));
    const olderWake = new Date(utc("11:04"));
    const during: Record<string, any> = {};
    ctx.openrouter.script({
      calls: [
        plan([NAP[0]!, row("feed-1", "feed", at("13:15"), at("13:30"), at("13:45"), "Fed less: sooner.")]),
        reply("Next feed a little sooner."),
      ],
      during: async () => {
        // Simulate an older restore wake (before this turn's server claim at 11:05:00).
        await markPending(ctx.db, session.baby.id, [], olderWake);
        ctx.setNow(new Date(at1 + 2_000).toISOString());
        // Second phone sends repeat answer with an offline clock stamped well in the past (11:00).
        during.second = await request("PATCH", `/api/events/${bottle.id}`, {
          token,
          body: { payload: { ...given, takenMl: 50, followUp: "less" }, updatedAt: utc("11:00") },
        });
      },
    });
    const first = await request("PATCH", `/api/events/${bottle.id}`, {
      token,
      body: { payload: { ...given, takenMl: 40, followUp: "less" }, updatedAt: utc("10:55") },
    });
    expect(first.status).toBe(200);
    expect(during.second.status).toBe(200);
    expect(during.second.body.event.updatedAt).toBe(utc("11:00"));

    // The bottle answer was absorbed (id removed, plan covers its rev), yet the older wake MUST stay.
    const state = await readState(ctx.db, session.baby.id);
    expect(state?.pendingEventIds).toEqual([]);
    expect(state?.pendingSince?.toISOString()).toBe(olderWake.toISOString());
    const after = await request("GET", "/api/plan", { token });
    expect(after.body.plan.logRev).toBeGreaterThanOrEqual(during.second.body.event.rev);
    expect(after.body.replanAt).toBeDefined();
  });

  it("LUL-101: absorbed bottle follow-up with past client updatedAt still clears its own wake", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("11:00"));
    const given = { milk: "formula", offeredMl: 120, takenMl: 120 };
    const bottle = {
      ...event("feed_bottle", at("10:40"), given, at("10:50")),
      updatedAt: utc("10:50"),
    };
    ctx.openrouter.script(calls(plan(FED), reply("Next nap around 12:45.")));
    await push(token, [...morningSleeps(), bottle]);

    ctx.setNow(utc("11:05"));
    const at1 = Date.parse(utc("11:05"));
    const during: Record<string, any> = {};
    ctx.openrouter.script({
      calls: [
        plan([NAP[0]!, row("feed-1", "feed", at("13:15"), at("13:30"), at("13:45"), "Fed less: sooner.")]),
        reply("Next feed a little sooner."),
      ],
      during: async () => {
        ctx.setNow(new Date(at1 + 2_000).toISOString());
        during.second = await request("PATCH", `/api/events/${bottle.id}`, {
          token,
          body: { payload: { ...given, takenMl: 50, followUp: "less" }, updatedAt: utc("11:00") },
        });
      },
    });
    const first = await request("PATCH", `/api/events/${bottle.id}`, {
      token,
      body: { payload: { ...given, takenMl: 40, followUp: "less" }, updatedAt: utc("10:55") },
    });
    expect(first.status).toBe(200);
    expect(during.second.status).toBe(200);
    const callsAfterFirst = ctx.openrouter.chats.length;

    const state = await readState(ctx.db, session.baby.id);
    expect(state?.pendingEventIds).toEqual([]);
    expect(state?.pendingSince).toBeNull();
    await ctx.advance(25_000);
    expect(ctx.openrouter.chats.length).toBe(callsAfterFirst);
    const after = await request("GET", "/api/plan", { token });
    expect(after.body.plan.logRev).toBeGreaterThanOrEqual(during.second.body.event.rev);
    expect(after.body.replanAt).toBeUndefined();
  });

  it("sends confidence as one of three words and volumeMl as a pair of numbers", async () => {
    // The app once decoded both as plain numbers; this pins what goes over the wire.
    const session = await ctx.signInReady();
    await ctx.db.insert(eventTable).values(
      [3, 4, 5].map((daysAgo) => {
        const ts = new Date(utc("10:00", -daysAgo));
        return {
          id: randomUUID(),
          babyId: session.baby.id,
          type: "feed_bottle" as const,
          startAt: ts,
          payload: { milk: "formula", takenMl: 120 },
          updatedAt: ts,
          rev: 0,
        };
      }),
    );
    await request("PATCH", "/api/baby", { token: session.token, body: { dreamFeed: "open" } });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(
        plan([
          { ...NAP[0]!, confidence: "medium" },
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap.", {
            confidence: "low",
          }),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Usual bedtime.", {
            confidence: "high",
          }),
          row("dream-feed", "dream_feed", at("22:15"), at("22:30"), at("22:45"), "Before bed.", {
            volumeMl: { min: 90, max: 130.5 },
          }),
        ]),
        reply("Planned."),
      ),
    );

    const pushed = await push(session.token, morningSleeps());
    const pulled = await request("GET", "/api/plan", { token: session.token });

    for (const rows of [pushed.body.update.plan.rows, pulled.body.plan.rows]) {
      expect(rows.map((r: any) => r.confidence)).toEqual(["medium", "low", "high", undefined]);
      expect(rows.map((r: any) => r.volumeMl)).toEqual([
        undefined,
        undefined,
        undefined,
        // LUL-137: ml volumes round to the nearest 5 ml while remaining a { min, max } pair.
        { min: 90, max: 130 },
      ]);
    }
    // Anything else is refused before it can reach the app.
    ctx.openrouter.script(
      calls(plan([{ ...NAP[0]!, confidence: 0.7 }])),
      calls(plan([{ ...NAP[0]!, volumeMl: 120 }])),
      say("Kept the plan."),
    );
    await ctx.advance(60_000);
    const refused = await push(session.token, [event("cue", at("11:01"), { kind: "yawning" })]);
    expect(JSON.parse(ctx.openrouter.chats[2]!.last.content!).error).toContain("rows.0.confidence");
    expect(JSON.parse(ctx.openrouter.chats[3]!.last.content!).error).toContain("rows.0.volumeMl");
    expect(refused.body.update.plan.rows.map((r: any) => r.confidence)).toEqual([
      "medium",
      "low",
      "high",
      undefined,
    ]);
  });
});
