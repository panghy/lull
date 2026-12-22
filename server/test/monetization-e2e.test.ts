import { randomUUID } from "node:crypto";

import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { appAccountTokenForAppleSub } from "@/lib/billing/products";
import { compactIfNeeded } from "@/lib/chat/compact";
import { COMPACT_SLACK_TURNS, VERBATIM_TURNS } from "@/lib/chat/store";
import {
  chatMessage,
  entitlementOverride,
  family,
  familySubscription,
  llmCall,
  nudge,
  question,
} from "@/lib/db/schema";
import { fireNudge } from "@/lib/nudges/fire";
import { syncNudges } from "@/lib/nudges/sync";
import { CHAT_FAILED_TEXT } from "@/lib/planner/turn";
import type { ApnsClient } from "@/lib/push/apns";
import type { QStashClient } from "@/lib/qstash";

import { rawRequest, request, setupApi } from "./harness";
import { VALID_KEY } from "./openrouter-mock";

describe("monetization runtime e2e (routing, redaction, lapse gating, exit paths)", () => {
  const ctx = setupApi();

  async function grantSubscription(
    session: { family: { id: string }; member: { id: string }; token: string },
    tier: "byok" | "standard" | "pro",
    opts: {
      sub?: string;
      status?: "active" | "trial" | "grace_period";
      autoRenewProductId?: string | null;
      origTx?: string;
    } = {},
  ) {
    const sub = opts.sub ?? `sub-${session.member.id}`;
    const origTx = opts.origTx ?? `orig-${randomUUID()}`;
    await ctx.db.insert(familySubscription).values({
      originalTransactionId: origTx,
      familyId: session.family.id,
      subscriberMemberId: session.member.id,
      subscriberAppleSub: sub,
      appAccountToken: appAccountTokenForAppleSub(sub),
      productId: `baby.lull.sub.${tier}.monthly`,
      tier,
      status: opts.status ?? "active",
      environment: "production",
      currentPeriodEnd: new Date("2027-01-15T12:00:00.000Z"),
      autoRenewProductId: opts.autoRenewProductId ?? `baby.lull.sub.${tier}.monthly`,
    });
    return origTx;
  }

  it("gates lapsed/free families with HTTP 402 subscription_required (before SSE), keeps manual logging & doctor-lines free, and blocks stale nudges", async () => {
    const session = await ctx.signInReady({ key: false, tier: "free" });

    // POST /api/plan -> 402
    const planRes = await request("POST", "/api/plan", {
      token: session.token,
      body: { reason: "manual" },
    });
    expect(planRes.status).toBe(402);
    expect(planRes.body.error.code).toBe("subscription_required");

    // POST /api/chat (JSON) -> 402
    const chatRes = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "When should he nap?" },
    });
    expect(chatRes.status).toBe(402);
    expect(chatRes.body.error.code).toBe("subscription_required");

    // POST /api/chat (SSE) -> HTTP 402 BEFORE opening stream
    const sseRes = await rawRequest("POST", "/api/chat", {
      token: session.token,
      body: { text: "When should he nap?" },
      headers: { accept: "text/event-stream" },
    });
    expect(sseRes.status).toBe(402);
    expect((await sseRes.json()).error.code).toBe("subscription_required");

    // POST /api/onboarding/questions -> 402
    const qRes = await request("POST", "/api/onboarding/questions", { token: session.token });
    expect(qRes.status).toBe(402);
    expect(qRes.body.error.code).toBe("subscription_required");

    // Manual logging stays free forever and makes ZERO LLM calls
    const evRes = await request("POST", "/api/events", {
      token: session.token,
      body: {
        events: [
          {
            id: randomUUID(),
            type: "sleep",
            startAt: "2026-12-08T10:00:00Z",
            endAt: "2026-12-08T11:00:00Z",
          },
        ],
      },
    });
    expect(evRes.status).toBe(200);
    expect(ctx.openrouter.chats.length).toBe(0);

    // Answering a question on free persists answers & doctor safety line without calling LLM
    const [qRow] = await ctx.db
      .insert(question)
      .values({
        babyId: session.baby.id,
        questions: [{ id: "q1", text: "How is he feeling?", options: ["Fine", "Fever"], allowText: true }],
        askedAt: ctx.now(),
        expiresAt: new Date("2026-12-09T12:00:00.000Z"),
        status: "open",
      })
      .returning();
    const ansRes = await request("POST", `/api/questions/${qRow!.id}/answers`, {
      token: session.token,
      body: { answers: [{ itemId: "q1", text: "High fever of 103F", skipped: false }] },
    });
    expect(ansRes.status).toBe(200);
    expect(ctx.openrouter.chats.length).toBe(0);
    expect(
      ansRes.body.messages.some((m: { safety?: string }) => m.safety === "doctor"),
    ).toBe(true);

    // Nudges defense-in-depth: fireNudge skips & syncNudges cancels pending nudges when free
    const pushes: unknown[] = [];
    const cancelled: string[] = [];
    const fakeQStash: QStashClient = {
      async publish() {
        return "q-1";
      },
      async cancel(id) {
        cancelled.push(id);
      },
      async verify() {
        return true;
      },
    };
    const fakeApns: ApnsClient = {
      async send(msg) {
        pushes.push(msg);
        return { ok: true };
      },
    };
    ctx.useDeps({ qstash: fakeQStash, apns: fakeApns, publicBaseUrl: "https://lull.family" });

    const [staleNudge] = await ctx.db
      .insert(nudge)
      .values({
        babyId: session.baby.id,
        fireAt: ctx.now(),
        kind: "must_put_down",
        title: "Put down",
        text: "Time for nap",
        qstashId: "qs-stale-1",
        status: "pending",
      })
      .returning();

    const fired = await fireNudge(staleNudge!.id, session.baby.id);
    expect(fired).toEqual({ outcome: "skipped", reason: "subscription lapsed" });
    expect(pushes).toEqual([]);

    await ctx.db.insert(nudge).values({
      babyId: session.baby.id,
      fireAt: new Date("2026-12-08T15:00:00.000Z"),
      kind: "must_put_down",
      title: "Put down",
      text: "Time for nap",
      qstashId: "qs-stale-2",
      status: "pending",
    });
    const synced = await syncNudges(session.baby.id);
    expect(synced.cancelled).toBe(1);
    expect(cancelled).toEqual(["qs-stale-2"]);
  });

  it("routes managed tiers deterministically, logs billing_mode='managed', and leaks zero model IDs, costs, or OpenRouter copy", async () => {
    // Seed a Standard family that ALSO has a preserved openrouterKeyEncrypted (upgraded from BYOK)
    const session = await ctx.signInReady({ sub: "sub-std-leak", tier: "byok" });
    await ctx.db
      .update(familySubscription)
      .set({
        productId: "baby.lull.sub.standard.monthly",
        tier: "standard",
        autoRenewProductId: "baby.lull.sub.standard.monthly",
      })
      .where(eq(familySubscription.familyId, session.family.id));

    // GET /api/settings skips OpenRouter keyInfo/creditsLeftUsd and nulls BYOK-only fields
    const keyCallsBefore = ctx.openrouter.requests.filter(
      (r) => r === "GET /key" || r === "GET /credits",
    ).length;
    const settingsRes = await request("GET", "/api/settings", { token: session.token });
    expect(settingsRes.status).toBe(200);
    const keyCallsAfter = ctx.openrouter.requests.filter(
      (r) => r === "GET /key" || r === "GET /credits",
    ).length;
    expect(keyCallsAfter).toBe(keyCallsBefore);
    expect(settingsRes.body.model).toBeNull();
    expect(settingsRes.body.reasoning).toBeNull();
    expect(settingsRes.body.todayCostUsd).toBeNull();
    expect(settingsRes.body.shortlist).toEqual([]);
    expect(settingsRes.body.creditLeftUsd).toBeUndefined();

    // GET /api/sync -> familyJson omits/nulls model & reasoningLevel on managed tier
    const syncRes = await request("GET", "/api/sync", { token: session.token });
    expect(syncRes.status).toBe(200);
    expect(syncRes.body.family.model).toBeNull();
    expect(syncRes.body.family.reasoningLevel).toBeNull();

    // PATCH /api/settings rejects model/reasoning edits with 403 managed_tier_fixed_model
    const patchRes = await request("PATCH", "/api/settings", {
      token: session.token,
      body: { model: "openai/gpt-6.1-sol" },
    });
    expect(patchRes.status).toBe(403);
    expect(patchRes.body.error.code).toBe("managed_tier_fixed_model");

    // PUT /api/settings/key rejected on managed without pending BYOK downgrade
    const keyBlocked = await request("PUT", "/api/settings/key", {
      token: session.token,
      body: { key: VALID_KEY },
    });
    expect(keyBlocked.status).toBe(403);
    expect(keyBlocked.body.error.code).toBe("managed_tier_no_byok_key");

    // Allow PUT /api/settings/key when auto_renew_product_id is BYOK (pending downgrade)
    await ctx.db
      .update(familySubscription)
      .set({ autoRenewProductId: "baby.lull.sub.byok.monthly" })
      .where(eq(familySubscription.familyId, session.family.id));
    const keyAllowed = await request("PUT", "/api/settings/key", {
      token: session.token,
      body: { key: VALID_KEY },
    });
    expect(keyAllowed.status).toBe(200);

    // Chat turn uses Standard managed model (Sonnet-class) and logs billing_mode="managed"
    ctx.openrouter.script({
      text: "Aim for a nap around 1:30 PM.",
      usage: { prompt_tokens: 500, completion_tokens: 80, cost: 0.02 },
    });
    const chatOk = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "When is nap 2?" },
    });
    expect(chatOk.status).toBe(200);
    expect(ctx.openrouter.chats.at(-1)!.body.model).toBe("managed/standard-model");
    expect(ctx.openrouter.chats.at(-1)!.body.provider).toEqual({
      data_collection: "deny",
      zdr: true,
      ignore: ["io-net"],
    });

    // Advance past 20s debounce; routine event re-plan (sleep start) uses Fast model on Standard
    await ctx.advance(30_000);
    ctx.openrouter.script({
      text: "Sleep started.",
      usage: { prompt_tokens: 400, completion_tokens: 50, cost: 0.005 },
    });
    await request("POST", "/api/events", {
      token: session.token,
      body: {
        events: [
          {
            id: randomUUID(),
            type: "sleep",
            startAt: "2026-12-08T12:00:20Z",
          },
        ],
      },
    });
    expect(ctx.openrouter.chats.at(-1)!.body.model).toBe("managed/fast-model");
    expect(ctx.openrouter.chats.at(-1)!.body.provider).toEqual({
      data_collection: "deny",
      zdr: true,
      ignore: ["io-net"],
    });

    // Move clock past 20s debounce and log day_start -> morning batch uses Standard model
    await ctx.advance(30_000);
    ctx.openrouter.script({
      text: "Good morning!",
      usage: { prompt_tokens: 400, completion_tokens: 50, cost: 0.02 },
    });
    await request("POST", "/api/events", {
      token: session.token,
      body: {
        events: [{ id: randomUUID(), type: "day_start", startAt: "2026-12-08T12:00:55Z" }],
      },
    });
    expect(ctx.openrouter.chats.at(-1)!.body.model).toBe("managed/standard-model");
    expect(ctx.openrouter.chats.at(-1)!.body.provider).toEqual({
      data_collection: "deny",
      zdr: true,
      ignore: ["io-net"],
    });

    // GET /api/debug/calls redacts model, reasoning, costUsd for managed tier
    const debugRes = await request("GET", "/api/debug/calls", { token: session.token });
    expect(debugRes.status).toBe(200);
    expect(debugRes.body.length).toBeGreaterThan(0);
    for (const call of debugRes.body) {
      expect(call.model).toBeUndefined();
      expect(call.reasoning).toBeUndefined();
      expect(call.costUsd).toBeUndefined();
      expect(call.estimated).toBeUndefined();
    }

    // Check llm_call rows have billing_mode="managed"
    const callRows = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id));
    expect(callRows.every((r) => r.billingMode === "managed")).toBe(true);

    // Managed-tier non-founder GET /api/debug/calls redacts vendor/OpenRouter error detail on failed calls
    // while keeping timeout reasons (idle_timeout/total_timeout) and full DB rows for diagnostics.
    // LUL-119: the 503 outlasts the one quick retry of its turn.
    ctx.openrouter.script(
      { fail: 503, message: "Provider returned error (Google: gemini overloaded)" },
      { fail: 503, message: "Provider returned error (Google: gemini overloaded)" },
      { fail: "timeout" },
    );
    await ctx.advance(1_000);
    await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "Check nap time?" },
    });
    await ctx.advance(1_000);
    await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "Still there?" },
    });
    const managedErrDebug = await request("GET", "/api/debug/calls", { token: session.token });
    expect(managedErrDebug.status).toBe(200);
    expect(managedErrDebug.body[0]).toMatchObject({
      outcome: "timeout",
      validation: "total_timeout",
    });
    // A managed tier reads the kind only: the HTTP status stays in the database (LUL-119).
    expect(managedErrDebug.body[1]).toMatchObject({
      outcome: "unavailable",
      validation: null,
    });
    expect(managedErrDebug.body[2]).toMatchObject({
      outcome: "unavailable",
      validation: null,
    });
    expect(JSON.stringify(managedErrDebug.body).toLowerCase()).not.toContain("google");
    expect(JSON.stringify(managedErrDebug.body).toLowerCase()).not.toContain("gemini");
    expect(JSON.stringify(managedErrDebug.body).toLowerCase()).not.toContain("openrouter");

    // DB rows still record the full diagnostic detail.
    const dbErrRows = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id));
    expect(
      dbErrRows.some(
        (r) =>
          r.outcome === "unavailable:503" &&
          r.validation === "http 503: Provider returned error (Google: gemini overloaded)",
      ),
    ).toBe(true);

    // Founder override sees full details in GET /api/debug/calls (including failure validation)
    await ctx.db.insert(entitlementOverride).values({
      familyId: session.family.id,
      tier: "pro",
      reason: "founder",
    });
    const founderDebug = await request("GET", "/api/debug/calls", { token: session.token });
    expect(founderDebug.status).toBe(200);
    expect(founderDebug.body[0].model).toBe("managed/standard-model");
    expect(founderDebug.body[1]).toMatchObject({
      outcome: "unavailable:503",
      validation: "http 503: Provider returned error (Google: gemini overloaded)",
    });

    // problemToFix on managed tier NEVER leaks OpenRouter credit/key/model-refusal copy
    ctx.openrouter.script({ fail: 402, message: "Insufficient OpenRouter credits" });
    const errChat = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "What about bedtime?" },
    });
    expect(errChat.status).toBe(200);
    const replyText = errChat.body.messages
      .map((m: { text?: string }) => m.text ?? "")
      .join(" ");
    expect(replyText).toContain(CHAT_FAILED_TEXT);
    expect(replyText.toLowerCase()).not.toContain("openrouter");
    expect(replyText.toLowerCase()).not.toContain("credit");
  });

  it("handles all four family-exit paths consistently (leaveFamily, DELETE /api/account, removeMember, acceptInvite)", async () => {
    // 1. removeMember removing the payer detaches subscription & grants 7-day grace
    const payer1 = await ctx.signIn("sub-exit-payer-1");
    const inv1 = await request("POST", "/api/invites", { token: payer1.token });
    const coOwner1 = await ctx.signIn("sub-exit-co-1");
    await request("POST", `/api/invites/${inv1.body.invite.token}/accept`, {
      token: coOwner1.token,
    });
    await request("POST", `/api/members/${coOwner1.member.id}/owner`, { token: payer1.token });
    const orig1 = await grantSubscription(payer1, "standard", { sub: "sub-exit-payer-1" });

    const rmRes = await request("DELETE", `/api/members/${payer1.member.id}`, {
      token: coOwner1.token,
    });
    expect(rmRes.status).toBe(204);

    const [sub1] = await ctx.db
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, orig1));
    expect(sub1!.familyId).toBeNull();
    expect(sub1!.subscriberMemberId).toBeNull();
    expect(sub1!.subscriberAppleSub).toBe("sub-exit-payer-1");

    const [fam1] = await ctx.db.select().from(family).where(eq(family.id, payer1.family.id));
    expect(fam1!.transitionGraceUntil?.toISOString()).toBe("2026-12-15T12:00:00.000Z");

    // 2. DELETE /api/account as sole owner with remaining caregiver auto-promotes, detaches, grants 7d grace
    const payer2 = await ctx.signIn("sub-exit-payer-2");
    const inv2 = await request("POST", "/api/invites", { token: payer2.token });
    const cg2 = await ctx.signIn("sub-exit-cg-2");
    await request("POST", `/api/invites/${inv2.body.invite.token}/accept`, { token: cg2.token });
    const orig2 = await grantSubscription(payer2, "pro", { sub: "sub-exit-payer-2" });

    expect((await request("DELETE", "/api/account", { token: payer2.token })).status).toBe(204);
    const [sub2] = await ctx.db
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, orig2));
    expect(sub2!.familyId).toBeNull();
    expect(sub2!.subscriberAppleSub).toBe("sub-exit-payer-2");
    const [fam2] = await ctx.db.select().from(family).where(eq(family.id, payer2.family.id));
    expect(fam2!.transitionGraceUntil?.toISOString()).toBe("2026-12-15T12:00:00.000Z");

    // 3. POST /api/account/leave as co-owner payer detaches & grants 7d grace
    const payer3 = await ctx.signIn("sub-exit-payer-3");
    const inv3 = await request("POST", "/api/invites", { token: payer3.token });
    const co3 = await ctx.signIn("sub-exit-co-3");
    await request("POST", `/api/invites/${inv3.body.invite.token}/accept`, { token: co3.token });
    await request("POST", `/api/members/${co3.member.id}/owner`, { token: payer3.token });
    const orig3 = await grantSubscription(payer3, "standard", { sub: "sub-exit-payer-3" });

    expect((await request("POST", "/api/account/leave", { token: payer3.token })).status).toBe(204);
    const [sub3] = await ctx.db
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, orig3));
    expect(sub3!.familyId).toBeNull();
    expect(sub3!.subscriberAppleSub).toBe("sub-exit-payer-3");
    const [fam3] = await ctx.db.select().from(family).where(eq(family.id, payer3.family.id));
    expect(fam3!.transitionGraceUntil?.toISOString()).toBe("2026-12-15T12:00:00.000Z");

    // 4. acceptInvite: familyHasData() protects solo family with active subscription, and joining
    // an already-covered target family detaches payer's sub without overwriting target's sub.
    const targetOwner = await ctx.signIn("sub-target-owner");
    const targetOrig = await grantSubscription(targetOwner, "pro", { sub: "sub-target-owner" });
    const invTarget = await request("POST", "/api/invites", { token: targetOwner.token });

    const soloPayer = await ctx.signIn("sub-solo-payer");
    const soloOrig = await grantSubscription(soloPayer, "standard", { sub: "sub-solo-payer" });

    // Without leaveAndDelete: blocked with 409 leave_confirmation_required
    const blockedJoin = await request("POST", `/api/invites/${invTarget.body.invite.token}/accept`, {
      token: soloPayer.token,
    });
    expect(blockedJoin.status).toBe(409);
    expect(blockedJoin.body.error.code).toBe("leave_confirmation_required");

    // With leaveAndDelete: succeeds, detaches soloPayer's sub, preserves target's sub, warns duplicate
    const okJoin = await request("POST", `/api/invites/${invTarget.body.invite.token}/accept`, {
      token: soloPayer.token,
      body: { leaveAndDelete: true },
    });
    expect(okJoin.status).toBe(200);
    expect(okJoin.body.duplicateSubscriptionWarning).toBe(true);

    const [soloSubAfter] = await ctx.db
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, soloOrig));
    expect(soloSubAfter!.familyId).toBeNull();
    expect(soloSubAfter!.subscriberAppleSub).toBe("sub-solo-payer");

    const [targetSubAfter] = await ctx.db
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, targetOrig));
    expect(targetSubAfter!.familyId).toBe(targetOwner.family.id);
    expect(targetSubAfter!.tier).toBe("pro");

    // 5. acceptInvite also warns duplicateSubscriptionWarning when caller already has a detached active sub
    const detachedPayer = await ctx.signIn("sub-detached-joiner");
    await ctx.db.insert(familySubscription).values({
      originalTransactionId: `orig-det-${randomUUID()}`,
      familyId: null,
      subscriberMemberId: null,
      subscriberAppleSub: "sub-detached-joiner",
      appAccountToken: appAccountTokenForAppleSub("sub-detached-joiner"),
      productId: "baby.lull.sub.standard.monthly",
      tier: "standard",
      status: "active",
      environment: "production",
      currentPeriodEnd: new Date("2027-01-15T12:00:00.000Z"),
    });
    const invTarget2 = await request("POST", "/api/invites", { token: targetOwner.token });
    const detachedJoin = await request("POST", `/api/invites/${invTarget2.body.invite.token}/accept`, {
      token: detachedPayer.token,
    });
    expect(detachedJoin.status).toBe(200);
    expect(detachedJoin.body.duplicateSubscriptionWarning).toBe(true);
  });

  it("preserves parent answers and medical safety doctorLine when answerQuestion hits 429 cap, and returns steppedDown on POST /api/billing/sync", async () => {
    const session = await ctx.signInReady({ sub: "sub-safety-cap", tier: "standard", key: false });

    // Seed $7.00 managed spend (above $6.50 Standard step-down) and 20 chat calls in the last hour
    await ctx.db.insert(llmCall).values(
      Array.from({ length: 20 }, (_, i) => ({
        familyId: session.family.id,
        purpose: "chat" as const,
        model: "managed/standard-model",
        costUsd: i === 0 ? "7.000000" : "0.010000",
        billingMode: "managed" as const,
        createdAt: new Date(ctx.now().getTime() - (i + 1) * 60_000),
      })),
    );

    // POST /api/billing/sync must preserve steppedDown: true (matching GET /api/billing/status)
    const txJws = ctx.storeKit.signTransaction({
      originalTransactionId: `test-orig-${session.family.id}`,
      productId: "baby.lull.sub.standard.monthly",
      appAccountToken: appAccountTokenForAppleSub("sub-safety-cap"),
      expiresDate: new Date("2027-01-15T12:00:00.000Z"),
      signedDate: ctx.now(),
    });
    const rnJws = ctx.storeKit.signRenewalInfo({
      originalTransactionId: `test-orig-${session.family.id}`,
      autoRenewProductId: "baby.lull.sub.standard.monthly",
      signedDate: ctx.now(),
    });
    const syncBilling = await request("POST", "/api/billing/sync", {
      token: session.token,
      body: { signedTransactionInfo: txJws, signedRenewalInfo: rnJws },
    });
    expect(syncBilling.status).toBe(200);
    expect(syncBilling.body.steppedDown).toBe(true);

    // Answering a fever check-in while chat burst-capped (429) must NOT drop the answer or doctorLine
    const [qRow] = await ctx.db
      .insert(question)
      .values({
        babyId: session.baby.id,
        questions: [{ id: "q1", text: "How is he feeling?", options: ["Fine", "Fever"], allowText: true }],
        askedAt: ctx.now(),
        expiresAt: new Date("2026-12-09T12:00:00.000Z"),
        status: "open",
      })
      .returning();
    const ansRes = await request("POST", `/api/questions/${qRow!.id}/answers`, {
      token: session.token,
      body: { answers: [{ itemId: "q1", text: "High fever of 103F", skipped: false }] },
    });
    expect(ansRes.status).toBe(200);
    expect(ctx.openrouter.chats.length).toBe(0);
    expect(
      ansRes.body.messages.some((m: { safety?: string }) => m.safety === "doctor"),
    ).toBe(true);
  });

  it("enforces ZDR + ignore io-net provider preferences on managed turn/plan calls across Standard, Pro, and Fast slots, and omits provider on BYOK", async () => {
    const expectedManagedProvider = {
      data_collection: "deny",
      zdr: true,
      ignore: ["io-net"],
    };

    // Managed Standard tier: chat -> Standard slot, plan -> Fast slot
    const managedStd = await ctx.signInReady({ sub: "sub-zdr-turn-std", tier: "standard", key: false });
    ctx.openrouter.script({ text: "Managed Standard reply." });
    const stdChat = await request("POST", "/api/chat", {
      token: managedStd.token,
      body: { text: "How are naps looking?" },
    });
    expect(stdChat.status).toBe(200);
    expect(ctx.openrouter.chats.at(-1)!.body.model).toBe("managed/standard-model");
    expect(ctx.openrouter.chats.at(-1)!.body.provider).toEqual(expectedManagedProvider);

    ctx.openrouter.script({ text: "Managed Fast plan." });
    const stdPlan = await request("POST", "/api/plan", {
      token: managedStd.token,
      body: { reason: "manual" },
    });
    expect(stdPlan.status).toBe(200);
    expect(ctx.openrouter.chats.at(-1)!.body.model).toBe("managed/fast-model");
    expect(ctx.openrouter.chats.at(-1)!.body.provider).toEqual(expectedManagedProvider);

    // Managed Pro tier: chat -> Pro slot, plan -> Standard slot
    const managedPro = await ctx.signInReady({ sub: "sub-zdr-turn-pro", tier: "pro", key: false });
    ctx.openrouter.script({ text: "Managed Pro reply." });
    const proChat = await request("POST", "/api/chat", {
      token: managedPro.token,
      body: { text: "Any bedtime tips?" },
    });
    expect(proChat.status).toBe(200);
    expect(ctx.openrouter.chats.at(-1)!.body.model).toBe("managed/pro-model");
    expect(ctx.openrouter.chats.at(-1)!.body.provider).toEqual(expectedManagedProvider);

    ctx.openrouter.script({ text: "Managed Pro plan." });
    const proPlan = await request("POST", "/api/plan", {
      token: managedPro.token,
      body: { reason: "manual" },
    });
    expect(proPlan.status).toBe(200);
    expect(ctx.openrouter.chats.at(-1)!.body.model).toBe("managed/standard-model");
    expect(ctx.openrouter.chats.at(-1)!.body.provider).toEqual(expectedManagedProvider);

    // BYOK tier: turn.ts (chat & plan) MUST omit provider completely
    const byok = await ctx.signInReady({ sub: "sub-zdr-turn-byok", tier: "byok" });
    ctx.openrouter.script({ text: "BYOK reply." });
    const byokChat = await request("POST", "/api/chat", {
      token: byok.token,
      body: { text: "How are naps looking?" },
    });
    expect(byokChat.status).toBe(200);
    expect("provider" in ctx.openrouter.chats.at(-1)!.body).toBe(false);
    expect(ctx.openrouter.chats.at(-1)!.body.provider).toBeUndefined();

    ctx.openrouter.script({ text: "BYOK plan." });
    const byokPlan = await request("POST", "/api/plan", {
      token: byok.token,
      body: { reason: "manual" },
    });
    expect(byokPlan.status).toBe(200);
    expect("provider" in ctx.openrouter.chats.at(-1)!.body).toBe(false);
    expect(ctx.openrouter.chats.at(-1)!.body.provider).toBeUndefined();
  });

  it("enforces ZDR + ignore io-net provider preferences on managed compaction calls (Standard & Pro) and omits provider on BYOK", async () => {
    const expectedManagedProvider = {
      data_collection: "deny",
      zdr: true,
      ignore: ["io-net"],
    };

    const seedTurns = async (babyId: string) => {
      const rows = [];
      for (let i = 0; i <= VERBATIM_TURNS + COMPACT_SLACK_TURNS + 1; i += 1) {
        const atTime = new Date(ctx.now().getTime() - (60 - i) * 60_000);
        rows.push(
          {
            babyId,
            kind: "parent" as const,
            visible: true,
            content: { text: `msg ${i}` },
            createdAt: atTime,
          },
          {
            babyId,
            kind: "model_text" as const,
            visible: true,
            content: { text: `reply ${i}` },
            createdAt: atTime,
          },
        );
      }
      await ctx.db.insert(chatMessage).values(rows);
    };

    const managedStd = await ctx.signInReady({ sub: "sub-zdr-compact-std", tier: "standard", key: false });
    await seedTurns(managedStd.baby.id);
    ctx.openrouter.script({ text: "Managed Standard compacted summary." });
    expect(await compactIfNeeded(managedStd.family.id, managedStd.baby.id)).toBe(true);
    expect(ctx.openrouter.chats.at(-1)!.body.model).toBe("managed/fast-model");
    expect(ctx.openrouter.chats.at(-1)!.body.provider).toEqual(expectedManagedProvider);

    const managedPro = await ctx.signInReady({ sub: "sub-zdr-compact-pro", tier: "pro", key: false });
    await seedTurns(managedPro.baby.id);
    ctx.openrouter.script({ text: "Managed Pro compacted summary." });
    expect(await compactIfNeeded(managedPro.family.id, managedPro.baby.id)).toBe(true);
    expect(ctx.openrouter.chats.at(-1)!.body.model).toBe("managed/fast-model");
    expect(ctx.openrouter.chats.at(-1)!.body.provider).toEqual(expectedManagedProvider);

    const byok = await ctx.signInReady({ sub: "sub-zdr-compact-byok", tier: "byok" });
    await seedTurns(byok.baby.id);
    ctx.openrouter.script({ text: "BYOK compacted summary." });
    expect(await compactIfNeeded(byok.family.id, byok.baby.id)).toBe(true);
    expect("provider" in ctx.openrouter.chats.at(-1)!.body).toBe(false);
    expect(ctx.openrouter.chats.at(-1)!.body.provider).toBeUndefined();
  });
});
