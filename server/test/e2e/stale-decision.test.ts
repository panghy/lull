/**
 * LUL-74: a wake decision card must not outlive the plan it was made from.
 *
 * 9:00: Milo fell asleep at 8:57. The plan has nap-1 with "should wake by 9:40" and "must wake
 * by 10:30", and the model shows "Wake Milo by 9:40". At 9:10 the parent asks Lull in chat to
 * let him sleep longer: a new plan moves the wake times. The old card (with the old time) must
 * be withdrawn, or replaced by a card with the new times, and never served past its deadline.
 */
import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { plannerState } from "@/lib/db/schema";
import { dropDreamFeedFromPlan } from "@/lib/planner/settle";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, gradient, plan, push, row, utc } from "../planner-helpers";

const chat = (token: string, text: string) =>
  request("POST", "/api/chat", { token, body: { text } });

const WAKE_ACTIONS = [
  { label: "Waking now", choice: "waking_now" },
  { label: "10 more min", choice: "ten_more" },
  { label: "Let sleep", choice: "let_sleep" },
];

function scenario() {
  const night = event("sleep", at("19:30", -1), { location: "crib" }, at("07:00"));
  const nap = event("sleep", at("08:57"), { location: "crib" });
  const rows = [
    row("nap-1", "nap", at("08:45"), at("08:57"), at("09:15"), "Morning nap.", {
      sleepEventId: nap.id,
    }),
    row("nap-2", "nap", at("11:50"), at("12:15"), at("12:30"), "Midday nap."),
    row("bedtime", "bedtime", at("18:45"), at("19:00"), at("19:15"), "Bedtime."),
  ];
  const zones = (shouldWakeBy: string, mustWakeBy: string, canWakeFrom = at("09:30")) =>
    gradient("nap-1", {
      sleepEventId: nap.id,
      canWakeFrom,
      shouldWakeBy,
      mustWakeBy,
    });
  const card = (by: string, deadline?: string) =>
    tool("show_decision", {
      text: `Wake Milo by ${by} so bedtime stays near 19:00.`,
      actions: WAKE_ACTIONS,
      rowId: "nap-1",
      point: "should_wake_by",
      ...(deadline ? { deadline } : {}),
    });
  return { events: [night, nap], nap, rows, zones, card };
}

