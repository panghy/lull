import { randomUUID } from "node:crypto";

import { describe, expect, it } from "vitest";

import { plan as planTable } from "@/lib/db/schema";
import { emitPlanSaved } from "@/lib/planner/hooks";
import type { PlanRow, SavedPlan } from "@/lib/planner/types";

import { grantTestSubscription, request, setupApi } from "../harness";
import { setupNudges } from "../nudges-harness";
import { calls } from "../openrouter-mock";
import { at, event, plan as planTool, reply, row as planRow, utc } from "../planner-helpers";

const TOKEN_A = "aa".repeat(32);
const TOKEN_B = "bb".repeat(32);

describe("multi-baby alert nudges and silent sync pushes", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);

  async function twoPhonesReady() {
    const phoneA = await ctx.signInReady({ sub: "multi-push-sub" });
    await ctx.runDeferred();
    await request("PATCH", "/api/device", {
      token: phoneA.token,
      body: { apnsToken: TOKEN_A },
    });
    const phoneB = await ctx.signIn("multi-push-sub", {
      device: { apnsToken: TOKEN_B },
    });
    return {
      familyId: phoneA.family.id as string,
      miloId: phoneA.baby.id as string,
      phoneA,
      phoneB,
    };
  }

  async function savePlanFor(
    familyId: string,
    babyId: string,
    rows: Record<string, unknown>[],
  ): Promise<SavedPlan> {
    const [inserted] = await ctx.db
      .insert(planTable)
      .values({
        babyId,
        rows,
        status: "fresh",
        trigger: "manual",
        model: "test-model",
        reasoning: "medium",
        dayStart: ctx.now(),
        createdAt: ctx.now(),
      })
      .returning();
    const saved: SavedPlan = {
      id: inserted!.id,
      seq: inserted!.seq,
      familyId,
      babyId,
      rows: rows as unknown as PlanRow[],
      status: "fresh",
      note: null,
      trigger: "manual",
      dayStart: ctx.now(),
      logRev: inserted!.logRev,
      prompts: [],
      createdAt: inserted!.createdAt,
    };
    await emitPlanSaved({ plan: saved, previousPlanId: null, reason: { kind: "manual" } });
    return saved;
  }

  it("keeps single-baby titles unchanged, prefixes 2+-baby alert titles with baby name + babyId, uses distinct collapse ids, and no-ops deleted-baby QStash jobs", async () => {
    const { familyId, miloId, phoneA } = await twoPhonesReady();
    await request("PATCH", `/api/babies/${miloId}`, {
      token: phoneA.token,
      body: { dreamFeed: "open" },
    });
    ctx.setNow(utc("12:00"));

    // 1) Single-baby family: alert title keeps single-baby copy, payload includes babyId,
    //    and the scheduled QStash message carries babyId.
    await savePlanFor(familyId, miloId, [
      {
        id: "nap-2",
        kind: "nap",
        earliest: at("12:45"),
        likely: at("12:55"),
        latest: at("13:05"),
        gradient: { mustDownBy: at("13:00") },
      },
    ]);
    await ctx.runDeferred();
    nudges.apns.pushes.length = 0;

    expect(nudges.qstash.messages).toHaveLength(1);
    const firstJobBody = JSON.parse(nudges.qstash.messages[0]!.body) as Record<string, unknown>;
    expect(firstJobBody.babyId).toBe(miloId);

    ctx.openrouter.script(
      calls(
        planTool([planRow("nap-2", "nap", at("12:45"), at("12:55"), at("13:00"), "Nap time.")]),
        reply("Time for Milo's nap."),
      ),
    );
    await nudges.advanceTo(at("13:00"));
    const singleAlert = nudges.apns.pushes.find((p) => p.headers["apns-push-type"] === "alert")!;
    expect(singleAlert.payload.aps.alert.title).toBe("Put Milo down now");
    expect(singleAlert.payload.babyId).toBe(miloId);

    // 2) Add a second baby (Mia) -> both babies get prefixed titles, distinct babyId, and
    //    distinct apns-collapse-id (<= 64 bytes).
    const addMia = await request("POST", "/api/babies", {
      token: phoneA.token,
      body: {
        name: "Mia",
        pronoun: "she",
        birthDate: "2026-10-01",
        feedingTypes: ["breast"],
        dreamFeed: "open",
      },
    });
    expect(addMia.status).toBe(201);
    const miaId = addMia.body.baby.id as string;
    await ctx.runDeferred();
    nudges.apns.pushes.length = 0;

    // Schedule dream_feed (no replanFirst) for both Milo and Mia at 21:00, and must_put_down for Mia at 15:00.
    await savePlanFor(familyId, miloId, [
      { id: "df-milo", kind: "dream_feed", likely: at("21:00") },
    ]);
    await savePlanFor(familyId, miaId, [
      {
        id: "nap-mia",
        kind: "nap",
        earliest: at("14:45"),
        likely: at("14:55"),
        latest: at("15:05"),
        gradient: { mustDownBy: at("15:00") },
      },
      { id: "df-mia", kind: "dream_feed", likely: at("21:00") },
    ]);
    await ctx.runDeferred();
    nudges.apns.pushes.length = 0;

    // Fire Mia's 15:00 must_put_down: hard-limit replan runs for Mia (not Milo).
    ctx.openrouter.script(
      calls(
        planTool([
          planRow("nap-mia", "nap", at("14:45"), at("14:55"), at("15:00"), "Mia nap."),
          planRow("df-mia", "dream_feed", at("20:45"), at("21:00"), at("21:15"), "Mia dream feed."),
        ]),
        reply("Put Mia down."),
      ),
    );
    await nudges.advanceTo(at("15:00"));
    expect(ctx.openrouter.chats.at(-1)!.context.baby.name).toBe("Mia");

    const miaPutDown = nudges.apns.pushes.find((p) => p.headers["apns-push-type"] === "alert")!;
    expect(miaPutDown.payload.aps.alert.title).toBe("Mia: Put her down now");
    expect(miaPutDown.payload.babyId).toBe(miaId);
    expect(miaPutDown.headers["apns-collapse-id"]!.length).toBeLessThanOrEqual(64);

    // Fire 21:00 dream_feed for both babies: distinct collapse ids and distinct prefixes.
    nudges.apns.pushes.length = 0;
    await nudges.advanceTo(at("21:00"));
    const alerts = nudges.apns.pushes.filter((p) => p.headers["apns-push-type"] === "alert");
    const byBaby = new Map(alerts.map((p) => [p.payload.babyId, p]));
    expect(byBaby.get(miloId)!.payload.aps.alert.title).toBe("Milo: Dream feed");
    expect(byBaby.get(miaId)!.payload.aps.alert.title).toBe("Mia: Dream feed");
    expect(byBaby.get(miloId)!.headers["apns-collapse-id"]).not.toBe(
      byBaby.get(miaId)!.headers["apns-collapse-id"],
    );

    // 3) Schedule a nudge for Mia, delete Mia, then deliver that stale QStash callback manually ->
    //    answers 200 { outcome: "ignored" } with 0 alert pushes.
    await savePlanFor(familyId, miaId, [
      { id: "df-mia-2", kind: "dream_feed", likely: at("22:30") },
    ]);
    const staleJob = nudges.qstash.messages.at(-1)!;
    const staleBody = JSON.parse(staleJob.body) as { nudgeId: string; babyId: string };
    expect(staleBody.babyId).toBe(miaId);

    const del = await request("DELETE", `/api/babies/${miaId}`, { token: phoneA.token });
    expect(del.status).toBe(204);
    await ctx.runDeferred();
    nudges.apns.pushes.length = 0;

    const jobRes = await request("POST", "/api/jobs/nudge", {
      headers: { "upstash-signature": await nudges.qstash.sign(staleJob.body) },
      body: staleBody,
    });
    expect(jobRes.status).toBe(200);
    expect(jobRes.body).toEqual({ outcome: "ignored" });
    expect(nudges.apns.pushes.filter((p) => p.headers["apns-push-type"] === "alert")).toEqual([]);
  });

  it("numbers unnamed or overlong-name babies as Baby, Baby 2, Baby 3 in creation order", async () => {
    const session = await ctx.signIn("unnamed-family-sub");
    await grantTestSubscription(ctx, session, "byok", "unnamed-family-sub");
    await request("PATCH", "/api/device", {
      token: session.token,
      body: { apnsToken: TOKEN_A },
    });
    ctx.setNow(utc("12:00"));
    const familyId = session.family.id as string;
    const firstId = session.baby.id as string; // unnamed
    await request("PATCH", `/api/babies/${firstId}`, {
      token: session.token,
      body: { dreamFeed: "open" },
    });

    // Add a named baby (Milo), a second unnamed baby, and a baby with a >20-char name.
    await ctx.advance(1_000);
    const miloRes = await request("POST", "/api/babies", {
      token: session.token,
      body: { name: "Milo", pronoun: "he", birthDate: "2026-08-01", dreamFeed: "open" },
    });
    await ctx.advance(1_000);
    const secondUnnamedRes = await request("POST", "/api/babies", {
      token: session.token,
      body: { pronoun: "she", birthDate: "2026-09-01", dreamFeed: "open" },
    });
    await ctx.advance(1_000);
    const longNameRes = await request("POST", "/api/babies", {
      token: session.token,
      body: {
        name: "Maximilian-Alexander Jr",
        pronoun: "he",
        birthDate: "2026-10-01",
        dreamFeed: "open",
      },
    });

    const miloId = miloRes.body.baby.id as string;
    const secondUnnamedId = secondUnnamedRes.body.baby.id as string;
    const longNameId = longNameRes.body.baby.id as string;

    for (const babyId of [firstId, miloId, secondUnnamedId, longNameId]) {
      await savePlanFor(familyId, babyId, [
        { id: `df-${babyId.slice(0, 6)}`, kind: "dream_feed", likely: at("21:00") },
      ]);
    }
    await nudges.advanceTo(at("21:00"));

    const alerts = nudges.apns.pushes.filter((p) => p.headers["apns-push-type"] === "alert");
    const titlesByBaby = new Map(alerts.map((p) => [p.payload.babyId, p.payload.aps.alert.title]));
    expect(titlesByBaby.get(firstId)).toBe("Baby: Dream feed");
    expect(titlesByBaby.get(miloId)).toBe("Milo: Dream feed");
    expect(titlesByBaby.get(secondUnnamedId)).toBe("Baby 2: Dream feed");
    expect(titlesByBaby.get(longNameId)).toBe("Baby 3: Dream feed");
  });

  it("sends babiesChanged sync pushes on add/edit/remove (skipping idempotent no-ops) and coalesces babyIds across babies", async () => {
    const { miloId, phoneA } = await twoPhonesReady();
    ctx.setNow(utc("12:00"));

    // 1) POST /api/babies sends babiesChanged: true + babyIds: [miaId] to phone B only.
    const clientBabyId = randomUUID();
    const added = await request("POST", "/api/babies", {
      token: phoneA.token,
      headers: { "X-Lull-Device": TOKEN_A },
      body: { id: clientBabyId, name: "Mia", pronoun: "she", birthDate: "2026-10-01" },
    });
    expect(added.status).toBe(201);
    const miaId = added.body.baby.id as string;
    await ctx.runDeferred();
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.deviceToken).toBe(TOKEN_B);
    expect(nudges.apns.pushes[0]!.payload).toEqual({
      aps: { "content-available": 1 },
      kind: "sync",
      babyIds: [miaId],
      babiesChanged: true,
    });

    // Idempotent retry (200) sends no push.
    await ctx.advance(10_000);
    const retried = await request("POST", "/api/babies", {
      token: phoneA.token,
      body: { id: clientBabyId, name: "Mia", pronoun: "she", birthDate: "2026-10-01" },
    });
    expect(retried.status).toBe(200);
    await ctx.runDeferred();
    expect(nudges.apns.pushes).toHaveLength(1);

    // 2) Coalescing across babies within the 5 s window:
    //    t = 0 s: event for Milo -> leading push with babyIds: [miloId] (no babiesChanged).
    //    t = 1 s: event for Mia -> suppressed.
    //    t = 2 s: PATCH /api/babies/:miaId -> suppressed, sets babiesChanged: true.
    //    t = 5 s: single trailing push carries babyIds: [miaId] and babiesChanged: true;
    //             if Milo also changed at t = 3 s, trailing carries both [miaId, miloId].
    await ctx.advance(10_000);
    nudges.apns.pushes.length = 0;

    ctx.openrouter.script(
      calls(planTool([planRow("nap-1", "nap", at("13:00"), at("13:15"), at("13:30"), "Milo.")]), reply("Ok.")),
      calls(planTool([planRow("nap-2", "nap", at("13:00"), at("13:15"), at("13:30"), "Mia.")]), reply("Ok.")),
    );
    await request("POST", "/api/events", {
      token: phoneA.token,
      headers: { "X-Lull-Baby": miloId },
      body: { events: [event("diaper", at("12:00"), { kind: "wet" })] },
    });
    await ctx.runDeferred();
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.payload).toEqual({
      aps: { "content-available": 1 },
      kind: "sync",
      babyIds: [miloId],
    });

    await ctx.advance(1_000);
    await request("POST", "/api/events", {
      token: phoneA.token,
      headers: { "X-Lull-Baby": miaId },
      body: { events: [event("diaper", at("12:00"), { kind: "wet" })] },
    });
    await ctx.runDeferred();

    await ctx.advance(1_000);
    const patched = await request("PATCH", `/api/babies/${miaId}`, {
      token: phoneA.token,
      body: { name: "Mia Rose" },
    });
    expect(patched.status).toBe(200);
    await ctx.runDeferred();
    expect(nudges.apns.pushes).toHaveLength(1);

    // At window end (t = 5 s), one trailing push carries BOTH babyIds (Milo from plan save + Mia from event & edit)
    // and babiesChanged: true.
    await ctx.advance(3_000);
    expect(nudges.apns.pushes).toHaveLength(2);
    const trailingPayload = nudges.apns.pushes[1]!.payload as {
      aps: Record<string, unknown>;
      kind: string;
      babyIds: string[];
      babiesChanged?: boolean;
    };
    expect(trailingPayload.kind).toBe("sync");
    expect(trailingPayload.babiesChanged).toBe(true);
    expect([...trailingPayload.babyIds].sort()).toEqual([miaId, miloId].sort());

    // 3) PATCH /api/baby sends babiesChanged: true + babyIds: [miloId].
    await ctx.advance(10_000);
    nudges.apns.pushes.length = 0;
    const patchLegacy = await request("PATCH", "/api/baby", {
      token: phoneA.token,
      headers: { "X-Lull-Baby": miloId },
      body: { name: "Milo Jr" },
    });
    expect(patchLegacy.status).toBe(200);
    await ctx.runDeferred();
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.payload).toEqual({
      aps: { "content-available": 1 },
      kind: "sync",
      babyIds: [miloId],
      babiesChanged: true,
    });

    // 4) DELETE /api/babies/:id sends babiesChanged: true + babyIds: [miaId]; repeat 204 sends no push.
    await ctx.advance(10_000);
    nudges.apns.pushes.length = 0;
    const removed = await request("DELETE", `/api/babies/${miaId}`, { token: phoneA.token });
    expect(removed.status).toBe(204);
    await ctx.runDeferred();
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.payload).toEqual({
      aps: { "content-available": 1 },
      kind: "sync",
      babyIds: [miaId],
      babiesChanged: true,
    });

    await ctx.advance(10_000);
    const removedAgain = await request("DELETE", `/api/babies/${miaId}`, { token: phoneA.token });
    expect(removedAgain.status).toBe(204);
    await ctx.runDeferred();
    expect(nudges.apns.pushes).toHaveLength(1);
  });
});
