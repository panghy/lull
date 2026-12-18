/**
 * Regression tests for what the first run with a real model showed (the PRD day with
 * Claude Sonnet 5.5). Each `describe` names the finding; the calls are the ones the model
 * really made.
 */
import { asc } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { llmCall, plan as planTable, plannerState } from "@/lib/db/schema";
import { messageText } from "@/lib/llm/cache";
import { replan } from "@/lib/planner";

import { request, setupApi } from "../harness";
import { setupNudges } from "../nudges-harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, gradient, plan, push, reply, row, utc } from "../planner-helpers";

const chat = (token: string, text: string) =>
  request("POST", "/api/chat", { token, body: { text } });

describe("1: show_decision with values in an extra pair of quotes", () => {
  const ctx = setupApi();

  /** The night of the run: asleep since 19:15, a dream feed planned for 22:30. */
  async function night() {
    const session = await ctx.signInReady();
    await request("PATCH", "/api/baby", { token: session.token, body: { dreamFeed: "open" } });
    ctx.setNow(utc("19:15"));
    const sleep = event("sleep", at("19:15"), { location: "crib" });
    ctx.openrouter.script(
      calls(
        plan([
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Down at 7:15."),
          row("dream-feed", "dream_feed", at("22:15"), at("22:30"), at("22:50"), "Before bed."),
        ]),
        reply("Down at 7:15."),
      ),
    );
    await push(session.token, [event("sleep", at("15:10"), {}, at("16:02")), sleep]);
    ctx.setNow(utc("22:30"));
    return session;
  }
  /** The call as the model sent it: `recommended` and `point` are JSON strings inside strings. */
  const quoted = {
    text: "Dream feed time. Offer a bottle without fully waking him.",
    actions: [
      { label: "Feeding now", choice: "feeding" },
      { label: "Skip tonight", choice: "skip" },
    ],
    recommended: '"feeding"',
    point: '"dream_feed"',
    rowId: "dream-feed",
    reason: "Last logged feed was 1:05 pm, so he is likely ready for a bottle.",
    deadline: at("22:50"),
  };
  const hardLimit = (familyId: string, babyId: string) =>
    replan(
      familyId,
      {
        kind: "hard_limit",
        rowId: "dream-feed",
        point: "dream_feed",
        at: utc("22:30"),
      },
      babyId,
    );

  it("accepts the call the first time, without a repair turn", async () => {
    const session = await night();
    ctx.openrouter.script(calls(tool("show_decision", quoted)), say("The dream feed card is up."));

    await hardLimit(session.family.id, session.baby.id);

    // After the plan of the evening: the card, then the model's closing words. No call to repair.
    expect(ctx.openrouter.chats).toHaveLength(3);
    expect(JSON.parse(ctx.openrouter.chats[2]!.last.content!)).toEqual({ shown: true });
    const [state] = await ctx.db.select().from(plannerState);
    expect(state!.decision).toMatchObject({
      id: "dream-feed:dream_feed",
      recommended: "feeding",
      point: "dream_feed",
      rowId: "dream-feed",
    });
    // The call log says what was done to the call, so the habit of a model stays visible.
    const log = await ctx.db.select().from(llmCall).orderBy(asc(llmCall.createdAt));
    expect(log.map((call) => call.validation)).toContain("show_decision: unquoted");
    expect(log.some((call) => call.validation?.includes("repair"))).toBe(false);
  });

  it("still sends a value that is wrong without the quotes back for a repair", async () => {
    const session = await night();
    ctx.openrouter.script(
      calls(tool("show_decision", { ...quoted, recommended: '"feed_now"' })),
      calls(tool("show_decision", { ...quoted, recommended: "feeding", point: "dream_feed" })),
      say("The dream feed card is up."),
    );

    await hardLimit(session.family.id, session.baby.id);

    expect(JSON.parse(ctx.openrouter.chats[2]!.last.content!)).toMatchObject({
      error: expect.stringContaining("recommended: Invalid option"),
      repair: expect.any(String),
    });
  });

  it("leaves quotes alone in a text that is valid with them", async () => {
    const session = await night();
    ctx.openrouter.script(
      calls(
        tool("show_decision", {
          ...quoted,
          recommended: "feeding",
          point: "dream_feed",
          text: '"Dream feed?"',
        }),
      ),
      say("Up."),
    );

    await hardLimit(session.family.id, session.baby.id);

    const [state] = await ctx.db.select().from(plannerState);
    expect((state!.decision as any).text).toBe('"Dream feed?"');
    const log = await ctx.db.select().from(llmCall).orderBy(asc(llmCall.createdAt));
    expect(log.some((call) => call.validation?.includes("unquoted"))).toBe(false);
  });
});

