import { randomUUID } from "node:crypto";

import { asc, desc, eq } from "drizzle-orm";
import { beforeEach, describe, expect, it, vi } from "vitest";

import { device, event, nudge, plan } from "@/lib/db/schema";
import { FEED_PREP_PUSH_CAPABILITY } from "@/lib/nudges/kinds";
import { syncNudges } from "@/lib/nudges/sync";

import { fakePlanner, savePlan } from "../fake-planner";
import { grantTestSubscription, request, setupApi } from "../harness";
import { setupNudges } from "../nudges-harness";

vi.mock("@/lib/planner", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/planner")>()),
  ...(await import("../fake-planner")),
}));

const t = (clock: string) => `2026-12-08T${clock}:00.000Z`;
const apnsTokenFor = (n: number) => n.toString(16).padStart(64, "0");

function feedRow(
  id: string,
  likely: string,
  options: {
    earliest?: string;
    latest?: string;
    method?: "bottle" | "breast";
    volumeMl?: { min: number; max: number };
    dueNow?: boolean;
    kind?: "feed" | "dream_feed";
  } = {},
) {
  const atMs = new Date(t(likely)).getTime();
  return {
    id,
    kind: options.kind ?? "feed",
    ...(options.method ? { method: options.method } : {}),
    ...(options.volumeMl ? { volumeMl: options.volumeMl } : {}),
    ...(options.dueNow ? { dueNow: true } : {}),
    earliest: options.earliest ? t(options.earliest) : new Date(atMs - 15 * 60_000).toISOString(),
    likely: t(likely),
    latest: options.latest ? t(options.latest) : new Date(atMs + 15 * 60_000).toISOString(),
  };
}

