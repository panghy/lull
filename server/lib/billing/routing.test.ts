import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import {
  entitlementOverride,
  family,
  familySubscription,
  llmCall,
  member,
} from "@/lib/db/schema";
import { createSecretBox } from "@/lib/crypto";
import { HttpError } from "@/lib/http";
import { keyContext } from "@/lib/settings";
import { createTestDb, type TestDb } from "@/test/harness";

import { resolveEntitlement } from "./entitlement";
import {
  enforceLlmCaps,
  fallbackManagedCostUsd,
  isManagedSteppedDown,
  resolveExecution,
  usesByokExecution,
  type ManagedConfig,
} from "./routing";

const TEST_MANAGED_CONFIG: ManagedConfig = {
  openrouterKey: "sk-or-managed-test-key-000000000000",
  models: {
    fast: "managed/fast-model",
    standard: "managed/standard-model",
    pro: "managed/pro-model",
  },
  thresholds: {
    standard30dUsd: 6.5,
    standardTrial7dUsd: 2.0,
    proStage130dUsd: 12.0,
    proStage230dUsd: 16.0,
    steppedDownDailyChatCap: 30,
    chatBurstHourlyCap: 20,
    chatBurstDailyCap: 100,
    sandboxDailyUsdCap: 1.0,
    sandboxDailyCallsCap: 25,
  },
};