describe("2: the re-plan after a chat turn", () => {
  const ctx = setupApi();
  const NAP = [
    row("feed-1", "feed", at("15:45"), at("16:00"), at("16:15"), "Afternoon bottle."),
    row("nap-4", "nap", at("17:30"), at("17:50"), at("18:10"), "A short catnap."),
  ];

  /** A plan exists, and the bottle of 13:05 is in the log with 120 ml. */
  async function afternoon() {
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:10"));
    const bottle = event(
      "feed_bottle",
      at("13:05"),
      { milk: "formula", offeredMl: 150, takenMl: 120 },
      at("13:05"),
    );
    const nap = event("sleep", at("13:30"), {}, at("15:10"));
    ctx.openrouter.script(calls(plan(NAP), reply("Catnap around 5:50.")));
    await push(session.token, [bottle, nap]);
    ctx.setNow(utc("15:20"));
    return { token: session.token as string, bottle, nap };
  }

  it("does not run after an edit that moves no time: the chat turn has said it all", async () => {
    const { token, bottle } = await afternoon();
    // What the model did in the run: fix the amount, and say that the plan stays.
    ctx.openrouter.script(
      calls(
        tool("edit_event", {
          eventId: bottle.id,
          payload: { milk: "formula", offeredMl: 150, takenMl: 130 },
        }),
      ),
      say("Fixed: 130 ml at 1:05. The plan stays the same."),
    );

    const said = await chat(token, "he took 130 at 1:05, not 120");

    expect(said.body.messages.map((m: any) => m.kind)).toEqual(["receipt", "model"]);
    expect(said.body.update.replanAt).toBeUndefined();
    // Nothing is waiting: no model call follows, whatever time passes.
    await ctx.advance(60_000);
    expect(ctx.openrouter.chats).toHaveLength(3);
    expect((await request("GET", "/api/plan", { token })).body.replanAt).toBeUndefined();
  });

  it("does not run after an edit that sends the times the event already has", async () => {
    const { token, nap } = await afternoon();
    ctx.openrouter.script(
      calls(
        tool("edit_event", {
          eventId: nap.id,
          startAt: at("13:30"),
          endAt: at("15:10"),
          payload: { location: "crib" },
        }),
      ),
      say("Noted: that nap was in the crib."),
    );

    const said = await chat(token, "that nap was in the crib");

    expect(said.body.update.replanAt).toBeUndefined();
    await ctx.advance(60_000);
    expect(ctx.openrouter.chats).toHaveLength(3);
  });

  it.each([
    [
      "moved the end of an event",
      (ids: { nap: string }) => tool("edit_event", { eventId: ids.nap, endAt: at("15:00") }),
    ],
    [
      "moved the start of an event",
      (ids: { nap: string }) => tool("edit_event", { eventId: ids.nap, startAt: at("13:40") }),
    ],
    [
      "changed an event's type",
      (ids: { bottle: string }) =>
        tool("edit_event", { eventId: ids.bottle, type: "feed_breast", payload: {} }),
    ],
    ["deleted an event", (ids: { nap: string }) => tool("delete_event", { eventId: ids.nap })],
    [
      "logged an event",
      () => tool("log_event", { type: "cue", startAt: at("15:15"), payload: { kind: "yawning" } }),
    ],
    ["saved a fact", () => tool("set_profile_fact", { key: "target_bedtime", value: "19:30" })],
  ])("still runs when the chat turn %s and left the plan alone", async (_what, change) => {
    const { token, bottle, nap } = await afternoon();
    ctx.openrouter.script(calls(change({ nap: nap.id, bottle: bottle.id })), say("Done."));

    const said = await chat(token, "please change that");

    expect(said.body.update.replanAt).toBe(
      new Date(Date.parse(utc("15:20")) + 20_000).toISOString(),
    );
    ctx.openrouter.script(calls(plan(NAP), reply("Planned around it.")));
    await ctx.advance(20_000);
    expect(ctx.openrouter.chats).toHaveLength(4);
    expect((await request("GET", "/api/plan", { token })).body.replanAt).toBeUndefined();
  });

  it("still runs when the chat turn changed only the details of a status", async () => {
    // Review of #10, S2. A status loosens the plan (spec 5.4), so its details are plan input.
    const { token } = await afternoon();
    const teething = event("status", at("09:00"), {
      kind: "teething",
      details: { signs: "Drooling" },
    });
    ctx.openrouter.script(say("Noted."));
    await push(token, [teething]);
    await ctx.advance(60_000);
    const before = ctx.openrouter.chats.length;

    ctx.openrouter.script(
      calls(
        tool("edit_event", {
          eventId: teething.id,
          payload: { kind: "sick", details: { temperature: "38 or higher", feeding: "much less" } },
        }),
      ),
      say("Call your doctor now."),
    );
    const said = await chat(token, "he is ill: 38.5 and feeding much less");

    expect(said.body.update.replanAt).toEqual(expect.any(String));
    ctx.openrouter.script(calls(plan(NAP), reply("A loose plan for a sick day.")));
    await ctx.advance(20_000);
    expect(ctx.openrouter.chats).toHaveLength(before + 3);
  });

  it.each([
    [
      "a fact that has the value it had",
      [tool("set_profile_fact", { key: "target_bedtime", value: "19:30" })],
      tool("set_profile_fact", { key: "target_bedtime", value: "19:30" }),
    ],
    [
      "a preference about questions, which is not about the day",
      [],
      tool("set_profile_fact", { key: "question_preference", value: "ask me less" }),
    ],
  ])("does not run after the chat turn saved %s", async (_what, earlier, saved) => {
    // Review of #10, O3.
    const { token } = await afternoon();
    for (const call of earlier) {
      ctx.openrouter.script(calls(call, plan(NAP)), say("Saved."));
      await chat(token, "bedtime is 7:30");
    }
    const before = ctx.openrouter.chats.length;
    ctx.openrouter.script(calls(saved), say("Saved."));

    const said = await chat(token, "please remember that");

    expect(said.body.update.replanAt).toBeUndefined();
    await ctx.advance(60_000);
    expect(ctx.openrouter.chats).toHaveLength(before + 2);
  });

  it("tells the model to change the plan in the chat turn itself", async () => {
    const { token } = await afternoon();
    ctx.openrouter.script(say("Hello."));

    await chat(token, "hi");

    expect(messageText(ctx.openrouter.chats.at(-1)!.body.messages[0]!.content)).toContain(
      "update the plan in the same turn",
    );
  });
});

