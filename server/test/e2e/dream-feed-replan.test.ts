/**
 * Changing `baby.dreamFeed` via `PATCH /api/babies/:id` or `PATCH /api/baby` schedules a re-plan
 * (respecting debounce, lease, route deadline, and transient-failure retry rules), keeps the
 * instant `dream_feed` drop when turning off, returns `replanAt` so the app shows the planning
 * light, and does nothing when the effective value does not change.
 */
import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { nudge, plannerState } from "@/lib/db/schema";
import {
  DEFERRED_SAFETY_MARGIN_MS,
  MIN_DEFERRED_BUDGET_MS,
  runPendingReplan,
} from "@/lib/planner";
import { DEBOUNCE_MS, PLAN_RETRY_BACKOFF_MS, RUNNING_RECHECK_MS } from "@/lib/planner/state";

import { request, setupApi } from "../harness";
import { setupNudges } from "../nudges-harness";
import { calls } from "../openrouter-mock";
import { at, event, gradient, LADDER, plan, push, reply, row, utc } from "../planner-helpers";

function bedtimeRow(sleepEventId: string) {
  return row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Night sleep.", {
    sleepEventId,
  });
}

function bedtimeGradient(sleepEventId: string) {
  return gradient("bedtime", {
    sleepEventId,
    canWakeFrom: at("06:00", 1),
    shouldWakeBy: at("07:00", 1),
    ladder: LADDER,
  });
}

const NIGHT_FEED_3AM = row(
  "feed-n1",
  "feed",
  at("02:30", 1),
  at("03:00", 1),
  at("03:30", 1),
  "Typical overnight bottle.",
  { method: "bottle", volumeMl: { min: 120, max: 150 } },
);

const NIGHT_FEED_REBALANCED = row(
  "feed-n1",
  "feed",
  at("01:00", 1),
  at("01:30", 1),
  at("02:00", 1),
  "Earlier overnight feed without a dream feed.",
  { method: "bottle", volumeMl: { min: 120, max: 150 } },
);

const DREAM_FEED = row(
  "dream-feed",
  "dream_feed",
  at("22:15"),
  at("22:30"),
  at("22:45"),
  "Top-up dream feed before parent bedtime.",
  { method: "bottle", volumeMl: { min: 120, max: 140 } },
);

