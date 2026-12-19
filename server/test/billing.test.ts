import { VerificationStatus } from "@apple/app-store-server-library";
import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { StoreKitVerificationError } from "@/lib/billing/apple-verifier";
import {
  listCompOverrides,
  parseCompArgs,
  revokeCompOverride,
  setCompOverride,
} from "@/lib/billing/comp";
import { appAccountTokenForAppleSub } from "@/lib/billing/products";
import {
  appleNotificationLog,
  baby,
  entitlementOverride,
  family,
  familySubscription,
  member,
  nudge,
} from "@/lib/db/schema";
import type { QStashClient } from "@/lib/qstash";

import { request, setupApi } from "./harness";

describe("billing API (/api/billing/sync, /api/billing/status, /api/webhooks/apple)", () => {
  const ctx = setupApi();

  function fakeQStash() {
    const cancelled: string[] = [];
    const client: QStashClient = {
      async publish() {
        return "msg-1";
      },
      async cancel(messageId) {
        cancelled.push(messageId);
      },
      async verify() {
        return true;
      },
    };
    return { client, cancelled };
  }

  it("GET /api/billing/status returns free for a new family with a deterministic appAccountToken", async () => {
    const session = await ctx.signIn("apple-sub-free");
    const res = await request("GET", "/api/billing/status", { token: session.token });
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({
      tier: "free",
      source: "free",
      status: "free",
      isPayer: false,
      isComplimentary: false,
      showBillingGraceBanner: false,
      showTransitionGraceBanner: false,
      pendingByokKeyNeeded: false,
      byokKeyNeeded: false,
      steppedDown: false,
      appAccountToken: appAccountTokenForAppleSub("apple-sub-free"),
    });
  });

  it("POST /api/billing/sync requires both signedTransactionInfo and signedRenewalInfo and verifies them", async () => {
    const session = await ctx.signIn("apple-sub-sync-1");

    // Missing signedRenewalInfo
    const missing = await request("POST", "/api/billing/sync", {
      token: session.token,
      body: { signedTransactionInfo: "tx-only" },
    });
    expect(missing.status).toBe(400);

    // Invalid signature
    const bad = await request("POST", "/api/billing/sync", {
      token: session.token,
      body: { signedTransactionInfo: "bogus-tx", signedRenewalInfo: "bogus-rn" },
    });
    expect(bad.status).toBe(401);
    expect(bad.body.error.code).toBe("invalid_billing_signature");

    // Valid 7-day Standard trial
    const token = appAccountTokenForAppleSub("apple-sub-sync-1");
    const txJws = ctx.storeKit.signTransaction({
      originalTransactionId: "orig-100",
      transactionId: "tx-100",
      productId: "baby.lull.sub.standard.monthly",
      environment: "production",
      inAppOwnershipType: "PURCHASED",
      appAccountToken: token,
      expiresDate: new Date("2026-12-15T12:00:00.000Z"),
      offerType: 1,
    });
    const rnJws = ctx.storeKit.signRenewalInfo({
      originalTransactionId: "orig-100",
      autoRenewProductId: "baby.lull.sub.standard.monthly",
      autoRenewStatus: 1,
      environment: "production",
    });

    const ok = await request("POST", "/api/billing/sync", {
      token: session.token,
      body: { signedTransactionInfo: txJws, signedRenewalInfo: rnJws },
    });
    expect(ok.status).toBe(200);
    expect(ok.body).toMatchObject({
      tier: "standard",
      source: "subscription",
      status: "trial",
      cadence: "monthly",
      productId: "baby.lull.sub.standard.monthly",
      autoRenewProductId: "baby.lull.sub.standard.monthly",
      isPayer: true,
      environment: "production",
    });
  });

  it("POST /api/billing/sync rejects FAMILY_SHARED, unknown SKUs, mismatched renewal info, and non-owners", async () => {
    const owner = await ctx.signIn("apple-sub-owner");

    // FAMILY_SHARED rejected
    const sharedTx = ctx.storeKit.signTransaction({
      originalTransactionId: "orig-fs",
      productId: "baby.lull.sub.standard.monthly",
      inAppOwnershipType: "FAMILY_SHARED",
      expiresDate: new Date("2027-01-08T12:00:00.000Z"),
    });
    const sharedRn = ctx.storeKit.signRenewalInfo({
      originalTransactionId: "orig-fs",
      autoRenewProductId: "baby.lull.sub.standard.monthly",
    });
    const fsRes = await request("POST", "/api/billing/sync", {
      token: owner.token,
      body: { signedTransactionInfo: sharedTx, signedRenewalInfo: sharedRn },
    });
    expect(fsRes.status).toBe(403);
    expect(fsRes.body.error.code).toBe("family_sharing_not_supported");

    // Unknown SKU rejected
    const unknownTx = ctx.storeKit.signTransaction({
      originalTransactionId: "orig-unk",
      productId: "baby.lull.sub.enterprise.monthly",
      expiresDate: new Date("2027-01-08T12:00:00.000Z"),
    });
    const unknownRn = ctx.storeKit.signRenewalInfo({ originalTransactionId: "orig-unk" });
    const unkRes = await request("POST", "/api/billing/sync", {
      token: owner.token,
      body: { signedTransactionInfo: unknownTx, signedRenewalInfo: unknownRn },
    });
    expect(unkRes.status).toBe(400);
    expect(unkRes.body.error.code).toBe("unknown_product");

    // Mismatched originalTransactionId rejected
    const txA = ctx.storeKit.signTransaction({
      originalTransactionId: "orig-A",
      productId: "baby.lull.sub.byok.monthly",
      expiresDate: new Date("2027-01-08T12:00:00.000Z"),
    });
    const rnB = ctx.storeKit.signRenewalInfo({ originalTransactionId: "orig-B" });
    const misRes = await request("POST", "/api/billing/sync", {
      token: owner.token,
      body: { signedTransactionInfo: txA, signedRenewalInfo: rnB },
    });
    expect(misRes.status).toBe(400);
    expect(misRes.body.error.code).toBe("billing_mismatch");

    // Non-owner caregiver rejected
    const inv = await request("POST", "/api/invites", { token: owner.token });
    expect(inv.status).toBe(201);
    const cg = await ctx.signIn("apple-sub-cg");
    const acc = await request("POST", `/api/invites/${inv.body.invite.token}/accept`, {
      token: cg.token,
    });
    expect(acc.status).toBe(200);
    const cgTx = ctx.storeKit.signTransaction({
      originalTransactionId: "orig-cg",
      productId: "baby.lull.sub.standard.monthly",
      expiresDate: new Date("2027-01-08T12:00:00.000Z"),
    });
    const cgRn = ctx.storeKit.signRenewalInfo({ originalTransactionId: "orig-cg" });
    const cgRes = await request("POST", "/api/billing/sync", {
      token: cg.token,
      body: { signedTransactionInfo: cgTx, signedRenewalInfo: cgRn },
    });
    expect(cgRes.status).toBe(403);
    expect(cgRes.body.error.code).toBe("owner_required");
  });

  it("enforces 1-family attachment: Restore Purchases re-attaches only for the original subscriber and grants 7-day grace to the old family", async () => {
    const payer = await ctx.signIn("apple-sub-payer");
    const inv = await request("POST", "/api/invites", { token: payer.token });
    expect(inv.status).toBe(201);
    const partner = await ctx.signIn("apple-sub-partner");
    const acc = await request("POST", `/api/invites/${inv.body.invite.token}/accept`, {
      token: partner.token,
    });
    expect(acc.status).toBe(200);

    const payerToken = appAccountTokenForAppleSub("apple-sub-payer");
    const txJws = ctx.storeKit.signTransaction({
      originalTransactionId: "orig-move-1",
      productId: "baby.lull.sub.pro.annual",
      appAccountToken: payerToken,
      expiresDate: new Date("2027-12-08T12:00:00.000Z"),
    });
    const rnJws = ctx.storeKit.signRenewalInfo({
      originalTransactionId: "orig-move-1",
      autoRenewProductId: "baby.lull.sub.pro.annual",
    });

    const first = await request("POST", "/api/billing/sync", {
      token: payer.token,
      body: { signedTransactionInfo: txJws, signedRenewalInfo: rnJws },
    });
    expect(first.status).toBe(200);
    expect(first.body.tier).toBe("pro");

    // Stranger in a different family cannot hijack the transaction
    const stranger = await ctx.signIn("apple-sub-stranger");
    const hijack = await request("POST", "/api/billing/sync", {
      token: stranger.token,
      body: { signedTransactionInfo: txJws, signedRenewalInfo: rnJws },
    });
    expect(hijack.status).toBe(403);
    expect(hijack.body.error.code).toBe("subscription_owned_by_another_account");

    // Payer promotes partner, leaves old family (hard-deleting payer's member row), and signs in fresh
    const promote = await request("POST", `/api/members/${partner.member.id}/owner`, {
      token: payer.token,
    });
    expect(promote.status).toBe(200);
    const leave = await request("POST", "/api/account/leave", { token: payer.token });
    expect(leave.status).toBe(204);

    const payerNew = await ctx.signIn("apple-sub-payer");
    expect(payerNew.family.id).not.toBe(payer.family.id);

    // Payer restores purchases onto their new family
    const restored = await request("POST", "/api/billing/sync", {
      token: payerNew.token,
      body: { signedTransactionInfo: txJws, signedRenewalInfo: rnJws },
    });
    expect(restored.status).toBe(200);
    expect(restored.body.tier).toBe("pro");
    expect(restored.body.isPayer).toBe(true);

    // Old family lost the subscription row and received 7-day transition_grace_until
    const [oldFam] = await ctx.db
      .select()
      .from(family)
      .where(eq(family.id, payer.family.id));
    expect(oldFam!.transitionGraceUntil?.toISOString()).toBe("2026-12-15T12:00:00.000Z");

    const oldStatus = await request("GET", "/api/billing/status", { token: partner.token });
    expect(oldStatus.status).toBe(200);
    expect(oldStatus.body.source).toBe("transition_grace");
    expect(oldStatus.body.showTransitionGraceBanner).toBe(true);
  });

  it("POST /api/webhooks/apple handles ASSN v2 lifecycle idempotently and cancels QStash nudges on lapse", async () => {
    const qstash = fakeQStash();
    ctx.useDeps({ qstash: qstash.client });

    const session = await ctx.signIn("apple-sub-wh");
    const txJws = ctx.storeKit.signTransaction({
      originalTransactionId: "orig-wh-1",
      productId: "baby.lull.sub.standard.monthly",
      appAccountToken: appAccountTokenForAppleSub("apple-sub-wh"),
      expiresDate: new Date("2027-01-08T12:00:00.000Z"),
      offerType: 1,
    });
    const rnJws = ctx.storeKit.signRenewalInfo({
      originalTransactionId: "orig-wh-1",
      autoRenewProductId: "baby.lull.sub.standard.monthly",
    });
    await request("POST", "/api/billing/sync", {
      token: session.token,
      body: { signedTransactionInfo: txJws, signedRenewalInfo: rnJws },
    });

    // Seed a pending nudge for this family's baby
    const [b] = await ctx.db.select().from(baby).where(eq(baby.familyId, session.family.id));
    await ctx.db.insert(nudge).values({
      babyId: b!.id,
      fireAt: new Date("2026-12-08T15:00:00.000Z"),
      kind: "must_put_down",
      title: "Put down",
      text: "Time for nap",
      qstashId: "qs-msg-99",
      status: "pending",
    });

    // 1. DID_FAIL_TO_RENEW with GRACE_PERIOD
    const failPayload = ctx.storeKit.signNotification({
      notificationUUID: "uuid-fail-1",
      notificationType: "DID_FAIL_TO_RENEW",
      subtype: "GRACE_PERIOD",
      signedTransactionInfo: ctx.storeKit.signTransaction({
        originalTransactionId: "orig-wh-1",
        productId: "baby.lull.sub.standard.monthly",
        expiresDate: new Date("2026-12-08T11:00:00.000Z"),
      }),
      signedRenewalInfo: ctx.storeKit.signRenewalInfo({
        originalTransactionId: "orig-wh-1",
        autoRenewProductId: "baby.lull.sub.standard.monthly",
        gracePeriodExpiresDate: new Date("2026-12-24T12:00:00.000Z"),
        isInBillingRetryPeriod: true,
      }),
    });
    const r1 = await request("POST", "/api/webhooks/apple", {
      body: { signedPayload: failPayload },
    });
    expect(r1.status).toBe(200);
    const st1 = await request("GET", "/api/billing/status", { token: session.token });
    expect(st1.body.status).toBe("grace_period");
    expect(st1.body.showBillingGraceBanner).toBe(true);
    expect(qstash.cancelled).toEqual([]);

    // Duplicate delivery of uuid-fail-1 is idempotent
    const r1Dup = await request("POST", "/api/webhooks/apple", {
      body: { signedPayload: failPayload },
    });
    expect(r1Dup.status).toBe(200);
    expect(r1Dup.body.duplicate).toBe(true);

    // 2. DID_CHANGE_RENEWAL_PREF → pending downgrade to BYOK
    const prefPayload = ctx.storeKit.signNotification({
      notificationUUID: "uuid-pref-1",
      notificationType: "DID_CHANGE_RENEWAL_PREF",
      subtype: "DOWNGRADE",
      signedTransactionInfo: ctx.storeKit.signTransaction({
        originalTransactionId: "orig-wh-1",
        productId: "baby.lull.sub.standard.monthly",
        expiresDate: new Date("2027-01-08T12:00:00.000Z"),
      }),
      signedRenewalInfo: ctx.storeKit.signRenewalInfo({
        originalTransactionId: "orig-wh-1",
        autoRenewProductId: "baby.lull.sub.byok.monthly",
        autoRenewStatus: 1,
      }),
    });
    expect(
      (await request("POST", "/api/webhooks/apple", { body: { signedPayload: prefPayload } }))
        .status,
    ).toBe(200);
    const st2 = await request("GET", "/api/billing/status", { token: session.token });
    expect(st2.body.autoRenewProductId).toBe("baby.lull.sub.byok.monthly");
    expect(st2.body.pendingByokKeyNeeded).toBe(true);

    // 3. EXPIRED cancels pending QStash nudges and moves family to free
    const expPayload = ctx.storeKit.signNotification({
      notificationUUID: "uuid-exp-1",
      notificationType: "EXPIRED",
      signedTransactionInfo: ctx.storeKit.signTransaction({
        originalTransactionId: "orig-wh-1",
        productId: "baby.lull.sub.standard.monthly",
        expiresDate: new Date("2026-12-08T11:00:00.000Z"),
      }),
      signedRenewalInfo: ctx.storeKit.signRenewalInfo({
        originalTransactionId: "orig-wh-1",
        autoRenewStatus: 0,
      }),
    });
    expect(
      (await request("POST", "/api/webhooks/apple", { body: { signedPayload: expPayload } }))
        .status,
    ).toBe(200);

    const st3 = await request("GET", "/api/billing/status", { token: session.token });
    expect(st3.body.tier).toBe("free");
    expect(qstash.cancelled).toEqual(["qs-msg-99"]);

    const [cancelledNudge] = await ctx.db.select().from(nudge).where(eq(nudge.babyId, b!.id));
    expect(cancelledNudge!.status).toBe("cancelled");

    // 4. Logged in apple_notification_log
    const logs = await ctx.db.select().from(appleNotificationLog);
    expect(logs.map((l) => l.notificationUuid).sort()).toEqual([
      "uuid-exp-1",
      "uuid-fail-1",
      "uuid-pref-1",
    ]);
  });

  it("POST /api/webhooks/apple handles REFUND/REVOKE, ignores FAMILY_SHARED, and preserves nudges when an override is active", async () => {
    const qstash = fakeQStash();
    ctx.useDeps({ qstash: qstash.client });

    const session = await ctx.signIn("apple-sub-founder");
    await ctx.db.insert(entitlementOverride).values({
      familyId: session.family.id,
      tier: "pro",
      reason: "founder",
      note: "Founder",
    });
    const txJws = ctx.storeKit.signTransaction({
      originalTransactionId: "orig-fnd-1",
      productId: "baby.lull.sub.standard.monthly",
      expiresDate: new Date("2027-01-08T12:00:00.000Z"),
    });
    const rnJws = ctx.storeKit.signRenewalInfo({ originalTransactionId: "orig-fnd-1" });
    await request("POST", "/api/billing/sync", {
      token: session.token,
      body: { signedTransactionInfo: txJws, signedRenewalInfo: rnJws },
    });

    const [b] = await ctx.db.select().from(baby).where(eq(baby.familyId, session.family.id));
    await ctx.db.insert(nudge).values({
      babyId: b!.id,
      fireAt: new Date("2026-12-08T15:00:00.000Z"),
      kind: "must_put_down",
      title: "Put down",
      text: "Time for nap",
      qstashId: "qs-keep-1",
      status: "pending",
    });

    const refundPayload = ctx.storeKit.signNotification({
      notificationUUID: "uuid-refund-1",
      notificationType: "REFUND",
      signedTransactionInfo: ctx.storeKit.signTransaction({
        originalTransactionId: "orig-fnd-1",
        productId: "baby.lull.sub.standard.monthly",
        revocationDate: new Date("2026-12-08T12:00:00.000Z"),
      }),
    });
    expect(
      (await request("POST", "/api/webhooks/apple", { body: { signedPayload: refundPayload } }))
        .status,
    ).toBe(200);

    // Subscription row marked revoked, but founder override keeps entitlement active & nudges untouched
    const [sub] = await ctx.db
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, "orig-fnd-1"));
    expect(sub!.status).toBe("revoked");
    expect(qstash.cancelled).toEqual([]);

    const status = await request("GET", "/api/billing/status", { token: session.token });
    expect(status.body.tier).toBe("pro");
    expect(status.body.isComplimentary).toBe(true);

    // FAMILY_SHARED webhook is ignored
    const fsPayload = ctx.storeKit.signNotification({
      notificationUUID: "uuid-fs-wh-1",
      notificationType: "SUBSCRIBED",
      signedTransactionInfo: ctx.storeKit.signTransaction({
        originalTransactionId: "orig-fs-wh",
        productId: "baby.lull.sub.standard.monthly",
        inAppOwnershipType: "FAMILY_SHARED",
        expiresDate: new Date("2027-01-08T12:00:00.000Z"),
      }),
    });
    const fsRes = await request("POST", "/api/webhooks/apple", {
      body: { signedPayload: fsPayload },
    });
    expect(fsRes.status).toBe(200);
    expect(fsRes.body.ignored).toBe("family_shared");
    const fsRows = await ctx.db
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, "orig-fs-wh"));
    expect(fsRows).toEqual([]);
  });

  it("comp CLI operations (set / list / revoke) manage entitlement_override safely", async () => {
    const parsed = parseCompArgs([
      "set",
      "--apple-sub",
      "sub-beta-1",
      "--tier",
      "pro",
      "--reason",
      "beta_tester",
      "--note",
      "TestFlight wave 1",
    ]);
    expect(parsed).toEqual({
      command: "set",
      appleSub: "sub-beta-1",
      familyId: undefined,
      tier: "pro",
      reason: "beta_tester",
      expiresAt: null,
      note: "TestFlight wave 1",
    });

    const created = await setCompOverride(ctx.db, {
      appleSub: "sub-beta-1",
      tier: "pro",
      reason: "beta_tester",
      note: "TestFlight wave 1",
      now: ctx.now(),
    });
    expect(created.tier).toBe("pro");

    const listed = await listCompOverrides(ctx.db, { activeOnly: true, now: ctx.now() });
    expect(listed.map((r) => r.id)).toEqual([created.id]);

    const revoked = await revokeCompOverride(ctx.db, { appleSub: "sub-beta-1" });
    expect(revoked).toBe(1);
    expect(await listCompOverrides(ctx.db, { activeOnly: false, now: ctx.now() })).toEqual([]);
  });

  it("rejects stale JWS replays and out-of-order webhooks so refunded/expired subscriptions cannot be resurrected", async () => {
    const session = await ctx.signIn("apple-sub-replay");
    const t1 = new Date("2026-12-08T10:00:00.000Z");
    const t2 = new Date("2026-12-08T11:00:00.000Z");

    const preRefundTx = ctx.storeKit.signTransaction({
      originalTransactionId: "orig-replay-1",
      productId: "baby.lull.sub.pro.annual",
      appAccountToken: appAccountTokenForAppleSub("apple-sub-replay"),
      expiresDate: new Date("2027-12-08T10:00:00.000Z"),
      signedDate: t1,
    });
    const preRefundRn = ctx.storeKit.signRenewalInfo({
      originalTransactionId: "orig-replay-1",
      autoRenewProductId: "baby.lull.sub.pro.annual",
      signedDate: t1,
    });

    const first = await request("POST", "/api/billing/sync", {
      token: session.token,
      body: { signedTransactionInfo: preRefundTx, signedRenewalInfo: preRefundRn },
    });
    expect(first.status).toBe(200);
    expect(first.body.tier).toBe("pro");

    // Newer REFUND webhook arrives at T2
    const refundPayload = ctx.storeKit.signNotification({
      notificationUUID: "uuid-replay-refund",
      notificationType: "REFUND",
      signedDate: t2,
      signedTransactionInfo: ctx.storeKit.signTransaction({
        originalTransactionId: "orig-replay-1",
        productId: "baby.lull.sub.pro.annual",
        revocationDate: t2,
        signedDate: t2,
      }),
    });
    expect(
      (await request("POST", "/api/webhooks/apple", { body: { signedPayload: refundPayload } }))
        .status,
    ).toBe(200);

    // Give the family a transition grace to ensure stale replay doesn't clear it either
    const graceEnd = new Date("2026-12-12T00:00:00.000Z");
    await ctx.db
      .update(family)
      .set({ transitionGraceUntil: graceEnd })
      .where(eq(family.id, session.family.id));

    // Replaying pre-refund JWS (T1 < T2) must NOT resurrect status="active" or clear transitionGraceUntil
    const replayRes = await request("POST", "/api/billing/sync", {
      token: session.token,
      body: { signedTransactionInfo: preRefundTx, signedRenewalInfo: preRefundRn },
    });
    expect(replayRes.status).toBe(200);
    const [subAfterReplay] = await ctx.db
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, "orig-replay-1"));
    expect(subAfterReplay!.status).toBe("revoked");
    expect(subAfterReplay!.lastTxSignedAt?.toISOString()).toBe(t2.toISOString());
    const [famAfterReplay] = await ctx.db
      .select()
      .from(family)
      .where(eq(family.id, session.family.id));
    expect(famAfterReplay!.transitionGraceUntil?.toISOString()).toBe(graceEnd.toISOString());

    // Mix-and-match attack: pair stale pre-refund Pro Annual tx1(T1) with a NEWER rn3(T3 > T2)
    // sharing the same originalTransactionId (e.g. from a cheaper BYOK trial in the same group).
    // Transaction freshness MUST remain gated on lastTxSignedAt so status stays "revoked"!
    const t3 = new Date("2026-12-08T11:30:00.000Z");
    const newerRn = ctx.storeKit.signRenewalInfo({
      originalTransactionId: "orig-replay-1",
      autoRenewProductId: "baby.lull.sub.byok.monthly",
      signedDate: t3,
    });
    const mixRes = await request("POST", "/api/billing/sync", {
      token: session.token,
      body: { signedTransactionInfo: preRefundTx, signedRenewalInfo: newerRn },
    });
    expect(mixRes.status).toBe(200);
    const [subAfterMix] = await ctx.db
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, "orig-replay-1"));
    expect(subAfterMix!.status).toBe("revoked");
    expect(subAfterMix!.lastTxSignedAt?.toISOString()).toBe(t2.toISOString());
    expect(subAfterMix!.lastRenewalSignedAt?.toISOString()).toBe(t3.toISOString());
    expect(subAfterMix!.autoRenewProductId).toBe("baby.lull.sub.byok.monthly");
    const [famAfterMix] = await ctx.db
      .select()
      .from(family)
      .where(eq(family.id, session.family.id));
    expect(famAfterMix!.transitionGraceUntil?.toISOString()).toBe(graceEnd.toISOString());

    // Out-of-order DID_RENEW webhook with older signedDate (T1 < T2) is ignored as stale
    const staleWh = ctx.storeKit.signNotification({
      notificationUUID: "uuid-replay-stale-renew",
      notificationType: "DID_RENEW",
      signedDate: t1,
      signedTransactionInfo: preRefundTx,
      signedRenewalInfo: preRefundRn,
    });
    const staleRes = await request("POST", "/api/webhooks/apple", {
      body: { signedPayload: staleWh },
    });
    expect(staleRes.status).toBe(200);
    expect(staleRes.body.ignored).toBe("stale");
    const [subAfterStale] = await ctx.db
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, "orig-replay-1"));
    expect(subAfterStale!.status).toBe("revoked");
  });

  it("allows claiming an unowned webhook-seeded subscription (no appAccountToken) on first sync", async () => {
    const t1 = new Date("2026-12-08T11:00:00.000Z");
    const whTx = ctx.storeKit.signTransaction({
      originalTransactionId: "orig-settings-sub",
      productId: "baby.lull.sub.standard.monthly",
      expiresDate: new Date("2027-01-08T11:00:00.000Z"),
      signedDate: t1,
    });
    const whRn = ctx.storeKit.signRenewalInfo({
      originalTransactionId: "orig-settings-sub",
      autoRenewProductId: "baby.lull.sub.standard.monthly",
      signedDate: t1,
    });
    const whPayload = ctx.storeKit.signNotification({
      notificationUUID: "uuid-settings-sub-1",
      notificationType: "SUBSCRIBED",
      signedDate: t1,
      signedTransactionInfo: whTx,
      signedRenewalInfo: whRn,
    });
    expect(
      (await request("POST", "/api/webhooks/apple", { body: { signedPayload: whPayload } })).status,
    ).toBe(200);

    const owner = await ctx.signIn("apple-sub-claimer");
    const claim = await request("POST", "/api/billing/sync", {
      token: owner.token,
      body: { signedTransactionInfo: whTx, signedRenewalInfo: whRn },
    });
    expect(claim.status).toBe(200);
    expect(claim.body.tier).toBe("standard");
    expect(claim.body.isPayer).toBe(true);
  });

  it("handles concurrent POST /api/billing/sync and POST /api/webhooks/apple without 23505 unique violations", async () => {
    const owner = await ctx.signIn("apple-sub-race");
    const t1 = new Date("2026-12-08T12:00:00.000Z");
    const txJws = ctx.storeKit.signTransaction({
      originalTransactionId: "orig-race-1",
      productId: "baby.lull.sub.standard.annual",
      appAccountToken: appAccountTokenForAppleSub("apple-sub-race"),
      expiresDate: new Date("2027-12-08T12:00:00.000Z"),
      signedDate: t1,
    });
    const rnJws = ctx.storeKit.signRenewalInfo({
      originalTransactionId: "orig-race-1",
      autoRenewProductId: "baby.lull.sub.standard.annual",
      signedDate: t1,
    });
    const whPayload = ctx.storeKit.signNotification({
      notificationUUID: "uuid-race-1",
      notificationType: "SUBSCRIBED",
      signedDate: t1,
      signedTransactionInfo: txJws,
      signedRenewalInfo: rnJws,
    });

    const [syncRes, whRes] = await Promise.all([
      request("POST", "/api/billing/sync", {
        token: owner.token,
        body: { signedTransactionInfo: txJws, signedRenewalInfo: rnJws },
      }),
      request("POST", "/api/webhooks/apple", { body: { signedPayload: whPayload } }),
    ]);

    expect(syncRes.status).toBe(200);
    expect(whRes.status).toBe(200);
    const rows = await ctx.db
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, "orig-race-1"));
    expect(rows.length).toBe(1);
    expect(rows[0]!.familyId).toBe(owner.family.id);
  });

  it("prevents a same-family co-owner from overwriting subscriberMemberId on another owner's subscription", async () => {
    const payer = await ctx.signIn("apple-sub-co-payer");
    const inv = await request("POST", "/api/invites", { token: payer.token });
    const coOwner = await ctx.signIn("apple-sub-co-owner");
    await request("POST", `/api/invites/${inv.body.invite.token}/accept`, { token: coOwner.token });
    await request("POST", `/api/members/${coOwner.member.id}/owner`, { token: payer.token });

    const txJws = ctx.storeKit.signTransaction({
      originalTransactionId: "orig-co-1",
      productId: "baby.lull.sub.standard.monthly",
      expiresDate: new Date("2027-01-08T12:00:00.000Z"),
    });
    const rnJws = ctx.storeKit.signRenewalInfo({ originalTransactionId: "orig-co-1" });
    expect(
      (
        await request("POST", "/api/billing/sync", {
          token: payer.token,
          body: { signedTransactionInfo: txJws, signedRenewalInfo: rnJws },
        })
      ).status,
    ).toBe(200);

    // Co-owner in the SAME family cannot hijack subscriberMemberId
    const hijack = await request("POST", "/api/billing/sync", {
      token: coOwner.token,
      body: { signedTransactionInfo: txJws, signedRenewalInfo: rnJws },
    });
    expect(hijack.status).toBe(403);
    expect(hijack.body.error.code).toBe("subscription_owned_by_another_account");

    const [sub] = await ctx.db
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, "orig-co-1"));
    expect(sub!.subscriberMemberId).toBe(payer.member.id);
  });

  it("does NOT grant 7-day transition grace when detaching an already expired subscription", async () => {
    const payer = await ctx.signIn("apple-sub-exp-payer");
    const inv = await request("POST", "/api/invites", { token: payer.token });
    const partner = await ctx.signIn("apple-sub-exp-partner");
    await request("POST", `/api/invites/${inv.body.invite.token}/accept`, { token: partner.token });
    await request("POST", `/api/members/${partner.member.id}/owner`, { token: payer.token });

    const token = appAccountTokenForAppleSub("apple-sub-exp-payer");
    const expTx = ctx.storeKit.signTransaction({
      originalTransactionId: "orig-exp-move",
      productId: "baby.lull.sub.standard.monthly",
      appAccountToken: token,
      expiresDate: new Date("2026-12-01T12:00:00.000Z"), // already expired
    });
    const expRn = ctx.storeKit.signRenewalInfo({ originalTransactionId: "orig-exp-move" });
    await request("POST", "/api/billing/sync", {
      token: payer.token,
      body: { signedTransactionInfo: expTx, signedRenewalInfo: expRn },
    });

    await request("POST", "/api/account/leave", { token: payer.token });
    const payerNew = await ctx.signIn("apple-sub-exp-payer");
    await request("POST", "/api/billing/sync", {
      token: payerNew.token,
      body: { signedTransactionInfo: expTx, signedRenewalInfo: expRn },
    });

    const [oldFam] = await ctx.db.select().from(family).where(eq(family.id, payer.family.id));
    expect(oldFam!.transitionGraceUntil).toBeNull();
  });

  it("returns HTTP 503 billing_verification_unavailable on transient RETRYABLE_VERIFICATION_FAILURE", async () => {
    const owner = await ctx.signIn("apple-sub-ocsp");
    ctx.useDeps({
      storeKit: {
        productionEnabled: true,
        async verifyTransaction() {
          throw new StoreKitVerificationError(
            "OCSP responder unavailable",
            VerificationStatus.RETRYABLE_VERIFICATION_FAILURE,
          );
        },
        async verifyRenewalInfo() {
          throw new StoreKitVerificationError(
            "OCSP responder unavailable",
            VerificationStatus.RETRYABLE_VERIFICATION_FAILURE,
          );
        },
        async verifyNotification() {
          throw new StoreKitVerificationError(
            "OCSP responder unavailable",
            VerificationStatus.RETRYABLE_VERIFICATION_FAILURE,
          );
        },
      },
    });

    const syncRes = await request("POST", "/api/billing/sync", {
      token: owner.token,
      body: { signedTransactionInfo: "any-tx", signedRenewalInfo: "any-rn" },
    });
    expect(syncRes.status).toBe(503);
    expect(syncRes.body.error.code).toBe("billing_verification_unavailable");

    const whRes = await request("POST", "/api/webhooks/apple", {
      body: { signedPayload: "any-wh" },
    });
    expect(whRes.status).toBe(503);
    expect(whRes.body.error.code).toBe("billing_verification_unavailable");
  });

  it("persists product_id and offer_type on apple_notification_log across trial, mid-trial SKU switch, Day-8 renewal, non-offer purchase, renewal-only, and TEST notifications", async () => {
    await ctx.signIn("apple-sub-attr");
    const appAccountToken = appAccountTokenForAppleSub("apple-sub-attr");

    // 1. Trial start (SUBSCRIBED / INITIAL_BUY with offerType: 1 on monthly SKU)
    const trialStart = ctx.storeKit.signNotification({
      notificationUUID: "uuid-attr-trial-1",
      notificationType: "SUBSCRIBED",
      subtype: "INITIAL_BUY",
      signedTransactionInfo: ctx.storeKit.signTransaction({
        originalTransactionId: "orig-attr-1",
        productId: "baby.lull.sub.standard.monthly",
        appAccountToken,
        expiresDate: new Date("2026-12-15T12:00:00.000Z"),
        offerType: 1,
      }),
      signedRenewalInfo: ctx.storeKit.signRenewalInfo({
        originalTransactionId: "orig-attr-1",
        productId: "baby.lull.sub.standard.monthly",
        autoRenewProductId: "baby.lull.sub.standard.monthly",
      }),
    });
    expect(
      (await request("POST", "/api/webhooks/apple", { body: { signedPayload: trialStart } })).status,
    ).toBe(200);

    // 2. Mid-trial SKU switch (DID_CHANGE_RENEWAL_PREF: still on monthly trial, switching to annual)
    const midTrialSwitch = ctx.storeKit.signNotification({
      notificationUUID: "uuid-attr-switch-1",
      notificationType: "DID_CHANGE_RENEWAL_PREF",
      subtype: "UPGRADE",
      signedTransactionInfo: ctx.storeKit.signTransaction({
        originalTransactionId: "orig-attr-1",
        productId: "baby.lull.sub.standard.monthly",
        appAccountToken,
        expiresDate: new Date("2026-12-15T12:00:00.000Z"),
        offerType: 1,
      }),
      signedRenewalInfo: ctx.storeKit.signRenewalInfo({
        originalTransactionId: "orig-attr-1",
        productId: "baby.lull.sub.standard.monthly",
        autoRenewProductId: "baby.lull.sub.standard.annual",
      }),
    });
    expect(
      (await request("POST", "/api/webhooks/apple", { body: { signedPayload: midTrialSwitch } }))
        .status,
    ).toBe(200);

    // 3. Day-8 paid conversion on switched annual SKU (offerType omitted → null)
    const day8Renew = ctx.storeKit.signNotification({
      notificationUUID: "uuid-attr-renew-1",
      notificationType: "DID_RENEW",
      signedTransactionInfo: ctx.storeKit.signTransaction({
        originalTransactionId: "orig-attr-1",
        productId: "baby.lull.sub.standard.annual",
        appAccountToken,
        expiresDate: new Date("2027-12-15T12:00:00.000Z"),
      }),
      signedRenewalInfo: ctx.storeKit.signRenewalInfo({
        originalTransactionId: "orig-attr-1",
        productId: "baby.lull.sub.standard.annual",
        autoRenewProductId: "baby.lull.sub.standard.annual",
      }),
    });
    expect(
      (await request("POST", "/api/webhooks/apple", { body: { signedPayload: day8Renew } })).status,
    ).toBe(200);

    // 4. Returning non-trial purchase (offerType absent → null)
    const nonTrialBuy = ctx.storeKit.signNotification({
      notificationUUID: "uuid-attr-nontrial-1",
      notificationType: "SUBSCRIBED",
      subtype: "RESUBSCRIBE",
      signedTransactionInfo: ctx.storeKit.signTransaction({
        originalTransactionId: "orig-attr-2",
        productId: "baby.lull.sub.pro.annual",
        appAccountToken,
        expiresDate: new Date("2027-12-15T12:00:00.000Z"),
      }),
    });
    expect(
      (await request("POST", "/api/webhooks/apple", { body: { signedPayload: nonTrialBuy } }))
        .status,
    ).toBe(200);

    // 5. Renewal-info-only payload (no signedTransactionInfo, falls back to renewalInfo)
    const renewalOnly = ctx.storeKit.signNotification({
      notificationUUID: "uuid-attr-rnonly-1",
      notificationType: "DID_CHANGE_RENEWAL_STATUS",
      subtype: "AUTO_RENEW_DISABLED",
      signedRenewalInfo: ctx.storeKit.signRenewalInfo({
        originalTransactionId: "orig-attr-1",
        productId: "baby.lull.sub.standard.annual",
        autoRenewProductId: "baby.lull.sub.standard.annual",
        autoRenewStatus: 0,
        offerType: 2,
      }),
    });
    expect(
      (await request("POST", "/api/webhooks/apple", { body: { signedPayload: renewalOnly } }))
        .status,
    ).toBe(200);

    // 6. Renewal-info-only payload with only autoRenewProductId
    const autoRenewFallback = ctx.storeKit.signNotification({
      notificationUUID: "uuid-attr-rnauto-1",
      notificationType: "DID_CHANGE_RENEWAL_STATUS",
      subtype: "AUTO_RENEW_ENABLED",
      signedRenewalInfo: ctx.storeKit.signRenewalInfo({
        originalTransactionId: "orig-attr-1",
        autoRenewProductId: "baby.lull.sub.pro.monthly",
        autoRenewStatus: 1,
      }),
    });
    expect(
      (
        await request("POST", "/api/webhooks/apple", {
          body: { signedPayload: autoRenewFallback },
        })
      ).status,
    ).toBe(200);

    // 7. TEST notification (neither txInfo nor renewalInfo → both null)
    const testNtf = ctx.storeKit.signNotification({
      notificationUUID: "uuid-attr-test-1",
      notificationType: "TEST",
    });
    expect(
      (await request("POST", "/api/webhooks/apple", { body: { signedPayload: testNtf } })).status,
    ).toBe(200);

    // 8. Duplicate delivery preserves original persisted attribution
    const dup = await request("POST", "/api/webhooks/apple", {
      body: { signedPayload: trialStart },
    });
    expect(dup.status).toBe(200);
    expect(dup.body.duplicate).toBe(true);

    const rows = await ctx.db.select().from(appleNotificationLog);
    const byUuid = new Map(rows.map((r) => [r.notificationUuid, r]));

    expect(byUuid.get("uuid-attr-trial-1")).toMatchObject({
      notificationType: "SUBSCRIBED",
      subtype: "INITIAL_BUY",
      productId: "baby.lull.sub.standard.monthly",
      offerType: 1,
    });
    expect(byUuid.get("uuid-attr-switch-1")).toMatchObject({
      notificationType: "DID_CHANGE_RENEWAL_PREF",
      subtype: "UPGRADE",
      productId: "baby.lull.sub.standard.monthly",
      offerType: 1,
    });
    expect(byUuid.get("uuid-attr-renew-1")).toMatchObject({
      notificationType: "DID_RENEW",
      productId: "baby.lull.sub.standard.annual",
      offerType: null,
    });
    expect(byUuid.get("uuid-attr-nontrial-1")).toMatchObject({
      notificationType: "SUBSCRIBED",
      subtype: "RESUBSCRIBE",
      productId: "baby.lull.sub.pro.annual",
      offerType: null,
    });
    expect(byUuid.get("uuid-attr-rnonly-1")).toMatchObject({
      notificationType: "DID_CHANGE_RENEWAL_STATUS",
      productId: "baby.lull.sub.standard.annual",
      offerType: 2,
    });
    expect(byUuid.get("uuid-attr-rnauto-1")).toMatchObject({
      notificationType: "DID_CHANGE_RENEWAL_STATUS",
      productId: "baby.lull.sub.pro.monthly",
      offerType: null,
    });
    expect(byUuid.get("uuid-attr-test-1")).toMatchObject({
      notificationType: "TEST",
      productId: null,
      offerType: null,
    });
  });
});