describe("3: the row of a sleep that has started", () => {
  const ctx = setupApi();
  const rowsOf = async () =>
    (await ctx.db.select().from(planTable).orderBy(asc(planTable.seq))).at(-1)!.rows as any[];

  /** Awake since 16:02, with a catnap planned for 17:10 to 17:50. */
  async function beforeTheCatnap() {
    const session = await ctx.signInReady();
    ctx.setNow(utc("16:02"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-4", "nap", at("17:10"), at("17:25"), at("17:50"), "A short catnap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Usual bedtime."),
        ]),
        gradient("nap-4", {
          cueFrom: at("17:05"),
          idealDown: at("17:25"),
          mustDownBy: at("17:50"),
        }),
        reply("Catnap around 5:25."),
      ),
    );
    await push(session.token, [event("sleep", at("15:10"), {}, at("16:02"))]);
    ctx.setNow(utc("17:02"));
    return session.token as string;
  }
  const bedtimeRow = row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime.");

  it("keeps the window it was planned with, though the model sends the start three times", async () => {
    const token = await beforeTheCatnap();
    const nap = event("sleep", at("17:02"), { location: "contact" });
    // The model's call in the run: earliest = likely = latest = the time he fell asleep.
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-4", "nap", at("17:02"), at("17:02"), at("17:02"), "Short last catnap.", {
            sleepEventId: nap.id,
          }),
          bedtimeRow,
        ]),
        gradient("nap-4", { canWakeFrom: at("17:30"), shouldWakeBy: at("17:45") }),
        reply("Catnap started at 5:02."),
      ),
    );

    const res = await push(token, [nap]);

    expect(res.body.update.plan.rows[0]).toMatchObject({
      id: "nap-4",
      sleepEventId: nap.id,
      earliest: utc("17:10"),
      likely: utc("17:25"),
      latest: utc("17:50"),
      why: "Short last catnap.",
      gradient: { shouldWakeBy: utc("17:45") },
    });
    // The put-down zone is over once he sleeps: only the model's wake zone is left, so no
    // "put him down" prompt can come from this row any more.
    const stored = await rowsOf();
    expect(stored.map((r) => r.id)).toEqual(["nap-4", "bedtime"]);
    expect(stored[0].gradient).toEqual({
      ladder: [],
      canWakeFrom: utc("17:30"),
      shouldWakeBy: utc("17:45"),
    });
  });

  it("keeps the planned window when the server links the sleep to its row", async () => {
    const token = await beforeTheCatnap();
    const nap = event("sleep", at("17:02"), {});
    // No sleepEventId from the model: the server finds the row.
    ctx.openrouter.script(
      calls(
        plan([row("nap-4", "nap", at("17:00"), at("17:02"), at("17:05"), "Asleep."), bedtimeRow]),
        reply("Asleep."),
      ),
    );

    const res = await push(token, [nap]);

    expect(res.body.update.plan.rows[0]).toMatchObject({
      sleepEventId: nap.id,
      earliest: utc("17:10"),
      likely: utc("17:25"),
      latest: utc("17:50"),
    });
    // The zones of the old row come along, but not the put-down zone: he is asleep.
    expect(res.body.update.plan.rows[0].gradient).toEqual({ ladder: [] });
  });

  it("keeps it through later plans of the same sleep", async () => {
    const token = await beforeTheCatnap();
    const nap = event("sleep", at("17:02"), {});
    const asleep = (why: string) =>
      plan([
        row("nap-4", "nap", at("17:02"), at("17:02"), at("17:02"), why, { sleepEventId: nap.id }),
        bedtimeRow,
      ]);
    ctx.openrouter.script(calls(asleep("Asleep."), reply("Asleep.")));
    await push(token, [nap]);

    ctx.setNow(utc("17:20"));
    ctx.openrouter.script(calls(asleep("Still asleep."), reply("Still asleep.")));
    const res = await push(token, [event("stir", at("17:20"), { level: "stirring" })]);

    expect(res.body.update.plan.rows[0]).toMatchObject({
      why: "Still asleep.",
      earliest: utc("17:10"),
      likely: utc("17:25"),
      latest: utc("17:50"),
    });
  });

  it("uses the time he fell asleep for a sleep that had no row", async () => {
    // The first plan of the run was made while he slept. The model used the three times for
    // the span of the nap: start 15:10, a wake around 16:15, a limit at 16:45.
    const session = await ctx.signInReady();
    ctx.setNow(utc("15:10"));
    const nap = event("sleep", at("15:10"), { location: "crib" });
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-3", "nap", at("15:10"), at("16:15"), at("16:45"), "Wake by 4:45.", {
            sleepEventId: nap.id,
            hardLimit: at("16:45"),
          }),
          row("nap-4", "nap", at("17:30"), at("17:50"), at("18:10"), "A short catnap."),
          bedtimeRow,
        ]),
        gradient("nap-3", { shouldWakeBy: at("16:30"), mustWakeBy: at("16:45") }),
        reply("Wake him by 4:45."),
      ),
    );

    const res = await push(session.token, [event("sleep", at("11:25"), {}, at("12:50")), nap]);

    expect(res.body.update.plan.rows[0]).toMatchObject({
      id: "nap-3",
      sleepEventId: nap.id,
      earliest: utc("15:10"),
      likely: utc("15:10"),
      latest: utc("15:10"),
      hardLimit: utc("16:45"),
      gradient: { shouldWakeBy: utc("16:30") },
    });
    // The rows of sleeps that have not started are as the model sent them.
    expect(res.body.update.plan.rows[1]).toMatchObject({
      earliest: utc("17:30"),
      latest: utc("18:10"),
    });
  });

  it("tells the model what it did", async () => {
    const token = await beforeTheCatnap();
    const nap = event("sleep", at("17:02"), {});
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-4", "nap", at("17:02"), at("17:02"), at("17:02"), "Asleep.", {
            sleepEventId: nap.id,
          }),
          bedtimeRow,
        ]),
      ),
      say("Asleep."),
    );

    await push(token, [nap]);

    expect(JSON.parse(ctx.openrouter.chats.at(-1)!.last.content!)).toEqual({
      saved: true,
      rows: ["nap-4", "bedtime"],
      totals: expect.any(Object),
      note: "nap-4 is the sleep in progress: its start times are kept as planned (17:10, 17:25, 17:50).",
    });
  });

  it("does not tie a row to a sleep the same turn has deleted", async () => {
    const token = await beforeTheCatnap();
    const nap = event("sleep", at("17:02"), {});
    ctx.openrouter.script(say("Asleep."));
    await push(token, [nap]);
    expect((await rowsOf())[0]).toMatchObject({ id: "nap-4", sleepEventId: nap.id });

    // 17:06: a false alarm. The model deletes the sleep and plans the catnap again.
    ctx.setNow(utc("17:06"));
    ctx.openrouter.script(
      calls(
        tool("delete_event", { eventId: nap.id }),
        plan([
          row("nap-4", "nap", at("17:20"), at("17:30"), at("17:55"), "Try again."),
          bedtimeRow,
        ]),
      ),
      say("No nap yet. Try again around 5:30."),
    );
    const said = await chat(token, "false alarm, he is awake");

    const [catnap] = said.body.update.plan.rows;
    expect(catnap).toMatchObject({
      id: "nap-4",
      earliest: utc("17:20"),
      likely: utc("17:30"),
      latest: utc("17:55"),
    });
    expect(catnap.sleepEventId).toBeUndefined();
  });

  it("refuses a row tied to a sleep the same turn has deleted", async () => {
    // Review of #10, O2: the model names the deleted sleep itself.
    const token = await beforeTheCatnap();
    const nap = event("sleep", at("17:02"), {});
    ctx.openrouter.script(say("Asleep."));
    await push(token, [nap]);

    ctx.setNow(utc("17:06"));
    const again = (extra: Record<string, unknown>) =>
      plan([
        row("nap-4", "nap", at("17:20"), at("17:30"), at("17:55"), "Try again.", extra),
        bedtimeRow,
      ]);
    ctx.openrouter.script(
      calls(tool("delete_event", { eventId: nap.id }), again({ sleepEventId: nap.id })),
      calls(again({})),
      say("No nap yet. Try again around 5:30."),
    );
    const said = await chat(token, "false alarm, he is awake");

    const refusal = ctx.openrouter.chats
      .at(-1)!
      .body.messages.filter((message: any) => message.role === "tool")
      .map((message: any) => JSON.parse(message.content))
      .find((result: any) => result.error);
    expect(refusal.error).toContain(`sleepEventId: ${nap.id} is not a logged sleep event`);
    const [catnap] = said.body.update.plan.rows;
    expect(catnap).toMatchObject({ id: "nap-4", likely: utc("17:30") });
    expect(catnap.sleepEventId).toBeUndefined();
  });

  it("ties the row to a sleep the same turn has logged", async () => {
    const token = await beforeTheCatnap();
    ctx.setNow(utc("17:04"));
    ctx.openrouter.script(
      calls(tool("log_event", { type: "sleep", startAt: at("17:02") })),
      calls(
        plan([row("nap-4", "nap", at("17:02"), at("17:02"), at("17:02"), "Asleep."), bedtimeRow]),
        gradient("nap-4", { canWakeFrom: at("17:30"), shouldWakeBy: at("17:45") }),
      ),
      say("Logged: asleep at 5:02."),
    );

    const said = await chat(token, "he fell asleep 2 minutes ago");

    const [catnap] = said.body.update.plan.rows;
    expect(catnap).toMatchObject({
      id: "nap-4",
      earliest: utc("17:10"),
      likely: utc("17:25"),
      latest: utc("17:50"),
      gradient: { ladder: [], canWakeFrom: utc("17:30"), shouldWakeBy: utc("17:45") },
    });
    expect(catnap.sleepEventId).toEqual(expect.any(String));
    expect(catnap.gradient.mustDownBy).toBeUndefined();
    // The checks on the plan know the sleep too: nothing is flagged.
    expect(said.body.update.plan.status).toBe("fresh");
  });

  it("ties the row at once when the turn logged the sleep and left the plan alone", async () => {
    const token = await beforeTheCatnap();
    ctx.setNow(utc("17:04"));
    ctx.openrouter.script(
      calls(tool("log_event", { type: "sleep", startAt: at("17:02") })),
      say("Logged: asleep at 5:02."),
    );

    const said = await chat(token, "he fell asleep 2 minutes ago");

    const [catnap] = said.body.update.plan.rows;
    expect(catnap).toMatchObject({ id: "nap-4", likely: utc("17:25") });
    expect(catnap.sleepEventId).toEqual(expect.any(String));
    expect(catnap.gradient).toEqual({ ladder: [] });
    // Tying the row is the server's doing, not a plan of the model: the re-plan still follows.
    expect(said.body.update.replanAt).toBe(
      new Date(Date.parse(utc("17:04")) + 20_000).toISOString(),
    );
    ctx.openrouter.script(
      calls(gradient("nap-4", { shouldWakeBy: at("17:45") })),
      say("Wake him by 5:45."),
    );
    await ctx.advance(20_000);
    expect((await rowsOf())[0].gradient).toEqual({ ladder: [], shouldWakeBy: utc("17:45") });
  });

  it("checks the plan against the day as the turn has left it", async () => {
    // 18:20: the parent says he has been asleep since 17:02. In the context of this turn he
    // was still awake since 16:02, which would make the time awake before a 21:30 bedtime
    // 5 h 28 min, and the nap's wake time (17:45) has passed.
    const token = await beforeTheCatnap();
    ctx.setNow(utc("18:20"));
    ctx.openrouter.script(
      calls(tool("log_event", { type: "sleep", startAt: at("17:02") })),
      calls(
        plan([
          row("nap-4", "nap", at("17:02"), at("17:02"), at("17:02"), "A long late nap."),
          row("bedtime", "bedtime", at("21:10"), at("21:30"), at("21:50"), "Later tonight."),
        ]),
        gradient("nap-4", { shouldWakeBy: at("17:45"), mustWakeBy: at("18:00") }),
      ),
      say("Logged. Wake him now; bedtime moves to about 9:30."),
    );

    const said = await chat(token, "he has been asleep since 5:02");

    // He is asleep, so the time awake before bedtime counts from now: 3 h 10 min. In bounds.
    expect(said.body.update.plan).toMatchObject({ status: "fresh" });
    expect(said.body.update.plan.note).toBeUndefined();
    // No retry was asked for: the first plan, then the three steps of this turn (log, plan, reply).
    expect(ctx.openrouter.chats).toHaveLength(4);
  });

  it("does not take a put-down zone for a sleep that has started, and says so", async () => {
    const token = await beforeTheCatnap();
    const nap = event("sleep", at("17:02"), {});
    ctx.openrouter.script(
      calls(
        gradient("nap-4", {
          sleepEventId: nap.id,
          idealDown: at("17:00"),
          mustDownBy: at("17:02"),
          shouldWakeBy: at("17:45"),
        }),
      ),
      say("Asleep."),
    );

    await push(token, [nap]);

    expect(JSON.parse(ctx.openrouter.chats.at(-1)!.last.content!)).toEqual({
      saved: true,
      totals: expect.any(Object),
      note: "nap-4 has started: its put-down zone is over (idealDown, mustDownBy not saved).",
    });
    expect((await rowsOf())[0].gradient).toEqual({ ladder: [], shouldWakeBy: utc("17:45") });
  });

  it("takes a wake zone that starts before the planned put-down zone ends", async () => {
    // He fell asleep at 17:02, before the zone (17:05 to 17:50). A wake zone from 17:30 is
    // in order for this sleep, though 17:30 is before the old must-be-down time.
    const token = await beforeTheCatnap();
    const nap = event("sleep", at("17:02"), {});
    ctx.openrouter.script(
      calls(gradient("nap-4", { canWakeFrom: at("17:30"), shouldWakeBy: at("17:45") })),
      say("Asleep."),
    );

    await push(token, [nap]);

    expect(JSON.parse(ctx.openrouter.chats.at(-1)!.last.content!)).toEqual({
      saved: true,
      totals: expect.any(Object),
    });
    expect((await rowsOf())[0]).toMatchObject({
      id: "nap-4",
      sleepEventId: nap.id,
      gradient: { ladder: [], canWakeFrom: utc("17:30"), shouldWakeBy: utc("17:45") },
    });
  });
});