describe("dreamFeed toggle triggers re-plan", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);

  async function seedNightPlan(sub: string, options: { dreamFeedOpen?: boolean } = {}) {
    const session = await ctx.signInReady({ sub });
    await request("PATCH", "/api/device", {
      token: session.token,
      body: { apnsToken: "ab".repeat(32) },
    });
    if (options.dreamFeedOpen) {
      // No plan exists yet -> setting initial profile preference does not schedule a re-plan.
      const initPatch = await request("PATCH", `/api/babies/${session.baby.id}`, {
        token: session.token,
        body: { dreamFeed: "open" },
      });
      expect(initPatch.status).toBe(200);
      expect(initPatch.body.replanAt).toBeUndefined();
    }
    ctx.setNow(utc("19:35"));
    const tonightSleep = event("sleep", at("19:30"), { location: "crib" }, null);
    const rows = options.dreamFeedOpen
      ? [bedtimeRow(tonightSleep.id), DREAM_FEED, NIGHT_FEED_3AM]
      : [bedtimeRow(tonightSleep.id), NIGHT_FEED_3AM];
    ctx.openrouter.script(
      calls(
        plan(rows, "Asleep for the night."),
        bedtimeGradient(tonightSleep.id),
        reply("Good night."),
      ),
    );
    const init = await push(session.token, [
      event("sleep", at("19:30", -1), { location: "crib" }, at("06:30")),
      event("sleep", at("13:00"), { location: "crib" }, at("14:00")),
      event("feed_bottle", at("18:45"), { milk: "formula", offeredMl: 150, takenMl: 140 }),
      tonightSleep,
    ]);
    expect(init.status).toBe(200);
    expect(init.body.update.plan.status).toBe("fresh");
    return { ...session, tonightSleepId: tonightSleep.id };
  }

  it("turning dreamFeed on via PATCH /api/babies/:id returns replanAt and re-plans with a dream_feed row", async () => {
    const { token, baby, tonightSleepId } = await seedNightPlan("df-on");
    // Move past the 20 s debounce window so the deferred re-plan is due immediately.
    ctx.setNow(utc("19:40"));

    const patched = await request("PATCH", `/api/babies/${baby.id}`, {
      token,
      body: { dreamFeed: "open" },
    });
    expect(patched.status).toBe(200);
    expect(patched.body.baby.dreamFeed).toBe("open");
    expect(patched.body.replanAt).toBe(utc("19:40"));

    // Deferred re-plan runs with the dream-feed-on trigger and adds the dream_feed row.
    ctx.openrouter.script(
      calls(
        plan(
          [bedtimeRow(tonightSleepId), DREAM_FEED, NIGHT_FEED_3AM],
          "Dream feed planned around 10:30 PM.",
        ),
        bedtimeGradient(tonightSleepId),
        reply("Added a dream feed."),
      ),
    );
    const ran = await ctx.runDeferred();
    expect(ran).toBeGreaterThanOrEqual(1);

    const lastCall = ctx.openrouter.chats.at(-1)!;
    expect(lastCall.context.baby.dreamFeed).toBe("open");
    expect(String(lastCall.last.content)).toContain("profile: dream feed on");

    const after = await request("GET", "/api/plan", { token });
    expect(after.status).toBe(200);
    expect(after.body.replanAt).toBeUndefined();
    expect(after.body.plan.rows.map((r: { kind: string }) => r.kind)).toEqual([
      "bedtime",
      "dream_feed",
      "feed",
    ]);
  });

  it("turning dreamFeed off drops dream_feed rows immediately, respects debounce, and re-plans to re-balance night feeds", async () => {
    const { token, baby, tonightSleepId } = await seedNightPlan("df-off", { dreamFeedOpen: true });
    // Dream-feed nudge was scheduled by the initial plan.
    const dreamNudgesBefore = (
      await ctx.db.select().from(nudge).where(eq(nudge.babyId, baby.id))
    ).filter((n) => n.kind === "dream_feed" && n.status === "pending");
    expect(dreamNudgesBefore).toHaveLength(1);

    // 5 s after the initial plan call (19:35) -> still inside the 20 s debounce window.
    const tInit = Date.parse(utc("19:35"));
    ctx.setNow(new Date(tInit + 5_000).toISOString());
    const expectedDueAt = new Date(tInit + DEBOUNCE_MS).toISOString();

    const patched = await request("PATCH", `/api/babies/${baby.id}`, {
      token,
      body: { dreamFeed: "off" },
    });
    expect(patched.status).toBe(200);
    expect(patched.body.baby.dreamFeed).toBe("off");
    expect(patched.body.replanAt).toBe(expectedDueAt);

    // Immediately after PATCH: dream_feed row is already dropped and its nudge is cancelled,
    // while replanAt stays advertised until the debounce window ends (no model call yet).
    const dreamNudgesAfter = (
      await ctx.db.select().from(nudge).where(eq(nudge.babyId, baby.id))
    ).filter((n) => n.kind === "dream_feed" && n.status === "pending");
    expect(dreamNudgesAfter).toHaveLength(0);
    expect(
      nudges.qstash.messages.find((m) => m.id === dreamNudgesBefore[0]!.qstashId)?.state,
    ).toBe("cancelled");
    const callsBeforeDebounce = ctx.openrouter.chats.length;
    const mid = await request("GET", "/api/plan", { token });
    expect(mid.status).toBe(200);
    expect(mid.body.plan.rows.map((r: { kind: string }) => r.kind)).toEqual(["bedtime", "feed"]);
    expect(mid.body.plan.rows[1].likely).toBe(utc("03:00", 1));
    expect(mid.body.replanAt).toBe(expectedDueAt);
    expect(ctx.openrouter.chats).toHaveLength(callsBeforeDebounce);

    // Advancing past the 20 s debounce runs the follow-up re-plan to re-balance the night feed.
    ctx.openrouter.script(
      calls(
        plan(
          [bedtimeRow(tonightSleepId), NIGHT_FEED_REBALANCED],
          "No dream feed; expect an earlier night feed.",
        ),
        bedtimeGradient(tonightSleepId),
        reply("Re-balanced night feeds."),
      ),
    );
    await ctx.advance(15_000);

    expect(ctx.openrouter.chats).toHaveLength(callsBeforeDebounce + 1);
    const lastCall = ctx.openrouter.chats.at(-1)!;
    expect(lastCall.context.baby.dreamFeed).toBe("off");
    expect(String(lastCall.last.content)).toContain("profile: dream feed off");

    const after = await request("GET", "/api/plan", { token });
    expect(after.status).toBe(200);
    expect(after.body.replanAt).toBeUndefined();
    expect(after.body.plan.rows.map((r: { kind: string }) => r.kind)).toEqual(["bedtime", "feed"]);
    expect(after.body.plan.rows[1].likely).toBe(utc("01:30", 1));
  });

  it("works on PATCH /api/baby (including open -> null) and skips re-plan when effective dreamFeed is unchanged", async () => {
    const { token, baby, tonightSleepId } = await seedNightPlan("df-noop");
    ctx.setNow(utc("19:40"));
    const baseCalls = ctx.openrouter.chats.length;

    // 1) Unrelated field (name) -> no re-plan.
    const nameOnly = await request("PATCH", "/api/baby", { token, body: { name: "Milo" } });
    expect(nameOnly.status).toBe(200);
    expect(nameOnly.body.replanAt).toBeUndefined();

    // 2) null -> "off" and "off" -> "off" and "off" -> null -> effective state stays off -> no re-plan.
    for (const value of ["off", "off", null] as const) {
      const res = await request("PATCH", "/api/baby", { token, body: { dreamFeed: value } });
      expect(res.status).toBe(200);
      expect(res.body.replanAt).toBeUndefined();
    }
    await ctx.runDeferred();
    expect(ctx.openrouter.chats).toHaveLength(baseCalls);
    const [stateNoop] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(stateNoop?.pendingSince).toBeNull();

    // 3) null -> "open" via PATCH /api/baby triggers re-plan.
    const opened = await request("PATCH", "/api/baby", { token, body: { dreamFeed: "open" } });
    expect(opened.status).toBe(200);
    expect(opened.body.replanAt).toBe(utc("19:40"));
    ctx.openrouter.script(
      calls(
        plan([bedtimeRow(tonightSleepId), DREAM_FEED, NIGHT_FEED_3AM], "Dream feed added."),
        bedtimeGradient(tonightSleepId),
        reply("Done."),
      ),
    );
    await ctx.runDeferred();
    expect(ctx.openrouter.chats).toHaveLength(baseCalls + 1);

    // 4) "open" -> "open" -> unchanged -> no re-plan.
    ctx.setNow(utc("19:45"));
    const sameOpen = await request("PATCH", `/api/babies/${baby.id}`, {
      token,
      body: { dreamFeed: "open" },
    });
    expect(sameOpen.status).toBe(200);
    expect(sameOpen.body.replanAt).toBeUndefined();
    await ctx.runDeferred();
    expect(ctx.openrouter.chats).toHaveLength(baseCalls + 1);

    // 5) "open" -> null via PATCH /api/baby drops dream_feed immediately and schedules re-plan.
    const cleared = await request("PATCH", "/api/baby", { token, body: { dreamFeed: null } });
    expect(cleared.status).toBe(200);
    expect(cleared.body.baby.dreamFeed).toBeNull();
    expect(cleared.body.replanAt).toBe(utc("19:45"));

    ctx.openrouter.script(
      calls(
        plan([bedtimeRow(tonightSleepId), NIGHT_FEED_REBALANCED], "Cleared dream feed."),
        bedtimeGradient(tonightSleepId),
        reply("Done."),
      ),
    );
    await ctx.runDeferred();
    expect(ctx.openrouter.chats).toHaveLength(baseCalls + 2);
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("profile: dream feed off");
  });

  it("respects active lease, route deadline budget (#157), and transient-failure retry (#162)", async () => {
    const { token, family, baby, tonightSleepId } = await seedNightPlan("df-guards");
    const t0 = Date.parse(utc("19:40"));
    ctx.setNow(new Date(t0).toISOString());

    // 1) Active lease: PATCH marks pending and returns replanAt capped to RUNNING_RECHECK_MS,
    //    without racing the active call.
    const leaseUntil = new Date(t0 + 30_000);
    await ctx.db
      .update(plannerState)
      .set({ leaseUntil })
      .where(eq(plannerState.babyId, baby.id));

    const callsBeforeLeasePatch = ctx.openrouter.chats.length;
    const whileLeased = await request("PATCH", `/api/babies/${baby.id}`, {
      token,
      body: { dreamFeed: "open" },
    });
    expect(whileLeased.status).toBe(200);
    expect(whileLeased.body.replanAt).toBe(new Date(t0 + RUNNING_RECHECK_MS).toISOString());
    await ctx.runDeferred();
    expect(ctx.openrouter.chats).toHaveLength(callsBeforeLeasePatch);

    // Release lease so the pending profile re-plan is eligible to run.
    await ctx.db
      .update(plannerState)
      .set({ leaseUntil: null })
      .where(eq(plannerState.babyId, baby.id));

    // 2) Route deadline (#157): with < MIN_DEFERRED_BUDGET_MS remaining, runPendingReplan
    //    does NOT claim and leaves pendingSince + pendingReason intact.
    const tightDeadline =
      performance.now() + DEFERRED_SAFETY_MARGIN_MS + MIN_DEFERRED_BUDGET_MS - 5_000;
    const skipped = await runPendingReplan(family.id, baby.id, { routeDeadlineMs: tightDeadline });
    expect(skipped).toBe(false);

    const [stillPending] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(stillPending!.pendingSince).not.toBeNull();
    expect(stillPending!.pendingReason).toBe("profile: dream feed on");

    // 3) Transient failure (#162): timeout schedules 1 min retry preserving pendingReason,
    //    and GET /api/plan at retryAfter runs the retry with the same profile trigger.
    ctx.openrouter.script({ fail: "timeout" });
    const attempted = await runPendingReplan(family.id, baby.id);
    expect(attempted).toBe(true);

    const expectedRetryAt = new Date(t0 + PLAN_RETRY_BACKOFF_MS[0]).toISOString();
    const [retryState] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, baby.id));
    expect(retryState!.retryAfter?.toISOString()).toBe(expectedRetryAt);
    expect(retryState!.pendingReason).toBe("profile: dream feed on");

    ctx.setNow(expectedRetryAt);
    ctx.openrouter.script(
      calls(
        plan(
          [bedtimeRow(tonightSleepId), DREAM_FEED, NIGHT_FEED_3AM],
          "Dream feed added on retry.",
        ),
        bedtimeGradient(tonightSleepId),
        reply("Done."),
      ),
    );
    const pulled = await request("GET", "/api/plan", { token });
    expect(pulled.status).toBe(200);
    expect(pulled.body.replanAt).toBeUndefined();
    expect(pulled.body.plan.rows.map((r: { kind: string }) => r.kind)).toEqual([
      "bedtime",
      "dream_feed",
      "feed",
    ]);
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("profile: dream feed on");
  });
});