describe("managed AI routing, soft step-down, and Postgres-backed caps", () => {
  let testDb: TestDb;
  const secrets = createSecretBox(Buffer.alloc(32, 7));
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

  async function seedFamilyWithSub(opts: {
    tier: "free" | "byok" | "standard" | "pro";
    status?: "active" | "trial" | "grace_period";
    environment?: "production" | "sandbox";
    withByokKey?: boolean;
    override?: { tier: "byok" | "standard" | "pro"; reason: "founder" | "beta_tester" };
  }) {
    const [fam] = await testDb.db
      .insert(family)
      .values({ model: "byok/custom-model", reasoningLevel: "high" })
      .returning();
    if (opts.withByokKey) {
      const sealed = secrets.encrypt("sk-or-byok-family-key-0000000000", keyContext(fam!.id));
      await testDb.db
        .update(family)
        .set({ openrouterKeyEncrypted: sealed })
        .where(eqId(fam!.id));
    }
    const [m] = await testDb.db
      .insert(member)
      .values({ familyId: fam!.id, appleSub: `sub-${fam!.id}`, role: "owner" })
      .returning();
    if (opts.tier !== "free") {
      await testDb.db.insert(familySubscription).values({
        originalTransactionId: `orig-${fam!.id}`,
        familyId: fam!.id,
        subscriberMemberId: m!.id,
        subscriberAppleSub: m!.appleSub,
        productId: `baby.lull.sub.${opts.tier}.monthly`,
        tier: opts.tier,
        status: opts.status ?? "active",
        environment: opts.environment ?? "production",
        currentPeriodEnd: new Date("2027-01-15T12:00:00.000Z"),
      });
    }
    if (opts.override) {
      await testDb.db.insert(entitlementOverride).values({
        familyId: fam!.id,
        tier: opts.override.tier,
        reason: opts.override.reason,
      });
    }
    const [reloaded] = await testDb.db.select().from(family).where(eqId(fam!.id));
    return reloaded!;
  }

  function eqId(id: string) {
    return (family.id as any).equals ? (family.id as any).equals(id) : eqFamily(id);
  }

  it("routes Standard and Pro deterministically across compact, routine plan, morning plan, chat, and onboarding", async () => {
    const stdFam = await seedFamilyWithSub({ tier: "standard" });
    const stdEnt = await resolveEntitlement(testDb.db, stdFam.id, now);

    const stdCompact = await resolveExecution(testDb.db, {
      family: stdFam,
      entitlement: stdEnt,
      callType: "compact",
      isMorningBatch: false,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: undefined,
    });
    expect(stdCompact).toMatchObject({
      ok: true,
      billingMode: "managed",
      model: "managed/fast-model",
      slot: "fast",
      steppedDown: false,
    });

    const stdRoutine = await resolveExecution(testDb.db, {
      family: stdFam,
      entitlement: stdEnt,
      callType: "plan",
      isMorningBatch: false,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: undefined,
    });
    expect(stdRoutine).toMatchObject({
      ok: true,
      billingMode: "managed",
      model: "managed/fast-model",
      slot: "fast",
    });

    const stdMorning = await resolveExecution(testDb.db, {
      family: stdFam,
      entitlement: stdEnt,
      callType: "plan",
      isMorningBatch: true,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: undefined,
    });
    expect(stdMorning).toMatchObject({
      ok: true,
      billingMode: "managed",
      model: "managed/standard-model",
      reasoning: "medium",
      slot: "standard",
    });

    const stdChat = await resolveExecution(testDb.db, {
      family: stdFam,
      entitlement: stdEnt,
      callType: "chat",
      isMorningBatch: false,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: undefined,
    });
    expect(stdChat).toMatchObject({
      ok: true,
      model: "managed/standard-model",
      reasoning: "medium",
      slot: "standard",
    });

    // Pro tier
    const proFam = await seedFamilyWithSub({ tier: "pro" });
    const proEnt = await resolveEntitlement(testDb.db, proFam.id, now);

    const proCompact = await resolveExecution(testDb.db, {
      family: proFam,
      entitlement: proEnt,
      callType: "compact",
      isMorningBatch: false,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: undefined,
    });
    expect(proCompact).toMatchObject({ ok: true, model: "managed/fast-model", slot: "fast" });

    const proRoutine = await resolveExecution(testDb.db, {
      family: proFam,
      entitlement: proEnt,
      callType: "plan",
      isMorningBatch: false,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: undefined,
    });
    expect(proRoutine).toMatchObject({
      ok: true,
      model: "managed/standard-model",
      reasoning: "medium",
      slot: "standard",
    });

    const proMorning = await resolveExecution(testDb.db, {
      family: proFam,
      entitlement: proEnt,
      callType: "plan",
      isMorningBatch: true,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: undefined,
    });
    expect(proMorning).toMatchObject({
      ok: true,
      model: "managed/pro-model",
      reasoning: "medium",
      slot: "pro",
    });

    const proOnboarding = await resolveExecution(testDb.db, {
      family: proFam,
      entitlement: proEnt,
      callType: "onboarding_questions",
      isMorningBatch: false,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: undefined,
    });
    expect(proOnboarding).toMatchObject({
      ok: true,
      model: "managed/pro-model",
      reasoning: "medium",
      slot: "pro",
    });
  });

  it("isolates billing_mode = 'byok' spend from managed soft step-down and steps down at $6.50 / $2.00 / $12->$16", async () => {
    // Standard paid: $50 of BYOK spend must NOT trigger step-down
    const stdFam = await seedFamilyWithSub({ tier: "standard", status: "active" });
    const stdEnt = await resolveEntitlement(testDb.db, stdFam.id, now);
    await testDb.db.insert(llmCall).values({
      familyId: stdFam.id,
      purpose: "chat",
      model: "byok/expensive",
      costUsd: "50.000000",
      billingMode: "byok",
      createdAt: new Date("2026-12-14T12:00:00.000Z"),
    });
    expect(await isManagedSteppedDown(testDb.db, stdFam.id, stdEnt, now, TEST_MANAGED_CONFIG)).toBe(
      false,
    );

    // Add $6.50 of managed spend -> steps down Sonnet to Fast
    await testDb.db.insert(llmCall).values({
      familyId: stdFam.id,
      purpose: "chat",
      model: "managed/standard-model",
      costUsd: "6.500000",
      billingMode: "managed",
      createdAt: new Date("2026-12-14T12:00:00.000Z"),
    });
    const stdStepped = await resolveExecution(testDb.db, {
      family: stdFam,
      entitlement: stdEnt,
      callType: "chat",
      isMorningBatch: false,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: undefined,
    });
    expect(stdStepped).toMatchObject({
      ok: true,
      model: "managed/fast-model",
      slot: "fast",
      steppedDown: true,
    });

    // Standard trial: $2.00 / 7d steps down
    const trialFam = await seedFamilyWithSub({ tier: "standard", status: "trial" });
    const trialEnt = await resolveEntitlement(testDb.db, trialFam.id, now);
    await testDb.db.insert(llmCall).values({
      familyId: trialFam.id,
      purpose: "chat",
      model: "managed/standard-model",
      costUsd: "2.050000",
      billingMode: "managed",
      createdAt: new Date("2026-12-13T12:00:00.000Z"),
    });
    const trialStepped = await resolveExecution(testDb.db, {
      family: trialFam,
      entitlement: trialEnt,
      callType: "chat",
      isMorningBatch: false,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: undefined,
    });
    expect(trialStepped).toMatchObject({
      ok: true,
      model: "managed/fast-model",
      steppedDown: true,
    });

    // Pro: $12 -> Sonnet (stage 1), $16 -> Fast (stage 2)
    const proFam = await seedFamilyWithSub({ tier: "pro", status: "active" });
    const proEnt = await resolveEntitlement(testDb.db, proFam.id, now);
    await testDb.db.insert(llmCall).values({
      familyId: proFam.id,
      purpose: "chat",
      model: "managed/pro-model",
      costUsd: "12.100000",
      billingMode: "managed",
      createdAt: new Date("2026-12-10T12:00:00.000Z"),
    });
    const proStage1 = await resolveExecution(testDb.db, {
      family: proFam,
      entitlement: proEnt,
      callType: "chat",
      isMorningBatch: false,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: undefined,
    });
    expect(proStage1).toMatchObject({
      ok: true,
      model: "managed/standard-model",
      slot: "standard",
      steppedDown: true,
    });

    await testDb.db.insert(llmCall).values({
      familyId: proFam.id,
      purpose: "chat",
      model: "managed/standard-model",
      costUsd: "4.000000",
      billingMode: "managed",
      createdAt: new Date("2026-12-12T12:00:00.000Z"),
    });
    const proStage2 = await resolveExecution(testDb.db, {
      family: proFam,
      entitlement: proEnt,
      callType: "chat",
      isMorningBatch: false,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: undefined,
    });
    expect(proStage2).toMatchObject({
      ok: true,
      model: "managed/fast-model",
      slot: "fast",
      steppedDown: true,
    });

    // Conservative fallback cost is strictly positive for every managed slot
    expect(fallbackManagedCostUsd("fast")).toBeGreaterThan(0);
    expect(fallbackManagedCostUsd("standard")).toBeGreaterThan(fallbackManagedCostUsd("fast"));
    expect(fallbackManagedCostUsd("pro")).toBeGreaterThan(fallbackManagedCostUsd("standard"));
  });

  it("enforces Postgres-backed hourly/daily chat burst caps, stepped-down 30/day cap, and Sandbox daily caps", async () => {
    // 20 chat turns/hr burst cap applies even to BYOK
    const byokFam = await seedFamilyWithSub({ tier: "byok", withByokKey: true });
    const byokEnt = await resolveEntitlement(testDb.db, byokFam.id, now);
    await testDb.db.insert(llmCall).values(
      Array.from({ length: 20 }, (_, i) => ({
        familyId: byokFam.id,
        purpose: "chat" as const,
        model: "byok/custom-model",
        billingMode: "byok" as const,
        createdAt: new Date(now.getTime() - (i + 1) * 60_000),
      })),
    );
    await expect(
      enforceLlmCaps(testDb.db, {
        familyId: byokFam.id,
        entitlement: byokEnt,
        billingMode: "byok",
        purpose: "chat",
        steppedDown: false,
        now,
        managedConfig: TEST_MANAGED_CONFIG,
      }),
    ).rejects.toMatchObject({ status: 429, code: "chat_rate_limited" });

    // Stepped-down 30 chat turns/day cap
    const stdFam = await seedFamilyWithSub({ tier: "standard" });
    const stdEnt = await resolveEntitlement(testDb.db, stdFam.id, now);
    await testDb.db.insert(llmCall).values(
      Array.from({ length: 30 }, (_, i) => ({
        familyId: stdFam.id,
        purpose: "chat" as const,
        model: "managed/fast-model",
        billingMode: "managed" as const,
        // Spread across 2..20 hours ago so hourly cap isn't hit
        createdAt: new Date(now.getTime() - (2 + Math.floor(i / 2)) * 3_600_000),
      })),
    );
    await expect(
      enforceLlmCaps(testDb.db, {
        familyId: stdFam.id,
        entitlement: stdEnt,
        billingMode: "managed",
        purpose: "chat",
        steppedDown: true,
        now,
        managedConfig: TEST_MANAGED_CONFIG,
      }),
    ).rejects.toMatchObject({ status: 429, code: "chat_daily_limit" });

    // Sandbox daily cap ($1.00/day or 25 managed calls/day) when no active override
    const sbFam = await seedFamilyWithSub({ tier: "standard", environment: "sandbox" });
    const sbEnt = await resolveEntitlement(testDb.db, sbFam.id, now);
    await testDb.db.insert(llmCall).values({
      familyId: sbFam.id,
      purpose: "plan",
      model: "managed/fast-model",
      costUsd: "1.010000",
      billingMode: "managed",
      createdAt: new Date(now.getTime() - 3_600_000),
    });
    await expect(
      enforceLlmCaps(testDb.db, {
        familyId: sbFam.id,
        entitlement: sbEnt,
        billingMode: "managed",
        purpose: "plan",
        steppedDown: false,
        now,
        managedConfig: TEST_MANAGED_CONFIG,
      }),
    ).rejects.toMatchObject({ status: 429, code: "sandbox_daily_limit" });

    // Active entitlement_override exempts sandbox cap
    const ovFam = await seedFamilyWithSub({
      tier: "standard",
      environment: "sandbox",
      override: { tier: "pro", reason: "beta_tester" },
    });
    const ovEnt = await resolveEntitlement(testDb.db, ovFam.id, now);
    await testDb.db.insert(llmCall).values({
      familyId: ovFam.id,
      purpose: "plan",
      model: "managed/pro-model",
      costUsd: "5.000000",
      billingMode: "managed",
      createdAt: new Date(now.getTime() - 3_600_000),
    });
    await expect(
      enforceLlmCaps(testDb.db, {
        familyId: ovFam.id,
        entitlement: ovEnt,
        billingMode: "managed",
        purpose: "plan",
        steppedDown: false,
        now,
        managedConfig: TEST_MANAGED_CONFIG,
      }),
    ).resolves.toBeUndefined();
  });

  it("also caps raw chat model calls at 4x each turn cap, hour and day (LUL-68 abuse ceiling)", async () => {
    const turnId = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
    const hourFam = await seedFamilyWithSub({ tier: "byok", withByokKey: true });
    const hourEnt = await resolveEntitlement(testDb.db, hourFam.id, now);
    const check = (familyId: string, entitlement: typeof hourEnt) =>
      enforceLlmCaps(testDb.db, {
        familyId,
        entitlement,
        billingMode: "byok",
        purpose: "chat",
        steppedDown: false,
        now,
        managedConfig: TEST_MANAGED_CONFIG,
      });
    // 79 calls in 10 turns in the last hour: under both caps.
    await testDb.db.insert(llmCall).values(
      Array.from({ length: 79 }, (_, i) => ({
        familyId: hourFam.id,
        purpose: "chat" as const,
        model: "byok/custom-model",
        billingMode: "byok" as const,
        turnId: turnId(Math.floor(i / 8)),
        step: (i % 8) + 1,
        createdAt: new Date(now.getTime() - (Math.floor(i / 8) + 1) * 60_000),
      })),
    );
    await expect(check(hourFam.id, hourEnt)).resolves.toBeUndefined();
    // The 80th call (4 x 20) hits the ceiling though only 10 turns ran.
    await testDb.db.insert(llmCall).values({
      familyId: hourFam.id,
      purpose: "chat",
      model: "byok/custom-model",
      billingMode: "byok",
      turnId: turnId(9),
      step: 8,
      createdAt: new Date(now.getTime() - 30_000),
    });
    await expect(check(hourFam.id, hourEnt)).rejects.toMatchObject({ status: 429, code: "chat_rate_limited" });

    // 400 calls (4 x 100) in 80 turns over the day, none in the last hour: daily ceiling.
    const dayFam = await seedFamilyWithSub({ tier: "byok", withByokKey: true });
    const dayEnt = await resolveEntitlement(testDb.db, dayFam.id, now);
    await testDb.db.insert(llmCall).values(
      Array.from({ length: 400 }, (_, i) => ({
        familyId: dayFam.id,
        purpose: "chat" as const,
        model: "byok/custom-model",
        billingMode: "byok" as const,
        turnId: turnId(1000 + Math.floor(i / 5)),
        step: (i % 5) + 1,
        createdAt: new Date(now.getTime() - (2 * 3_600_000 + Math.floor(i / 5) * 600_000)),
      })),
    );
    await expect(check(dayFam.id, dayEnt)).rejects.toMatchObject({ status: 429, code: "chat_daily_limit" });
  });

  it("counts chat turns, not model calls: the steps of one turn share a turn id (LUL-68)", async () => {
    const fam = await seedFamilyWithSub({ tier: "byok", withByokKey: true });
    const ent = await resolveEntitlement(testDb.db, fam.id, now);
    const check = () =>
      enforceLlmCaps(testDb.db, {
        familyId: fam.id,
        entitlement: ent,
        billingMode: "byok",
        purpose: "chat",
        steppedDown: false,
        now,
        managedConfig: TEST_MANAGED_CONFIG,
      });
    // 19 turns in the last hour, each with a correction call: 38 rows, 19 turns.
    await testDb.db.insert(llmCall).values(
      Array.from({ length: 38 }, (_, i) => ({
        familyId: fam.id,
        purpose: "chat" as const,
        model: "byok/custom-model",
        billingMode: "byok" as const,
        turnId: `00000000-0000-4000-8000-${String(Math.floor(i / 2)).padStart(12, "0")}`,
        step: (i % 2) + 1,
        retryReason: i % 2 === 1 ? ("bounds" as const) : null,
        createdAt: new Date(now.getTime() - (Math.floor(i / 2) + 1) * 60_000),
      })),
    );
    await expect(check()).resolves.toBeUndefined();

    // A row from before turn ids (turn_id null) still counts as one turn: 20 turns, capped.
    await testDb.db.insert(llmCall).values({
      familyId: fam.id,
      purpose: "chat",
      model: "byok/custom-model",
      billingMode: "byok",
      createdAt: new Date(now.getTime() - 30 * 60_000),
    });
    await expect(check()).rejects.toMatchObject({ status: 429, code: "chat_rate_limited" });
  });
});