describe("LUL-74: stale wake decision cards", () => {
  const ctx = setupApi();
  const savedDecision = async (babyId: string) =>
    (await ctx.db.select().from(plannerState).where(eq(plannerState.babyId, babyId)))[0]!
      .decision as Record<string, unknown> | null;

  async function withCard(s = scenario()) {
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      calls(
        plan(s.rows),
        s.zones(at("09:40"), at("10:30")),
        s.card("09:40", at("10:30")),
      ),
      say("Milo is napping."),
    );
    const res = await push(session.token, s.events);
    expect(res.status).toBe(200);
    expect(res.body.update.decision).toMatchObject({ id: "nap-1:should_wake_by" });
    return { session, s };
  }

  it("a chat turn that moves the nap's wake times withdraws the old card", async () => {
    const { session, s } = await withCard();

    ctx.setNow(utc("09:10"));
    ctx.openrouter.script(
      calls(s.zones(at("10:30"), at("10:45"))),
      say("OK, he can sleep until 10:30."),
    );
    const res = await chat(session.token, "Let him sleep longer today");

    expect(res.status).toBe(200);
    expect(res.body.update.decision).toBeUndefined();
    expect(await savedDecision(session.baby.id)).toBeNull();
    const pulled = await request("GET", "/api/plan", { token: session.token });
    expect(pulled.body.decision).toBeUndefined();
  });

  it("an edit_plan_rows correction of the card's row withdraws the old card", async () => {
    // A put-down card about nap-2, which has not started: edit_plan_rows may move it.
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      calls(
        plan(s.rows),
        tool("show_decision", {
          text: "Put Milo down by 12:30 for the midday nap.",
          actions: [
            { label: "Putting down", choice: "putting_down" },
            { label: "Not tired", choice: "not_tired" },
          ],
          rowId: "nap-2",
        }),
      ),
      say("Milo is napping."),
    );
    // LUL-75: a card about a row with no point has no pointAt: a bare 12:30 is left as written.
    expect((await push(session.token, s.events)).body.update.decision).toMatchObject({
      text: "Put Milo down by 12:30 for the midday nap.",
    });

    ctx.setNow(utc("09:10"));
    ctx.openrouter.script(
      calls(
        tool("edit_plan_rows", {
          edits: [{ rowId: "nap-2", likely: at("12:45"), latest: at("13:00") }],
        }),
      ),
      say("Updated."),
    );
    const res = await chat(session.token, "The midday nap is later on Tuesdays");

    expect(res.status).toBe(200);
    expect(res.body.update.decision).toBeUndefined();
    expect(await savedDecision(session.baby.id)).toBeNull();
  });

  it("a card re-issued with the new times in the same turn is kept, with 12-hour times", async () => {
    const { session, s } = await withCard();

    ctx.setNow(utc("09:10"));
    ctx.openrouter.script(
      calls(
        s.zones(at("10:30"), at("10:45")),
        s.card("10:30", at("10:45"))),
      say("OK, he can sleep until 10:30."),
    );
    const res = await chat(session.token, "Let him sleep longer today");

    expect(res.body.update.decision).toMatchObject({
      id: "nap-1:should_wake_by",
      text: "Wake Milo by 10:30 AM so bedtime stays near 7:00 PM.",
      deadline: utc("10:45"),
      pointAt: utc("10:30"),
    });
  });

  it("a plan change that leaves the card's row alone keeps the card", async () => {
    const { session } = await withCard();

    ctx.setNow(utc("09:10"));
    ctx.openrouter.script(
      calls(
        tool("edit_plan_rows", { edits: [{ rowId: "nap-2", likely: at("12:20") }] })),
      say("Moved the midday nap."),
    );
    const res = await chat(session.token, "Midday nap a bit later");

    expect(res.body.update.decision).toMatchObject({ id: "nap-1:should_wake_by" });
    expect(await savedDecision(session.baby.id)).toMatchObject({ id: "nap-1:should_wake_by" });
  });

  it("a card saved before the fix (no basis) is withdrawn when a new plan moves its row", async () => {
    const { session, s } = await withCard();
    const legacy = { ...(await savedDecision(session.baby.id))! };
    delete legacy.basis;
    delete legacy.pointAt;
    await ctx.db
      .update(plannerState)
      .set({ decision: legacy })
      .where(eq(plannerState.babyId, session.baby.id));

    ctx.setNow(utc("09:10"));
    ctx.openrouter.script(
      calls(s.zones(at("10:30"), at("10:45"))),
      say("OK, he can sleep until 10:30."),
    );
    const res = await chat(session.token, "Let him sleep longer today");

    expect(res.body.update.decision).toBeUndefined();
    expect(await savedDecision(session.baby.id)).toBeNull();
  });

  it("update_plan that moves the card's point withdraws the card", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      calls(
        plan(s.rows),
        gradient("nap-2", { mustDownBy: at("12:30") }),
        tool("show_decision", {
          text: "Put Milo down by 12:30 for the midday nap.",
          actions: [
            { label: "Putting down", choice: "putting_down" },
            { label: "Not tired", choice: "not_tired" },
          ],
          rowId: "nap-2",
          point: "must_down_by",
        }),
      ),
      say("Milo is napping."),
    );
    const first = await push(session.token, s.events);
    expect(first.body.update.decision).toMatchObject({
      text: "Put Milo down by 12:30 PM for the midday nap.",
      pointAt: utc("12:30"),
      // No deadline from the model: the point + 30 min.
      deadline: utc("13:00"),
    });

    ctx.setNow(utc("09:10"));
    const later = s.rows.map((r) =>
      r.id === "nap-2" ? { ...r, earliest: at("12:30"), likely: at("12:45"), latest: at("13:00") } : r,
    );
    ctx.openrouter.script(
      calls(plan(later), gradient("nap-2", { mustDownBy: at("13:00") })),
      say("Moved the midday nap."),
    );
    const res = await chat(session.token, "Midday nap later today");

    expect(res.status).toBe(200);
    expect(res.body.update.plan.rows.find((r: any) => r.id === "nap-2").likely).toBe(utc("12:45"));
    expect(res.body.update.decision).toBeUndefined();
    expect(await savedDecision(session.baby.id)).toBeNull();
  });

  it("a card with no deadline is not served once its point has passed", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    ctx.openrouter.script(
      calls(plan(s.rows), s.zones(at("09:40"), at("10:30")), s.card("09:40")),
      say("Milo is napping."),
    );
    const first = await push(session.token, s.events);
    // Until the must-wake time (later than 9:40 + 30 min).
    expect(first.body.update.decision).toMatchObject({ deadline: utc("10:30") });

    ctx.setNow(utc("10:20"));
    expect((await request("GET", "/api/plan", { token: session.token })).body.decision).toMatchObject({
      id: "nap-1:should_wake_by",
    });
    ctx.setNow(utc("10:30"));
    expect((await request("GET", "/api/plan", { token: session.token })).body.decision).toBeUndefined();
  });

  it("a stored legacy card (no basis, no pointAt) whose row moved is withdrawn at read time", async () => {
    const { session, s } = await withCard();
    const legacy: Record<string, unknown> = {
      ...(await savedDecision(session.baby.id))!,
      text: "Wake Milo by 09:40 so bedtime stays near 19:00.",
      deadline: utc("10:30"),
    };
    delete legacy.basis;
    delete legacy.pointAt;

    // As stored by the old server, the plan unchanged: served, with 12-hour times.
    await ctx.db.update(plannerState).set({ decision: legacy }).where(eq(plannerState.babyId, session.baby.id));
    expect((await request("GET", "/api/plan", { token: session.token })).body.decision).toMatchObject({
      text: "Wake Milo by 9:40 AM so bedtime stays near 7:00 PM.",
    });

    // The old server kept the card through a chat that moved the wake time.
    ctx.setNow(utc("09:10"));
    ctx.openrouter.script(calls(s.zones(at("10:00"), at("10:45"))), say("OK, until 10:00."));
    await chat(session.token, "Let him sleep longer today");
    await ctx.db.update(plannerState).set({ decision: legacy }).where(eq(plannerState.babyId, session.baby.id));

    const pulled = await request("GET", "/api/plan", { token: session.token });
    expect(pulled.status).toBe(200);
    expect(pulled.body.decision).toBeUndefined();
  });

  it("settle: a plan saved without the card's row (dream feed turned off) withdraws the card", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    const dreamFeed = row("dream-feed", "dream_feed", at("22:15"), at("22:30"), at("22:45"), "Top-up.", {
      method: "bottle",
      volumeMl: { min: 120, max: 140 },
    });
    ctx.setNow(utc("22:00"));
    const open = await request("PATCH", `/api/babies/${session.baby.id}`, {
      token: session.token,
      body: { dreamFeed: "open" },
    });
    expect(open.status).toBe(200);
    ctx.openrouter.script(
      calls(
        plan([...s.rows, dreamFeed]),
        tool("show_decision", {
          text: "Dream feed at 22:30?",
          actions: [
            { label: "Feeding", choice: "feeding" },
            { label: "Skip", choice: "skip" },
          ],
          rowId: "dream-feed",
          point: "dream_feed",
        }),
      ),
      say("Planned."),
    );
    const first = await push(session.token, s.events);
    expect(first.body.update.plan.rows.map((r: any) => r.id)).toContain("dream-feed");
    expect(first.body.update.decision).toMatchObject({ text: "Dream feed at 10:30 PM?" });

    expect(await dropDreamFeedFromPlan(ctx.db, session.family.id, session.baby.id, new Date(utc("22:01")))).toBe(
      true,
    );
    ctx.setNow(utc("22:01"));
    expect((await request("GET", "/api/plan", { token: session.token })).body.decision).toBeUndefined();
  });

  it("undo: the plan and card restored together are served again", async () => {
    const s = scenario();
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    const putDown = tool("show_decision", {
      text: "Put Milo down by 12:30 for the midday nap.",
      actions: [
        { label: "Putting down", choice: "putting_down" },
        { label: "Not tired", choice: "not_tired" },
      ],
      rowId: "nap-2",
    });
    ctx.openrouter.script(calls(plan(s.rows), putDown), say("Milo is napping."));
    await push(session.token, s.events);
    await ctx.runDeferred();

    // A bottle logged by mistake re-plans and moves nap-2: the card goes.
    ctx.setNow(utc("09:05"));
    const bottle = event("feed_bottle", at("09:05"), { milk: "formula", takenMl: 120 });
    const later = s.rows.map((r) =>
      r.id === "nap-2" ? { ...r, earliest: at("12:30"), likely: at("12:45"), latest: at("13:00") } : r,
    );
    ctx.openrouter.script(calls(plan(later)), say("Fed."));
    const fed = await push(session.token, [bottle]);
    expect(fed.body.update.decision).toBeUndefined();
    await ctx.runDeferred();

    // Undo restores the plan the card was made from, and the card with it.
    ctx.setNow(utc("09:06"));
    const undo = await request("DELETE", `/api/events/${bottle.id}`, { token: session.token });
    expect(undo.status).toBe(200);
    expect(undo.body.update.plan.rows.find((r: any) => r.id === "nap-2").likely).toBe(utc("12:15"));
    // LUL-75: no point, no pointAt: the bare 12:30 is left as written.
    expect(undo.body.update.decision).toMatchObject({ text: "Put Milo down by 12:30 for the midday nap." });
  });

  it("review 1: a stir and a re-plan with the same wake times keep the card", async () => {
    const { session, s } = await withCard();

    ctx.setNow(utc("09:20"));
    const stir = event("stir", at("09:20"), { level: "stirring", sleepId: s.nap.id });
    const rows = s.rows.map((r) =>
      r.id === "bedtime" ? { ...r, latest: at("19:30") } : r,
    );
    ctx.openrouter.script(
      calls(plan(rows), s.zones(at("09:40"), at("10:30"), at("09:35"))),
      say("He stirred; give him a few minutes."),
    );
    const res = await push(session.token, [stir]);

    expect(res.status).toBe(200);
    expect(res.body.update.decision).toMatchObject({ id: "nap-1:should_wake_by" });
    expect(await savedDecision(session.baby.id)).toMatchObject({ id: "nap-1:should_wake_by" });
  });

  it("a card past its deadline is not served by GET /api/plan", async () => {
    const { session } = await withCard();

    ctx.setNow(utc("10:31"));
    const pulled = await request("GET", "/api/plan", { token: session.token });

    expect(pulled.status).toBe(200);
    expect(pulled.body.decision).toBeUndefined();
  });
});
