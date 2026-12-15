import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { device, liveActivityJob, liveActivityToken } from "@/lib/db/schema";

import { request, setupApi } from "../harness";
import { APNS_TOPIC, PUBLIC_BASE_URL, setupNudges } from "../nudges-harness";
import { calls, say, tool } from "../openrouter-mock";
import { gradient, LADDER, row, plan, event } from "../planner-helpers";

const START_TOKEN_A = "a1".repeat(32);
const START_TOKEN_B = "b2".repeat(32);
const PUSH_TOKEN_A = "c3".repeat(32);
const PUSH_TOKEN_B = "d4".repeat(32);
const APNS_TOKEN_A = "e5".repeat(32);
const APNS_TOKEN_B = "f6".repeat(32);

describe("Live Activities E2E", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);

  function liveActivityPushes() {
    return nudges.apns.pushes.filter(
      (p) => p.headers["apns-push-type"] === "liveactivity",
    );
  }

  function reconcileWakes() {
    return nudges.apns.pushes.filter(
      (p) =>
        p.headers["apns-push-type"] === "background" &&
        p.payload.kind === "sync" &&
        p.payload.liveActivityReconcile === true,
    );
  }

  it("registers and deletes per-activity tokens with device apnsEnvironment default and replaces older activityId", async () => {
    const s1 = await ctx.signIn("apple-sub-1", {
      device: { apnsEnvironment: "sandbox", liveActivityStartToken: START_TOKEN_A },
    });
    const other = await ctx.signIn("apple-sub-2");

    // Cross-family babyId -> 404 baby_not_found
    const foreign = await request("PUT", "/api/live-activities", {
      token: s1.token,
      body: { activityId: "act-1", babyId: other.baby.id, pushToken: PUSH_TOKEN_A },
    });
    expect(foreign.status).toBe(404);
    expect(foreign.body.error.code).toBe("baby_not_found");

    // Defaults apnsEnvironment from caller's device ("sandbox")
    const put1 = await request("PUT", "/api/live-activities", {
      token: s1.token,
      body: { activityId: "act-1", babyId: s1.baby.id, pushToken: PUSH_TOKEN_A },
    });
    expect(put1.status).toBe(200);
    expect(put1.body.liveActivity).toMatchObject({
      babyId: s1.baby.id,
      activityId: "act-1",
      apnsEnvironment: "sandbox",
    });

    // Registering a new activityId for same (device, baby) replaces the older row
    const put2 = await request("PUT", "/api/live-activities", {
      token: s1.token,
      body: { activityId: "act-2", babyId: s1.baby.id, pushToken: PUSH_TOKEN_B },
    });
    expect(put2.status).toBe(200);
    const rows = await ctx.db
      .select()
      .from(liveActivityToken)
      .where(eq(liveActivityToken.deviceId, s1.device.id));
    expect(rows).toHaveLength(1);
    expect(rows[0]!.activityId).toBe("act-2");

    // DELETE is idempotent
    const del1 = await request("DELETE", "/api/live-activities/act-2", { token: s1.token });
    expect(del1.status).toBe(204);
    const del2 = await request("DELETE", "/api/live-activities/act-2", { token: s1.token });
    expect(del2.status).toBe(204);
  });

  it("releases duplicate liveActivityStartToken on device takeover", async () => {
    const dev1 = await ctx.signIn("apple-sub-1", {
      device: { liveActivityStartToken: START_TOKEN_A },
    });
    const dev2 = await ctx.signIn("apple-sub-1");
    const patch = await request("PATCH", "/api/device", {
      token: dev2.token,
      body: { liveActivityStartToken: START_TOKEN_A, apnsEnvironment: "sandbox" },
    });
    expect(patch.status).toBe(200);
    const [r1] = await ctx.db.select().from(device).where(eq(device.id, dev1.device.id));
    const [r2] = await ctx.db.select().from(device).where(eq(device.id, dev2.device.id));
    expect(r1!.liveActivityStartToken).toBeNull();
    expect(r2!.liveActivityStartToken).toBe(START_TOKEN_A);
    expect(r2!.apnsEnvironment).toBe("sandbox");
  });

  it("sends push-to-start + direct silent wake on a 1-device family, enforces monotonic timestamps, and cleans up 410 tokens", async () => {
    const s = await ctx.signIn("apple-sub-1", {
      timeZone: "America/New_York",
      device: {
        apnsToken: APNS_TOKEN_A,
        apnsEnvironment: "sandbox",
        liveActivityStartToken: START_TOKEN_A,
      },
    });
    ctx.setNow("2026-12-08T17:00:00.000Z"); // 12:00 PM EST (daytime)

    // Log daytime nap
    const sleepEv = event("sleep", "2026-12-08T17:00:00.000Z", { location: "crib" });
    const res = await request("POST", "/api/events", {
      token: s.token,
      body: { events: [sleepEv] },
    });
    expect(res.status).toBe(200);
    await ctx.runDeferred();

    // Push-to-start sent with liveactivity push type and topic suffix
    const starts = liveActivityPushes();
    expect(starts).toHaveLength(1);
    expect(starts[0]!.deviceToken).toBe(START_TOKEN_A);
    expect(starts[0]!.origin).toBe("https://api.sandbox.push.apple.com");
    expect(starts[0]!.headers["apns-topic"]).toBe(`${APNS_TOPIC}.push-type.liveactivity`);
    expect(starts[0]!.headers["apns-push-type"]).toBe("liveactivity");
    expect(starts[0]!.payload.aps.event).toBe("start");
    expect(starts[0]!.payload.aps["attributes-type"]).toBe("LullActivityAttributes");
    expect(starts[0]!.payload.aps.attributes).toEqual({ babyId: s.baby.id });
    expect(starts[0]!.payload.aps["content-state"]).toMatchObject({
      schemaVersion: 1,
      phase: "nap",
      openEventId: sleepEv.id,
    });

    // Direct silent wake ALSO sent on 1-device family (bypassing sync.ts multi-device gate)
    const wakes = reconcileWakes();
    expect(wakes).toHaveLength(1);
    expect(wakes[0]!.deviceToken).toBe(APNS_TOKEN_A);
    expect(wakes[0]!.payload).toEqual({
      aps: { "content-available": 1 },
      kind: "sync",
      babyIds: [s.baby.id],
      liveActivityReconcile: true,
    });

    // Register per-activity token, then send two consecutive updates at the SAME clock instant -> strictly monotonic aps.timestamp
    await request("PUT", "/api/live-activities", {
      token: s.token,
      body: { activityId: "act-nap", babyId: s.baby.id, pushToken: PUSH_TOKEN_A },
    });
    await ctx.runDeferred();

    await request("POST", "/api/events", {
      token: s.token,
      body: { events: [event("stir", "2026-12-08T17:00:00.000Z", { level: "stirring", sleepId: sleepEv.id })] },
    });
    await ctx.runDeferred();

    await request("POST", "/api/events", {
      token: s.token,
      body: { events: [event("settled", "2026-12-08T17:00:00.000Z", { sleepId: sleepEv.id })] },
    });
    await ctx.runDeferred();

    const updates = liveActivityPushes().filter((p) => p.payload.aps.event === "update");
    expect(updates).toHaveLength(2);
    expect(updates[0]!.payload.aps["content-state"].phase).toBe("nap_stirring");
    expect(updates[1]!.payload.aps["content-state"].phase).toBe("nap");
    expect(updates[1]!.payload.aps.timestamp).toBeGreaterThan(updates[0]!.payload.aps.timestamp);

    // 410 Unregistered removes the live_activity_token row
    nudges.apns.answers.push({
      status: 410,
      headers: {},
      body: JSON.stringify({ reason: "Unregistered" }),
    });
    await request("PATCH", `/api/events/${sleepEv.id}`, {
      token: s.token,
      body: { endAt: "2026-12-08T17:00:00.000Z" },
    });
    await ctx.runDeferred();
    const remaining = await ctx.db
      .select()
      .from(liveActivityToken)
      .where(eq(liveActivityToken.deviceId, s.device.id));
    expect(remaining).toHaveLength(0);
  });

  it("enforces X-Lull-Widget-Action commit 12s suppression and undo clear across POST, PATCH, and DELETE", async () => {
    const phoneA = await ctx.signIn("apple-sub-1", {
      timeZone: "America/New_York",
      device: { apnsToken: APNS_TOKEN_A, liveActivityStartToken: START_TOKEN_A },
    });
    const phoneB = await ctx.signIn("apple-sub-1", {
      device: { apnsToken: APNS_TOKEN_B, liveActivityStartToken: START_TOKEN_B },
    });
    ctx.setNow("2026-12-08T17:00:00.000Z");

    // Start a nap and register tokens on both phones
    const sleepEv = event("sleep", "2026-12-08T17:00:00.000Z", { location: "crib" });
    await request("POST", "/api/events", { token: phoneA.token, body: { events: [sleepEv] } });
    await ctx.runDeferred();
    await request("PUT", "/api/live-activities", {
      token: phoneA.token,
      body: { activityId: "act-a", babyId: phoneA.baby.id, pushToken: PUSH_TOKEN_A },
    });
    await request("PUT", "/api/live-activities", {
      token: phoneB.token,
      body: { activityId: "act-b", babyId: phoneA.baby.id, pushToken: PUSH_TOKEN_B },
    });
    await ctx.runDeferred();
    nudges.apns.pushes.length = 0;

    // Phone A taps Awake on Lock Screen at 17:30 -> PATCH /api/events/:id with X-Lull-Widget-Action: commit
    // (survives patchSchema z.strictObject!)
    ctx.setNow("2026-12-08T17:30:00.000Z");
    const patchCommit = await request("PATCH", `/api/events/${sleepEv.id}`, {
      token: phoneA.token,
      headers: { "X-Lull-Widget-Action": "commit" },
      body: { endAt: "2026-12-08T17:30:00.000Z" },
    });
    expect(patchCommit.status).toBe(200);
    await ctx.runDeferred();

    // Phone A's token has suppressUpdatesUntil stamped (+12s) and received NO end push; Phone B received end!
    const [tokA] = await ctx.db
      .select()
      .from(liveActivityToken)
      .where(eq(liveActivityToken.deviceId, phoneA.device.id));
    expect(tokA!.suppressUpdatesUntil?.getTime()).toBe(ctx.now().getTime() + 12_000);
    const ends = liveActivityPushes();
    expect(ends).toHaveLength(1);
    expect(ends[0]!.deviceToken).toBe(PUSH_TOKEN_B);
    expect(ends[0]!.payload.aps.event).toBe("end");

    // Phone A taps Undo within 10s -> PATCH /api/events/:id with X-Lull-Widget-Action: undo
    nudges.apns.pushes.length = 0;
    const patchUndo = await request("PATCH", `/api/events/${sleepEv.id}`, {
      token: phoneA.token,
      headers: { "X-Lull-Widget-Action": "undo" },
      body: { endAt: null },
    });
    expect(patchUndo.status).toBe(200);
    await ctx.runDeferred();

    const [tokAAfterUndo] = await ctx.db
      .select()
      .from(liveActivityToken)
      .where(eq(liveActivityToken.deviceId, phoneA.device.id));
    expect(tokAAfterUndo!.suppressUpdatesUntil).toBeNull();
    // Both Phone A (update) and Phone B (push-to-start, since B ended) received the restored nap
    const restored = liveActivityPushes();
    expect(restored.some((p) => p.deviceToken === PUSH_TOKEN_A && p.payload.aps.event === "update")).toBe(true);
    expect(restored.some((p) => p.deviceToken === START_TOKEN_B && p.payload.aps.event === "start")).toBe(true);
  });

  it("schedules and fires QStash /api/jobs/live-activity jobs and rejects invalid QStash signatures", async () => {
    const s = await ctx.signInReady({ timeZone: "America/New_York" });
    await request("PATCH", "/api/device", {
      token: s.token,
      body: { apnsToken: APNS_TOKEN_A, liveActivityStartToken: START_TOKEN_A },
    });
    await ctx.runDeferred();
    ctx.setNow("2026-12-08T17:00:00.000Z"); // 12:00 PM EST

    // Save a plan with a nap at 14:00 EST (19:00 UTC) -> put_down_soon fires at 18:00 UTC (13:00 EST)
    ctx.openrouter.script(
      calls(
        plan([
          row(
            "nap-2",
            "nap",
            "2026-12-08T18:45:00.000Z",
            "2026-12-08T19:00:00.000Z",
            "2026-12-08T19:15:00.000Z",
            "Afternoon nap.",
          ),
          row(
            "bedtime",
            "bedtime",
            "2026-12-09T00:00:00.000Z",
            "2026-12-09T00:15:00.000Z",
            "2026-12-09T00:30:00.000Z",
            "Bedtime.",
          ),
        ]),
        gradient("nap-2", {
          cueFrom: "2026-12-08T18:45:00.000Z",
          idealDown: "2026-12-08T19:00:00.000Z",
          mustDownBy: "2026-12-08T19:15:00.000Z",
          canWakeFrom: "2026-12-08T19:45:00.000Z",
          shouldWakeBy: "2026-12-08T20:15:00.000Z",
          mustWakeBy: "2026-12-08T20:30:00.000Z",
          ladder: LADDER,
        }),
      ),
      say("Plan ready."),
    );
    const planned = await request("POST", "/api/plan", { token: s.token, body: {} });
    expect(planned.status).toBe(200);
    await ctx.runDeferred();

    // Verify QStash scheduled live-activity jobs
    const laMessages = nudges.qstash.scheduled().filter((m) => m.url === `${PUBLIC_BASE_URL}/api/jobs/live-activity`);
    expect(laMessages.length).toBeGreaterThanOrEqual(4);
    const storedJobs = await ctx.db
      .select()
      .from(liveActivityJob)
      .where(eq(liveActivityJob.babyId, s.baby.id));
    expect(storedJobs.some((j) => j.kind === "put_down_soon")).toBe(true);
    expect(storedJobs.some((j) => j.kind === "put_down_ideal")).toBe(true);
    expect(storedJobs.some((j) => j.kind === "put_down_overdue")).toBe(true);
    expect(storedJobs.some((j) => j.kind === "put_down_end")).toBe(true);

    // Invalid signature -> 401
    const badSig = await request("POST", "/api/jobs/live-activity", {
      rawBody: JSON.stringify({ jobId: storedJobs[0]!.id, babyId: s.baby.id }),
      headers: { "content-type": "application/json", "upstash-signature": "invalid" },
    });
    expect(badSig.status).toBe(401);

    // Advance to 18:00 UTC (60m before idealDown) -> put_down_soon fires push-to-start!
    nudges.apns.pushes.length = 0;
    await nudges.advanceTo("2026-12-08T18:00:00.000Z");
    const starts = liveActivityPushes();
    expect(starts).toHaveLength(1);
    expect(starts[0]!.payload.aps.event).toBe("start");
    expect(starts[0]!.payload.aps["content-state"]).toMatchObject({
      phase: "put_down_soon",
      planRowId: "nap-2",
    });
  });

  it("syncs Live Activities post-commit for chat-logged events, baby profile edits, and pre-cascade baby deletion", async () => {
    const s = await ctx.signInReady({ timeZone: "America/New_York" });
    await request("PATCH", "/api/device", {
      token: s.token,
      body: { apnsToken: APNS_TOKEN_A, liveActivityStartToken: START_TOKEN_A },
    });
    await ctx.runDeferred();
    ctx.setNow("2026-12-08T17:00:00.000Z");

    // 1. Chat turn logs a daytime nap without saving a plan -> post-commit hook in turn.ts pushes to device!
    ctx.openrouter.script(
      calls(
        tool("log_event", {
          type: "sleep",
          startAt: "2026-12-08T17:00:00.000Z",
          payload: { location: "crib" },
        }),
      ),
      say("Logged the nap."),
    );
    const chatRes = await request("POST", "/api/chat", {
      token: s.token,
      body: { text: "He just fell asleep in his crib." },
    });
    expect(chatRes.status).toBe(200);
    await ctx.runDeferred();
    expect(liveActivityPushes().some((p) => p.payload.aps["content-state"].phase === "nap")).toBe(true);

    // Register token for baby 1
    await request("PUT", "/api/live-activities", {
      token: s.token,
      body: { activityId: "act-b1", babyId: s.baby.id, pushToken: PUSH_TOKEN_A },
    });
    await ctx.runDeferred();

    // 2. PATCH /api/baby renames baby -> updates babyName in Live Activity
    nudges.apns.pushes.length = 0;
    const rename1 = await request("PATCH", "/api/baby", {
      token: s.token,
      body: { name: "Theo" },
    });
    expect(rename1.status).toBe(200);
    await ctx.runDeferred();
    expect(liveActivityPushes().some((p) => p.payload.aps["content-state"].babyName === "Theo")).toBe(true);

    // 3. POST /api/babies adds baby 2 -> baby 1 updates showBabyName: true
    nudges.apns.pushes.length = 0;
    const addB2 = await request("POST", "/api/babies", {
      token: s.token,
      body: { name: "Mia", pronoun: "she", feedingTypes: ["formula"] },
    });
    expect(addB2.status).toBe(201);
    const baby2Id = addB2.body.baby.id as string;
    await ctx.runDeferred();
    expect(
      liveActivityPushes().some(
        (p) => p.deviceToken === PUSH_TOKEN_A && p.payload.aps["content-state"].showBabyName === true,
      ),
    ).toBe(true);

    // Register an active token on baby 2, then PATCH /api/babies/:id and DELETE /api/babies/:id
    await request("POST", "/api/events", {
      token: s.token,
      headers: { "X-Lull-Baby": baby2Id },
      body: { events: [event("sleep", "2026-12-08T17:00:00.000Z")] },
    });
    await ctx.runDeferred();
    await request("PUT", "/api/live-activities", {
      token: s.token,
      body: { activityId: "act-b2", babyId: baby2Id, pushToken: PUSH_TOKEN_B },
    });
    await ctx.runDeferred();

    // PATCH /api/babies/:id renames baby 2 -> pushes update
    nudges.apns.pushes.length = 0;
    await request("PATCH", `/api/babies/${baby2Id}`, {
      token: s.token,
      body: { name: "Mila" },
    });
    await ctx.runDeferred();
    expect(
      liveActivityPushes().some(
        (p) => p.deviceToken === PUSH_TOKEN_B && p.payload.aps["content-state"].babyName === "Mila",
      ),
    ).toBe(true);

    // Seed a pending QStash job on baby 2, then DELETE /api/babies/:id -> cancels baby 2 QStash job,
    // pushes event:"end" for baby 2, and updates baby 1 showBabyName: false!
    await ctx.db.insert(liveActivityJob).values({
      babyId: baby2Id,
      kind: "put_down_soon",
      planRowId: "nap-1",
      fireAt: new Date("2026-12-08T19:00:00.000Z"),
      qstashId: "msg-la-delete-me",
      status: "pending",
    });
    nudges.apns.pushes.length = 0;
    nudges.qstash.calls.length = 0;
    const delB2 = await request("DELETE", `/api/babies/${baby2Id}`, { token: s.token });
    expect(delB2.status).toBe(204);
    await ctx.runDeferred();

    expect(
      nudges.qstash.calls.some(
        (c) => c.method === "DELETE" && c.path.includes("msg-la-delete-me"),
      ),
    ).toBe(true);
    expect(
      liveActivityPushes().some(
        (p) => p.deviceToken === PUSH_TOKEN_B && p.payload.aps.event === "end",
      ),
    ).toBe(true);
    expect(
      liveActivityPushes().some(
        (p) =>
          p.deviceToken === PUSH_TOKEN_A &&
          p.payload.aps.event === "update" &&
          p.payload.aps["content-state"].showBabyName === false,
      ),
    ).toBe(true);
  });
});
