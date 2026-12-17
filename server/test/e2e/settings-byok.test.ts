/**
 * LUL-7: optional OpenRouter BYOK on Standard & Pro (`family.prefer_byok`).
 *
 * Owners on a managed tier may opt in to their own OpenRouter key. Turning it off wipes the key
 * from the server at once, routing fails closed without a key, and the debug log never reveals
 * the managed model of earlier calls.
 */
import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { family, familySubscription, llmCall } from "@/lib/db/schema";
import { getDeps } from "@/lib/deps";

import { rawRequest, request, setupApi, TEST_MANAGED_KEY } from "../harness";
import { VALID_KEY } from "../openrouter-mock";

const SWITCH_BACK = "switch back to Lull's included AI";

describe("optional BYOK on Standard & Pro", () => {
  const ctx = setupApi();

  const patch = (token: string, body: unknown) =>
    request("PATCH", "/api/settings", { token, body });
  const putKey = (token: string, key: string) =>
    request("PUT", "/api/settings/key", { token, body: { key } });
  const deleteKey = (token: string) => request("DELETE", "/api/settings/key", { token });
  const billing = (token: string) => request("GET", "/api/billing/status", { token });

  async function familyRow(id: string) {
    const [row] = await ctx.db.select().from(family).where(eq(family.id, id));
    return row!;
  }

  async function addCaregiver(ownerToken: string) {
    const created = await request("POST", "/api/invites", { token: ownerToken });
    expect(created.status).toBe(201);
    const caregiver = await ctx.signIn("apple-caregiver-byok", { displayName: "Alex" });
    const accepted = await request("POST", `/api/invites/${created.body.invite.token}/accept`, {
      token: caregiver.token,
      body: {},
    });
    expect(accepted.status).toBe(200);
    expect(accepted.body.member.role).toBe("caregiver");
    return caregiver.token as string;
  }

  it("lets a Standard owner opt in, save a key and choose the model and reasoning", async () => {
    const session = await ctx.signInReady({ tier: "standard", key: false });

    const before = await billing(session.token);
    expect(before.body).toMatchObject({ tier: "standard", preferByok: false, byokKeyNeeded: false });

    const on = await patch(session.token, { preferByok: true });
    expect(on.status).toBe(200);
    expect(on.body.preferByok).toBe(true);
    expect((await familyRow(session.family.id)).preferByok).toBe(true);

    const status = await billing(session.token);
    expect(status.body).toMatchObject({ tier: "standard", preferByok: true, byokKeyNeeded: true });

    const key = await putKey(session.token, VALID_KEY);
    expect(key.status).toBe(200);
    expect(key.body).toMatchObject({ keyMasked: "sk-or-…abcd", preferByok: true });

    const chosen = await patch(session.token, {
      model: "openai/gpt-6.1-sol",
      reasoning: "high",
    });
    expect(chosen.status).toBe(200);
    expect(chosen.body).toMatchObject({
      model: "openai/gpt-6.1-sol",
      reasoning: "high",
      preferByok: true,
    });

    const after = await billing(session.token);
    expect(after.body).toMatchObject({ tier: "standard", preferByok: true, byokKeyNeeded: false });

    const sync = await request("GET", "/api/sync", { token: session.token });
    expect(sync.body.family).toMatchObject({
      model: "openai/gpt-6.1-sol",
      reasoningLevel: "high",
      preferByok: true,
      hasOpenRouterKey: true,
    });
  });

  it("keeps managed defaults: preferByok false, model fields hidden, model changes refused", async () => {
    const session = await ctx.signInReady({ tier: "pro", key: false });
    const settings = await request("GET", "/api/settings", { token: session.token });
    expect(settings.body).toMatchObject({ model: null, reasoning: null, preferByok: false });
    const refused = await patch(session.token, { model: "openai/gpt-6.1-sol" });
    expect(refused.status).toBe(403);
    expect(refused.body.error.code).toBe("managed_tier_fixed_model");
    const keyRefused = await putKey(session.token, VALID_KEY);
    expect(keyRefused.status).toBe(403);
    expect(keyRefused.body.error.code).toBe("managed_tier_no_byok_key");
  });

  it("refuses the opt-in to caregivers, free families and pure BYOK", async () => {
    const owner = await ctx.signInReady({ tier: "standard", key: false });
    const caregiverToken = await addCaregiver(owner.token);

    const caregiverOn = await patch(caregiverToken, { preferByok: true });
    expect(caregiverOn.status).toBe(403);
    expect(caregiverOn.body.error.code).toBe("owner_required");
    const caregiverDelete = await deleteKey(caregiverToken);
    expect(caregiverDelete.status).toBe(403);
    expect(caregiverDelete.body.error.code).toBe("owner_required");
    expect((await familyRow(owner.family.id)).preferByok).toBe(false);

    await ctx.db
      .delete(familySubscription)
      .where(eq(familySubscription.familyId, owner.family.id));
    const freeOn = await patch(owner.token, { preferByok: true });
    expect(freeOn.status).toBe(403);
    expect(freeOn.body.error.code).toBe("subscription_required");

    const byok = await ctx.signInReady({ sub: "apple-sub-pure-byok", tier: "byok" });
    const byokOn = await patch(byok.token, { preferByok: true });
    expect(byokOn.status).toBe(400);
    expect(byokOn.body.error.code).toBe("invalid_setting");
    expect((await familyRow(byok.family.id)).preferByok).toBe(false);
  });

  it("DELETE /api/settings/key wipes the key and the opt-in in one step", async () => {
    const session = await ctx.signInReady({ tier: "standard", key: false });
    await patch(session.token, { preferByok: true });
    await putKey(session.token, VALID_KEY);
    expect((await familyRow(session.family.id)).openrouterKeyEncrypted).not.toBeNull();

    const res = await deleteKey(session.token);
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({
      preferByok: false,
      hasOpenRouterKey: false,
      model: null,
      reasoning: null,
    });
    expect(JSON.stringify(res.body)).not.toContain(VALID_KEY);
    const row = await familyRow(session.family.id);
    expect(row.openrouterKeyEncrypted).toBeNull();
    expect(row.preferByok).toBe(false);

    const status = await billing(session.token);
    expect(status.body).toMatchObject({ tier: "standard", preferByok: false, byokKeyNeeded: false });
  });

  it("PATCH preferByok false also wipes the key, except a key pre-saved for a pending BYOK downgrade", async () => {
    const session = await ctx.signInReady({ tier: "standard", key: false });
    await patch(session.token, { preferByok: true });
    await putKey(session.token, VALID_KEY);

    const off = await patch(session.token, { preferByok: false });
    expect(off.status).toBe(200);
    expect(off.body.preferByok).toBe(false);
    let row = await familyRow(session.family.id);
    expect(row.openrouterKeyEncrypted).toBeNull();
    expect(row.preferByok).toBe(false);

    // A Standard subscriber whose renewal moves to BYOK may save a key early: it stays.
    await ctx.db
      .update(familySubscription)
      .set({ autoRenewProductId: "baby.lull.sub.byok.monthly" })
      .where(eq(familySubscription.familyId, session.family.id));
    const presaved = await putKey(session.token, VALID_KEY);
    expect(presaved.status).toBe(200);
    row = await familyRow(session.family.id);
    expect(row.preferByok).toBe(false);
    expect(row.openrouterKeyEncrypted).not.toBeNull();

    const offAgain = await patch(session.token, { preferByok: false });
    expect(offAgain.status).toBe(200);
    row = await familyRow(session.family.id);
    expect(row.openrouterKeyEncrypted).not.toBeNull();
    expect(row.preferByok).toBe(false);

    // The pre-saved key alone never moves the family off managed AI.
    ctx.openrouter.script({ text: "Aim for a nap around 1:30 PM." });
    const chat = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "When is nap 2?" },
    });
    expect(chat.status).toBe(200);
    expect(ctx.openrouter.chats.at(-1)!.key).toBe(TEST_MANAGED_KEY);
    expect(ctx.openrouter.chats.at(-1)!.body.model).toBe("managed/standard-model");
  });

  for (const [label, turnOff] of [
    ["DELETE /api/settings/key", (token: string) => deleteKey(token)],
    ["PATCH preferByok false", (token: string) => patch(token, { preferByok: false })],
  ] as const) {
    it(`never stores a key when ${label} lands while OpenRouter checks it`, async () => {
      const session = await ctx.signInReady({ tier: "standard", key: false });
      expect((await patch(session.token, { preferByok: true })).status).toBe(200);

      // The owner turns BYOK off on another phone while this phone's key check is in flight.
      const base = getDeps().openrouter;
      let raced = 0;
      ctx.useDeps({
        openrouter: {
          ...base,
          keyInfo: async (key: string) => {
            raced += 1;
            expect((await turnOff(session.token)).status).toBe(200);
            return base.keyInfo(key);
          },
        },
      });

      const res = await putKey(session.token, VALID_KEY);
      expect(raced).toBe(1);
      expect(res.status).toBe(403);
      expect(res.body.error.code).toBe("managed_tier_no_byok_key");
      const row = await familyRow(session.family.id);
      expect(row.openrouterKeyEncrypted).toBeNull();
      expect(row.preferByok).toBe(false);
    });
  }

  it("debug calls show the family's own BYOK rows but keep earlier managed rows redacted", async () => {
    const session = await ctx.signInReady({ tier: "standard", key: false });

    ctx.openrouter.script({
      text: "Aim for a nap around 1:30 PM.",
      usage: { prompt_tokens: 500, completion_tokens: 80, cost: 0.02 },
    });
    expect(
      (await request("POST", "/api/chat", { token: session.token, body: { text: "Nap?" } }))
        .status,
    ).toBe(200);

    await patch(session.token, { preferByok: true });
    await putKey(session.token, VALID_KEY);
    await ctx.advance(1_000);
    ctx.openrouter.script({
      text: "Bedtime around 7 PM.",
      usage: { prompt_tokens: 400, completion_tokens: 60, cost: 0.01 },
    });
    expect(
      (await request("POST", "/api/chat", { token: session.token, body: { text: "Bedtime?" } }))
        .status,
    ).toBe(200);
    expect(ctx.openrouter.chats.at(-1)!.key).toBe(VALID_KEY);
    expect(ctx.openrouter.chats.at(-1)!.body.provider).toBeUndefined();

    const rows = await ctx.db
      .select()
      .from(llmCall)
      .where(eq(llmCall.familyId, session.family.id));
    expect(rows.map((r) => r.billingMode).sort()).toEqual(["byok", "managed"]);

    const debug = await request("GET", "/api/debug/calls", { token: session.token });
    expect(debug.status).toBe(200);
    const byokRow = debug.body.find((c: { id: string }) =>
      rows.some((r) => r.id === c.id && r.billingMode === "byok"),
    );
    const managedRow = debug.body.find((c: { id: string }) =>
      rows.some((r) => r.id === c.id && r.billingMode === "managed"),
    );
    expect(byokRow).toMatchObject({ model: "anthropic/claude-sonnet-5.5", costUsd: 0.01 });
    expect(byokRow.reasoning).toBeDefined();
    expect(managedRow.model).toBeUndefined();
    expect(managedRow.reasoning).toBeUndefined();
    expect(managedRow.costUsd).toBeUndefined();
    expect(managedRow.estimated).toBeUndefined();
    expect(JSON.stringify(debug.body)).not.toContain("managed/");

    // Turning BYOK off again redacts everything.
    await deleteKey(session.token);
    const off = await request("GET", "/api/debug/calls", { token: session.token });
    for (const call of off.body) expect(call.model).toBeUndefined();
  });

  it("fails closed without a key: chat answers 409 no_key, never the managed key", async () => {
    const session = await ctx.signInReady({ tier: "standard", key: false });
    await patch(session.token, { preferByok: true });

    const chat = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "When is nap 2?" },
    });
    expect(chat.status).toBe(409);
    expect(chat.body.error.code).toBe("no_key");

    const sse = await rawRequest("POST", "/api/chat", {
      token: session.token,
      body: { text: "When is nap 2?" },
      headers: { accept: "text/event-stream" },
    });
    expect(sse.status).toBe(409);
    expect((await sse.json()).error.code).toBe("no_key");

    const plan = await request("POST", "/api/plan", {
      token: session.token,
      body: { reason: "manual" },
    });
    expect(plan.status).toBe(409);
    expect(plan.body.error.code).toBe("no_key");
    expect(ctx.openrouter.chats).toHaveLength(0);
  });

  it("ignores managed step-down while BYOK is on", async () => {
    const session = await ctx.signInReady({ tier: "standard", key: false });
    await ctx.db.insert(llmCall).values({
      familyId: session.family.id,
      purpose: "chat",
      model: "managed/standard-model",
      costUsd: "50.000000",
      billingMode: "managed",
      createdAt: new Date(ctx.now().getTime() - 86_400_000),
    });
    expect((await billing(session.token)).body.steppedDown).toBe(true);

    await patch(session.token, { preferByok: true });
    await putKey(session.token, VALID_KEY);
    expect((await billing(session.token)).body.steppedDown).toBe(false);

    ctx.openrouter.script({ text: "Aim for a nap around 1:30 PM." });
    const sse = await rawRequest("POST", "/api/chat", {
      token: session.token,
      body: { text: "When is nap 2?" },
      headers: { accept: "text/event-stream" },
    });
    expect(sse.status).toBe(200);
    await sse.text();
    const last = ctx.openrouter.chats.at(-1)!;
    expect(last.key).toBe(VALID_KEY);
    expect(last.body.model).toBe("anthropic/claude-sonnet-5.5");
  });

  for (const [status, expected] of [
    [
      402,
      "Your OpenRouter key has no remaining credit. Check your key in Settings, or switch back to Lull's included AI.",
    ],
    [
      401,
      "OpenRouter no longer accepts your key. Enter a new key in Settings, or switch back to Lull's included AI.",
    ],
  ] as const) {
    it(`fails closed on OpenRouter ${status} with neutral copy and no managed retry`, async () => {
      const session = await ctx.signInReady({ tier: "standard", key: false });
      await patch(session.token, { preferByok: true });
      await putKey(session.token, VALID_KEY);

      ctx.openrouter.script({ fail: status, message: "upstream says no" });
      const chat = await request("POST", "/api/chat", {
        token: session.token,
        body: { text: "What about bedtime?" },
      });
      expect(chat.status).toBe(200);
      const text = chat.body.messages.map((m: { text?: string }) => m.text ?? "").join(" ");
      expect(text).toContain(expected);
      expect(text).toContain(SWITCH_BACK);
      expect(text.toLowerCase()).not.toMatch(/buy|purchase|top up|https?:\/\//);
      expect(ctx.openrouter.chats.every((c) => c.key === VALID_KEY)).toBe(true);
      expect(ctx.openrouter.chats.some((c) => c.key === TEST_MANAGED_KEY)).toBe(false);
    });
  }
});
