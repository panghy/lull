import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import {
  entitlementOverride,
  family,
  familySubscription,
  member,
} from "@/lib/db/schema";
import { createTestDb, type TestDb } from "@/test/harness";

import { billingStatusJson, resolveEntitlement } from "./entitlement";
import {
  appAccountTokenForAppleSub,
  isByokProduct,
  isManagedTier,
  PRODUCT_CATALOG,
  productForId,
} from "./products";

describe("product catalog & deterministic appAccountToken", () => {
  it("defines all 6 SKUs in one rank order (Pro > Standard > BYOK)", () => {
    expect(Object.keys(PRODUCT_CATALOG).sort()).toEqual([
      "baby.lull.sub.byok.annual",
      "baby.lull.sub.byok.monthly",
      "baby.lull.sub.pro.annual",
      "baby.lull.sub.pro.monthly",
      "baby.lull.sub.standard.annual",
      "baby.lull.sub.standard.monthly",
    ]);

    const byok = productForId("baby.lull.sub.byok.monthly")!;
    const standard = productForId("baby.lull.sub.standard.annual")!;
    const pro = productForId("baby.lull.sub.pro.monthly")!;
    expect(pro.rank).toBeGreaterThan(standard.rank);
    expect(standard.rank).toBeGreaterThan(byok.rank);
    expect(isByokProduct(byok.productId)).toBe(true);
    expect(isByokProduct(standard.productId)).toBe(false);
    expect(isManagedTier("standard")).toBe(true);
    expect(isManagedTier("pro")).toBe(true);
    expect(isManagedTier("byok")).toBe(false);
    expect(isManagedTier("free")).toBe(false);
  });

  it("derives a stable RFC 4122 UUIDv5 appAccountToken per Apple sub", () => {
    const a1 = appAccountTokenForAppleSub("000123.abc.456");
    const a2 = appAccountTokenForAppleSub("000123.abc.456");
    const b = appAccountTokenForAppleSub("000999.xyz.789");
    expect(a1).toBe(a2);
    expect(a1).not.toBe(b);
    expect(a1).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
  });
});