describe("LUL-7 optional BYOK on Standard & Pro (prefer_byok)", () => {
  let testDb: TestDb;
  const secrets = createSecretBox(Buffer.alloc(32, 7));
  const now = new Date("2026-12-15T12:00:00.000Z");
  const FAMILY_KEY = "sk-or-byok-family-key-0000000000";

  beforeAll(async () => {
    testDb = await createTestDb();
  }, 60_000);

  beforeEach(async () => {
    await testDb.reset();
  });

  afterAll(async () => {
    await testDb.close();
  });

  async function seed(opts: {
    tier: "standard" | "pro" | "byok";
    preferByok: boolean;
    withKey?: boolean;
    autoRenewProductId?: string;
  }) {
    const [fam] = await testDb.db
      .insert(family)
      .values({ model: "byok/custom-model", reasoningLevel: "high", preferByok: opts.preferByok })
      .returning();
    if (opts.withKey) {
      await testDb.db
        .update(family)
        .set({ openrouterKeyEncrypted: secrets.encrypt(FAMILY_KEY, keyContext(fam!.id)) })
        .where(eqFamily(fam!.id));
    }
    const [m] = await testDb.db
      .insert(member)
      .values({ familyId: fam!.id, appleSub: `sub-${fam!.id}`, role: "owner" })
      .returning();
    await testDb.db.insert(familySubscription).values({
      originalTransactionId: `orig-${fam!.id}`,
      familyId: fam!.id,
      subscriberMemberId: m!.id,
      subscriberAppleSub: m!.appleSub,
      productId: `baby.lull.sub.${opts.tier}.monthly`,
      autoRenewProductId: opts.autoRenewProductId ?? `baby.lull.sub.${opts.tier}.monthly`,
      tier: opts.tier,
      status: "active",
      environment: "production",
      currentPeriodEnd: new Date("2027-01-15T12:00:00.000Z"),
    });
    const [reloaded] = await testDb.db.select().from(family).where(eqFamily(fam!.id));
    const entitlement = await resolveEntitlement(testDb.db, fam!.id, now);
    return { fam: reloaded!, entitlement };
  }

  async function addManagedSpend(familyId: string, usd: string) {
    await testDb.db.insert(llmCall).values({
      familyId,
      purpose: "chat",
      model: "managed/standard-model",
      costUsd: usd,
      billingMode: "managed",
      createdAt: new Date("2026-12-14T12:00:00.000Z"),
    });
  }

  it("usesByokExecution is true only for pure BYOK or a managed tier with prefer_byok", async () => {
    const std = await seed({ tier: "standard", preferByok: false });
    expect(usesByokExecution(std.entitlement, false)).toBe(false);
    expect(usesByokExecution(std.entitlement, true)).toBe(true);
    const byok = await seed({ tier: "byok", preferByok: false });
    expect(usesByokExecution(byok.entitlement, false)).toBe(true);
  });

  it("Standard + prefer_byok + key routes byok with the family's model/reasoning and ignores managed step-down", async () => {
    const { fam, entitlement } = await seed({ tier: "standard", preferByok: true, withKey: true });
    await addManagedSpend(fam.id, "50.000000");
    const exec = await resolveExecution(testDb.db, {
      family: fam,
      entitlement,
      callType: "plan",
      isMorningBatch: true,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: FAMILY_KEY,
    });
    expect(exec).toEqual({
      ok: true,
      billingMode: "byok",
      key: FAMILY_KEY,
      model: "byok/custom-model",
      reasoning: "high",
      steppedDown: false,
      isSandbox: false,
    });
  });

  it("Pro + prefer_byok + key routes byok and its spend never counts towards managed step-down", async () => {
    const { fam, entitlement } = await seed({ tier: "pro", preferByok: true, withKey: true });
    const exec = await resolveExecution(testDb.db, {
      family: fam,
      entitlement,
      callType: "chat",
      isMorningBatch: false,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: FAMILY_KEY,
    });
    expect(exec).toMatchObject({ ok: true, billingMode: "byok", model: "byok/custom-model" });
    await testDb.db.insert(llmCall).values({
      familyId: fam.id,
      purpose: "chat",
      model: "byok/custom-model",
      costUsd: "40.000000",
      billingMode: "byok",
      createdAt: new Date("2026-12-14T12:00:00.000Z"),
    });
    expect(
      await isManagedSteppedDown(testDb.db, fam.id, entitlement, now, TEST_MANAGED_CONFIG),
    ).toBe(false);
  });

  it("Standard/Pro + prefer_byok without a key fails closed and never returns the managed key", async () => {
    for (const tier of ["standard", "pro"] as const) {
      const { fam, entitlement } = await seed({ tier, preferByok: true });
      const exec = await resolveExecution(testDb.db, {
        family: fam,
        entitlement,
        callType: "chat",
        isMorningBatch: false,
        now,
        managedConfig: TEST_MANAGED_CONFIG,
        byokKey: undefined,
      });
      expect(exec).toEqual({ ok: false, reason: "no_key" });
      expect(JSON.stringify(exec)).not.toContain(TEST_MANAGED_CONFIG.openrouterKey!);
    }
  });

  it("a pre-saved key during a pending BYOK downgrade (prefer_byok false) stays on managed AI", async () => {
    const { fam, entitlement } = await seed({
      tier: "standard",
      preferByok: false,
      withKey: true,
      autoRenewProductId: "baby.lull.sub.byok.monthly",
    });
    expect(entitlement.isPendingByokDowngrade).toBe(true);
    expect(fam.openrouterKeyEncrypted).not.toBeNull();
    const exec = await resolveExecution(testDb.db, {
      family: fam,
      entitlement,
      callType: "chat",
      isMorningBatch: false,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: FAMILY_KEY,
    });
    expect(exec).toMatchObject({
      ok: true,
      billingMode: "managed",
      key: TEST_MANAGED_CONFIG.openrouterKey,
    });
  });

  it("compact with prefer_byok routes byok with reasoning off (or low when mandatory)", async () => {
    const { fam, entitlement } = await seed({ tier: "standard", preferByok: true, withKey: true });
    const exec = await resolveExecution(testDb.db, {
      family: fam,
      entitlement,
      callType: "compact",
      isMorningBatch: false,
      now,
      managedConfig: TEST_MANAGED_CONFIG,
      byokKey: FAMILY_KEY,
    });
    expect(exec).toMatchObject({
      ok: true,
      billingMode: "byok",
      model: "byok/custom-model",
      reasoning: "off",
      steppedDown: false,
    });
  });
});

import { eq } from "drizzle-orm";
function eqFamily(id: string) {
  return eq(family.id, id);
}
