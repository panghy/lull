/**
 * Regression tests for what the first run with a real model showed (the PRD day with
 * Claude Sonnet 5.5). Each `describe` names the finding; the calls are the ones the model
 * really made.
 */
import { asc } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { llmCall, plan as planTable, plannerState } from "@/lib/db/schema";
import { replan } from "@/lib/planner";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, gradient, plan, push, reply, row, utc } from "../planner-helpers";

const chat = (token: string, text: string) =>
  request("POST", "/api/chat", { token, body: { text } });

describe("1: show_decision with values in an extra pair of quotes", () => {
  const ctx = setupApi();

  /** The night of the run: asleep since 19:15, a dream feed planned for 22:30. */
  async function night() {
    const session = await ctx.signInReady();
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
  const hardLimit = (familyId: string) =>
    replan(familyId, {
      kind: "hard_limit",
      rowId: "dream-feed",
      point: "dream_feed",
      at: utc("22:30"),
    });

  it("accepts the call the first time, without a repair turn", async () => {
    const session = await night();
    ctx.openrouter.script(calls(tool("show_decision", quoted)), say("The dream feed card is up."));

    await hardLimit(session.family.id);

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

    await hardLimit(session.family.id);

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

    await hardLimit(session.family.id);

    const [state] = await ctx.db.select().from(plannerState);
    expect((state!.decision as any).text).toBe('"Dream feed?"');
    const log = await ctx.db.select().from(llmCall).orderBy(asc(llmCall.createdAt));
    expect(log.some((call) => call.validation?.includes("unquoted"))).toBe(false);
  });
});

describe("2: the re-plan after a chat turn", () => {
  const ctx = setupApi();
  const NAP = [row("nap-4", "nap", at("17:30"), at("17:50"), at("18:10"), "A short catnap.")];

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
        reply("Fixed: 130 ml at 1:05. The plan stays the same."),
      ),
    );

    const said = await chat(token, "he took 130 at 1:05, not 120");

    expect(said.body.messages.map((m: any) => m.kind)).toEqual(["receipt", "model"]);
    expect(said.body.update.replanAt).toBeUndefined();
    // Nothing is waiting: no model call follows, whatever time passes.
    await ctx.advance(60_000);
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect((await request("GET", "/api/plan", { token })).body.replanAt).toBeUndefined();
  });

  it.each([
    [
      "moved an event's time",
      (ids: { nap: string }) => tool("edit_event", { eventId: ids.nap, endAt: at("15:00") }),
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
    ctx.openrouter.script(calls(change({ nap: nap.id, bottle: bottle.id }), reply("Done.")));

    const said = await chat(token, "please change that");

    expect(said.body.update.replanAt).toBe(
      new Date(Date.parse(utc("15:20")) + 20_000).toISOString(),
    );
    ctx.openrouter.script(calls(plan(NAP), reply("Planned around it.")));
    await ctx.advance(20_000);
    expect(ctx.openrouter.chats).toHaveLength(3);
    expect((await request("GET", "/api/plan", { token })).body.replanAt).toBeUndefined();
  });

  it("tells the model to change the plan in the chat turn itself", async () => {
    const { token } = await afternoon();
    ctx.openrouter.script(say("Hello."));

    await chat(token, "hi");

    expect(ctx.openrouter.chats.at(-1)!.body.messages[0]!.content).toContain(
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
    // The put-down zone stays as planned too; the wake zone is the model's new one.
    const stored = await rowsOf();
    expect(stored.map((r) => r.id)).toEqual(["nap-4", "bedtime"]);
    expect(stored[0].gradient).toMatchObject({
      idealDown: utc("17:25"),
      mustDownBy: utc("17:50"),
      canWakeFrom: utc("17:30"),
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
      note: "nap-4 is the sleep in progress: its start times are kept as planned (17:10, 17:25, 17:50).",
    });
  });
});