describe("entitlement resolution priority", () => {
  let testDb: TestDb;
  const now = new Date("2026-12-15T12:00:00.000Z");

  beforeAll(async () => {
    testDb = await createTestDb();
  }, 60_000);

  beforeEach(async () => {
    await testDb.reset();
  });

  afterAll(async () => {
    await testDb.close();
  });

  async function seedFamily(opts: {
    openrouterKeyEncrypted?: string | null;
    transitionGraceUntil?: Date | null;
    members?: { displayName?: string; appleSub: string; role?: "owner" | "caregiver" }[];
  } = {}) {
    const [fam] = await testDb.db
      .insert(family)
      .values({
        openrouterKeyEncrypted: opts.openrouterKeyEncrypted ?? null,
        transitionGraceUntil: opts.transitionGraceUntil ?? null,
      })
      .returning();
    const insertedMembers = [];
    for (const m of opts.members ?? [{ displayName: "Alex", appleSub: "sub-alex", role: "owner" }]) {
      const [row] = await testDb.db
        .insert(member)
        .values({
          familyId: fam!.id,
          displayName: m.displayName ?? null,
          appleSub: m.appleSub,
          role: m.role ?? "owner",
        })
        .returning();
      insertedMembers.push(row!);
    }
    return { family: fam!, members: insertedMembers };
  }

  it("resolves to free when there is no override, subscription, or transition grace", async () => {
    const { family: fam } = await seedFamily();
    const res = await resolveEntitlement(testDb.db, fam.id, now);
    expect(res.tier).toBe("free");
    expect(res.source).toBe("free");
    expect(res.isActive).toBe(false);
  });

  it("prioritizes active entitlement_override (by family_id or member apple_sub) over subscription and grace", async () => {
    const { family: fam, members } = await seedFamily({
      transitionGraceUntil: new Date("2026-12-20T00:00:00.000Z"),
      members: [
        { displayName: "Owner", appleSub: "sub-owner", role: "owner" },
        { displayName: "Partner", appleSub: "sub-partner", role: "caregiver" },
      ],
    });
    await testDb.db.insert(familySubscription).values({
      originalTransactionId: "tx-std-1",
      familyId: fam.id,
      subscriberMemberId: members[0]!.id,
      subscriberAppleSub: "sub-owner",
      productId: "baby.lull.sub.standard.monthly",
      tier: "standard",
      status: "active",
      environment: "production",
      currentPeriodEnd: new Date("2027-01-15T00:00:00.000Z"),
    });
    await testDb.db.insert(entitlementOverride).values({
      appleSub: "sub-partner",
      tier: "pro",
      reason: "founder",
      expiresAt: null,
      note: "Founder family",
    });

    const res = await resolveEntitlement(testDb.db, fam.id, now);
    expect(res.tier).toBe("pro");
    expect(res.source).toBe("override");
    expect(res.overrideReason).toBe("founder");
    expect(res.isActive).toBe(true);
  });

  it("ignores expired overrides and expired/revoked subscriptions, falling through to transition grace then free", async () => {
    const { family: fam, members } = await seedFamily({
      transitionGraceUntil: new Date("2026-12-22T12:00:00.000Z"),
    });
    await testDb.db.insert(entitlementOverride).values({
      familyId: fam.id,
      tier: "pro",
      reason: "beta_tester",
      expiresAt: new Date("2026-12-15T11:59:59.000Z"),
    });
    await testDb.db.insert(familySubscription).values({
      originalTransactionId: "tx-exp-1",
      familyId: fam.id,
      subscriberMemberId: members[0]!.id,
      subscriberAppleSub: "sub-alex",
      productId: "baby.lull.sub.standard.monthly",
      tier: "standard",
      status: "expired",
      environment: "production",
      currentPeriodEnd: new Date("2026-12-10T00:00:00.000Z"),
    });

    const inGrace = await resolveEntitlement(testDb.db, fam.id, now);
    expect(inGrace.source).toBe("transition_grace");
    expect(inGrace.tier).toBe("standard");
    expect(inGrace.isActive).toBe(true);

    const afterGrace = await resolveEntitlement(
      testDb.db,
      fam.id,
      new Date("2026-12-22T12:00:01.000Z"),
    );
    expect(afterGrace.source).toBe("free");
    expect(afterGrace.tier).toBe("free");
    expect(afterGrace.isActive).toBe(false);
  });

  it("keeps grace_period active until grace_expires_at and shows billing banner ONLY to the payer", async () => {
    const { family: fam, members } = await seedFamily({
      members: [
        { displayName: "Sam", appleSub: "sub-sam", role: "owner" },
        { displayName: "Pat", appleSub: "sub-pat", role: "caregiver" },
      ],
    });
    await testDb.db.insert(familySubscription).values({
      originalTransactionId: "tx-grace-1",
      familyId: fam.id,
      subscriberMemberId: members[0]!.id,
      subscriberAppleSub: "sub-sam",
      productId: "baby.lull.sub.standard.monthly",
      tier: "standard",
      status: "grace_period",
      environment: "production",
      currentPeriodEnd: new Date("2026-12-14T00:00:00.000Z"),
      graceExpiresAt: new Date("2026-12-30T00:00:00.000Z"),
      autoRenewProductId: "baby.lull.sub.byok.monthly",
    });

    const payerStatus = await billingStatusJson(
      testDb.db,
      { deviceId: "d1", memberId: members[0]!.id, familyId: fam.id, role: "owner", platform: "iphone" },
      now,
    );
    expect(payerStatus.tier).toBe("standard");
    expect(payerStatus.status).toBe("grace_period");
    expect(payerStatus.isPayer).toBe(true);
    expect(payerStatus.payerName).toBe("Sam");
    expect(payerStatus.showBillingGraceBanner).toBe(true);
    expect(payerStatus.pendingByokKeyNeeded).toBe(true);

    const partnerStatus = await billingStatusJson(
      testDb.db,
      { deviceId: "d2", memberId: members[1]!.id, familyId: fam.id, role: "caregiver", platform: "iphone" },
      now,
    );
    expect(partnerStatus.tier).toBe("standard");
    expect(partnerStatus.isPayer).toBe(false);
    expect(partnerStatus.payerName).toBe("Sam");
    expect(partnerStatus.showBillingGraceBanner).toBe(false);
  });
});
