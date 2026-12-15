import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";

import { eq, sql } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { baby, device, event, family, invite, member, nudge } from "@/lib/db/schema";
import { GET as joinFallbackGet } from "@/app/join/[token]/route";
import { hashInviteToken } from "@/lib/invites";
import type { ApnsClient, ApnsResult } from "@/lib/push/apns";
import type { QStashClient } from "@/lib/qstash";

import { request, setupApi } from "../harness";

interface SentPush {
  token: string;
  payload: Record<string, unknown>;
  pushType: string;
  priority: number;
}

function fakeApns() {
  const sent: SentPush[] = [];
  const client: ApnsClient = {
    async send(input): Promise<ApnsResult> {
      sent.push({
        token: input.deviceToken,
        payload: input.payload,
        pushType: input.pushType ?? "alert",
        priority: input.priority ?? 10,
      });
      return { ok: true };
    },
  };
  return { sent, client };
}

function fakeQStash() {
  const cancelled: string[] = [];
  const client: QStashClient = {
    async publish() {
      return `qmsg-${randomUUID()}`;
    },
    async cancel(messageId) {
      cancelled.push(messageId);
    },
    async verify() {
      return true;
    },
  };
  return { cancelled, client };
}

const apnsTokenFor = (n: number) => n.toString(16).padStart(64, "a");

