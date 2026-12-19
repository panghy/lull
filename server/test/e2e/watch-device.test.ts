import { randomUUID } from "node:crypto";

import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { device } from "@/lib/db/schema";

import { request, setupApi } from "../harness";

const APNS = "0123456789abcdef".repeat(4);

function nap(over: Record<string, unknown> = {}) {
  return {
    id: randomUUID(),
    type: "sleep",
    startAt: "2026-12-08T11:00:00.000Z",
    payload: { location: "crib" },
    source: "watch",
    updatedAt: "2026-12-08T11:00:00.000Z",
    ...over,
  };
}

describe("Apple Watch device tokens (LUL-6)", () => {
  const ctx = setupApi();

  async function paired() {
    const phone = await ctx.signIn();
    const res = await request("POST", "/api/device/watch", {
      token: phone.token,
      body: { appBuild: "1.1 (7)" },
    });
    expect(res.status).toBe(201);
    return { phone, watch: res.body as { token: string; device: any } };
  }

  describe("POST /api/device/watch", () => {
    it("mints a Watch token that is a child of the calling iPhone", async () => {
      const { phone, watch } = await paired();
      expect(watch.token).toMatch(/^lull_dt_/);
      expect(watch.device).toMatchObject({
        platform: "watch",
        appBuild: "1.1 (7)",
      });
      expect(watch.device.apnsToken).toBeNull();
      const [row] = await ctx.db.select().from(device).where(eq(device.id, watch.device.id));
      expect(row).toMatchObject({
        parentDeviceId: phone.device.id,
        platform: "watch",
      });
      const sync = await request("GET", "/api/sync", { token: watch.token });
      expect(sync.status).toBe(200);
    });

    it("works without a body", async () => {
      const phone = await ctx.signIn();
      const res = await request("POST", "/api/device/watch", {
        token: phone.token,
      });
      expect(res.status).toBe(201);
      expect(res.body.device.appBuild).toBeNull();
    });

    it("replaces the previous Watch row and revokes the old token", async () => {
      const { phone, watch: first } = await paired();
      const second = await request("POST", "/api/device/watch", {
        token: phone.token,
      });
      expect(second.status).toBe(201);
      const rows = await ctx.db.select().from(device).where(eq(device.platform, "watch"));
      expect(rows).toHaveLength(1);
      expect(rows[0]!.id).toBe(second.body.device.id);
      expect((await request("GET", "/api/sync", { token: first.token })).status).toBe(401);
      expect((await request("GET", "/api/sync", { token: second.body.token })).status).toBe(200);
    });

    it("rate limits to 10 mints an hour per device", async () => {
      const phone = await ctx.signIn();
      for (let i = 0; i < 10; i++) {
        const ok = await request("POST", "/api/device/watch", {
          token: phone.token,
        });
        expect(ok.status).toBe(201);
      }
      const limited = await request("POST", "/api/device/watch", {
        token: phone.token,
      });
      expect(limited.status).toBe(429);
      expect(limited.body.error.code).toBe("rate_limited");
      await ctx.advance(3_600_001);
      expect((await request("POST", "/api/device/watch", { token: phone.token })).status).toBe(201);
    });

    it("refuses a Watch caller", async () => {
      const { watch } = await paired();
      const res = await request("POST", "/api/device/watch", {
        token: watch.token,
      });
      expect(res.status).toBe(403);
      expect(res.body.error.code).toBe("watch_scope_forbidden");
    });

    it("refuses a child device row even if its platform is iphone", async () => {
      const { phone } = await paired();
      const rogue = await ctx.signIn("apple-sub-1");
      await ctx.db
        .update(device)
        .set({ parentDeviceId: phone.device.id })
        .where(eq(device.id, rogue.device.id));
      const res = await request("POST", "/api/device/watch", {
        token: rogue.token,
      });
      expect(res.status).toBe(403);
      expect(res.body.error.code).toBe("watch_scope_forbidden");
    });

    it("requires a token", async () => {
      expect((await request("POST", "/api/device/watch")).status).toBe(401);
    });
  });

  describe("scope", () => {
    it("allows the six Watch routes", async () => {
      const { watch, phone } = await paired();
      const token = watch.token;

      const sync = await request("GET", "/api/sync", { token });
      expect(sync.status).toBe(200);
      expect(Object.keys(sync.body.family).sort()).toEqual(["id", "timeZone", "volumeUnit"]);
      expect(sync.body.family).toEqual({
        id: phone.family.id,
        timeZone: phone.family.timeZone,
        volumeUnit: "ml",
      });

      expect((await request("GET", "/api/babies", { token })).status).toBe(200);

      const e = nap();
      const created = await request("POST", "/api/events", {
        token,
        body: { events: [e] },
      });
      expect(created.status).toBe(200);
      expect(created.body.results[0].status).toBe("created");
      expect(created.body.results[0].event.source).toBe("watch");

      const patched = await request("PATCH", `/api/events/${e.id}`, {
        token,
        body: {
          endAt: "2026-12-08T11:30:00.000Z",
          updatedAt: "2026-12-08T11:30:00.000Z",
        },
      });
      expect(patched.status).toBe(200);

      const del = await request("DELETE", `/api/events/${e.id}`, { token });
      expect(del.status).toBe(200);

      const build = await request("PATCH", "/api/device", {
        token,
        body: { appBuild: "1234" },
      });
      expect(build.status).toBe(200);
      expect(build.body.device.appBuild).toBe("1234");
    });

    it("keeps the iPhone family projection unchanged", async () => {
      const phone = await ctx.signIn();
      const sync = await request("GET", "/api/sync", { token: phone.token });
      expect(Object.keys(sync.body.family).length).toBeGreaterThan(2);
    });

    it("is idempotent on client UUID", async () => {
      const { watch } = await paired();
      const e = nap();
      await request("POST", "/api/events", {
        token: watch.token,
        body: { events: [e] },
      });
      await request("POST", "/api/events", {
        token: watch.token,
        body: { events: [e] },
      });
      const sync = await request("GET", "/api/sync", { token: watch.token });
      expect(sync.body.events.filter((x: any) => x.id === e.id)).toHaveLength(1);
    });

    it.each([
      ["apnsToken", { apnsToken: APNS }],
      ["apnsEnvironment", { apnsEnvironment: "sandbox" }],
      ["liveActivityStartToken", { liveActivityStartToken: APNS }],
      ["toolManifest", { toolManifest: ["update_plan@1"] }],
      ["platform", { platform: "iphone" }],
      ["platform watch", { platform: "watch" }],
      ["appBuild plus apnsToken", { appBuild: "1", apnsToken: APNS }],
    ])("refuses PATCH /api/device with %s", async (_n, body) => {
      const { watch } = await paired();
      const res = await request("PATCH", "/api/device", {
        token: watch.token,
        body,
      });
      expect(res.status).toBe(403);
      expect(res.body.error.code).toBe("watch_scope_forbidden");
      const [row] = await ctx.db.select().from(device).where(eq(device.id, watch.device.id));
      expect(row).toMatchObject({
        apnsToken: null,
        platform: "watch",
        appBuild: "1.1 (7)",
      });
    });

    it.each([
      ["POST", "/api/babies", { name: "X" }],
      ["PATCH", "/api/babies/00000000-0000-4000-8000-000000000000", { name: "X" }],
      ["DELETE", "/api/babies/00000000-0000-4000-8000-000000000000", undefined],
      ["GET", "/api/baby", undefined],
      ["PATCH", "/api/baby", { name: "X" }],
      ["GET", "/api/settings", undefined],
      ["PATCH", "/api/settings", { model: "x" }],
      ["PUT", "/api/settings/key", { key: "sk-or-v1-x" }],
      ["GET", "/api/models", undefined],
      ["GET", "/api/debug/calls", undefined],
      ["GET", "/api/billing/status", undefined],
      ["POST", "/api/billing/sync", {}],
      ["POST", "/api/chat", { message: "hi" }],
      ["GET", "/api/plan", undefined],
      ["GET", "/api/account", undefined],
      ["PATCH", "/api/account", { displayName: "X" }],
      ["DELETE", "/api/account", undefined],
      ["POST", "/api/account/leave", undefined],
      ["POST", "/api/invites", undefined],
      ["POST", "/api/auth/signout", undefined],
      ["POST", "/api/device/watch", undefined],
      ["DELETE", "/api/device/watch", undefined],
    ])("refuses %s %s with watch_scope_forbidden", async (method, path, body) => {
      const { watch } = await paired();
      const res = await request(method as any, path, {
        token: watch.token,
        body,
      });
      expect(res.status).toBe(403);
      expect(res.body.error.code).toBe("watch_scope_forbidden");
    });

    it("rejects an iPhone changing its platform", async () => {
      const phone = await ctx.signIn();
      const res = await request("PATCH", "/api/device", {
        token: phone.token,
        body: { platform: "watch" },
      });
      expect(res.status).toBe(403);
      const [row] = await ctx.db.select().from(device).where(eq(device.id, phone.device.id));
      expect(row!.platform).toBe("iphone");
    });

    it("still accepts the shipped app re-sending its own platform", async () => {
      const phone = await ctx.signIn();
      const res = await request("PATCH", "/api/device", {
        token: phone.token,
        body: { platform: "iphone", appBuild: "1.0 (9)" },
      });
      expect(res.status).toBe(200);
      expect(res.body.device.appBuild).toBe("1.0 (9)");
    });
  });

  describe("revocation", () => {
    it("iPhone sign-out cascades to its Watch, an iPad sign-out does not", async () => {
      const { phone, watch } = await paired();
      const ipad = await ctx.signIn("apple-sub-1");
      expect((await request("POST", "/api/auth/signout", { token: ipad.token })).status).toBe(204);
      expect((await request("GET", "/api/sync", { token: watch.token })).status).toBe(200);
      expect((await request("POST", "/api/auth/signout", { token: phone.token })).status).toBe(204);
      expect((await request("GET", "/api/sync", { token: watch.token })).status).toBe(401);
    });

    it("DELETE /api/device/watch revokes only the Watch", async () => {
      const { phone, watch } = await paired();
      const res = await request("DELETE", "/api/device/watch", {
        token: phone.token,
      });
      expect(res.status).toBe(204);
      expect((await request("GET", "/api/sync", { token: watch.token })).status).toBe(401);
      expect((await request("GET", "/api/sync", { token: phone.token })).status).toBe(200);
    });

    it("DELETE /api/device/watch leaves another iPhone's Watch alone", async () => {
      const { watch } = await paired();
      const other = await ctx.signIn("apple-sub-1");
      expect((await request("DELETE", "/api/device/watch", { token: other.token })).status).toBe(
        204,
      );
      expect((await request("GET", "/api/sync", { token: watch.token })).status).toBe(200);
    });

    it("deleting the account revokes iPhone and Watch", async () => {
      const { phone, watch } = await paired();
      const res = await request("DELETE", "/api/account", {
        token: phone.token,
      });
      expect(res.status).toBe(204);
      expect((await request("GET", "/api/sync", { token: watch.token })).status).toBe(401);
      expect(await ctx.db.select().from(device)).toHaveLength(0);
    });
  });
});
