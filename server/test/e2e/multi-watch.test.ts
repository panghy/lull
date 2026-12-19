/** LUL-43: one iPhone, several Apple Watches, each with its own `watchKey` and token. */
import { randomUUID } from "node:crypto";

import { and, eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { device } from "@/lib/db/schema";
import { manifestOf } from "@/lib/planner/turn";
import { FULL_MANIFEST } from "@/lib/tools/schemas";

import { request, setupApi } from "../harness";

describe("multiple Apple Watches per iPhone (LUL-43)", () => {
  const ctx = setupApi();

  async function mint(phone: { token: string }, watchKey?: string) {
    const res = await request("POST", "/api/device/watch", {
      token: phone.token,
      body: watchKey === undefined ? {} : { watchKey },
    });
    expect(res.status).toBe(201);
    return res.body as { token: string; device: { id: string } };
  }
  const sync = (token: string) => request("GET", "/api/sync", { token });
  const watchRows = (phoneId: string) =>
    ctx.db
      .select()
      .from(device)
      .where(and(eq(device.parentDeviceId, phoneId), eq(device.platform, "watch")));

  it("authenticates two Watches at once", async () => {
    const phone = await ctx.signIn();
    const w1 = await mint(phone, randomUUID());
    const w2 = await mint(phone, randomUUID());
    expect((await sync(w1.token)).status).toBe(200);
    expect((await sync(w2.token)).status).toBe(200);
    for (const w of [w1, w2]) {
      const res = await request("POST", "/api/events", {
        token: w.token,
        body: {
          events: [
            {
              id: randomUUID(),
              type: "sleep",
              startAt: "2026-12-08T11:00:00.000Z",
              payload: { location: "crib" },
              source: "watch",
              updatedAt: "2026-12-08T11:00:00.000Z",
            },
          ],
        },
      });
      expect(res.status).toBe(200);
    }
  });

  it("normalizes the watchKey to lowercase and rejects a non-UUID or extra field", async () => {
    const phone = await ctx.signIn();
    const key = randomUUID();
    const w = await mint(phone, key.toUpperCase());
    const [row] = await ctx.db.select().from(device).where(eq(device.id, w.device.id));
    expect(row!.watchKey).toBe(key);
    for (const body of [{ watchKey: "nope" }, { watchKey: "" }, { other: 1 }]) {
      const bad = await request("POST", "/api/device/watch", { token: phone.token, body });
      expect(bad.status).toBe(400);
    }
  });

  it("re-minting one Watch replaces only that Watch", async () => {
    const phone = await ctx.signIn();
    const k1 = randomUUID();
    const w1 = await mint(phone, k1);
    const w2 = await mint(phone, randomUUID());
    const w1b = await mint(phone, k1);
    expect((await sync(w1.token)).status).toBe(401);
    expect((await sync(w1b.token)).status).toBe(200);
    expect((await sync(w2.token)).status).toBe(200);
    expect(await watchRows(phone.device.id)).toHaveLength(2);
  });

  it("evicts only the oldest Watch when a sixth is minted", async () => {
    const phone = await ctx.signIn();
    const minted = [];
    for (let i = 0; i < 5; i++) minted.push(await mint(phone, randomUUID()));
    // Explicit last-seen times: Watch 1 is the oldest, Watch 3 the most recently seen.
    const base = Date.now() + 3_600_000;
    const seen = [0, 1, 9, 3, 4];
    for (let i = 0; i < 5; i++) {
      await ctx.db
        .update(device)
        .set({ lastSeenAt: new Date(base + seen[i]! * 1000) })
        .where(eq(device.id, minted[i]!.device.id));
    }
    const sixth = await mint(phone, randomUUID());
    expect((await watchRows(phone.device.id)).length).toBe(5);
    expect((await sync(minted[0]!.token)).status).toBe(401);
    for (const w of [minted[1]!, minted[2]!, minted[3]!, minted[4]!, sixth]) {
      expect((await sync(w.token)).status).toBe(200);
    }
  });

  it("a legacy mint without watchKey replaces only keyless rows", async () => {
    const phone = await ctx.signIn();
    const keyed = await mint(phone, randomUUID());
    const legacy1 = await mint(phone);
    const legacy2 = await mint(phone);
    expect((await sync(legacy1.token)).status).toBe(401);
    expect((await sync(legacy2.token)).status).toBe(200);
    expect((await sync(keyed.token)).status).toBe(200);
    expect(await watchRows(phone.device.id)).toHaveLength(2);
  });

  describe("DELETE /api/device/watch", () => {
    it("scoped delete revokes one Watch and leaves the other", async () => {
      const phone = await ctx.signIn();
      const k1 = randomUUID();
      const w1 = await mint(phone, k1);
      const w2 = await mint(phone, randomUUID());
      const res = await request("DELETE", `/api/device/watch?watchKey=${k1.toUpperCase()}`, {
        token: phone.token,
      });
      expect(res.status).toBe(204);
      expect((await sync(w1.token)).status).toBe(401);
      expect((await sync(w2.token)).status).toBe(200);
    });

    it.each(["?watchKey=", "?watchKey=not-a-uuid"])(
      "fails closed on %s and revokes nothing",
      async (query) => {
        const phone = await ctx.signIn();
        const w1 = await mint(phone, randomUUID());
        const w2 = await mint(phone, randomUUID());
        const res = await request("DELETE", `/api/device/watch${query}`, { token: phone.token });
        expect(res.status).toBe(400);
        expect((await sync(w1.token)).status).toBe(200);
        expect((await sync(w2.token)).status).toBe(200);
      },
    );

    it("refuses a Watch token, scoped or blanket", async () => {
      const phone = await ctx.signIn();
      const key = randomUUID();
      const w1 = await mint(phone, key);
      const w2 = await mint(phone, randomUUID());
      for (const path of [`/api/device/watch?watchKey=${key}`, "/api/device/watch"]) {
        const res = await request("DELETE", path, { token: w1.token });
        expect(res.status).toBe(403);
        expect(res.body.error.code).toBe("watch_scope_forbidden");
      }
      expect((await sync(w1.token)).status).toBe(200);
      expect((await sync(w2.token)).status).toBe(200);
    });

    it("cannot reach another iPhone's Watch (cross-phone IDOR)", async () => {
      const phoneA = await ctx.signIn();
      const phoneB = await ctx.signIn("apple-sub-1");
      const keyB = randomUUID();
      const wB = await mint(phoneB, keyB);
      const res = await request("DELETE", `/api/device/watch?watchKey=${keyB}`, {
        token: phoneA.token,
      });
      expect(res.status).toBe(204);
      expect((await sync(wB.token)).status).toBe(200);
      expect(await watchRows(phoneB.device.id)).toHaveLength(1);
    });

    it("blanket delete revokes all of this iPhone's Watches; sign-out cascades", async () => {
      const phone = await ctx.signIn();
      const w1 = await mint(phone, randomUUID());
      const w2 = await mint(phone, randomUUID());
      expect((await request("DELETE", "/api/device/watch", { token: phone.token })).status).toBe(
        204,
      );
      expect((await sync(w1.token)).status).toBe(401);
      expect((await sync(w2.token)).status).toBe(401);
      expect((await sync(phone.token)).status).toBe(200);

      const w3 = await mint(phone, randomUUID());
      const w4 = await mint(phone, randomUUID());
      expect((await request("POST", "/api/auth/signout", { token: phone.token })).status).toBe(
        204,
      );
      expect((await sync(w3.token)).status).toBe(401);
      expect((await sync(w4.token)).status).toBe(401);
    });
  });

  it("manifestOf resolves the parent manifest with two child Watches", async () => {
    const phone = await ctx.signInReady();
    const w1 = await mint(phone, randomUUID());
    const w2 = await mint(phone, randomUUID());
    for (const w of [w1, w2]) {
      expect(await manifestOf(ctx.db, phone.family.id, w.device.id)).toEqual(FULL_MANIFEST);
    }
  });
});