describe("caregiver invites (QR) and member management", () => {
  const ctx = setupApi();

  it("creates a 24 h single-use invite (storing only the hash), previews only inviter + baby names, and lets a new user join", async () => {
    const apns = fakeApns();
    ctx.useDeps({ apns: apns.client });

    // Parent A signs in, sets displayName, names two babies, and registers an APNs token.
    const parentA = await ctx.signIn("apple-parent-a", {
      displayName: "Sam",
      device: { apnsToken: apnsTokenFor(1), apnsEnvironment: "sandbox" },
    });
    const tokenA = parentA.token as string;
    const babyA1 = parentA.baby.id as string;
    await request("PATCH", `/api/babies/${babyA1}`, {
      token: tokenA,
      body: { name: "Theo" },
    });
    await ctx.advance(1_000);
    const addSecond = await request("POST", "/api/babies", {
      token: tokenA,
      body: { name: "Mia" },
    });
    expect(addSecond.status).toBe(201);
    // Clear pushes from baby creation so we only observe join pushes below.
    await ctx.runDeferred();
    await ctx.advance(6_000);
    apns.sent.length = 0;

    // 1) POST /api/invites creates a 24 h invite and returns token + universal link URL.
    const created = await request("POST", "/api/invites", { token: tokenA });
    expect(created.status).toBe(201);
    const { id: inviteId, token: inviteToken, url, expiresAt } = created.body.invite;
    expect(typeof inviteId).toBe("string");
    expect(inviteToken).toMatch(/^lull_inv_[A-Za-z0-9_-]{43}$/);
    expect(url).toBe(`https://lull.family/join/${inviteToken}`);
    expect(Date.parse(expiresAt) - ctx.now().getTime()).toBe(24 * 3_600_000);

    // Only the SHA-256 hash is stored in Postgres (never the plaintext token).
    const [storedInvite] = await ctx.db.select().from(invite).where(eq(invite.id, inviteId));
    expect(storedInvite?.tokenHash).toBe(hashInviteToken(inviteToken));
    expect(storedInvite?.tokenHash).not.toBe(inviteToken);

    // Static /join/<token> fallback page never reflects the token and sends no-store / no-referrer.
    const fallbackRes = joinFallbackGet(new Request(`https://lull.family/join/${inviteToken}`));
    expect(fallbackRes.status).toBe(200);
    expect(fallbackRes.headers.get("cache-control")).toBe("no-store");
    expect(fallbackRes.headers.get("referrer-policy")).toBe("no-referrer");
    const fallbackHtml = await fallbackRes.text();
    expect(fallbackHtml).not.toContain(inviteToken);

    // 2) GET /api/invites/:token/preview works without auth and returns ONLY inviterName + babyNames.
    const preview = await request("GET", `/api/invites/${inviteToken}/preview`);
    expect(preview.status).toBe(200);
    expect(preview.body).toEqual({
      inviterName: "Sam",
      babyNames: ["Theo", "Mia"],
    });
    expect(Object.keys(preview.body).sort()).toEqual(["babyNames", "inviterName"]);

    // 3) Caregiver B signs in with Apple (empty brand-new family) and accepts without leaveAndDelete.
    const caregiverB = await ctx.signIn("apple-caregiver-b", {
      displayName: "Alex",
      device: { apnsToken: apnsTokenFor(2), apnsEnvironment: "sandbox" },
    });
    const tokenB = caregiverB.token as string;
    const oldFamilyB = caregiverB.family.id as string;

    const accepted = await request("POST", `/api/invites/${inviteToken}/accept`, {
      token: tokenB,
      body: {},
    });
    expect(accepted.status).toBe(200);
    expect(accepted.body.family.id).toBe(parentA.family.id);
    expect(accepted.body.member).toMatchObject({
      id: caregiverB.member.id,
      displayName: "Alex",
      role: "caregiver",
    });
    expect(accepted.body.members.map((m: { displayName: string }) => m.displayName)).toEqual([
      "Sam",
      "Alex",
    ]);
    expect(accepted.body.babies.map((b: { name: string }) => b.name)).toEqual(["Theo", "Mia"]);

    // Caregiver B's empty orphan family was deleted.
    const oldFamRows = await ctx.db.select().from(family).where(eq(family.id, oldFamilyB));
    expect(oldFamRows).toHaveLength(0);

    // Caregiver B's existing token now accesses Parent A's family directly.
    const bBabies = await request("GET", "/api/babies", { token: tokenB });
    expect(bBabies.status).toBe(200);
    expect(bBabies.body.babies.map((b: { name: string }) => b.name)).toEqual(["Theo", "Mia"]);

    // Sync push was sent to Parent A's device (and not Caregiver B's joining device).
    await ctx.runDeferred();
    expect(apns.sent).toHaveLength(1);
    expect(apns.sent[0]).toMatchObject({
      token: apnsTokenFor(1),
      pushType: "background",
      priority: 5,
      payload: {
        aps: { "content-available": 1 },
        kind: "sync",
        membersChanged: true,
      },
    });

    // 4) Single-use: preview and second accept both return 410 invite_used.
    const usedPreview = await request("GET", `/api/invites/${inviteToken}/preview`);
    expect(usedPreview.status).toBe(410);
    expect(usedPreview.body.error.code).toBe("invite_used");

    const caregiverC = await ctx.signIn("apple-caregiver-c");
    const usedAccept = await request("POST", `/api/invites/${inviteToken}/accept`, {
      token: caregiverC.token,
    });
    expect(usedAccept.status).toBe(410);
    expect(usedAccept.body.error.code).toBe("invite_used");

    // Deleting an already-used invite returns 409 invite_used.
    const delUsed = await request("DELETE", `/api/invites/${inviteId}`, { token: tokenA });
    expect(delUsed.status).toBe(409);
    expect(delUsed.body.error.code).toBe("invite_used");
  });

  it("handles expired, unknown, cancelled, wrong-family, and already-in-family invites", async () => {
    const parentA = await ctx.signIn("apple-a", { displayName: "Parent A" });
    const parentB = await ctx.signIn("apple-b", { displayName: "Parent B" });

    // Unknown and malformed tokens -> 404 invite_not_found.
    const badFormat = await request("GET", "/api/invites/not-a-valid-token/preview");
    expect(badFormat.status).toBe(404);
    expect(badFormat.body.error.code).toBe("invite_not_found");

    const unknownToken = `lull_inv_${"a".repeat(43)}`;
    const unknownPreview = await request("GET", `/api/invites/${unknownToken}/preview`);
    expect(unknownPreview.status).toBe(404);
    expect(unknownPreview.body.error.code).toBe("invite_not_found");

    const unknownAccept = await request("POST", `/api/invites/${unknownToken}/accept`, {
      token: parentB.token,
    });
    expect(unknownAccept.status).toBe(404);
    expect(unknownAccept.body.error.code).toBe("invite_not_found");

    // Create two invites for Family A.
    const inv1 = (await request("POST", "/api/invites", { token: parentA.token })).body.invite;
    const inv2 = (await request("POST", "/api/invites", { token: parentA.token })).body.invite;

    // Parent A accepting their own family's invite -> 409 already_in_family (invite stays unused).
    const selfAccept = await request("POST", `/api/invites/${inv1.token}/accept`, {
      token: parentA.token,
    });
    expect(selfAccept.status).toBe(409);
    expect(selfAccept.body.error.code).toBe("already_in_family");
    expect((await request("GET", `/api/invites/${inv1.token}/preview`)).status).toBe(200);

    // Parent B (wrong family) cannot cancel Family A's invite -> 404 not_found, invite still valid.
    const wrongDelete = await request("DELETE", `/api/invites/${inv1.id}`, {
      token: parentB.token,
    });
    expect(wrongDelete.status).toBe(404);
    expect((await request("GET", `/api/invites/${inv1.token}/preview`)).status).toBe(200);

    // Parent A cancels inv1 -> 204, preview & accept return 404 invite_not_found.
    const cancelled = await request("DELETE", `/api/invites/${inv1.id}`, { token: parentA.token });
    expect(cancelled.status).toBe(204);
    expect((await request("GET", `/api/invites/${inv1.token}/preview`)).status).toBe(404);
    expect(
      (await request("POST", `/api/invites/${inv1.token}/accept`, { token: parentB.token })).status,
    ).toBe(404);

    // Advance 24 h -> inv2 expires (410 invite_expired on preview and accept).
    await ctx.advance(24 * 3_600_000);
    const expPreview = await request("GET", `/api/invites/${inv2.token}/preview`);
    expect(expPreview.status).toBe(410);
    expect(expPreview.body.error.code).toBe("invite_expired");

    const expAccept = await request("POST", `/api/invites/${inv2.token}/accept`, {
      token: parentB.token,
    });
    expect(expAccept.status).toBe(410);
    expect(expAccept.body.error.code).toBe("invite_expired");
  });

  it("enforces the 6-caregiver family limit on create and accept", async () => {
    const founder = await ctx.signIn("apple-founder", { displayName: "Founder" });

    // Pre-create a 6th-slot invite and an extra invite while still below limit.
    const extraInvite = (await request("POST", "/api/invites", { token: founder.token })).body
      .invite;

    for (let i = 2; i <= 6; i += 1) {
      const inv = (await request("POST", "/api/invites", { token: founder.token })).body.invite;
      const joiner = await ctx.signIn(`apple-member-${i}`, { displayName: `Member ${i}` });
      const res = await request("POST", `/api/invites/${inv.token}/accept`, {
        token: joiner.token,
      });
      expect(res.status).toBe(200);
    }

    // Family now has 6 caregivers: creating a new invite is refused with 409 family_full.
    const blockedCreate = await request("POST", "/api/invites", { token: founder.token });
    expect(blockedCreate.status).toBe(409);
    expect(blockedCreate.body.error.code).toBe("family_full");

    // Accepting the pre-created invite is also refused with 409 family_full (and invite stays unused).
    const seventh = await ctx.signIn("apple-member-7", { displayName: "Member 7" });
    const blockedAccept = await request("POST", `/api/invites/${extraInvite.token}/accept`, {
      token: seventh.token,
    });
    expect(blockedAccept.status).toBe(409);
    expect(blockedAccept.body.error.code).toBe("family_full");
    expect((await request("GET", `/api/invites/${extraInvite.token}/preview`)).status).toBe(200);
  });

  it("requires leaveAndDelete when caller's family has data, deleting the old family only if caller was its last member", async () => {
    const apns = fakeApns();
    const qstash = fakeQStash();
    ctx.useDeps({ apns: apns.client, qstash: qstash.client });

    const familyA = await ctx.signIn("apple-fam-a", {
      displayName: "Parent A",
      device: { apnsToken: apnsTokenFor(10), apnsEnvironment: "sandbox" },
    });
    await request("PATCH", `/api/babies/${familyA.baby.id}`, {
      token: familyA.token,
      body: { name: "Milo" },
    });

    // Case 1: Solo parent B has data (named baby + logged event + pending nudge).
    const soloB = await ctx.signIn("apple-solo-b", {
      displayName: "Solo B",
      authorizationCode: "code-solo-b",
    });
    await request("PATCH", `/api/babies/${soloB.baby.id}`, {
      token: soloB.token,
      body: { name: "OldBaby" },
    });
    await request("POST", "/api/events", {
      token: soloB.token,
      body: {
        events: [
          {
            id: randomUUID(),
            type: "diaper",
            startAt: ctx.now().toISOString(),
            payload: { kind: "wet" },
          },
        ],
      },
    });
    await ctx.db.insert(nudge).values({
      babyId: soloB.baby.id,
      kind: "must_put_down",
      title: "Put down",
      text: "Put OldBaby down now.",
      fireAt: new Date(ctx.now().getTime() + 600_000),
      status: "pending",
      qstashId: "qmsg-old-nudge",
    });

    const invForSolo = (await request("POST", "/api/invites", { token: familyA.token })).body
      .invite;

    // Without leaveAndDelete -> 409 leave_confirmation_required, willDeleteOldFamily: true.
    const needsConfirm = await request("POST", `/api/invites/${invForSolo.token}/accept`, {
      token: soloB.token,
    });
    expect(needsConfirm.status).toBe(409);
    expect(needsConfirm.body.error.code).toBe("leave_confirmation_required");
    expect(needsConfirm.body.willDeleteOldFamily).toBe(true);
    // Invite was NOT consumed.
    expect((await request("GET", `/api/invites/${invForSolo.token}/preview`)).status).toBe(200);

    // With leaveAndDelete: true -> moves Solo B, deletes old family + cancels QStash nudge,
    // does NOT revoke Solo B's Apple grant (they are still signed in!).
    const joined = await request("POST", `/api/invites/${invForSolo.token}/accept`, {
      token: soloB.token,
      body: { leaveAndDelete: true },
    });
    expect(joined.status).toBe(200);
    expect(joined.body.family.id).toBe(familyA.family.id);
    expect(await ctx.db.select().from(family).where(eq(family.id, soloB.family.id))).toHaveLength(
      0,
    );
    expect(qstash.cancelled).toContain("qmsg-old-nudge");
    expect(ctx.appleTokens.revokes).toHaveLength(0);

    // Case 2: Shared family C has two members (C1 and C2) + data. C2 accepts an invite to Family A
    // with leaveAndDelete: true -> moves C2 ONLY; Family C and C1's data survive, and C1 gets a sync push.
    const c1 = await ctx.signIn("apple-c1", {
      displayName: "Parent C1",
      device: { apnsToken: apnsTokenFor(20), apnsEnvironment: "sandbox" },
    });
    await request("PATCH", `/api/babies/${c1.baby.id}`, {
      token: c1.token,
      body: { name: "SharedBaby" },
    });
    const invC = (await request("POST", "/api/invites", { token: c1.token })).body.invite;
    const c2 = await ctx.signIn("apple-c2", {
      displayName: "Parent C2",
      device: { apnsToken: apnsTokenFor(21), apnsEnvironment: "sandbox" },
    });
    expect(
      (await request("POST", `/api/invites/${invC.token}/accept`, { token: c2.token })).status,
    ).toBe(200);

    await ctx.runDeferred();
    await ctx.advance(6_000);
    await ctx.advance(6_000);
    apns.sent.length = 0;

    const invAForC2 = (await request("POST", "/api/invites", { token: familyA.token })).body.invite;
    const c2NeedsConfirm = await request("POST", `/api/invites/${invAForC2.token}/accept`, {
      token: c2.token,
    });
    expect(c2NeedsConfirm.status).toBe(409);
    expect(c2NeedsConfirm.body.error.code).toBe("leave_confirmation_required");
    expect(c2NeedsConfirm.body.willDeleteOldFamily).toBe(false);

    const c2Moved = await request("POST", `/api/invites/${invAForC2.token}/accept`, {
      token: c2.token,
      body: { leaveAndDelete: true },
    });
    expect(c2Moved.status).toBe(200);
    expect(c2Moved.body.family.id).toBe(familyA.family.id);

    // Family C and C1's baby survive intact, with only C1 left.
    const c1Account = await request("GET", "/api/account", { token: c1.token });
    expect(c1Account.status).toBe(200);
    expect(c1Account.body.members.map((m: { id: string }) => m.id)).toEqual([c1.member.id]);
    const c1Babies = await request("GET", "/api/babies", { token: c1.token });
    expect(c1Babies.body.babies[0].name).toBe("SharedBaby");

    // Both Family A (A's device) and Family C (C1's device) got a membersChanged sync push.
    await ctx.runDeferred();
    const pushedTokens = apns.sent.map((p) => p.token);
    expect(pushedTokens).toContain(apnsTokenFor(10));
    expect(pushedTokens).toContain(apnsTokenFor(20));
  });

  it("removes another caregiver (revoking sessions and push tokens), refuses removing self/foreign, and handles leave", async () => {
    const apns = fakeApns();
    ctx.useDeps({ apns: apns.client });

    const parentA = await ctx.signIn("apple-mgr-a", {
      displayName: "Parent A",
      authorizationCode: "code-mgr-a",
      device: { apnsToken: apnsTokenFor(30), apnsEnvironment: "sandbox" },
    });
    const outsider = await ctx.signIn("apple-outsider", { displayName: "Outsider" });

    // Join Caregiver B (with 2 signed-in devices) and Caregiver C into Family A.
    const invB = (await request("POST", "/api/invites", { token: parentA.token })).body.invite;
    const bDev1 = await ctx.signIn("apple-mgr-b", {
      displayName: "Caregiver B",
      device: { apnsToken: apnsTokenFor(31), apnsEnvironment: "sandbox" },
    });
    expect(
      (await request("POST", `/api/invites/${invB.token}/accept`, { token: bDev1.token })).status,
    ).toBe(200);
    const bDev2 = await ctx.signIn("apple-mgr-b", {
      device: { apnsToken: apnsTokenFor(32), apnsEnvironment: "sandbox" },
    });

    const invC = (await request("POST", "/api/invites", { token: parentA.token })).body.invite;
    const caregiverC = await ctx.signIn("apple-mgr-c", {
      displayName: "Caregiver C",
      device: { apnsToken: apnsTokenFor(33), apnsEnvironment: "sandbox" },
    });
    expect(
      (await request("POST", `/api/invites/${invC.token}/accept`, { token: caregiverC.token }))
        .status,
    ).toBe(200);

    await ctx.runDeferred();
    await ctx.advance(6_000);
    await ctx.advance(6_000);
    apns.sent.length = 0;

    // Removing yourself -> 409 cannot_remove_self.
    const removeSelf = await request("DELETE", `/api/members/${parentA.member.id}`, {
      token: parentA.token,
    });
    expect(removeSelf.status).toBe(409);
    expect(removeSelf.body.error.code).toBe("cannot_remove_self");

    // Removing a member from another family -> 404 not_found (outsider unaffected).
    const removeForeign = await request("DELETE", `/api/members/${outsider.member.id}`, {
      token: parentA.token,
    });
    expect(removeForeign.status).toBe(404);
    expect((await request("GET", "/api/account", { token: outsider.token })).status).toBe(200);

    // Parent A removes Caregiver B -> 204, both of B's sessions & push tokens revoked immediately.
    const removedB = await request("DELETE", `/api/members/${bDev1.member.id}`, {
      token: parentA.token,
    });
    expect(removedB.status).toBe(204);
    expect((await request("GET", "/api/account", { token: bDev1.token })).status).toBe(401);
    expect((await request("GET", "/api/account", { token: bDev2.token })).status).toBe(401);
    expect(
      await ctx.db.select().from(device).where(eq(device.memberId, bDev1.member.id)),
    ).toHaveLength(0);

    // Remaining other member (Caregiver C) receives a sync push; B's revoked tokens do not.
    await ctx.runDeferred();
    expect(apns.sent.map((p) => p.token)).toEqual([apnsTokenFor(33)]);

    // Caregiver C leaves the family via POST /api/account/leave -> only C is removed, Family A survives.
    await ctx.runDeferred();
    await ctx.advance(6_000);
    await ctx.advance(6_000);
    apns.sent.length = 0;
    const cLeft = await request("POST", "/api/account/leave", { token: caregiverC.token });
    expect(cLeft.status).toBe(204);
    expect((await request("GET", "/api/account", { token: caregiverC.token })).status).toBe(401);
    expect(await ctx.db.select().from(member).where(eq(member.id, caregiverC.member.id))).toHaveLength(
      0,
    );

    const aStillHere = await request("GET", "/api/account", { token: parentA.token });
    expect(aStillHere.status).toBe(200);
    expect(aStillHere.body.members.map((m: { id: string }) => m.id)).toEqual([parentA.member.id]);
    await ctx.runDeferred();
    expect(apns.sent.map((p) => p.token)).toEqual([apnsTokenFor(30)]);

    // Parent A is now the last member: POST /api/account/leave revokes Apple grant and deletes family.
    const aLeft = await request("POST", "/api/account/leave", { token: parentA.token });
    expect(aLeft.status).toBe(204);
    expect((await request("GET", "/api/account", { token: parentA.token })).status).toBe(401);
    expect(await ctx.db.select().from(family).where(eq(family.id, parentA.family.id))).toHaveLength(
      0,
    );
    expect(ctx.appleTokens.revokes).toHaveLength(1);
  });

  it("rate-limits invite creation, preview, and accept", async () => {
    const parentA = await ctx.signIn("apple-rl-a");
    const headers = { "x-forwarded-for": "203.0.113.42" };

    // Create limit: 10 per hour per family -> 11th returns 429 rate_limited with Retry-After.
    let lastToken = "";
    for (let i = 0; i < 10; i += 1) {
      const res = await request("POST", "/api/invites", { token: parentA.token, headers });
      expect(res.status).toBe(201);
      lastToken = res.body.invite.token as string;
    }
    const overCreate = await request("POST", "/api/invites", { token: parentA.token, headers });
    expect(overCreate.status).toBe(429);
    expect(overCreate.body.error.code).toBe("rate_limited");
    expect(Number(overCreate.headers.get("retry-after"))).toBeGreaterThan(0);

    // Preview limit: 30 per 15 min per IP -> 31st returns 429.
    for (let i = 0; i < 30; i += 1) {
      const res = await request("GET", `/api/invites/${lastToken}/preview`, { headers });
      expect(res.status).toBe(200);
    }
    const overPreview = await request("GET", `/api/invites/${lastToken}/preview`, { headers });
    expect(overPreview.status).toBe(429);
    expect(overPreview.body.error.code).toBe("rate_limited");

    // Accept limit: 10 per 15 min per member/IP -> 11th returns 429.
    const attacker = await ctx.signIn("apple-rl-b");
    const bogus = `lull_inv_${"b".repeat(43)}`;
    for (let i = 0; i < 10; i += 1) {
      const res = await request("POST", `/api/invites/${bogus}/accept`, {
        token: attacker.token,
        headers: { "x-forwarded-for": "203.0.113.99" },
      });
      expect(res.status).toBe(404);
    }
    const overAccept = await request("POST", `/api/invites/${bogus}/accept`, {
      token: attacker.token,
      headers: { "x-forwarded-for": "203.0.113.99" },
    });
    expect(overAccept.status).toBe(429);
    expect(overAccept.body.error.code).toBe("rate_limited");

    // Window expiry restores access.
    await ctx.advance(16 * 60_000);
    const afterWait = await request("GET", `/api/invites/${lastToken}/preview`, { headers });
    expect(afterWait.status).toBe(200);
  });

  it("DELETE /api/account removes only the caller when other members remain, keeping the family and data intact", async () => {
    const apns = fakeApns();
    ctx.useDeps({ apns: apns.client });

    const ownerA = await ctx.signIn("apple-del-a", {
      displayName: "Parent A",
      authorizationCode: "code-del-a",
      device: { apnsToken: apnsTokenFor(40), apnsEnvironment: "sandbox" },
    });
    await request("PATCH", "/api/baby", {
      token: ownerA.token,
      body: { name: "Milo" },
    });
    const eventA = randomUUID();
    expect(
      (
        await request("POST", "/api/events", {
          token: ownerA.token,
          body: { events: [{ id: eventA, type: "diaper", startAt: "2026-12-08T10:00:00Z", payload: { kind: "wet" } }] },
        })
      ).status,
    ).toBe(200);

    // Caregiver B joins Family A and logs an event too.
    const inv = (await request("POST", "/api/invites", { token: ownerA.token })).body.invite;
    const caregiverB = await ctx.signIn("apple-del-b", {
      displayName: "Caregiver B",
      authorizationCode: "code-del-b",
      device: { apnsToken: apnsTokenFor(41), apnsEnvironment: "sandbox" },
    });
    expect(
      (await request("POST", `/api/invites/${inv.token}/accept`, { token: caregiverB.token })).status,
    ).toBe(200);
    const eventB = randomUUID();
    expect(
      (
        await request("POST", "/api/events", {
          token: caregiverB.token,
          body: { events: [{ id: eventB, type: "diaper", startAt: "2026-12-08T10:30:00Z", payload: { kind: "dirty" } }] },
        })
      ).status,
    ).toBe(200);

    await ctx.runDeferred();
    await ctx.advance(6_000);
    await ctx.advance(6_000);
    apns.sent.length = 0;

    // Caregiver B deletes their account -> only B is removed; A's babies and events stay intact!
    const delB = await request("DELETE", "/api/account", { token: caregiverB.token });
    expect(delB.status).toBe(204);

    // B's session is immediately refused and ONLY B's Apple grant was revoked.
    expect((await request("GET", "/api/account", { token: caregiverB.token })).status).toBe(401);
    expect(await ctx.db.select().from(member).where(eq(member.id, caregiverB.member.id))).toHaveLength(0);
    expect(await ctx.db.select().from(device).where(eq(device.memberId, caregiverB.member.id))).toHaveLength(0);
    expect(ctx.appleTokens.revokes).toHaveLength(1);
    expect(ctx.appleTokens.revokes[0]!.refreshToken).toContain("code-del-b");

    // A's family, babies, and both events survive (B's event has memberId nulled).
    const syncA = await request("GET", "/api/sync", { token: ownerA.token });
    expect(syncA.status).toBe(200);
    expect(syncA.body.baby.name).toBe("Milo");
    expect(syncA.body.events.map((e: { id: string }) => e.id).sort()).toEqual([eventA, eventB].sort());
    const storedEventB = (await ctx.db.select().from(event).where(eq(event.id, eventB)))[0];
    expect(storedEventB?.memberId).toBeNull();

    // A received a membersChanged sync push.
    await ctx.runDeferred();
    expect(apns.sent).toHaveLength(1);
    expect(apns.sent[0]!.token).toBe(apnsTokenFor(40));
    expect(apns.sent[0]!.payload.membersChanged).toBe(true);
  });

  it("enforces owner role for invites, removal, promotion, and last-owner protection", async () => {
    const apns = fakeApns();
    ctx.useDeps({ apns: apns.client });

    // Creator of a new family is an owner.
    const ownerA = await ctx.signIn("apple-role-a", {
      displayName: "Owner A",
      authorizationCode: "code-role-a",
      device: { apnsToken: apnsTokenFor(50), apnsEnvironment: "sandbox" },
    });
    expect(ownerA.member.role).toBe("owner");

    // Invite Caregiver B and Caregiver C -> invitees join as "caregiver".
    const invB = (await request("POST", "/api/invites", { token: ownerA.token })).body.invite;
    await ctx.advance(1_000);
    const caregiverB = await ctx.signIn("apple-role-b", {
      displayName: "Caregiver B",
      device: { apnsToken: apnsTokenFor(51), apnsEnvironment: "sandbox" },
    });
    const acceptB = await request("POST", `/api/invites/${invB.token}/accept`, {
      token: caregiverB.token,
    });
    expect(acceptB.status).toBe(200);
    expect(acceptB.body.member.role).toBe("caregiver");

    const invC = (await request("POST", "/api/invites", { token: ownerA.token })).body.invite;
    await ctx.advance(1_000);
    const caregiverC = await ctx.signIn("apple-role-c", {
      displayName: "Caregiver C",
      device: { apnsToken: apnsTokenFor(52), apnsEnvironment: "sandbox" },
    });
    expect(
      (await request("POST", `/api/invites/${invC.token}/accept`, { token: caregiverC.token })).status,
    ).toBe(200);

    // GET /api/account returns each member's role.
    const acct = await request("GET", "/api/account", { token: caregiverB.token });
    expect(acct.status).toBe(200);
    expect(acct.body.member.role).toBe("caregiver");
    expect(acct.body.members).toEqual([
      { id: ownerA.member.id, displayName: "Owner A", role: "owner" },
      { id: caregiverB.member.id, displayName: "Caregiver B", role: "caregiver" },
      { id: caregiverC.member.id, displayName: "Caregiver C", role: "caregiver" },
    ]);

    // Caregiver B cannot create invites, cancel invites, remove members, or promote owners.
    const bInvite = await request("POST", "/api/invites", { token: caregiverB.token });
    expect(bInvite.status).toBe(403);
    expect(bInvite.body.error.code).toBe("owner_required");

    const pendingInv = (await request("POST", "/api/invites", { token: ownerA.token })).body.invite;
    const bCancel = await request("DELETE", `/api/invites/${pendingInv.id}`, {
      token: caregiverB.token,
    });
    expect(bCancel.status).toBe(403);
    expect(bCancel.body.error.code).toBe("owner_required");

    const bRemoveOwner = await request("DELETE", `/api/members/${ownerA.member.id}`, {
      token: caregiverB.token,
    });
    expect(bRemoveOwner.status).toBe(403);
    expect(bRemoveOwner.body.error.code).toBe("owner_required");

    const bRemoveC = await request("DELETE", `/api/members/${caregiverC.member.id}`, {
      token: caregiverB.token,
    });
    expect(bRemoveC.status).toBe(403);
    expect(bRemoveC.body.error.code).toBe("owner_required");

    const bPromote = await request("POST", `/api/members/${caregiverC.member.id}/owner`, {
      token: caregiverB.token,
    });
    expect(bPromote.status).toBe(403);
    expect(bPromote.body.error.code).toBe("owner_required");

    // Last owner A cannot leave or jump to another family while others remain.
    const aLeaveRefused = await request("POST", "/api/account/leave", { token: ownerA.token });
    expect(aLeaveRefused.status).toBe(409);
    expect(aLeaveRefused.body.error.code).toBe("owner_must_transfer");
    expect(ctx.appleTokens.revokes).toHaveLength(0);

    const otherFamilyOwner = await ctx.signIn("apple-role-other");
    const otherInv = (await request("POST", "/api/invites", { token: otherFamilyOwner.token })).body
      .invite;
    const aJumpRefused = await request("POST", `/api/invites/${otherInv.token}/accept`, {
      token: ownerA.token,
      body: { leaveAndDelete: true },
    });
    expect(aJumpRefused.status).toBe(409);
    expect(aJumpRefused.body.error.code).toBe("owner_must_transfer");

    // Owner A promotes Caregiver B to owner -> 200 and membersChanged push.
    await ctx.runDeferred();
    await ctx.advance(6_000);
    await ctx.advance(6_000);
    apns.sent.length = 0;

    const promoted = await request("POST", `/api/members/${caregiverB.member.id}/owner`, {
      token: ownerA.token,
    });
    expect(promoted.status).toBe(200);
    expect(promoted.body.member).toEqual({
      id: caregiverB.member.id,
      displayName: "Caregiver B",
      role: "owner",
    });
    await ctx.runDeferred();
    expect(apns.sent.map((p) => p.token).sort()).toEqual([apnsTokenFor(51), apnsTokenFor(52)].sort());

    // Promoted owner B can now create invites and remove Caregiver C.
    const bCanInvite = await request("POST", "/api/invites", { token: caregiverB.token });
    expect(bCanInvite.status).toBe(201);
    const bRemoveCNow = await request("DELETE", `/api/members/${caregiverC.member.id}`, {
      token: caregiverB.token,
    });
    expect(bRemoveCNow.status).toBe(204);
    expect((await request("GET", "/api/account", { token: caregiverC.token })).status).toBe(401);

    // Now that B is also an owner, A can leave without deleting the family.
    const aLeavesNow = await request("POST", "/api/account/leave", { token: ownerA.token });
    expect(aLeavesNow.status).toBe(204);
    expect((await request("GET", "/api/account", { token: ownerA.token })).status).toBe(401);
    const bAfterALeft = await request("GET", "/api/account", { token: caregiverB.token });
    expect(bAfterALeft.status).toBe(200);
    expect(bAfterALeft.body.members).toEqual([
      { id: caregiverB.member.id, displayName: "Caregiver B", role: "owner" },
    ]);
  });

  it("backfills the oldest member of each existing family as owner via migration 0013", async () => {
    const [legacyFamily] = await ctx.db
      .insert(family)
      .values({ timeZone: "UTC", createdAt: new Date("2026-10-01T00:00:00Z") })
      .returning();
    await ctx.db.insert(baby).values({ familyId: legacyFamily!.id, colorIndex: 0 });
    const [older] = await ctx.db
      .insert(member)
      .values({
        familyId: legacyFamily!.id,
        appleSub: "legacy-older",
        role: "caregiver",
        createdAt: new Date("2026-10-01T00:00:00Z"),
      })
      .returning();
    const [newer] = await ctx.db
      .insert(member)
      .values({
        familyId: legacyFamily!.id,
        appleSub: "legacy-newer",
        role: "caregiver",
        createdAt: new Date("2026-10-02T00:00:00Z"),
      })
      .returning();

    const migrationSql = readFileSync(
      resolve(process.cwd(), "drizzle/0013_member_owner_role.sql"),
      "utf8",
    );
    for (const stmt of migrationSql.split("--> statement-breakpoint")) {
      const trimmed = stmt.trim();
      if (trimmed) await ctx.db.execute(sql.raw(trimmed));
    }

    const updated = await ctx.db
      .select({ id: member.id, role: member.role })
      .from(member)
      .where(eq(member.familyId, legacyFamily!.id));
    expect(updated.find((m) => m.id === older!.id)?.role).toBe("owner");
    expect(updated.find((m) => m.id === newer!.id)?.role).toBe("caregiver");

    // Inserting a member without an explicit role defaults to "owner" (deploy-window safety).
    const [defaultFamily] = await ctx.db
      .insert(family)
      .values({ timeZone: "UTC", createdAt: new Date("2026-10-03T00:00:00Z") })
      .returning();
    const [insertedWithoutRole] = await ctx.db
      .insert(member)
      .values({
        familyId: defaultFamily!.id,
        appleSub: "deploy-window-signup",
        createdAt: new Date("2026-10-03T00:00:00Z"),
      })
      .returning();
    expect(insertedWithoutRole?.role).toBe("owner");
  });

  it("DELETE /api/account by the last owner promotes the oldest remaining member to owner instead of blocking", async () => {
    const apns = fakeApns();
    ctx.useDeps({ apns: apns.client });

    const ownerA = await ctx.signIn("apple-del-owner-a", {
      displayName: "Owner A",
      authorizationCode: "code-del-owner-a",
      device: { apnsToken: apnsTokenFor(60), apnsEnvironment: "sandbox" },
    });
    await request("PATCH", "/api/baby", { token: ownerA.token, body: { name: "Luna" } });
    const evId = randomUUID();
    expect(
      (
        await request("POST", "/api/events", {
          token: ownerA.token,
          body: {
            events: [{ id: evId, type: "diaper", startAt: "2026-12-08T10:00:00Z", payload: { kind: "wet" } }],
          },
        })
      ).status,
    ).toBe(200);

    // Caregiver B joins before Caregiver C.
    const invB = (await request("POST", "/api/invites", { token: ownerA.token })).body.invite;
    await ctx.advance(1_000);
    const caregiverB = await ctx.signIn("apple-del-owner-b", {
      displayName: "Caregiver B",
      device: { apnsToken: apnsTokenFor(61), apnsEnvironment: "sandbox" },
    });
    expect(
      (await request("POST", `/api/invites/${invB.token}/accept`, { token: caregiverB.token }))
        .status,
    ).toBe(200);

    const invC = (await request("POST", "/api/invites", { token: ownerA.token })).body.invite;
    await ctx.advance(1_000);
    const caregiverC = await ctx.signIn("apple-del-owner-c", {
      displayName: "Caregiver C",
      device: { apnsToken: apnsTokenFor(62), apnsEnvironment: "sandbox" },
    });
    expect(
      (await request("POST", `/api/invites/${invC.token}/accept`, { token: caregiverC.token }))
        .status,
    ).toBe(200);

    await ctx.runDeferred();
    await ctx.advance(6_000);
    await ctx.advance(6_000);
    apns.sent.length = 0;

    // Last owner A deletes their account -> 204 (App Store 5.1.1(v): never blocked).
    const delA = await request("DELETE", "/api/account", { token: ownerA.token });
    expect(delA.status).toBe(204);
    expect((await request("GET", "/api/account", { token: ownerA.token })).status).toBe(401);
    expect(ctx.appleTokens.revokes).toHaveLength(1);
    expect(ctx.appleTokens.revokes[0]!.refreshToken).toContain("code-del-owner-a");

    // Oldest remaining member (B) was promoted to owner; C stays caregiver; family & data survive.
    const acctB = await request("GET", "/api/account", { token: caregiverB.token });
    expect(acctB.status).toBe(200);
    expect(acctB.body.member.role).toBe("owner");
    expect(acctB.body.members).toEqual([
      { id: caregiverB.member.id, displayName: "Caregiver B", role: "owner" },
      { id: caregiverC.member.id, displayName: "Caregiver C", role: "caregiver" },
    ]);
    const syncB = await request("GET", "/api/sync", { token: caregiverB.token });
    expect(syncB.body.baby.name).toBe("Luna");
    expect(syncB.body.events.map((e: { id: string }) => e.id)).toEqual([evId]);

    // Promoted owner B can now create invites.
    expect((await request("POST", "/api/invites", { token: caregiverB.token })).status).toBe(201);

    // Remaining devices got the membersChanged push.
    await ctx.runDeferred();
    expect(apns.sent.map((p) => p.token).sort()).toEqual([apnsTokenFor(61), apnsTokenFor(62)].sort());
  });

  it("clears appleRefreshTokenEncrypted after a successful revoke even if leave is then refused in a race", async () => {
    const ownerA = await ctx.signIn("apple-race-a", {
      displayName: "Owner A",
      authorizationCode: "code-race-a",
    });
    const invB = (await request("POST", "/api/invites", { token: ownerA.token })).body.invite;
    await ctx.advance(1_000);
    const ownerB = await ctx.signIn("apple-race-b", { displayName: "Owner B" });
    expect(
      (await request("POST", `/api/invites/${invB.token}/accept`, { token: ownerB.token })).status,
    ).toBe(200);
    expect(
      (await request("POST", `/api/members/${ownerB.member.id}/owner`, { token: ownerA.token }))
        .status,
    ).toBe(200);

    // Simulate a race where the other owner leaves/demotes during A's Apple revoke call.
    ctx.appleTokens.onRevoke = async () => {
      await ctx.db
        .update(member)
        .set({ role: "caregiver" })
        .where(eq(member.id, ownerB.member.id));
    };

    const res = await request("POST", "/api/account/leave", { token: ownerA.token });
    expect(res.status).toBe(409);
    expect(res.body.error.code).toBe("owner_must_transfer");

    // The revoked Apple refresh token must be cleared so no dead token stays stored.
    const [stillA] = await ctx.db
      .select({ token: member.appleRefreshTokenEncrypted })
      .from(member)
      .where(eq(member.id, ownerA.member.id));
    expect(stillA?.token).toBeNull();
  });

  it("does not let a non-owner caregiver exhaust the family invite creation rate limit", async () => {
    const owner = await ctx.signIn("apple-rl-owner", { displayName: "Owner" });
    const inv = (await request("POST", "/api/invites", { token: owner.token })).body.invite;
    const caregiver = await ctx.signIn("apple-rl-caregiver", { displayName: "Caregiver" });
    expect(
      (await request("POST", `/api/invites/${inv.token}/accept`, { token: caregiver.token }))
        .status,
    ).toBe(200);

    // Caregiver sends more than CREATE_LIMIT (10) attempts: all must fail with 403 owner_required.
    for (let i = 0; i < 12; i += 1) {
      const attempt = await request("POST", "/api/invites", { token: caregiver.token });
      expect(attempt.status).toBe(403);
      expect(attempt.body.error.code).toBe("owner_required");
    }

    // Owner's family invite bucket was not consumed by the caregiver's unauthorized attempts.
    const ownerInvite = await request("POST", "/api/invites", { token: owner.token });
    expect(ownerInvite.status).toBe(201);
  });
});
