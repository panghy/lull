import { randomUUID } from "node:crypto";

import { describe, expect, it } from "vitest";

import type { Db } from "@/lib/db/client";
import {
  appleNotificationLog,
  chatMessage,
  entitlementOverride,
  event,
  familySubscription,
  importJob,
  liveActivityJob,
  liveActivityToken,
  llmCall,
  modelPrice,
  nudge,
  plan,
  plannerState,
  productEvent,
  profileFact,
  question,
} from "@/lib/db/schema";

import { countRows, GLOBAL_TABLES, request, setupApi } from "../harness";

interface Session {
  token: string;
  family: { id: string };
  member: { id: string };
  device: { id: string };
  baby: { id: string };
}

/** Puts at least one row in every family-owned table, through the API where one exists. */
async function fillEveryTable(db: Db, session: Session): Promise<void> {
  await request("PATCH", "/api/baby", {
    token: session.token,
    body: { name: "Milo", birthDate: "2026-09-01" },
  });
  await request("PATCH", "/api/device", {
    token: session.token,
    body: { apnsToken: randomUUID().replaceAll("-", "").repeat(2) },
  });
  const pushed = await request("POST", "/api/events", {
    token: session.token,
    body: {
      events: [
        { id: randomUUID(), type: "sleep", startAt: "2026-12-08T09:00:00Z" },
        {
          id: randomUUID(),
          type: "diaper",
          startAt: "2026-12-08T10:00:00Z",
          payload: { kind: "wet" },
        },
      ],
    },
  });
  expect(pushed.status).toBe(200);

  const babyId = session.baby.id;
  const familyId = session.family.id;
  const memberId = session.member.id;

  const [job] = await db
    .insert(importJob)
    .values({ familyId, fileHash: "abc", status: "committed" })
    .returning();
  await db.insert(event).values({
    id: randomUUID(),
    babyId,
    type: "note",
    startAt: new Date("2026-12-01T10:00:00Z"),
    payload: { text: "imported" },
    source: "import",
    importJobId: job!.id,
    updatedAt: new Date("2026-12-08T12:00:00Z"),
    rev: 0,
  });
  await db
    .insert(profileFact)
    .values({ babyId, key: "target_bedtime", value: "19:15", source: "user" });
  const [storedPlan] = await db
    .insert(plan)
    .values({ babyId, rows: [], trigger: "event", status: "fresh" })
    .returning();
  await db.insert(nudge).values({
    babyId,
    planId: storedPlan!.id,
    fireAt: new Date("2026-12-08T15:00:00Z"),
    kind: "must_wake",
    text: "Wake him now",
    status: "pending",
  });
  await db.insert(question).values({
    babyId,
    questions: [{ text: "Is he still hungry?", options: ["Yes", "No"] }],
    askedAt: new Date("2026-12-08T12:00:00Z"),
    expiresAt: new Date("2026-12-08T12:15:00Z"),
    status: "done",
    answeredBy: memberId,
  });
  await db
    .insert(chatMessage)
    .values({ babyId, memberId, kind: "parent", visible: true, content: "hello" });
  await db.insert(llmCall).values({ familyId, memberId, purpose: "plan", model: "test/model" });
  await db.insert(plannerState).values({ babyId, statusLine: "Next nap around 1:40." });
  await db.insert(liveActivityToken).values({
    deviceId: session.device.id,
    babyId,
    activityId: `act-${babyId}`,
    pushToken: "ab".repeat(32),
    apnsEnvironment: "production",
  });
  await db.insert(liveActivityJob).values({
    babyId,
    kind: "put_down_soon",
    planRowId: "nap-1",
    fireAt: new Date("2026-12-08T14:00:00Z"),
    status: "pending",
  });
  await request("POST", "/api/invites", { token: session.token });
}

describe("DELETE /api/account", () => {
  const ctx = setupApi();

  it("removes every row of the caller's family and leaves other families alone", async () => {
    await ctx.db.insert(modelPrice).values({ modelId: "test/model", fetchedAt: ctx.now() });
    await ctx.db.insert(appleNotificationLog).values({
      notificationUuid: "acct-test-uuid-1",
      notificationType: "TEST",
      environment: "production",
    });
    await ctx.db.insert(productEvent).values({
      anonId: "3f1c2a4b-8d7e-4f60-9a1b-2c3d4e5f6a7b",
      eventName: "onboarding_started",
      properties: { step: "baby" },
    });
    const keep = await ctx.signIn("sub-keep");
    await ctx.db.insert(entitlementOverride).values({
      familyId: keep.family.id,
      tier: "pro",
      reason: "founder",
    });
    await ctx.db.insert(familySubscription).values({
      originalTransactionId: "acct-test-orig-1",
      familyId: keep.family.id,
      subscriberMemberId: keep.member.id,
      subscriberAppleSub: "sub-keep",
      productId: "baby.lull.sub.standard.monthly",
      tier: "standard",
      status: "active",
      environment: "production",
    });
    await fillEveryTable(ctx.db, keep);
    const withOneFamily = await countRows(ctx.db);
    // The check below is only as strong as the seeding: every table must hold a row.
    expect(Object.entries(withOneFamily).filter(([, n]) => n === 0)).toEqual([]);

    const leave = await ctx.signIn("sub-leave");
    const secondDevice = await ctx.signIn("sub-leave");
    await fillEveryTable(ctx.db, leave);
    const withTwoFamilies = await countRows(ctx.db);
    for (const [table, n] of Object.entries(withTwoFamilies)) {
      if (!GLOBAL_TABLES.includes(table)) expect(n, table).toBeGreaterThan(withOneFamily[table]!);
    }

    const res = await request("DELETE", "/api/account", { token: leave.token });

    expect(res.status).toBe(204);
    expect(res.body).toBeNull();
    expect(await countRows(ctx.db)).toEqual(withOneFamily);
    expect((await request("GET", "/api/sync", { token: keep.token })).status).toBe(200);
    for (const token of [leave.token, secondDevice.token]) {
      expect((await request("GET", "/api/sync", { token })).status).toBe(401);
    }
  });

  it("starts the same Apple account from nothing when it signs in again", async () => {
    const before = await ctx.signIn("sub-leave");
    await fillEveryTable(ctx.db, before);
    await request("DELETE", "/api/account", { token: before.token });

    const after = await ctx.signIn("sub-leave");

    expect(after.created).toBe(true);
    expect(after.family.id).not.toBe(before.family.id);
    expect(after.baby).toMatchObject({ name: null, birthDate: null });
    const sync = await request("GET", "/api/sync", { token: after.token });
    expect(sync.body).toMatchObject({ events: [], cursor: "0" });
  });

  it("lets the freed event ids be used again", async () => {
    const before = await ctx.signIn("sub-leave");
    const nap = { id: randomUUID(), type: "sleep", startAt: "2026-12-08T09:00:00Z" };
    await request("POST", "/api/events", { token: before.token, body: { events: [nap] } });
    await request("DELETE", "/api/account", { token: before.token });

    const after = await ctx.signIn("sub-leave");
    const res = await request("POST", "/api/events", {
      token: after.token,
      body: { events: [nap] },
    });

    expect(res.body.results[0].status).toBe("created");
  });
});