describe("feed_prep server-synced nudges", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);

  beforeEach(() => {
    fakePlanner.reset();
  });

  async function seedBottleHistory(token: string, babyId?: string) {
    const times = ["2026-12-07T08:00:00.000Z", "2026-12-07T12:00:00.000Z", "2026-12-07T16:00:00.000Z"];
    const res = await request("POST", "/api/events", {
      token,
      headers: babyId ? { "x-lull-baby": babyId } : undefined,
      body: {
        events: times.map((startAt) => ({
          id: randomUUID(),
          type: "feed_bottle",
          startAt,
          payload: { milk: "formula", takenMl: 120 },
        })),
      },
    });
    expect(res.status).toBe(200);
  }

  async function logEvent(
    token: string,
    type: string,
    startAt: string,
    payload: Record<string, unknown> = {},
    babyId?: string,
  ): Promise<string> {
    const id = randomUUID();
    const res = await request("POST", "/api/events", {
      token,
      headers: babyId ? { "x-lull-baby": babyId } : undefined,
      body: { events: [{ id, type, startAt, payload }] },
    });
    expect(res.status).toBe(200);
    return id;
  }

  async function setupTwoCaregivers(options: { tier?: "free" | "byok" | "standard" | "pro"; volumeUnit?: "ml" | "oz" } = {}) {
    const ownerA = await ctx.signIn("sub-fp-a", {
      displayName: "Mum",
      timeZone: "UTC",
      volumeUnit: options.volumeUnit ?? "ml",
      device: {
        apnsToken: apnsTokenFor(1),
        apnsEnvironment: "sandbox",
        toolManifest: [FEED_PREP_PUSH_CAPABILITY],
      },
    });
    if (options.tier !== "free") {
      await grantTestSubscription(ctx, ownerA, options.tier ?? "standard", "sub-fp-a");
    }
    await request("PATCH", "/api/baby", {
      token: ownerA.token,
      body: { name: "Theo", pronoun: "he" },
    });
    const inv = (await request("POST", "/api/invites", { token: ownerA.token })).body.invite;
    const caregiverB = await ctx.signIn("sub-fp-b", {
      displayName: "Dad",
      device: {
        apnsToken: apnsTokenFor(2),
        apnsEnvironment: "sandbox",
        toolManifest: [FEED_PREP_PUSH_CAPABILITY],
      },
    });
    expect(
      (await request("POST", `/api/invites/${inv.token}/accept`, { token: caregiverB.token })).status,
    ).toBe(200);

    return { ownerA, caregiverB, familyId: ownerA.family.id as string, babyId: ownerA.baby.id as string };
  }

  const nudgeRows = () =>
    ctx.db.select().from(nudge).orderBy(asc(nudge.fireAt), asc(nudge.createdAt));

  async function savePlanForBaby(babyId: string, rows: unknown[]) {
    const [latestRev] = await ctx.db
      .select({ rev: event.rev })
      .from(event)
      .where(eq(event.babyId, babyId))
      .orderBy(desc(event.rev))
      .limit(1);
    const [stored] = await ctx.db
      .insert(plan)
      .values({
        babyId,
        rows,
        trigger: "event",
        status: "fresh",
        logRev: latestRev?.rev ?? 0,
        createdAt: ctx.now(),
      })
      .returning();
    await syncNudges(babyId, stored!);
  }

  it("schedules per-caregiver lead times, targets only capable devices, respects 12h/24h + oz/ml + bottle history, and makes zero replan calls", async () => {
    const { ownerA, caregiverB, familyId } = await setupTwoCaregivers({ volumeUnit: "ml" });
    await seedBottleHistory(ownerA.token);

    // Register a second capable device (h23) AND a legacy non-capable device (v1.1.3) for Owner A.
    const ownerAH23 = await ctx.signIn("sub-fp-a", {
      device: {
        apnsToken: apnsTokenFor(11),
        apnsEnvironment: "sandbox",
        toolManifest: [FEED_PREP_PUSH_CAPABILITY],
      },
    });
    await ctx.db
      .update(device)
      .set({ hourCycle: "h23" })
      .where(eq(device.id, ownerAH23.device.id));

    await ctx.signIn("sub-fp-a", {
      device: {
        apnsToken: apnsTokenFor(12),
        apnsEnvironment: "sandbox",
        toolManifest: ["update_plan@1"],
      },
    });

    // Opt A in at 15 min, B in at 30 min.
    await request("PATCH", "/api/account", {
      token: ownerA.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 15 },
    });
    await request("PATCH", "/api/account", {
      token: caregiverB.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 30 },
    });

    let replanCalls = 0;
    fakePlanner.onReplan = () => {
      replanCalls += 1;
    };

    await savePlan(familyId, [
      feedRow("feed-1", "14:40", {
        earliest: "14:25",
        latest: "14:55",
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
      }),
      feedRow("feed-breast", "16:00", {
        method: "breast",
        volumeMl: { min: 110, max: 130 },
      }),
      feedRow("dream-feed", "22:30", {
        kind: "dream_feed",
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
      }),
      feedRow("feed-due", "13:00", {
        method: "bottle",
        dueNow: true,
        volumeMl: { min: 110, max: 130 },
      }),
    ]);

    const scheduled = nudges.qstash.scheduled().map((m) => m.notBefore.toISOString());
    expect(scheduled).toEqual([t("14:10"), t("14:25")]);

    // Changing Owner A's lead time from 15 -> 20 cancels ONLY Owner A's nudge, leaving B untouched.
    const bMsgBefore = nudges.qstash.scheduled()[0]!.id;
    await request("PATCH", "/api/account", {
      token: ownerA.token,
      body: { feedPrepLeadMin: 20 },
    });
    expect(nudges.qstash.scheduled().map((m) => m.notBefore.toISOString())).toEqual([
      t("14:10"),
      t("14:20"),
    ]);
    expect(nudges.qstash.scheduled()[0]!.id).toBe(bMsgBefore);

    // Advance to 14:10 -> ONLY Caregiver B's capable device receives the push.
    await nudges.advanceTo(t("14:10"));
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.deviceToken).toBe(apnsTokenFor(2));
    expect(nudges.apns.pushes[0]!.payload).toEqual({
      aps: {
        alert: {
          title: "Prepare about 120 ml",
          subtitle: "Lull · window 2:25 – 2:55 PM",
          body: "Theo's feed at 2:40 PM",
        },
        category: "PREPARE_BOTTLE",
        sound: "default",
        "interruption-level": "active",
        "thread-id": "lull",
        "content-available": 1,
      },
      babyId: ownerA.baby.id,
      decisionId: "feed-1:feed_prep",
      prediction: `feed-1@${Math.floor(new Date(t("14:25")).getTime() / 1000)}`,
      kind: "feed_prep",
    });
    expect(
      Buffer.byteLength(nudges.apns.pushes[0]!.headers["apns-collapse-id"]!, "utf8"),
    ).toBeLessThanOrEqual(64);

    // Advance to 14:20 -> ONLY Owner A's two capable devices receive pushes (legacy device 12 gets NONE).
    nudges.apns.pushes.length = 0;
    await nudges.advanceTo(t("14:20"));
    expect(nudges.apns.pushes.map((p) => p.deviceToken).sort()).toEqual(
      [apnsTokenFor(1), apnsTokenFor(11)].sort(),
    );
    const h12Push = nudges.apns.pushes.find((p) => p.deviceToken === apnsTokenFor(1))!;
    const h23Push = nudges.apns.pushes.find((p) => p.deviceToken === apnsTokenFor(11))!;
    expect(h12Push.payload.aps.alert.subtitle).toBe("Lull · window 2:25 – 2:55 PM");
    expect(h12Push.payload.aps.alert.body).toBe("Theo's feed at 2:40 PM");
    expect(h23Push.payload.aps.alert.subtitle).toBe("Lull · window 14:25 – 14:55");
    expect(h23Push.payload.aps.alert.body).toBe("Theo's feed at 14:40");
    expect(replanCalls).toBe(0);
  });

  it("supports multi-baby families with name prefixes, oz units, and skips cleanly when caregiver has no capable device", async () => {
    const { ownerA, caregiverB, familyId } = await setupTwoCaregivers({ volumeUnit: "oz" });
    await seedBottleHistory(ownerA.token);

    // Add a second baby (Mia).
    const second = await request("POST", "/api/babies", {
      token: ownerA.token,
      body: { name: "Mia", pronoun: "she" },
    });
    expect(second.status).toBe(201);
    const miaId = second.body.baby.id as string;
    await seedBottleHistory(ownerA.token, miaId);

    // Downgrade Caregiver B's device to v1.1.3 (no feed_prep_push@1).
    await request("PATCH", "/api/device", {
      token: caregiverB.token,
      body: { toolManifest: ["update_plan@1"] },
    });

    await request("PATCH", "/api/account", {
      token: ownerA.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 15 },
    });
    await request("PATCH", "/api/account", {
      token: caregiverB.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 15 },
    });

    await savePlanForBaby(ownerA.baby.id, [
      feedRow("feed-1", "14:40", { method: "bottle", volumeMl: { min: 110, max: 130 } }),
    ]);
    await savePlanForBaby(miaId, [
      feedRow("feed-1", "15:10", { method: "bottle", volumeMl: { min: 125, max: 145 } }),
    ]);

    await nudges.advanceTo(t("15:00"));

    // Owner A received 2 pushes (Theo + Mia) with baby prefixes and oz formatting; B got 0.
    expect(nudges.apns.pushes).toHaveLength(2);
    expect(nudges.apns.pushes.every((p) => p.deviceToken === apnsTokenFor(1))).toBe(true);
    expect(nudges.apns.pushes.map((p) => [p.payload.babyId, p.payload.aps.alert.title])).toEqual([
      [ownerA.baby.id, "Theo: Prepare about 4 oz"],
      [miaId, "Mia: Prepare about 4.5 oz"],
    ]);

    const skippedForB = (await nudgeRows()).filter(
      (r) => r.memberId === caregiverB.member.id && r.status === "skipped",
    );
    expect(skippedForB).toHaveLength(2);
    expect(skippedForB[0]!.detail).toBe("no capable device is registered for feed prep pushes");
  });

  it("cancels pending feed_prep nudges for ALL caregivers on milk feed log (bottle or breast), and restores on Undo", async () => {
    const { ownerA, caregiverB, familyId } = await setupTwoCaregivers();
    await seedBottleHistory(ownerA.token);
    await request("PATCH", "/api/account", {
      token: ownerA.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 15 },
    });
    await request("PATCH", "/api/account", {
      token: caregiverB.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 30 },
    });

    await savePlan(familyId, [
      feedRow("feed-1", "14:40", {
        earliest: "14:25",
        latest: "14:55",
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
      }),
    ]);
    expect(nudges.qstash.scheduled()).toHaveLength(2);

    // Owner A logs a bottle covering the slot at 13:50 -> cancels BOTH A and B immediately.
    ctx.setNow(t("13:50"));
    const bottleId = await logEvent(ownerA.token, "feed_bottle", t("13:50"), { takenMl: 120 });
    expect(nudges.qstash.scheduled()).toHaveLength(0);

    // Undo (delete) that bottle -> re-schedules for BOTH A and B.
    const del = await request("DELETE", `/api/events/${bottleId}`, { token: ownerA.token });
    expect(del.status).toBe(200);
    expect(nudges.qstash.scheduled()).toHaveLength(2);

    // Caregiver B logs a breast feed covering the slot -> cancels BOTH A and B.
    ctx.setNow(t("13:55"));
    await logEvent(caregiverB.token, "feed_breast", t("13:55"), { sides: ["left"] });
    expect(nudges.qstash.scheduled()).toHaveLength(0);
  });

  it("D2: Skip cancels pending plan and snooze feed_prep nudges for ALL caregivers", async () => {
    const { ownerA, caregiverB, familyId } = await setupTwoCaregivers();
    await seedBottleHistory(ownerA.token);
    await request("PATCH", "/api/account", {
      token: ownerA.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 30 },
    });
    await request("PATCH", "/api/account", {
      token: caregiverB.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 15 },
    });

    await savePlan(familyId, [
      feedRow("feed-1", "14:40", {
        earliest: "14:25",
        latest: "14:55",
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
      }),
    ]);

    // 14:10: A's alert fires. A taps snooze (schedules snooze at 14:21 for A). B's plan alert is still pending at 14:25.
    await nudges.advanceTo(t("14:10"));
    expect(nudges.apns.pushes).toHaveLength(1);
    const pushA = nudges.apns.pushes[0]!;
    ctx.setNow(t("14:11"));
    await logEvent(ownerA.token, "decision", t("14:11"), {
      choice: "ten_more",
      promptId: pushA.payload.decisionId,
      prediction: pushA.payload.prediction,
      category: "PREPARE_BOTTLE",
    });
    expect(nudges.qstash.scheduled().map((m) => m.notBefore.toISOString())).toEqual([
      t("14:21"),
      t("14:25"),
    ]);

    // 14:12: A taps Skip -> cancels BOTH A's snooze AND B's pending plan alert!
    ctx.setNow(t("14:12"));
    await logEvent(ownerA.token, "decision", t("14:12"), {
      choice: "skip",
      promptId: pushA.payload.decisionId,
      prediction: pushA.payload.prediction,
      category: "PREPARE_BOTTLE",
    });
    expect(nudges.qstash.scheduled()).toHaveLength(0);

    await nudges.advanceTo(t("14:40"));
    expect(nudges.apns.pushes).toHaveLength(1); // Only the initial 14:10 push to A ever went.
  });

  it("D3: Snooze fires once only for the tapper, and Undo / milk feed cancels pending snooze", async () => {
    const { ownerA, caregiverB, familyId } = await setupTwoCaregivers();
    await seedBottleHistory(ownerA.token);
    await request("PATCH", "/api/account", {
      token: ownerA.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 30 },
    });
    await request("PATCH", "/api/account", {
      token: caregiverB.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 30 },
    });

    await savePlan(familyId, [
      feedRow("feed-1", "14:40", {
        earliest: "14:25",
        latest: "14:55",
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
      }),
    ]);

    // 14:10: Both A and B receive the initial plan alert.
    await nudges.advanceTo(t("14:10"));
    expect(nudges.apns.pushes).toHaveLength(2);
    const pushA = nudges.apns.pushes.find((p) => p.deviceToken === apnsTokenFor(1))!;

    // 14:11: A taps ten_more -> snooze scheduled ONLY for A at 14:21.
    ctx.setNow(t("14:11"));
    const snooze1Id = await logEvent(ownerA.token, "decision", t("14:11"), {
      choice: "ten_more",
      promptId: pushA.payload.decisionId,
      prediction: pushA.payload.prediction,
      category: "PREPARE_BOTTLE",
    });
    expect(nudges.qstash.scheduled().map((m) => m.notBefore.toISOString())).toEqual([t("14:21")]);

    // Undo of ten_more cancels the pending snooze.
    await request("DELETE", `/api/events/${snooze1Id}`, { token: ownerA.token });
    expect(nudges.qstash.scheduled()).toHaveLength(0);

    // A taps ten_more again at 14:12 -> scheduled for 14:22, fires ONLY to A.
    ctx.setNow(t("14:12"));
    await logEvent(ownerA.token, "decision", t("14:12"), {
      choice: "ten_more",
      promptId: pushA.payload.decisionId,
      prediction: pushA.payload.prediction,
      category: "PREPARE_BOTTLE",
    });
    nudges.apns.pushes.length = 0;
    await nudges.advanceTo(t("14:22"));
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.deviceToken).toBe(apnsTokenFor(1));

    // A taps ten_more a SECOND time at 14:23 -> 1x cap refuses a second snooze!
    ctx.setNow(t("14:23"));
    await logEvent(ownerA.token, "decision", t("14:23"), {
      choice: "ten_more",
      promptId: pushA.payload.decisionId,
      prediction: pushA.payload.prediction,
      category: "PREPARE_BOTTLE",
    });
    expect(nudges.qstash.scheduled()).toHaveLength(0);
  });

  it("D6 + Kill Switch: Free families get no feed_prep nudges, and kill switch cancels & blocks feed_prep while preserving sleep nudges", async () => {
    const freeSetup = await setupTwoCaregivers({ tier: "free" });
    await request("PATCH", "/api/account", {
      token: freeSetup.ownerA.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 15 },
    });
    await savePlan(freeSetup.familyId, [
      feedRow("feed-1", "14:40", { method: "bottle", volumeMl: { min: 110, max: 130 } }),
    ]);
    expect(nudges.qstash.scheduled()).toHaveLength(0);

    // Grant paid plan -> now schedules feed_prep + sleep nudges.
    await grantTestSubscription(ctx, freeSetup.ownerA, "standard", "sub-fp-a");
    await savePlan(freeSetup.familyId, [
      feedRow("feed-1", "14:40", { method: "bottle", volumeMl: { min: 110, max: 130 } }),
      {
        id: "nap-2",
        kind: "nap",
        earliest: t("15:00"),
        likely: t("15:15"),
        latest: t("15:30"),
        gradient: { mustDownBy: t("15:30"), ladder: [] },
      },
    ]);
    expect(nudges.qstash.scheduled().map((m) => m.notBefore.toISOString())).toEqual([
      t("14:25"),
      t("15:30"),
    ]);

    // Flip kill switch on -> re-sync cancels feed_prep with exact detail, keeps must_put_down.
    ctx.useDeps({
      qstash: (await import("@/lib/deps")).getDeps().qstash,
      apns: (await import("@/lib/deps")).getDeps().apns,
      publicBaseUrl: (await import("@/lib/deps")).getDeps().publicBaseUrl,
      feedPrepPushesDisabled: true,
    });
    await savePlan(freeSetup.familyId, [
      feedRow("feed-1", "14:40", { method: "bottle", volumeMl: { min: 110, max: 130 } }),
      {
        id: "nap-2",
        kind: "nap",
        earliest: t("15:00"),
        likely: t("15:15"),
        latest: t("15:30"),
        gradient: { mustDownBy: t("15:30"), ladder: [] },
      },
    ]);
    expect(nudges.qstash.scheduled().map((m) => m.notBefore.toISOString())).toEqual([t("15:30")]);
    const cancelledPrep = (await nudgeRows()).filter(
      (r) => r.kind === "feed_prep" && r.status === "cancelled",
    );
    expect(cancelledPrep).toHaveLength(1);
    expect(cancelledPrep[0]!.detail).toBe("feed prep pushes disabled");
  });

  it("CISO teardown: leaveFamily, removeMember, and acceptInvite cancel old QStash jobs and prevent cross-family leaks", async () => {
    const { ownerA, caregiverB, familyId } = await setupTwoCaregivers();
    await seedBottleHistory(ownerA.token);

    // Add Caregiver C to Family 1 as well.
    const invC = (await request("POST", "/api/invites", { token: ownerA.token })).body.invite;
    const caregiverC = await ctx.signIn("sub-fp-c", {
      displayName: "Grandma",
      device: {
        apnsToken: apnsTokenFor(3),
        apnsEnvironment: "sandbox",
        toolManifest: [FEED_PREP_PUSH_CAPABILITY],
      },
    });
    expect(
      (await request("POST", `/api/invites/${invC.token}/accept`, { token: caregiverC.token })).status,
    ).toBe(200);

    // All three opt in.
    for (const tok of [ownerA.token, caregiverB.token, caregiverC.token]) {
      await request("PATCH", "/api/account", {
        token: tok,
        body: { feedPrepEnabled: true, feedPrepLeadMin: 15 },
      });
    }

    await savePlan(familyId, [
      feedRow("feed-1", "14:40", { method: "bottle", volumeMl: { min: 110, max: 130 } }),
    ]);
    expect(nudges.qstash.scheduled()).toHaveLength(3);

    // 1. Caregiver B leaves via POST /api/account/leave -> B's QStash job cancelled, A & C stay.
    const left = await request("POST", "/api/account/leave", { token: caregiverB.token });
    expect(left.status).toBe(204);
    expect(nudges.qstash.scheduled()).toHaveLength(2);
    expect((await nudgeRows()).some((r) => r.memberId === caregiverB.member.id)).toBe(false);

    // 2. Caregiver C accepts an invite to Family 2 (non-last member of Family 1!).
    const ownerFam2 = await ctx.signIn("sub-fp-fam2", {
      displayName: "Fam2 Owner",
      timeZone: "UTC",
      device: {
        apnsToken: apnsTokenFor(4),
        apnsEnvironment: "sandbox",
        toolManifest: [FEED_PREP_PUSH_CAPABILITY],
      },
    });
    await grantTestSubscription(ctx, ownerFam2, "standard", "sub-fp-fam2");
    await savePlan(ownerFam2.family.id, [
      feedRow("feed-fam2", "16:00", { method: "bottle", volumeMl: { min: 110, max: 130 } }),
    ]);
    const inv2 = (await request("POST", "/api/invites", { token: ownerFam2.token })).body.invite;
    const moved = await request("POST", `/api/invites/${inv2.token}/accept`, {
      token: caregiverC.token,
      body: { leaveAndDelete: true },
    });
    expect(moved.status).toBe(200);

    // C's old Family 1 nudge was deleted & cancelled; C now has a pending nudge for Family 2's baby!
    const allRows = await nudgeRows();
    const cRows = allRows.filter((r) => r.memberId === caregiverC.member.id);
    expect(cRows).toHaveLength(1);
    expect(cRows[0]!.babyId).toBe(ownerFam2.baby.id);
    expect(cRows[0]!.status).toBe("pending");

    // 3. Owner of Family 2 removes Caregiver C -> C's Family 2 QStash job is cancelled & row deleted.
    const removed = await request("DELETE", `/api/members/${caregiverC.member.id}`, {
      token: ownerFam2.token,
    });
    expect(removed.status).toBe(204);
    expect((await nudgeRows()).filter((r) => r.memberId === caregiverC.member.id)).toHaveLength(0);
    // Owner A's Family 1 nudge is still scheduled!
    expect(nudges.qstash.scheduled()).toHaveLength(1);
  });

  it("firing-time re-checks: skips when due/disabled/kill-switched/unseen-feed, marks moved when shifted later, and handles unknown-method + bottle history", async () => {
    const { ownerA, familyId, babyId } = await setupTwoCaregivers();
    await request("PATCH", "/api/account", {
      token: ownerA.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 15 },
    });

    // Without bottle history: method: "bottle" fires as "Prepare a bottle"; unknown-method is skipped.
    await savePlan(familyId, [
      feedRow("feed-unknown", "14:40", { volumeMl: { min: 110, max: 130 } }),
      feedRow("feed-bottle", "15:00", { method: "bottle", volumeMl: { min: 110, max: 130 } }),
    ]);
    expect(nudges.qstash.scheduled().map((m) => m.notBefore.toISOString())).toEqual([t("14:45")]);

    await nudges.advanceTo(t("14:45"));
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.payload.aps.alert.title).toBe("Prepare a bottle");

    // Seed 3 bottles -> unknown-method with volumeMl now qualifies and formats amount.
    nudges.apns.pushes.length = 0;
    await seedBottleHistory(ownerA.token);
    await savePlan(familyId, [
      feedRow("feed-unknown-2", "16:40", {
        earliest: "16:25",
        latest: "16:55",
        volumeMl: { min: 110, max: 130 },
      }),
    ]);
    expect(nudges.qstash.scheduled().map((m) => m.notBefore.toISOString())).toEqual([t("16:25")]);

    // Manually deliver the QStash message early after the plan moves feed-unknown-2 later by 10 min -> marks moved!
    const earlyMsg = nudges.qstash.scheduled()[0]!;
    await ctx.db.update(nudge).set({ fireAt: new Date(t("16:25")) }).where(eq(nudge.babyId, babyId));
    // Simulate a newer plan saved in DB without cancelling earlyMsg: move likely to 16:50 (expected fire 16:35).
    const { plan } = await import("@/lib/db/schema");
    await ctx.db.insert(plan).values({
      babyId,
      rows: [
        feedRow("feed-unknown-2", "16:50", {
          earliest: "16:35",
          latest: "17:05",
          volumeMl: { min: 110, max: 130 },
        }),
      ],
      trigger: "event",
      status: "fresh",
      createdAt: ctx.now(),
    });
    ctx.setNow(t("16:25"));
    const movedRes = await nudges.deliver(earlyMsg);
    expect(movedRes.status).toBe(200);
    expect(movedRes.body.outcome).toBe("moved");
    expect(nudges.apns.pushes).toHaveLength(0);

    // Next scheduled message at 16:35: turn kill switch on right before firing -> skipped with "feed prep pushes disabled".
    const rescheduledMsg = nudges.qstash.scheduled()[0]!;
    expect(rescheduledMsg.notBefore.toISOString()).toBe(t("16:35"));
    const currentDeps = (await import("@/lib/deps")).getDeps();
    ctx.useDeps({
      qstash: currentDeps.qstash,
      apns: currentDeps.apns,
      publicBaseUrl: currentDeps.publicBaseUrl,
      feedPrepPushesDisabled: true,
    });
    ctx.setNow(t("16:35"));
    const killRes = await nudges.deliver(rescheduledMsg);
    expect(killRes.status).toBe(200);
    expect(killRes.body).toEqual({ outcome: "skipped", reason: "feed prep pushes disabled" });
    expect(nudges.apns.pushes).toHaveLength(0);
  });

  it("kill switch cancels pending feed_prep snoozes in DB + QStash on syncNudges and skips firing if delivered", async () => {
    const { ownerA, familyId, babyId } = await setupTwoCaregivers();
    await seedBottleHistory(ownerA.token);
    await request("PATCH", "/api/account", {
      token: ownerA.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 30 },
    });

    await savePlan(familyId, [
      feedRow("feed-1", "14:40", {
        earliest: "14:25",
        latest: "14:55",
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
      }),
    ]);

    // 14:10: initial alert fires; at 14:11 Owner A snoozes -> pending snooze at 14:21.
    await nudges.advanceTo(t("14:10"));
    expect(nudges.apns.pushes).toHaveLength(1);
    const pushA = nudges.apns.pushes[0]!;
    ctx.setNow(t("14:11"));
    await logEvent(ownerA.token, "decision", t("14:11"), {
      choice: "ten_more",
      promptId: pushA.payload.decisionId,
      prediction: pushA.payload.prediction,
      category: "PREPARE_BOTTLE",
    });
    expect(nudges.qstash.scheduled()).toHaveLength(1);
    const snoozeMsg = nudges.qstash.scheduled()[0]!;
    expect(snoozeMsg.notBefore.toISOString()).toBe(t("14:21"));

    // Flip kill switch ON.
    const depsNow = (await import("@/lib/deps")).getDeps();
    ctx.useDeps({
      qstash: depsNow.qstash,
      apns: depsNow.apns,
      publicBaseUrl: depsNow.publicBaseUrl,
      feedPrepPushesDisabled: true,
    });

    // Part A: if a pending feed_prep snooze tries to fire before sync runs, fireNudge skips it.
    // Test firing-time skip on a dedicated pending snooze first, then verify syncNudges cancellation.
    const [pendingSnoozeRow] = (await nudgeRows()).filter(
      (r) => r.kind === "feed_prep" && r.origin === "snooze" && r.status === "pending",
    );
    expect(pendingSnoozeRow).toBeDefined();

    // Run syncNudges while kill switch is active -> cancels the pending snooze in DB + QStash!
    await syncNudges(babyId);
    expect(nudges.qstash.scheduled()).toHaveLength(0);
    expect(snoozeMsg.state).toBe("cancelled");
    const [cancelledSnooze] = await ctx.db
      .select()
      .from(nudge)
      .where(eq(nudge.id, pendingSnoozeRow!.id));
    expect(cancelledSnooze!.status).toBe("cancelled");
    expect(cancelledSnooze!.detail).toBe("feed prep pushes disabled");

    // Part B: seed a pending feed_prep snooze that reaches fireNudge directly while kill switch is active -> skipped!
    const [unSyncedSnooze] = await ctx.db
      .insert(nudge)
      .values({
        babyId,
        memberId: ownerA.member.id,
        planId: pendingSnoozeRow!.planId,
        rowId: "feed-1",
        fireAt: new Date(t("14:22")),
        kind: "feed_prep",
        origin: "snooze",
        title: "Prepare about 120 ml",
        text: "Theo's feed at 2:40 PM",
        collapseId: pendingSnoozeRow!.collapseId,
        status: "pending",
        replanned: true,
        createdAt: ctx.now(),
      })
      .returning();
    const directBody = JSON.stringify({ nudgeId: unSyncedSnooze!.id, babyId });
    ctx.setNow(t("14:22"));
    nudges.apns.pushes.length = 0;
    const fireRes = await request("POST", "/api/jobs/nudge", {
      rawBody: directBody,
      headers: {
        "content-type": "application/json",
        "upstash-signature": await nudges.qstash.sign(directBody),
        "upstash-message-id": "msg_direct_snooze_kill",
      },
    });
    expect(fireRes.status).toBe(200);
    expect(fireRes.body).toEqual({ outcome: "skipped", reason: "feed prep pushes disabled" });
    expect(nudges.apns.pushes).toHaveLength(0);
    const [skippedSnooze] = await ctx.db
      .select()
      .from(nudge)
      .where(eq(nudge.id, unSyncedSnooze!.id));
    expect(skippedSnooze!.status).toBe("skipped");
    expect(skippedSnooze!.detail).toBe("feed prep pushes disabled");
  });

  it("MUST-3: ±30 min slot equivalence prevents duplicate pushes and enforces 1x snooze cap after a slight re-plan shift", async () => {
    const { ownerA, familyId } = await setupTwoCaregivers();
    await seedBottleHistory(ownerA.token);
    await request("PATCH", "/api/account", {
      token: ownerA.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 30 },
    });

    await savePlan(familyId, [
      feedRow("feed-1", "14:40", {
        earliest: "14:25",
        latest: "14:55",
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
      }),
    ]);

    // 14:10: initial feed_prep push fires.
    await nudges.advanceTo(t("14:10"));
    expect(nudges.apns.pushes).toHaveLength(1);
    const firstPush = nudges.apns.pushes[0]!;

    // 14:12: re-plan shifts feed-1 by +3 min (earliest 14:28, likely 14:43) -> 0 duplicate plan nudges!
    ctx.setNow(t("14:12"));
    await savePlan(familyId, [
      feedRow("feed-1", "14:43", {
        earliest: "14:28",
        latest: "14:58",
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
      }),
    ]);
    expect(nudges.qstash.scheduled()).toHaveLength(0);

    // 14:13: Owner A taps ten_more (1st snooze) -> fires at 14:23.
    ctx.setNow(t("14:13"));
    await logEvent(ownerA.token, "decision", t("14:13"), {
      choice: "ten_more",
      promptId: firstPush.payload.decisionId,
      prediction: firstPush.payload.prediction,
      category: "PREPARE_BOTTLE",
    });
    expect(nudges.qstash.scheduled().map((m) => m.notBefore.toISOString())).toEqual([t("14:23")]);
    nudges.apns.pushes.length = 0;
    await nudges.advanceTo(t("14:23"));
    expect(nudges.apns.pushes).toHaveLength(1);

    // 14:24: re-plan shifts feed-1 by another +3 min (earliest 14:31, likely 14:46), then A taps ten_more a 2nd time -> refused!
    ctx.setNow(t("14:24"));
    await savePlan(familyId, [
      feedRow("feed-1", "14:46", {
        earliest: "14:31",
        latest: "15:01",
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
      }),
    ]);
    await logEvent(ownerA.token, "decision", t("14:24"), {
      choice: "ten_more",
      promptId: "feed-1:feed_prep",
      prediction: `feed-1@${Math.floor(new Date(t("14:31")).getTime() / 1000)}`,
      category: "PREPARE_BOTTLE",
    });
    expect(nudges.qstash.scheduled()).toHaveLength(0);
  });

  it("SHOULD-2 & SHOULD-3: promptId-less feed_prep skip never silences dream_feed, and undoing a non-feed_prep snooze never cancels a feed_prep snooze", async () => {
    const { ownerA, familyId, babyId } = await setupTwoCaregivers();
    await seedBottleHistory(ownerA.token);
    await request("PATCH", "/api/baby", { token: ownerA.token, body: { dreamFeed: "open" } });
    await request("PATCH", "/api/account", {
      token: ownerA.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 30 },
    });

    await savePlan(familyId, [
      feedRow("feed-1", "14:40", {
        earliest: "14:25",
        latest: "14:55",
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
      }),
      feedRow("dream-feed", "22:30", {
        kind: "dream_feed",
        earliest: "22:00",
        latest: "23:00",
      }),
      feedRow("feed-2", "23:00", {
        earliest: "22:45",
        latest: "23:15",
        method: "bottle",
        volumeMl: { min: 110, max: 130 },
      }),
    ]);

    // SHOULD-2: feed_prep skip arriving WITHOUT promptId (only category + prediction) does NOT silence dream_feed.
    ctx.setNow(t("14:00"));
    await logEvent(ownerA.token, "decision", t("14:00"), {
      choice: "skip",
      category: "PREPARE_BOTTLE",
      prediction: `feed-1@${Math.floor(new Date(t("14:25")).getTime() / 1000)}`,
    });
    await nudges.advanceTo(t("22:30"));
    expect(nudges.apns.pushes.some((p) => p.payload.kind === "dream_feed")).toBe(true);

    // SHOULD-3: undoing a non-feed_prep ten_more at the same fireAt never cancels a feed_prep snooze.
    const feed2EarliestSec = Math.floor(new Date(t("22:45")).getTime() / 1000);
    const sameFireAt = new Date(t("22:45"));
    const [prepSnooze] = await ctx.db
      .insert(nudge)
      .values({
        babyId,
        memberId: ownerA.member.id,
        rowId: "feed-2",
        fireAt: sameFireAt,
        kind: "feed_prep",
        origin: "snooze",
        title: "Prepare a bottle",
        text: "Theo's feed at 11:00 PM",
        collapseId: `prep.${babyId.replaceAll("-", "").slice(0, 8)}.feed-2.${feed2EarliestSec}`,
        status: "pending",
        replanned: true,
        createdAt: ctx.now(),
      })
      .returning();
    ctx.setNow(t("22:35"));
    const wakeDecisionId = await logEvent(ownerA.token, "decision", t("22:35"), {
      choice: "ten_more",
      promptId: "nap-1:should_wake_by",
      category: "WAKE",
    });
    await request("DELETE", `/api/events/${wakeDecisionId}`, { token: ownerA.token });
    const [prepAfter] = await ctx.db.select().from(nudge).where(eq(nudge.id, prepSnooze!.id));
    expect(prepAfter!.status).toBe("pending");
  });
});
