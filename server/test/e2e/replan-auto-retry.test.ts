/**
 * Automatic server-side retries for transiently failed plan updates with exponential backoff
 * (1 min, 3 min, 10 min, then stop until the next event), driven by `update.replanAt`
 * (`GET /api/plan`), `GET /api/sync`, and the nudge job.
 */
import { asc, eq } from "drizzle-orm";
import { describe, expect, it, vi } from "vitest";

import { plan as planTable, plannerState } from "@/lib/db/schema";
import { DEFERRED_SAFETY_MARGIN_MS, MIN_DEFERRED_BUDGET_MS, runPendingReplan } from "@/lib/planner";
import { DEBOUNCE_MS, PLAN_RETRY_BACKOFF_MS } from "@/lib/planner/state";
import { SHIFTED_STATUS } from "@/lib/planner/turn";

import { request, setupApi } from "../harness";
import { setupNudges } from "../nudges-harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

const NAP = [row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap.")];
const NAP_REFRESHED = [
  row("nap-2", "nap", at("12:45"), at("13:00"), at("13:15"), "Refreshed midday nap."),
];

describe("automatic retry for failed plan turns", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);

  async function seedFreshPlan(sub = "retry-user") {
    const session = await ctx.signInReady({ sub });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP, "Midday nap around 12:45."), reply("All set.")));
    const init = await push(session.token, [
      event("sleep", at("19:30", -1), {}, at("07:00")),
      event("sleep", at("09:30"), {}, at("10:30")),
    ]);
    expect(init.body.update.plan.status).toBe("fresh");
    return session;
  }

  it("keeps pending with 1 min backoff on timeout and clears stale on next GET /api/sync after backoff", async () => {
    const { token, baby } = await seedFreshPlan("retry-sync");
    const t0 = Date.parse(utc("11:05"));
    ctx.setNow(new Date(t0).toISOString());

    const cue = event("cue", at("11:05"), { kind: "yawning" });
    ctx.openrouter.script({ fail: "timeout" });
    const pushed = await push(token, [cue]);

    const expectedRetryAt = new Date(t0 + PLAN_RETRY_BACKOFF_MS[0]).toISOString();
    expect(pushed.status).toBe(200);
    expect(pushed.body.update.plan.status).toBe("shifted");
    expect(pushed.body.update.statusLine).toBe(SHIFTED_STATUS);
    expect(pushed.body.update.replanAt).toBe(expectedRetryAt);

    const [stateAfterFail] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(stateAfterFail!.pendingSince).not.toBeNull();
    expect(stateAfterFail!.pendingEventIds).toContain(cue.id);
    expect(stateAfterFail!.planRetryCount).toBe(1);
    expect(stateAfterFail!.retryAfter?.toISOString()).toBe(expectedRetryAt);

    // A sync before the backoff elapses does not call OpenRouter and keeps replanAt.
    const callsAfterFail = ctx.openrouter.chats.length;
    ctx.setNow(new Date(t0 + 30_000).toISOString());
    const earlySync = await request("GET", "/api/sync", { token });
    expect(earlySync.status).toBe(200);
    expect(earlySync.body.update.plan.status).toBe("shifted");
    expect(earlySync.body.update.replanAt).toBe(expectedRetryAt);
    expect(ctx.openrouter.chats).toHaveLength(callsAfterFail);

    // Next sync at/after the 1 min backoff runs the retry, clears stale, and resets retry state.
    ctx.setNow(expectedRetryAt);
    ctx.openrouter.script(calls(plan(NAP_REFRESHED, "Refreshed after retry."), reply("Done.")));
    const synced = await request("GET", "/api/sync", { token });
    expect(synced.status).toBe(200);
    expect(synced.body.update.plan.status).toBe("fresh");
    expect(synced.body.update.statusLine).toBe("Refreshed after retry.");
    expect(synced.body.update.replanAt).toBeUndefined();
    expect(ctx.openrouter.chats).toHaveLength(callsAfterFail + 1);
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("Cue at 11:05: yawning");

    const [stateAfterOk] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(stateAfterOk!.pendingSince).toBeNull();
    expect(stateAfterOk!.pendingEventIds).toEqual([]);
    expect(stateAfterOk!.planRetryCount).toBe(0);
    expect(stateAfterOk!.retryAfter).toBeNull();

    // Both the failed attempt and the successful retry are recorded in llm_call for Debug.
    const debugRes = await request("GET", "/api/debug/calls", { token });
    expect(debugRes.status).toBe(200);
    expect(
      debugRes.body.slice(0, 2).map((c: any) => ({ purpose: c.purpose, outcome: c.outcome })),
    ).toEqual([
      { purpose: "plan", outcome: "ok" },
      { purpose: "plan", outcome: "timeout" },
    ]);
  });

  it("runs a due retry on GET /api/plan (the app's replanAt poll) and clears stale", async () => {
    const { token } = await seedFreshPlan("retry-plan-get");
    const t0 = Date.parse(utc("11:05"));
    ctx.setNow(new Date(t0).toISOString());

    // LUL-119: an outage outlasts the one quick retry of the turn.
    ctx.openrouter.script({ fail: 503 }, { fail: 503 });
    const pushed = await push(token, [event("cue", at("11:05"), { kind: "grumpy" })]);
    const retryAt = new Date(t0 + PLAN_RETRY_BACKOFF_MS[0]).toISOString();
    expect(pushed.body.update.replanAt).toBe(retryAt);

    // App polls GET /api/plan 3 s after replanAt.
    ctx.setNow(new Date(t0 + PLAN_RETRY_BACKOFF_MS[0] + 3_000).toISOString());
    ctx.openrouter.script(calls(plan(NAP_REFRESHED, "Fresh via GET /plan."), reply("Updated.")));
    const pulled = await request("GET", "/api/plan", { token });
    expect(pulled.status).toBe(200);
    expect(pulled.body.plan.status).toBe("fresh");
    expect(pulled.body.statusLine).toBe("Fresh via GET /plan.");
    expect(pulled.body.replanAt).toBeUndefined();
  });

  it("backs off 1 min, 3 min, 10 min across 3 retries and stops until the next event", async () => {
    expect(PLAN_RETRY_BACKOFF_MS).toEqual([60_000, 180_000, 600_000]);
    const { token, baby } = await seedFreshPlan("retry-backoff-cap");
    const callsStart = ctx.openrouter.chats.length;

    let clockMs = Date.parse(utc("11:05"));
    ctx.setNow(new Date(clockMs).toISOString());

    // Initial failure -> schedules retry 1 at +1 min (within 75 s -> advertised in replanAt).
    ctx.openrouter.script({ fail: "timeout" });
    const initial = await push(token, [event("cue", at("11:05"), { kind: "yawning" })]);
    const retry1At = clockMs + 60_000;
    expect(initial.body.update.replanAt).toBe(new Date(retry1At).toISOString());

    // Retry 1 at +1 min fails -> schedules retry 2 at +3 min (> 75 s -> NOT advertised in replanAt).
    clockMs = retry1At;
    ctx.setNow(new Date(clockMs).toISOString());
    // LUL-119: an outage outlasts the one quick retry of the turn.
    ctx.openrouter.script({ fail: 503 }, { fail: 503 });
    const r1 = await request("GET", "/api/sync", { token });
    const retry2At = clockMs + 180_000;
    expect(r1.body.update.plan.status).toBe("shifted");
    expect(r1.body.update.replanAt).toBeUndefined();
    const [stateAfterR1] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(stateAfterR1!.planRetryCount).toBe(2);
    expect(stateAfterR1!.retryAfter?.toISOString()).toBe(new Date(retry2At).toISOString());

    // Sync with > 75 s remaining does not call OpenRouter and does not advertise replanAt.
    ctx.setNow(new Date(clockMs + 60_000).toISOString());
    const early2 = await request("GET", "/api/sync", { token });
    expect(early2.body.update.replanAt).toBeUndefined();
    expect(ctx.openrouter.chats).toHaveLength(callsStart + 3);

    // Once within 75 s of the retry time (30 s left), replanAt is advertised without calling yet.
    ctx.setNow(new Date(clockMs + 150_000).toISOString());
    const soon2 = await request("GET", "/api/sync", { token });
    expect(soon2.body.update.replanAt).toBe(new Date(retry2At).toISOString());
    expect(ctx.openrouter.chats).toHaveLength(callsStart + 3);

    // Retry 2 at +3 min fails -> schedules retry 3 at +10 min (> 75 s -> NOT advertised in replanAt).
    clockMs = retry2At;
    ctx.setNow(new Date(clockMs).toISOString());
    ctx.openrouter.script({ fail: "timeout" });
    const r2 = await request("GET", "/api/sync", { token });
    const retry3At = clockMs + 600_000;
    expect(r2.body.update.plan.status).toBe("shifted");
    expect(r2.body.update.replanAt).toBeUndefined();
    const [stateAfterR2] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(stateAfterR2!.planRetryCount).toBe(3);
    expect(stateAfterR2!.retryAfter?.toISOString()).toBe(new Date(retry3At).toISOString());

    // Sync before +10 min (5 min remaining > 75 s) does not call OpenRouter or advertise replanAt.
    ctx.setNow(new Date(clockMs + 300_000).toISOString());
    const early3 = await request("GET", "/api/sync", { token });
    expect(early3.body.update.replanAt).toBeUndefined();
    expect(ctx.openrouter.chats).toHaveLength(callsStart + 4);

    // Retry 3 at +10 min fails -> stops retrying; no replanAt, pending cleared.
    clockMs = retry3At;
    ctx.setNow(new Date(clockMs).toISOString());
    ctx.openrouter.script({ fail: "timeout" });
    const r3 = await request("GET", "/api/sync", { token });
    expect(r3.body.update.plan.status).toBe("shifted");
    expect(r3.body.update.replanAt).toBeUndefined();

    const [stateStopped] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(stateStopped!.pendingSince).toBeNull();
    expect(stateStopped!.pendingEventIds).toEqual([]);
    expect(stateStopped!.planRetryCount).toBe(0);
    expect(stateStopped!.retryAfter).toBeNull();

    // Further syncs and plan pulls make zero model calls.
    ctx.setNow(new Date(clockMs + 1_800_000).toISOString());
    const laterSync = await request("GET", "/api/sync", { token });
    const laterPlan = await request("GET", "/api/plan", { token });
    expect(laterSync.body.update.replanAt).toBeUndefined();
    expect(laterPlan.body.replanAt).toBeUndefined();
    expect(ctx.openrouter.chats).toHaveLength(callsStart + 5);

    // All 4 attempts (initial + 3 retries) are logged in llm_call with purpose "plan". The 503
    // attempt is two calls: the failed one and its one quick retry in the same turn (LUL-119).
    const debugRes = await request("GET", "/api/debug/calls", { token });
    expect(debugRes.status).toBe(200);
    expect(
      debugRes.body.slice(0, 5).map((c: any) => ({ purpose: c.purpose, outcome: c.outcome })),
    ).toEqual([
      { purpose: "plan", outcome: "timeout" },
      { purpose: "plan", outcome: "timeout" },
      { purpose: "plan", outcome: "unavailable:503" },
      { purpose: "plan", outcome: "unavailable:503" },
      { purpose: "plan", outcome: "timeout" },
    ]);
  });

  it("does not retry on non-transient failures (401 invalid_key, 402 no_credit, 400 rejected, or validation drop)", async () => {
    for (const [label, step, expectedOutcome] of [
      ["401 invalid_key", { fail: 401 as const }, "invalid_key:401"],
      ["402 no_credit", { fail: 402 as const }, "no_credit:402"],
      // LUL-119: "rejected" is what names the model; a 4xx that names nothing is tried again.
      [
        "400 rejected",
        { fail: 400 as const, message: "test/unknown is not a valid model ID" },
        "rejected:400:invalid_model",
      ],
      [
        "validation drop",
        calls(tool("update_plan", { rows: "not-an-array" })),
        "ok",
      ],
    ] as const) {
      const { token, baby } = await seedFreshPlan(`non-transient-${label}`);
      const t0 = Date.parse(utc("11:05"));
      ctx.setNow(new Date(t0).toISOString());

      if (label === "validation drop") {
        // First bad call gets a repair chance; second bad call drops and shifts the plan;
        // third step closes the turn without a network/provider failure.
        ctx.openrouter.script(step, step, say("Could not update."));
      } else {
        ctx.openrouter.script(step);
      }
      const res = await push(token, [event("cue", at("11:05"), { kind: "yawning" })]);
      expect(res.status, label).toBe(200);
      expect(res.body.update.plan.status, label).toBe("shifted");
      expect(res.body.update.replanAt, label).toBeUndefined();

      const [state] = await ctx.db
        .select()
        .from(plannerState)
        .where(eq(plannerState.babyId, baby.id));
      expect(state!.pendingSince, label).toBeNull();
      expect(state!.planRetryCount, label).toBe(0);
      expect(state!.retryAfter, label).toBeNull();

      // Sync 5 min later makes zero model calls.
      const callsBefore = ctx.openrouter.chats.length;
      ctx.setNow(new Date(t0 + 300_000).toISOString());
      const later = await request("GET", "/api/sync", { token });
      expect(later.body.update.replanAt, label).toBeUndefined();
      expect(ctx.openrouter.chats, label).toHaveLength(callsBefore);

      const debugRes = await request("GET", "/api/debug/calls", { token });
      expect(debugRes.status, label).toBe(200);
      expect(debugRes.body[0], label).toMatchObject({
        purpose: "plan",
        outcome: expectedOutcome,
      });
    }
  });

  it("resets backoff and retry count when a new event arrives (outside or inside the 20 s debounce)", async () => {
    const { token, baby } = await seedFreshPlan("retry-new-event-reset");
    let clockMs = Date.parse(utc("11:05"));
    ctx.setNow(new Date(clockMs).toISOString());

    // Fail twice -> waiting for 3 min backoff (planRetryCount = 2).
    ctx.openrouter.script({ fail: "timeout" });
    await push(token, [event("cue", at("11:05"), { kind: "yawning" })]);
    clockMs += 60_000;
    ctx.setNow(new Date(clockMs).toISOString());
    ctx.openrouter.script({ fail: "timeout" });
    await request("GET", "/api/sync", { token });
    const [mid] = await ctx.db.select().from(plannerState).where(eq(plannerState.babyId, baby.id));
    expect(mid!.planRetryCount).toBe(2);

    // 1) New event outside the 20 s debounce (+30 s) runs immediately and resets retry count:
    //    if it also times out, backoff restarts at 1 min (planRetryCount = 1), not 10 min.
    clockMs += 30_000;
    ctx.setNow(new Date(clockMs).toISOString());
    ctx.openrouter.script({ fail: "timeout" });
    const afterNew = await push(token, [event("cue", at("11:06"), { kind: "eye_rubbing" })]);
    expect(afterNew.body.update.replanAt).toBe(new Date(clockMs + 60_000).toISOString());
    const [afterReset] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(afterReset!.planRetryCount).toBe(1);

    // 2) New event inside the 20 s debounce (+5 s) clears retryAfter and resets planRetryCount
    //    to 0, so replanAt moves up to the normal 20 s debounce window.
    const debounceEnd = new Date(clockMs + DEBOUNCE_MS).toISOString();
    ctx.setNow(new Date(clockMs + 5_000).toISOString());
    const debounced = await push(token, [event("cue", at("11:06"), { kind: "grumpy" })]);
    expect(debounced.body.update.replanAt).toBe(debounceEnd);
    const [afterDebounced] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(afterDebounced!.planRetryCount).toBe(0);
    expect(afterDebounced!.retryAfter).toBeNull();

    // Pulling at the 20 s debounce end succeeds and clears pending.
    ctx.setNow(debounceEnd);
    ctx.openrouter.script(calls(plan(NAP_REFRESHED, "Fresh after new event."), reply("Ok.")));
    const fresh = await request("GET", "/api/plan", { token });
    expect(fresh.body.plan.status).toBe("fresh");
    expect(fresh.body.replanAt).toBeUndefined();
  });

  it("runs a due retry when a nudge job fires after the backoff", async () => {
    const session = await ctx.signInReady({ sub: "retry-nudge" });
    await request("PATCH", "/api/device", {
      token: session.token,
      body: { apnsToken: "ab".repeat(32) },
    });
    await request("PATCH", `/api/babies/${session.baby.id}`, {
      token: session.token,
      body: { dreamFeed: "open" },
    });
    ctx.setNow(utc("21:00"));
    const nightRows = [
      row("bedtime", "bedtime", at("19:30"), at("19:45"), at("20:00"), "Night sleep."),
      {
        id: "dream-feed",
        kind: "dream_feed" as const,
        earliest: at("21:10"),
        likely: at("21:15"),
        latest: at("21:25"),
        why: "Dream feed before parent bedtime.",
      },
    ];
    ctx.openrouter.script(calls(plan(nightRows, "Asleep for the night."), reply("Good night.")));
    const init = await push(session.token, [
      event("sleep", at("19:30", -1), {}, at("07:00")),
      event("sleep", at("10:00"), {}, at("11:30")),
      event("sleep", at("19:45"), { location: "crib" }),
    ]);
    expect(init.body.update.plan.status).toBe("fresh");

    // 21:05: a cue triggers a plan turn that times out -> schedules retry at 21:06 (+1 min).
    ctx.setNow(utc("21:05"));
    ctx.openrouter.script({ fail: "timeout" });
    const failed = await push(session.token, [event("cue", at("21:05"), { kind: "grumpy" })]);
    expect(failed.body.update.plan.status).toBe("shifted");
    expect(failed.body.update.replanAt).toBe(utc("21:06"));

    // 21:15: the dream_feed nudge (replanFirst: false) fires after the 21:06 retry is due.
    // The push MUST be sent before the catch-up retry calls OpenRouter, and the retry still
    // refreshes the plan to fresh.
    let pushesBeforeRetryCall = -1;
    ctx.openrouter.respond = () => {
      pushesBeforeRetryCall = nudges.apns.pushes.length;
      return calls(plan(nightRows, "Refreshed by nudge job."), reply("Plan refreshed."));
    };
    await nudges.advanceTo(utc("21:15"));
    ctx.openrouter.respond = undefined;

    expect(nudges.apns.pushes).toHaveLength(1);
    expect(pushesBeforeRetryCall).toBe(1);

    const latestPlans = await ctx.db
      .select({ status: planTable.status })
      .from(planTable)
      .where(eq(planTable.babyId, session.baby.id))
      .orderBy(asc(planTable.seq));
    expect(latestPlans.at(-1)?.status).toBe("fresh");

    const [stateAfter] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, session.baby.id));
    expect(stateAfter!.pendingSince).toBeNull();
    expect(stateAfter!.planRetryCount).toBe(0);
    expect(stateAfter!.retryAfter).toBeNull();
  });

  it("leaves a due retry intact when the route deadline has less than MIN_DEFERRED_BUDGET_MS left", async () => {
    const { token, family, baby } = await seedFreshPlan("retry-deadline");
    const t0 = Date.parse(utc("11:05"));
    ctx.setNow(new Date(t0).toISOString());

    ctx.openrouter.script({ fail: "timeout" });
    await push(token, [event("cue", at("11:05"), { kind: "yawning" })]);

    const callsBefore = ctx.openrouter.chats.length;
    ctx.setNow(new Date(t0 + 60_000).toISOString());
    const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => {});
    try {
      const tightDeadline =
        performance.now() + DEFERRED_SAFETY_MARGIN_MS + MIN_DEFERRED_BUDGET_MS - 5_000;
      const ran = await runPendingReplan(family.id, baby.id, { routeDeadlineMs: tightDeadline });
      expect(ran).toBe(false);
    } finally {
      warnSpy.mockRestore();
    }

    expect(ctx.openrouter.chats).toHaveLength(callsBefore);
    const [state] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(state!.pendingSince).not.toBeNull();
    expect(state!.planRetryCount).toBe(1);
    expect(state!.retryAfter?.toISOString()).toBe(new Date(t0 + 60_000).toISOString());
  });

  it("clears an obsolete pending retry when a chat turn saves a fresh plan", async () => {
    const { token, baby } = await seedFreshPlan("retry-cleared-by-chat");
    const t0 = Date.parse(utc("11:05"));
    ctx.setNow(new Date(t0).toISOString());

    ctx.openrouter.script({ fail: "timeout" });
    const failed = await push(token, [event("cue", at("11:05"), { kind: "yawning" })]);
    expect(failed.body.update.replanAt).toBe(new Date(t0 + 60_000).toISOString());

    // Parent chats 15 s later and the model updates the plan in that turn.
    ctx.setNow(new Date(t0 + 15_000).toISOString());
    ctx.openrouter.script(calls(plan(NAP_REFRESHED, "Updated in chat.")), say("Done, updated."));
    const chatted = await request("POST", "/api/chat", {
      token,
      body: { text: "Please push his nap back 15 minutes." },
    });
    expect(chatted.status).toBe(200);
    expect(chatted.body.update.plan.status).toBe("fresh");
    expect(chatted.body.update.replanAt).toBeUndefined();

    const [state] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(state!.pendingSince).toBeNull();
    expect(state!.planRetryCount).toBe(0);
    expect(state!.retryAfter).toBeNull();
  });

  it("retries a transiently failed forced re-plan (POST /api/plan) with no pending event ids", async () => {
    const { token, baby } = await seedFreshPlan("retry-forced-replan");
    const t0 = Date.parse(utc("11:05"));
    ctx.setNow(new Date(t0).toISOString());

    ctx.openrouter.script({ fail: "timeout" });
    const forced = await request("POST", "/api/plan", { token, body: { reason: "manual" } });
    const retryAt = new Date(t0 + PLAN_RETRY_BACKOFF_MS[0]).toISOString();
    expect(forced.status).toBe(200);
    expect(forced.body.plan.status).toBe("shifted");
    expect(forced.body.statusLine).toBe(SHIFTED_STATUS);
    expect(forced.body.replanAt).toBe(retryAt);

    const [stateAfterFail] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(stateAfterFail!.pendingSince).not.toBeNull();
    expect(stateAfterFail!.pendingEventIds).toEqual([]);
    expect(stateAfterFail!.planRetryCount).toBe(1);
    expect(stateAfterFail!.retryAfter?.toISOString()).toBe(retryAt);

    // After the 1 min backoff, GET /api/plan runs the retry with empty event ids and refreshes.
    const callsAfterFail = ctx.openrouter.chats.length;
    ctx.setNow(retryAt);
    ctx.openrouter.script(
      calls(plan(NAP_REFRESHED, "Refreshed forced plan."), reply("Plan updated.")),
    );
    const retried = await request("GET", "/api/plan", { token });
    expect(retried.status).toBe(200);
    expect(retried.body.plan.status).toBe("fresh");
    expect(retried.body.statusLine).toBe("Refreshed forced plan.");
    expect(retried.body.replanAt).toBeUndefined();
    expect(ctx.openrouter.chats).toHaveLength(callsAfterFail + 1);
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain(
      "The log or the profile changed since your last plan.",
    );

    const [stateAfterOk] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(stateAfterOk!.pendingSince).toBeNull();
    expect(stateAfterOk!.pendingEventIds).toEqual([]);
    expect(stateAfterOk!.planRetryCount).toBe(0);
    expect(stateAfterOk!.retryAfter).toBeNull();
  });
});
