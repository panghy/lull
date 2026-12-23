/**
 * Every transaction in invites and account deletion sends one query at a time (LUL-76).
 * A transaction runs on a single database client; node-postgres queues overlapping queries with
 * a deprecation warning in pg 8 and refuses them in pg 9. PGlite serializes queries, so this
 * test wraps `db.transaction` with `watchOverlap` and asserts `maxInFlight <= 1` on every path.
 */
import { randomUUID } from "node:crypto";

import { eq } from "drizzle-orm";
import { afterEach, describe, expect, it, vi } from "vitest";

import type { Tx } from "@/lib/db/client";
import { device, liveActivityJob, liveActivityToken, nudge } from "@/lib/db/schema";
import type { ApnsClient, ApnsResult } from "@/lib/push/apns";
import type { QStashClient } from "@/lib/qstash";

import { request, setupApi } from "../harness";
import { watchOverlap } from "../single-client";

const LA_PUSH_TOKEN = "ab".repeat(32);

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

function fakeApns() {
  const sent: { deviceToken: string; pushType: string }[] = [];
  const client: ApnsClient = {
    async send(input): Promise<ApnsResult> {
      sent.push({ deviceToken: input.deviceToken, pushType: input.pushType ?? "alert" });
      return { ok: true };
    },
  };
  return { sent, client };
}

describe("invites & account transactions: one query at a time (LUL-76)", () => {
  const ctx = setupApi();
  let restore: (() => void) | undefined;

  afterEach(() => {
    restore?.();
    restore = undefined;
  });

  /** Wraps every transaction the server opens from now on; returns each transaction's peak overlap. */
  function watchTransactions() {
    const peaks: number[] = [];
    const db = ctx.db;
    const original = db.transaction.bind(db);
    const spy = vi.spyOn(db, "transaction").mockImplementation(((
      body: (tx: Tx) => Promise<unknown>,
      config?: unknown,
    ) =>
      original(async (tx: Tx) => {
        const watched = watchOverlap(tx);
        try {
          return await body(watched.handle);
        } finally {
          peaks.push(watched.maxInFlight());
        }
      }, config as never)) as typeof db.transaction);
    restore = () => spy.mockRestore();
    return peaks;
  }

  async function seedPendingJobs(babyId: string, prefix: string) {
    const fireAt = new Date(ctx.now().getTime() + 30 * 60_000);
    await ctx.db.insert(nudge).values({
      babyId,
      fireAt,
      kind: "must_put_down",
      text: "Nap soon.",
      qstashId: `${prefix}-nudge`,
      status: "pending",
    });
    await ctx.db.insert(liveActivityJob).values({
      babyId,
      kind: "put_down_soon",
      fireAt,
      qstashId: `${prefix}-la-job`,
      status: "pending",
    });
  }

  async function seedLiveActivityToken(memberId: string, babyId: string, activityId: string) {
    const [dev] = await ctx.db
      .select({ id: device.id })
      .from(device)
      .where(eq(device.memberId, memberId))
      .limit(1);
    if (!dev) throw new Error("expected signed-in device");
    await ctx.db.insert(liveActivityToken).values({
      deviceId: dev.id,
      babyId,
      activityId,
      pushToken: LA_PUSH_TOKEN,
      apnsEnvironment: "sandbox",
    });
  }

  it("POST /api/invites/:token/accept runs familyHasData, collectPendingFamilyNudges, and member/baby listing sequentially", async () => {
    const qstash = fakeQStash();
    ctx.useDeps({ qstash: qstash.client });

    const parentA = await ctx.signIn("apple-tx-accept-a", { displayName: "Sam" });
    const created = await request("POST", "/api/invites", { token: parentA.token });
    expect(created.status).toBe(201);
    const inviteToken = created.body.invite.token as string;

    // Caregiver B has an empty family (so familyHasData checks all 5 baby tables) plus pending
    // QStash nudge & LA job rows (so collectPendingFamilyNudges queries both tables).
    const caregiverB = await ctx.signIn("apple-tx-accept-b", { displayName: "Alex" });
    await seedPendingJobs(caregiverB.baby.id as string, "accept");

    const peaks = watchTransactions();
    const accepted = await request("POST", `/api/invites/${inviteToken}/accept`, {
      token: caregiverB.token,
    });

    expect(accepted.status).toBe(200);
    expect(accepted.body.members).toHaveLength(2);
    expect(accepted.body.babies).toHaveLength(1);
    expect(qstash.cancelled.sort()).toEqual(["accept-la-job", "accept-nudge"]);
    expect(peaks.length).toBeGreaterThanOrEqual(1);
    expect(Math.max(...peaks)).toBe(1);
  });

  it("POST /api/account/leave (last member) collects pending nudges and live activity snapshots sequentially", async () => {
    const qstash = fakeQStash();
    const apns = fakeApns();
    ctx.useDeps({ qstash: qstash.client, apns: apns.client });

    const solo = await ctx.signIn("apple-tx-leave-solo", { displayName: "Sam" });
    await seedPendingJobs(solo.baby.id as string, "leave");
    await seedLiveActivityToken(solo.member.id as string, solo.baby.id as string, "la-leave-1");

    const peaks = watchTransactions();
    const left = await request("POST", "/api/account/leave", { token: solo.token });

    expect(left.status).toBe(204);
    expect(qstash.cancelled.sort()).toEqual(["leave-la-job", "leave-nudge"]);
    expect(apns.sent).toEqual([{ deviceToken: LA_PUSH_TOKEN, pushType: "liveactivity" }]);
    expect(peaks.length).toBeGreaterThanOrEqual(1);
    expect(Math.max(...peaks)).toBe(1);
  });

  it("DELETE /api/babies/:id collects pending nudges, live activity jobs, and tokens sequentially", async () => {
    const qstash = fakeQStash();
    const apns = fakeApns();
    ctx.useDeps({ qstash: qstash.client, apns: apns.client });

    const parent = await ctx.signIn("apple-tx-delete-baby", { displayName: "Sam" });
    const second = await request("POST", "/api/babies", {
      token: parent.token,
      body: { name: "Mia" },
    });
    expect(second.status).toBe(201);
    const secondBabyId = second.body.baby.id as string;
    await seedPendingJobs(secondBabyId, "delbaby");
    await seedLiveActivityToken(parent.member.id as string, secondBabyId, "la-delbaby-1");

    const peaks = watchTransactions();
    const deleted = await request("DELETE", `/api/babies/${secondBabyId}`, {
      token: parent.token,
    });

    expect(deleted.status).toBe(204);
    expect(qstash.cancelled.sort()).toEqual(["delbaby-la-job", "delbaby-nudge"]);
    expect(apns.sent).toEqual([{ deviceToken: LA_PUSH_TOKEN, pushType: "liveactivity" }]);
    expect(peaks.length).toBeGreaterThanOrEqual(1);
    expect(Math.max(...peaks)).toBe(1);
  });
});
