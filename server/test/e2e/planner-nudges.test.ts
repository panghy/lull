/**
 * The real planner and the real nudges together: a plan the model makes schedules the
 * prompts, and a hard-limit job re-plans with the model before it pushes. OpenRouter, QStash
 * and APNs are stand-ins; everything between them is the server's own code.
 */
import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import {
  llmCall,
  nudge as nudgeTable,
  plan as planTable,
  plannerState,
} from "@/lib/db/schema";

import { request, setupApi } from "../harness";
import { setupNudges } from "../nudges-harness";
import { calls, say } from "../openrouter-mock";
import { at, event, gradient, LADDER, plan, push, reply, row, utc } from "../planner-helpers";

const APNS_TOKEN = "cd".repeat(32);

describe("planner and nudges together", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx, { artifacts: true });

  const pending = () => nudges.qstash.scheduled().map((message) => message.notBefore.toISOString());
  const pushes = () =>
    nudges.apns.pushes.map((sent) => [
      sent.at,
      sent.payload.aps.alert.title,
      sent.payload.decisionId,
    ]);

  /** A family the planner can work for, with a nap in progress. Registers `apnsToken` by default. */
  async function napInProgress(options?: {
    apnsToken?: string | null;
    liveActivityStartToken?: string | null;
    activeLiveActivity?: boolean;
  }) {
    const session = await ctx.signInReady();
    const apnsToken = options?.apnsToken === undefined ? APNS_TOKEN : options.apnsToken;
    if (apnsToken || options?.liveActivityStartToken) {
      await request("PATCH", "/api/device", {
        token: session.token,
        body: {
          ...(apnsToken ? { apnsToken } : {}),
          ...(options?.liveActivityStartToken
            ? { liveActivityStartToken: options.liveActivityStartToken }
            : {}),
        },
      });
    }
    if (options?.activeLiveActivity) {
      await request("PUT", "/api/live-activities", {
        token: session.token,
        body: {
          activityId: "la-nap-3",
          babyId: session.baby.id,
          pushToken: "ef".repeat(32),
        },
      });
    }
    ctx.setNow(utc("14:00"));
    const nap = event("sleep", at("14:00"), { location: "crib" });
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-3", "nap", at("13:50"), at("14:00"), at("14:10"), "Afternoon nap."),
          row("nap-4", "nap", at("16:30"), at("16:45"), at("17:00"), "A short catnap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Usual bedtime."),
        ]),
        gradient("nap-3", {
          canWakeFrom: at("14:45"),
          shouldWakeBy: at("15:00"),
          mustWakeBy: at("15:20"),
          ladder: LADDER,
        }),
        gradient("nap-4", { canWakeFrom: at("17:15") }),
        gradient("bedtime", { idealDown: at("19:05"), mustDownBy: at("19:30") }),
        reply("Asleep at 2:00. Wake him by 3:00."),
      ),
    );
    const first = await push(session.token, [
      event("sleep", at("19:30", -1), {}, at("07:00")),
      nap,
    ]);
    expect(first.body.update.plan.status).toBe("fresh");
    return { session, nap, token: session.token as string };
  }

  it("schedules the prompts of a plan the model made", async () => {
    const { nap } = await napInProgress();

    // He is asleep: the wake points of this nap and the put-down point of bedtime.
    expect(pending()).toEqual([utc("15:00"), utc("15:20"), utc("19:30")]);
    const [row] = await ctx.db.select().from(planTable);
    expect((row!.rows as any[])[0]).toMatchObject({ id: "nap-3", sleepEventId: nap.id });
    expect(nudges.apns.pushes).toEqual([]);
  });

  it("re-plans with the model at a hard-limit time, then pushes with the new time", async () => {
    const { nap } = await napInProgress();
    const modelCalls = () => ctx.openrouter.chats.length;
    expect(modelCalls()).toBe(1);

    // 15:00, app closed. The job asks the planner first; the model gives him ten more minutes.
    ctx.openrouter.script(
      calls(
        gradient("nap-3", { shouldWakeBy: at("15:10"), mustWakeBy: at("15:25") }),
        reply("He went down late: ten more minutes."),
      ),
    );
    const [atOldTime] = await nudges.advanceTo(utc("15:00"));
    expect(modelCalls()).toBe(2);
    expect(ctx.openrouter.chats[1]!.last.content).toContain(
      "Trigger: It is 15:00: the should-wake time of nap-3 has come.",
    );
    // The job's re-plan offers no tool that changes the log.
    expect(ctx.openrouter.chats[1]!.tools).not.toContain("log_event");
    expect(atOldTime!.body).toEqual({ outcome: "moved", to: utc("15:10") });
    expect(nudges.apns.pushes).toEqual([]);
    expect(pending()).toEqual([utc("15:10"), utc("15:25"), utc("19:30")]);

    // 15:10: the alert goes with the new time, and without another model call.
    await nudges.advanceTo(utc("15:10"));
    expect(modelCalls()).toBe(2);
    expect(pushes()).toEqual([[utc("15:10"), "Wake Milo by 3:10 PM", "nap-3:should_wake_by"]]);
    expect(nudges.apns.pushes[0]!.payload.sleepId).toBe(nap.id);

    const log = await ctx.db.select().from(llmCall).orderBy(llmCall.createdAt);
    expect(log.map((call) => [call.purpose, call.memberId === null])).toEqual([
      ["plan", false],
      ["plan", true],
    ]);
  });

  it("after 'let him sleep' re-plans and sends one must-wake reminder only", async () => {
    const { nap, token } = await napInProgress();

    // 15:00: the model keeps the time, so the alert goes now.
    ctx.openrouter.script(say("Time to wake him."));
    await nudges.advanceTo(utc("15:00"));
    expect(pushes()).toEqual([[utc("15:00"), "Wake Milo by 3:00 PM", "nap-3:should_wake_by"]]);

    // 15:02: the parent taps "Let him sleep". The planner re-plans around it.
    ctx.setNow(utc("15:02"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-3", "nap", at("13:50"), at("14:00"), at("14:10"), "A long nap today.", {
            sleepEventId: nap.id,
          }),
          row("nap-4", "nap", at("17:00"), at("17:15"), at("17:30"), "A later catnap."),
          row(
            "bedtime",
            "bedtime",
            at("19:20"),
            at("19:40"),
            at("20:00"),
            "Later after a long nap.",
          ),
        ]),
        gradient("nap-3", { shouldWakeBy: at("15:15"), mustWakeBy: at("15:30") }),
        gradient("nap-4", { canWakeFrom: at("17:45") }),
        gradient("bedtime", { idealDown: at("19:30"), mustDownBy: at("20:00") }),
        reply("Letting him sleep. Bedtime moves to about 7:40."),
      ),
    );
    const decided = await push(token, [
      event("decision", at("15:02"), {
        choice: "let_sleep",
        promptId: "nap-3:should_wake_by",
        sleepId: nap.id,
      }),
    ]);
    expect(decided.body.update.statusLine).toBe("Letting him sleep. Bedtime moves to about 7:40.");
    // No second should-wake, though the model set a new one: only must wake and bedtime are left.
    expect(pending()).toEqual([utc("15:30"), utc("20:00")]);

    // 15:30: the one reminder.
    ctx.openrouter.script(say("He should get up now."));
    await nudges.advanceTo(utc("15:30"));
    expect(pushes().map(([sentAt, title]) => [sentAt, title])).toEqual([
      [utc("15:00"), "Wake Milo by 3:00 PM"],
      [utc("15:30"), "Wake Milo now"],
    ]);

    // He sleeps on. Nothing more for this sleep, whatever time passes.
    ctx.openrouter.respond = () => say("Still asleep.");
    await nudges.advanceTo(utc("16:30"));
    expect(nudges.apns.pushes).toHaveLength(2);
  });

  it("pushes with the stored time when OpenRouter is down at the hard-limit time", async () => {
    await napInProgress();

    // LUL-119: an outage outlasts the one quick retry of the turn.
    ctx.openrouter.script({ fail: 503 }, { fail: 503 });
    const [answer] = await nudges.advanceTo(utc("15:00"));

    expect(answer!.status).toBe(200);
    expect(pushes()).toEqual([[utc("15:00"), "Wake Milo by 3:00 PM", "nap-3:should_wake_by"]]);
    // The plan is marked as not refreshed, and its prompts stay scheduled.
    const plans = await ctx.db.select().from(planTable).orderBy(planTable.seq);
    expect(plans.map((row) => row.status)).toEqual(["fresh", "shifted"]);
    expect(pending()).toEqual([utc("15:20"), utc("19:30")]);
  });

  // LUL-109: skip nudge re-plan when no device can receive a push or Live Activity update.
  it("LUL-109: skips hard-limit re-plan and pending catch-up with 0 nudge model calls when family has no push or Live Activity token", async () => {
    const { session } = await napInProgress({ apnsToken: null });
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(pending()).toEqual([utc("15:00"), utc("15:20"), utc("19:30")]);

    // Mark a pending debounced re-plan to verify catchUpPendingReplan() is also NOT called.
    await ctx.db
      .update(plannerState)
      .set({ pendingSince: new Date(utc("14:30")) })
      .where(eq(plannerState.babyId, session.baby.id));

    ctx.openrouter.respond = () => say("Would have replanned.");
    const results = await nudges.advanceTo(utc("15:20"));

    expect(results.map((r) => r.body)).toEqual([
      { outcome: "skipped", reason: "no device is registered for pushes" },
      { outcome: "skipped", reason: "no device is registered for pushes" },
    ]);
    // 0 model calls from nudges, 0 extra plans written, 0 pushes.
    expect(ctx.openrouter.chats).toHaveLength(1);
    const plans = await ctx.db.select().from(planTable);
    expect(plans).toHaveLength(1);
    expect(nudges.apns.pushes).toEqual([]);
    const nudgeRows = await ctx.db.select().from(nudgeTable);
    expect(nudgeRows.filter((n) => n.status === "skipped")).toHaveLength(2);
  });

  it("LUL-109: still runs hard-limit re-plan when only liveActivityStartToken is registered", async () => {
    await napInProgress({ apnsToken: null, liveActivityStartToken: "ab".repeat(32) });
    expect(ctx.openrouter.chats).toHaveLength(1);

    ctx.openrouter.script(
      calls(
        gradient("nap-3", { shouldWakeBy: at("15:10"), mustWakeBy: at("15:25") }),
        reply("Ten more minutes."),
      ),
    );
    const [res] = await nudges.advanceTo(utc("15:00"));

    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(res!.body).toEqual({ outcome: "moved", to: utc("15:10") });
    // At the moved time, no alert push token exists so alert push skips cleanly.
    const [atNewTime] = await nudges.advanceTo(utc("15:10"));
    expect(atNewTime!.body).toEqual({ outcome: "skipped", reason: "no device is registered for pushes" });
    expect(ctx.openrouter.chats).toHaveLength(2);
  });

  it("LUL-109: still runs hard-limit re-plan when only an active liveActivityToken exists for the baby", async () => {
    await napInProgress({ apnsToken: null, activeLiveActivity: true });
    expect(ctx.openrouter.chats).toHaveLength(1);

    ctx.openrouter.script(say("Time to wake him."));
    const [res] = await nudges.advanceTo(utc("15:00"));

    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(res!.body).toEqual({ outcome: "skipped", reason: "no device is registered for pushes" });
    // Alert push is skipped, though Live Activity updates may still sync.
    const alertPushes = nudges.apns.pushes.filter(
      (p) => p.headers["apns-push-type"] !== "liveactivity",
    );
    expect(alertPushes).toEqual([]);
  });

  it("LUL-109: mock-data repro (2-week-old, 4 feeds + 1 nap, no token) spends 0 nudge model calls and writes 0 extra plans", async () => {
    // 2-week-old newborn (born 14 days before 2026-12-08) with no APNs or Live Activity token.
    const session = await ctx.signInReady({ birthDate: "2026-11-24" });
    ctx.setNow(utc("14:00"));
    const nap = event("sleep", at("14:00"), { location: "crib" });
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-1", "nap", at("13:50"), at("14:00"), at("14:15"), "Afternoon nap."),
          row("feed-1", "feed", at("15:30"), at("16:00"), at("16:30"), "Next milk feed.", {
            volumeMl: { min: 60, max: 90 },
          }),
          row("nap-2", "nap", at("16:30"), at("16:45"), at("17:00"), "Late afternoon nap."),
          row("feed-2", "feed", at("18:30"), at("19:00"), at("19:30"), "Evening feed.", {
            volumeMl: { min: 60, max: 90 },
          }),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
          row("feed-3", "feed", at("21:30"), at("22:00"), at("22:30"), "Night feed.", {
            volumeMl: { min: 60, max: 90 },
          }),
        ]),
        gradient("nap-1", {
          canWakeFrom: at("14:45"),
          shouldWakeBy: at("15:00"),
          mustWakeBy: at("15:20"),
          ladder: LADDER,
        }),
        gradient("nap-2", { canWakeFrom: at("17:15") }),
        gradient("bedtime", { idealDown: at("19:05"), mustDownBy: at("19:30") }),
        reply("Newborn nap started at 2:00. Wake by 3:00."),
      ),
    );
    const first = await push(session.token, [
      event("feed_bottle", at("05:00"), { offeredMl: 75, takenMl: 75 }),
      event("feed_bottle", at("08:00"), { offeredMl: 75, takenMl: 75 }),
      event("feed_bottle", at("11:00"), { offeredMl: 75, takenMl: 75 }),
      event("feed_bottle", at("13:45"), { offeredMl: 75, takenMl: 75 }),
      nap,
    ]);
    expect(first.body.update.plan.status).toBe("fresh");
    expect(ctx.openrouter.chats).toHaveLength(1);
    const plansBefore = (await ctx.db.select().from(planTable)).length;
    expect(plansBefore).toBe(1);

    // Advance across all scheduled hard-limit nudges (15:00, 15:20, 19:30).
    ctx.openrouter.respond = () =>
      calls(
        gradient("nap-1", { shouldWakeBy: at("15:00"), mustWakeBy: at("15:20") }),
        reply("Still asleep."),
      );
    const fired = await nudges.advanceTo(utc("20:00"));
    const nudgeModelCalls = ctx.openrouter.chats.length - 1;
    const plansAfter = (await ctx.db.select().from(planTable)).length;

    expect(fired.length).toBeGreaterThanOrEqual(2);
    expect(fired.every((r) => r.body.outcome === "skipped")).toBe(true);
    expect({ nudgeModelCalls, plansAfter }).toEqual({
      nudgeModelCalls: 0,
      plansAfter: plansBefore,
    });
  });
});
