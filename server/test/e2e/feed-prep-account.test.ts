import { describe, expect, it } from "vitest";

import { FEED_PREP_LEAD_OPTIONS } from "@/lib/account";
import type { ApnsClient, ApnsResult } from "@/lib/push/apns";

import { request, setupApi } from "../harness";

const apnsTokenFor = (n: number) => n.toString(16).padStart(64, "0");

function fakeApns() {
  const sent: { token: string; payload: Record<string, unknown> }[] = [];
  const client: ApnsClient = {
    async send(notification): Promise<ApnsResult> {
      sent.push({ token: notification.deviceToken, payload: notification.payload });
      return { ok: true };
    },
  };
  return { sent, client };
}

describe("Per-caregiver feed prep preferences API and CISO auth/privacy scoping", () => {
  const ctx = setupApi();

  it("exposes FEED_PREP_LEAD_OPTIONS and scopes feedPrep prefs strictly to self across all endpoints", async () => {
    expect(FEED_PREP_LEAD_OPTIONS).toEqual([5, 10, 15, 20, 30, 45]);

    const apns = fakeApns();
    ctx.useDeps({ apns: apns.client });

    const ownerA = await ctx.signIn("sub-prep-owner", {
      displayName: "Owner A",
      device: { apnsToken: apnsTokenFor(1), apnsEnvironment: "sandbox" },
    });
    expect(ownerA.member).toEqual({
      id: ownerA.member.id,
      displayName: "Owner A",
      role: "owner",
      feedPrepEnabled: null,
      feedPrepLeadMin: 15,
    });

    // Second device for Owner A (so silent sync push has another device to wake).
    const ownerADev2 = await ctx.signIn("sub-prep-owner", {
      device: { apnsToken: apnsTokenFor(2), apnsEnvironment: "sandbox" },
    });

    // Invite Caregiver B into the family (at a later timestamp so member ordering is deterministic).
    ctx.setNow("2026-12-08T12:01:00.000Z");
    const invite = (await request("POST", "/api/invites", { token: ownerA.token })).body.invite;
    const caregiverB = await ctx.signIn("sub-prep-caregiver", {
      displayName: "Caregiver B",
      device: { apnsToken: apnsTokenFor(3), apnsEnvironment: "sandbox" },
    });
    const accepted = await request("POST", `/api/invites/${invite.token}/accept`, {
      token: caregiverB.token,
    });
    expect(accepted.status).toBe(200);
    expect(accepted.body.member).toEqual({
      id: caregiverB.member.id,
      displayName: "Caregiver B",
      role: "caregiver",
      feedPrepEnabled: null,
      feedPrepLeadMin: 15,
    });
    // members[] NEVER includes feedPrep prefs.
    for (const m of accepted.body.members as Record<string, unknown>[]) {
      expect(Object.keys(m).sort()).toEqual(["displayName", "id", "role"]);
    }

    // Caregiver B enables feed prep with 30-min lead time.
    apns.sent.length = 0;
    const patchB = await request("PATCH", "/api/account", {
      token: caregiverB.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 30 },
    });
    expect(patchB.status).toBe(200);
    expect(patchB.body).toEqual({
      member: {
        id: caregiverB.member.id,
        displayName: "Caregiver B",
        role: "caregiver",
        feedPrepEnabled: true,
        feedPrepLeadMin: 30,
      },
      members: [
        { id: ownerA.member.id, displayName: "Owner A", role: "owner" },
        { id: caregiverB.member.id, displayName: "Caregiver B", role: "caregiver" },
      ],
      feedPrepServerEnabled: true,
    });

    // Silent sync push with membersChanged: true goes to other devices (excluding caller).
    await ctx.runDeferred();
    expect(apns.sent.some((p) => p.payload.membersChanged === true)).toBe(true);
    expect(apns.sent.every((p) => p.token !== apnsTokenFor(3))).toBe(true);

    // Owner A NEVER sees Caregiver B's prefs, and Owner A's own prefs remain unset/default.
    const getA = await request("GET", "/api/account", { token: ownerA.token });
    expect(getA.status).toBe(200);
    expect(getA.body).toEqual({
      member: {
        id: ownerA.member.id,
        displayName: "Owner A",
        role: "owner",
        feedPrepEnabled: null,
        feedPrepLeadMin: 15,
      },
      members: [
        { id: ownerA.member.id, displayName: "Owner A", role: "owner" },
        { id: caregiverB.member.id, displayName: "Caregiver B", role: "caregiver" },
      ],
      feedPrepServerEnabled: true,
    });

    // POST /api/members/:id/owner NEVER leaks the promoted member's feedPrep prefs.
    const promoted = await request("POST", `/api/members/${caregiverB.member.id}/owner`, {
      token: ownerA.token,
    });
    expect(promoted.status).toBe(200);
    expect(promoted.body.member).toEqual({
      id: caregiverB.member.id,
      displayName: "Caregiver B",
      role: "owner",
    });
    expect("feedPrepEnabled" in promoted.body.member).toBe(false);
    expect("feedPrepLeadMin" in promoted.body.member).toBe(false);

    // Owner A's second device sees Owner A's own updated prefs after Owner A patches.
    const patchA = await request("PATCH", "/api/account", {
      token: ownerA.token,
      body: { feedPrepEnabled: false, feedPrepLeadMin: 10 },
    });
    expect(patchA.status).toBe(200);
    const getADev2 = await request("GET", "/api/account", { token: ownerADev2.token });
    expect(getADev2.body.member).toMatchObject({ feedPrepEnabled: false, feedPrepLeadMin: 10 });
  });

  it("rejects unknown fields (memberId, role, familyId) and invalid feedPrep values on PATCH /api/account", async () => {
    const owner = await ctx.signIn("sub-prep-strict");

    const invalidBodies = [
      {},
      { memberId: owner.member.id, feedPrepEnabled: true },
      { role: "caregiver", feedPrepEnabled: true },
      { familyId: owner.family.id, feedPrepEnabled: true },
      { feedPrepEnabled: null },
      { feedPrepEnabled: "true" },
      { feedPrepLeadMin: 0 },
      { feedPrepLeadMin: 12 },
      { feedPrepLeadMin: 60 },
      { feedPrepLeadMin: 15.5 },
      { feedPrepLeadMin: "15" },
      { feedPrepLeadMin: null },
    ];
    for (const body of invalidBodies) {
      const res = await request("PATCH", "/api/account", { token: owner.token, body });
      expect(res.status, JSON.stringify(body)).toBe(400);
    }

    // All valid lead options succeed.
    for (const lead of FEED_PREP_LEAD_OPTIONS) {
      const res = await request("PATCH", "/api/account", {
        token: owner.token,
        body: { feedPrepLeadMin: lead },
      });
      expect(res.status, String(lead)).toBe(200);
      expect(res.body.member.feedPrepLeadMin).toBe(lead);
    }
  });

  it("flips feedPrepServerEnabled from true to false via env or deps kill switch while continuing to save preferences", async () => {
    const owner = await ctx.signIn("sub-prep-kill-api");

    // Default: kill switch off -> GET and PATCH report feedPrepServerEnabled: true.
    const getEnabled = await request("GET", "/api/account", { token: owner.token });
    expect(getEnabled.status).toBe(200);
    expect(getEnabled.body.feedPrepServerEnabled).toBe(true);

    const patchEnabled = await request("PATCH", "/api/account", {
      token: owner.token,
      body: { feedPrepEnabled: true, feedPrepLeadMin: 15 },
    });
    expect(patchEnabled.status).toBe(200);
    expect(patchEnabled.body.feedPrepServerEnabled).toBe(true);

    // Env var LULL_FEED_PREP_PUSHES_DISABLED=1 flips both GET and PATCH to false while saving normally.
    const prevEnv = process.env.LULL_FEED_PREP_PUSHES_DISABLED;
    process.env.LULL_FEED_PREP_PUSHES_DISABLED = "1";
    try {
      const getEnvDisabled = await request("GET", "/api/account", { token: owner.token });
      expect(getEnvDisabled.status).toBe(200);
      expect(getEnvDisabled.body.feedPrepServerEnabled).toBe(false);

      const patchEnvDisabled = await request("PATCH", "/api/account", {
        token: owner.token,
        body: { feedPrepLeadMin: 30 },
      });
      expect(patchEnvDisabled.status).toBe(200);
      expect(patchEnvDisabled.body.feedPrepServerEnabled).toBe(false);
      expect(patchEnvDisabled.body.member).toMatchObject({
        feedPrepEnabled: true,
        feedPrepLeadMin: 30,
      });
    } finally {
      if (prevEnv === undefined) delete process.env.LULL_FEED_PREP_PUSHES_DISABLED;
      else process.env.LULL_FEED_PREP_PUSHES_DISABLED = prevEnv;
    }

    // deps.feedPrepPushesDisabled=true also flips both GET and PATCH to false while saving normally.
    ctx.useDeps({ feedPrepPushesDisabled: true });
    const getDepsDisabled = await request("GET", "/api/account", { token: owner.token });
    expect(getDepsDisabled.status).toBe(200);
    expect(getDepsDisabled.body.feedPrepServerEnabled).toBe(false);

    const patchDepsDisabled = await request("PATCH", "/api/account", {
      token: owner.token,
      body: { feedPrepEnabled: false, feedPrepLeadMin: 20 },
    });
    expect(patchDepsDisabled.status).toBe(200);
    expect(patchDepsDisabled.body.feedPrepServerEnabled).toBe(false);
    expect(patchDepsDisabled.body.member).toMatchObject({
      feedPrepEnabled: false,
      feedPrepLeadMin: 20,
    });
  });
});