describe("3: the put-down prompt of a sleep that has started", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);
  const pending = () => nudges.qstash.scheduled().map((message) => message.notBefore.toISOString());

  it("is not sent for a nap he has already taken", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    await request("PATCH", "/api/device", { token, body: { apnsToken: "ab".repeat(32) } });
    ctx.setNow(utc("16:10"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-4", "nap", at("17:10"), at("17:25"), at("17:50"), "A short catnap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime."),
        ]),
        gradient("nap-4", {
          cueFrom: at("17:05"),
          idealDown: at("17:25"),
          mustDownBy: at("17:50"),
        }),
        gradient("bedtime", { idealDown: at("19:15"), mustDownBy: at("19:40") }),
        reply("Catnap around 5:25."),
      ),
    );
    await push(token, [event("sleep", at("15:10"), {}, at("16:02"))]);
    expect(pending()).toEqual([utc("17:50"), utc("19:40")]);

    // 17:02: asleep, before the zone. The model leaves the plan alone; the server ties the
    // sleep to its row, and the row's "put him down by 17:50" goes with that.
    ctx.setNow(utc("17:02"));
    const nap = event("sleep", at("17:02"), {});
    ctx.openrouter.script(say("Asleep at 5:02."));
    await push(token, [nap]);

    const [stored] = (await ctx.db.select().from(planTable).orderBy(asc(planTable.seq))).at(-1)!
      .rows as any[];
    expect(stored).toMatchObject({ id: "nap-4", sleepEventId: nap.id, latest: utc("17:50") });
    expect(stored.gradient).toEqual({ ladder: [] });
    expect(pending()).toEqual([utc("19:40")]);

    // 17:36: awake again, and the model is down, so the old plan stays in force (shifted).
    ctx.setNow(utc("17:36"));
    ctx.openrouter.respond = () => ({ fail: 503 });
    const woke = await push(token, [{ ...nap, endAt: at("17:36") }]);
    expect(woke.body.update.plan.status).toBe("shifted");

    // 17:50 passes without a "put him down" for the catnap that is over.
    await nudges.advanceTo(utc("17:55"));
    expect(nudges.apns.pushes).toEqual([]);
  });

  it("is not sent when the model is down at both ends of the nap", async () => {
    // Review of #10, S1. The row has both zones. With the model down, the wake shifts the
    // plan from the model's last plan, which still had the put-down zone.
    const session = await ctx.signInReady();
    const token = session.token as string;
    await request("PATCH", "/api/device", { token, body: { apnsToken: "ab".repeat(32) } });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:30"), at("12:45"), at("13:10"), "Midday nap."),
          row("nap-3", "nap", at("16:00"), at("16:15"), at("16:40"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime."),
        ]),
        gradient("nap-2", {
          cueFrom: at("12:35"),
          idealDown: at("12:45"),
          mustDownBy: at("13:10"),
          canWakeFrom: at("13:45"),
          shouldWakeBy: at("14:15"),
        }),
        reply("Nap around 12:45."),
      ),
    );
    await push(token, [
      event("sleep", at("19:30", -1), {}, at("07:00")),
      event("sleep", at("09:00"), {}, at("10:15")),
    ]);
    expect(pending()).toEqual([utc("13:10"), utc("14:15")]);

    // The key runs out of credit. Asleep at 12:25, awake at 12:55.
    ctx.openrouter.respond = () => ({ fail: 402 });
    ctx.setNow(utc("12:25"));
    const nap = event("sleep", at("12:25"), {});
    expect((await push(token, [nap])).body.update.plan.status).toBe("shifted");
    ctx.setNow(utc("12:55"));
    const woke = await push(token, [{ ...nap, endAt: at("12:55") }]);

    expect(woke.body.update.plan.status).toBe("shifted");
    const taken = woke.body.update.plan.rows.find((r: any) => r.id === "nap-2");
    expect(taken.sleepEventId).toBe(nap.id);
    expect(taken.gradient).not.toHaveProperty("mustDownBy");
    expect(taken.gradient).not.toHaveProperty("idealDown");
    expect(taken.gradient).not.toHaveProperty("cueFrom");
    expect(taken.gradient).toHaveProperty("shouldWakeBy");
    expect(pending()).not.toContain(utc("13:10"));

    await nudges.advanceTo(utc("13:20"));
    expect(nudges.apns.pushes.map((sent) => sent.payload.aps.alert.title)).not.toContain(
      "Put Milo down now",
    );
    expect(nudges.apns.pushes.map((sent) => sent.payload.decisionId)).not.toContain(
      "nap-2:must_down_by",
    );
  });
});

describe("3: a false start", () => {
  // Re-review of #10, F1. A sleep of under 20 minutes is a failed attempt, not the row's
  // sleep. The row was tied to it and lost its put-down zone; when the attempt is over the
  // row is free again and has the zone it had, so the second try gets its prompt.
  const ctx = setupApi();
  const nudges = setupNudges(ctx);
  const pending = () => nudges.qstash.scheduled().map((message) => message.notBefore.toISOString());
  const bedtimeOf = (res: any) => res.body.update.plan.rows.find((r: any) => r.id === "bedtime");

  /** 18:30, awake since 17:36: bedtime around 19:15, down by 19:30 at the latest. */
  async function beforeBedtime(more: unknown[] = []) {
    const session = await ctx.signInReady();
    const token = session.token as string;
    await request("PATCH", "/api/baby", { token, body: { dreamFeed: "open" } });
    await request("PATCH", "/api/device", { token, body: { apnsToken: "ab".repeat(32) } });
    ctx.setNow(utc("18:30"));
    ctx.openrouter.script(
      calls(
        plan([
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime."),
          ...more,
        ]),
        gradient("bedtime", {
          cueFrom: at("18:55"),
          idealDown: at("19:10"),
          mustDownBy: at("19:30"),
        }),
        reply("Bedtime around 7:15."),
      ),
    );
    await push(token, [
      event("sleep", at("13:00"), {}, at("14:30")),
      event("sleep", at("17:02"), {}, at("17:36")),
    ]);
    expect(pending().slice(0, 1)).toEqual([utc("19:30")]);
    return token;
  }
  const ZONE = { cueFrom: utc("18:55"), idealDown: utc("19:10"), mustDownBy: utc("19:30") };

  it("gives the row back its put-down zone when the model is down", async () => {
    const token = await beforeBedtime([
      row("dream-feed", "dream_feed", at("22:15"), at("22:30"), at("22:50"), "Before your bed."),
    ]);
    ctx.openrouter.respond = () => ({ fail: 503 });
    ctx.setNow(utc("19:05"));
    const attempt = event("sleep", at("19:05"), {});
    const down = await push(token, [attempt]);
    // He fell asleep 5 minutes before the planned put-down: the shift moves the night with it.
    expect(bedtimeOf(down)).toMatchObject({ sleepEventId: attempt.id, likely: utc("19:10") });
    expect(pending()).toEqual([utc("22:25")]);

    // 19:15: up again after ten minutes.
    ctx.setNow(utc("19:15"));
    const up = await push(token, [{ ...attempt, endAt: at("19:15") }]);

    const bedtime = bedtimeOf(up);
    expect(bedtime.sleepEventId).toBeUndefined();
    expect(bedtime).toMatchObject({
      earliest: utc("19:00"),
      likely: utc("19:15"),
      latest: utc("19:40"),
      gradient: ZONE,
    });
    // The attempt is undone: the rest of the night is where the model planned it.
    expect(up.body.update.plan.rows.map((r: any) => [r.id, r.likely])).toEqual([
      ["bedtime", utc("19:15")],
      ["dream-feed", utc("22:30")],
    ]);
    expect(pending()).toEqual([utc("19:30"), utc("22:30")]);

    await nudges.advanceTo(utc("19:40"));
    expect(nudges.apns.pushes.map((sent) => sent.payload.decisionId)).toEqual([
      "bedtime:must_down_by",
    ]);
  });

  it("gives it back when the model answers and leaves the plan alone", async () => {
    const token = await beforeBedtime();
    ctx.setNow(utc("19:05"));
    const attempt = event("sleep", at("19:05"), {});
    ctx.openrouter.script(say("Asleep at 7:05."));
    expect(bedtimeOf(await push(token, [attempt]))).toMatchObject({ sleepEventId: attempt.id });
    expect(pending()).toEqual([]);

    ctx.setNow(utc("19:15"));
    ctx.openrouter.script(say("Up again. Try once more."));
    const up = await push(token, [{ ...attempt, endAt: at("19:15") }]);

    const bedtime = bedtimeOf(up);
    expect(bedtime.sleepEventId).toBeUndefined();
    expect(bedtime).toMatchObject({ likely: utc("19:15"), gradient: ZONE });
    expect(up.body.update.plan.status).toBe("fresh");
    expect(pending()).toEqual([utc("19:30")]);
  });

  it("gives it back when the model was there for the start and is down for the end", async () => {
    // The model's last plan is then the one with the row tied to the attempt.
    const token = await beforeBedtime();
    ctx.setNow(utc("19:05"));
    const attempt = event("sleep", at("19:05"), {});
    ctx.openrouter.script(say("Asleep at 7:05."));
    await push(token, [attempt]);

    ctx.setNow(utc("19:15"));
    ctx.openrouter.respond = () => ({ fail: 503 });
    const up = await push(token, [{ ...attempt, endAt: at("19:15") }]);

    expect(up.body.update.plan.status).toBe("shifted");
    expect(bedtimeOf(up).sleepEventId).toBeUndefined();
    expect(bedtimeOf(up)).toMatchObject({ likely: utc("19:15"), gradient: ZONE });
    expect(pending()).toEqual([utc("19:30")]);
  });

  it("gives it back when the attempt is deleted", async () => {
    const token = await beforeBedtime();
    ctx.openrouter.respond = () => ({ fail: 503 });
    ctx.setNow(utc("19:05"));
    const attempt = event("sleep", at("19:05"), {});
    await push(token, [attempt]);

    ctx.setNow(utc("19:08"));
    const gone = await request("DELETE", `/api/events/${attempt.id}`, { token });

    const bedtime = bedtimeOf(gone);
    expect(bedtime.sleepEventId).toBeUndefined();
    expect(bedtime.gradient).toMatchObject(ZONE);
    expect(pending()).toEqual([utc("19:30")]);
  });

  it("lets the model plan the second try: the row is not a started sleep any more", async () => {
    const token = await beforeBedtime();
    ctx.setNow(utc("19:05"));
    const attempt = event("sleep", at("19:05"), {});
    ctx.openrouter.script(say("Asleep at 7:05."));
    await push(token, [attempt]);

    // The model moves the put-down zone of the row. Before, the server answered that the
    // row had started and took no put-down zone.
    ctx.setNow(utc("19:15"));
    ctx.openrouter.script(
      calls(gradient("bedtime", { idealDown: at("19:25"), mustDownBy: at("19:45") })),
      say("Up again. Try once more by 7:45."),
    );
    const up = await push(token, [{ ...attempt, endAt: at("19:15") }]);

    // Saved, with the time the app now shows for it (its new idealDown).
    expect(JSON.parse(ctx.openrouter.chats.at(-1)!.last.content!)).toEqual({
      saved: true,
      note: "The app shows bedtime around 19:25 (its idealDown), not 19:15. Say 19:25 when you tell the parent when it is.",
    });
    const bedtime = bedtimeOf(up);
    expect(bedtime.sleepEventId).toBeUndefined();
    expect(bedtime.gradient).toMatchObject({
      cueFrom: utc("18:55"),
      idealDown: utc("19:25"),
      mustDownBy: utc("19:45"),
    });
    expect(pending()).toEqual([utc("19:45")]);
  });

  it("frees the row in the turn that deletes the attempt", async () => {
    const token = await beforeBedtime();
    ctx.setNow(utc("19:05"));
    const attempt = event("sleep", at("19:05"), {});
    ctx.openrouter.script(say("Asleep at 7:05."));
    await push(token, [attempt]);

    // The parent says it was a false alarm. The model deletes the sleep and moves the zone.
    ctx.setNow(utc("19:08"));
    ctx.openrouter.script(
      calls(tool("delete_event", { eventId: attempt.id })),
      calls(gradient("bedtime", { mustDownBy: at("19:40") })),
      say("No sleep yet. Down by 7:40."),
    );
    const said = await chat(token, "false alarm, he is awake");

    const bedtime = bedtimeOf(said);
    expect(bedtime.sleepEventId).toBeUndefined();
    expect(bedtime.gradient).toMatchObject({ idealDown: utc("19:10"), mustDownBy: utc("19:40") });
    expect(pending()).toEqual([utc("19:40")]);
  });

  it("frees the row in the turn that ends the attempt", async () => {
    const token = await beforeBedtime();
    ctx.setNow(utc("19:05"));
    const attempt = event("sleep", at("19:05"), {});
    ctx.openrouter.script(say("Asleep at 7:05."));
    await push(token, [attempt]);

    ctx.setNow(utc("19:16"));
    ctx.openrouter.script(
      calls(tool("edit_event", { eventId: attempt.id, endAt: at("19:15") })),
      calls(gradient("bedtime", { mustDownBy: at("19:45") })),
      say("Logged. Down by 7:45."),
    );
    const said = await chat(token, "he woke up a minute ago");

    const bedtime = bedtimeOf(said);
    expect(bedtime.sleepEventId).toBeUndefined();
    expect(bedtime.gradient).toMatchObject({ idealDown: utc("19:10"), mustDownBy: utc("19:45") });
    expect(pending()).toEqual([utc("19:45")]);
  });

  it("carries the zone to the row of a new plan, moved with the row", async () => {
    const token = await beforeBedtime();
    ctx.setNow(utc("19:05"));
    const attempt = event("sleep", at("19:05"), {});
    ctx.openrouter.script(say("Asleep at 7:05."));
    await push(token, [attempt]);

    ctx.setNow(utc("19:15"));
    ctx.openrouter.script(
      calls(
        plan([row("bedtime", "bedtime", at("19:25"), at("19:35"), at("19:55"), "Second try.")]),
        reply("Up again. Bedtime around 7:35."),
      ),
    );
    const up = await push(token, [{ ...attempt, endAt: at("19:15") }]);

    // The row moved by 20 minutes, and its zone with it.
    expect(bedtimeOf(up).gradient).toMatchObject({
      idealDown: utc("19:30"),
      mustDownBy: utc("19:50"),
    });
  });

  it("keeps the row tied to a sleep of 20 minutes or more", async () => {
    const token = await beforeBedtime();
    ctx.openrouter.respond = () => ({ fail: 503 });
    ctx.setNow(utc("19:05"));
    const night = event("sleep", at("19:05"), {});
    await push(token, [night]);

    ctx.setNow(utc("19:25"));
    const up = await push(token, [{ ...night, endAt: at("19:25") }]);

    expect(bedtimeOf(up)).toMatchObject({ sleepEventId: night.id });
    expect(bedtimeOf(up).gradient).not.toHaveProperty("mustDownBy");
    expect(pending()).toEqual([]);
  });
});
