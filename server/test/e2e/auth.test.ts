import { randomUUID } from "node:crypto";

import { eq } from "drizzle-orm";
import { describe, expect, it, vi } from "vitest";

import { createAppleVerifier } from "@/lib/auth/apple";
import { device, family, member } from "@/lib/db/schema";
import { setDepsForTests } from "@/lib/deps";

import { countRows, request, setupApi, sha256Hex, TEST_AUDIENCE } from "../harness";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

describe("POST /api/auth/apple", () => {
  const ctx = setupApi();

  it("creates a family with one member, one baby and one device on the first sign-in", async () => {
    const identityToken = await ctx.apple.token({ sub: "001234.abc" });

    const res = await request("POST", "/api/auth/apple", { body: { identityToken } });

    expect(res.status).toBe(200);
    expect(res.headers.get("cache-control")).toBe("no-store");
    expect(res.body).toEqual({
      token: expect.stringMatching(/^lull_dt_[A-Za-z0-9_-]{43}$/),
      created: true,
      family: {
        id: expect.stringMatching(UUID),
        timeZone: "UTC",
        volumeUnit: "ml",
        model: null,
        reasoningLevel: "medium",
        hasOpenRouterKey: false,
        preferByok: false,
      },
      member: {
        id: expect.stringMatching(UUID),
        displayName: null,
        role: "owner",
        feedPrepEnabled: null,
        feedPrepLeadMin: 15,
      },
      device: {
        id: expect.stringMatching(UUID),
        platform: "iphone",
        appBuild: null,
        toolManifest: [],
        apnsToken: null,
        apnsEnvironment: "production",
      },
      baby: {
        id: expect.stringMatching(UUID),
        name: null,
        pronoun: null,
        birthDate: null,
        dueDate: null,
        feedingTypes: [],
        dreamFeed: null,
        colorIndex: 0,
      },
    });
    expect(await countRows(ctx.db)).toMatchObject({ family: 1, member: 1, baby: 1, device: 1 });

    const [row] = await ctx.db.select().from(member);
    expect(row).toMatchObject({ appleSub: "001234.abc", familyId: res.body.family.id });
  });

  it("keeps only the Apple subject: no email and no identity token", async () => {
    const identityToken = await ctx.apple.token({ sub: "001234.abc" });
    await request("POST", "/api/auth/apple", { body: { identityToken } });

    const stored = JSON.stringify([
      await ctx.db.select().from(family),
      await ctx.db.select().from(member),
      await ctx.db.select().from(device),
    ]);
    expect(stored).not.toContain("privaterelay");
    expect(stored).not.toContain(identityToken);
  });

  it("stores the device token only as a hash", async () => {
    const session = await ctx.signIn();

    const [row] = await ctx.db.select().from(device);
    expect(row!.tokenHash).toBe(sha256Hex(session.token));
    expect(JSON.stringify(row)).not.toContain(session.token);
  });

  it("signs the same Apple account in to the same family, with a new device token", async () => {
    const first = await ctx.signIn("001234.abc");
    const second = await ctx.signIn("001234.abc");

    expect(second.created).toBe(false);
    expect(second.family.id).toBe(first.family.id);
    expect(second.member.id).toBe(first.member.id);
    expect(second.baby.id).toBe(first.baby.id);
    expect(second.device.id).not.toBe(first.device.id);
    expect(second.token).not.toBe(first.token);
    expect(await countRows(ctx.db)).toMatchObject({ family: 1, member: 1, baby: 1, device: 2 });

    for (const token of [first.token, second.token]) {
      expect((await request("GET", "/api/sync", { token })).status).toBe(200);
    }
  });

  it("gives each Apple account its own family", async () => {
    const a = await ctx.signIn("sub-a");
    const b = await ctx.signIn("sub-b");

    expect(b.family.id).not.toBe(a.family.id);
    expect(b.baby.id).not.toBe(a.baby.id);
    expect(await countRows(ctx.db)).toMatchObject({ family: 2, member: 2, baby: 2, device: 2 });
  });

  it("creates one family when the first sign-in is sent several times at once", async () => {
    const results = await Promise.all(
      Array.from({ length: 5 }, async () => {
        const identityToken = await ctx.apple.token({ sub: "racing-sub" });
        return request("POST", "/api/auth/apple", { body: { identityToken } });
      }),
    );

    expect(results.map((r) => r.status)).toEqual([200, 200, 200, 200, 200]);
    expect(new Set(results.map((r) => r.body.family.id)).size).toBe(1);
    expect(results.filter((r) => r.body.created)).toHaveLength(1);
    expect(await countRows(ctx.db)).toMatchObject({ family: 1, member: 1, baby: 1, device: 5 });
  });

  it("stores the device details and the family time zone sent at sign-in", async () => {
    const apnsToken = "a1".repeat(32);

    const session = await ctx.signIn("001234.abc", {
      timeZone: "Europe/Amsterdam",
      displayName: "Sam",
      device: {
        platform: "iphone",
        appBuild: "1.0 (42)",
        toolManifest: ["update_plan@1", "reply@1"],
        apnsToken,
        apnsEnvironment: "sandbox",
      },
    });

    expect(session.family.timeZone).toBe("Europe/Amsterdam");
    expect(session.member.displayName).toBe("Sam");
    expect(session.device).toMatchObject({
      platform: "iphone",
      appBuild: "1.0 (42)",
      toolManifest: ["update_plan@1", "reply@1"],
      apnsToken,
      apnsEnvironment: "sandbox",
    });
  });

  it("stores the time zone under its official name", async () => {
    const session = await ctx.signIn("001234.abc", { timeZone: "europe/amsterdam" });

    expect(session.family.timeZone).toBe("Europe/Amsterdam");
  });

  it("answers 503 when Apple's keys cannot be fetched, so the app tries again", async () => {
    const identityToken = await ctx.apple.token();
    setDepsForTests({
      db: ctx.db,
      now: ctx.now,
      apple: createAppleVerifier({
        jwks: () => Promise.reject(new TypeError("fetch failed")),
        audiences: [TEST_AUDIENCE],
        now: ctx.now,
      }),
    });

    const res = await request("POST", "/api/auth/apple", { body: { identityToken } });
    setDepsForTests({ db: ctx.db, now: ctx.now, apple: ctx.apple.verifier });

    expect(res.status).toBe(503);
    expect(res.body).toEqual({
      error: { code: "apple_unavailable", message: expect.any(String) },
    });
    expect(await countRows(ctx.db)).toMatchObject({ family: 0 });
  });

  it("does not change the family time zone on a later sign-in", async () => {
    await ctx.signIn("001234.abc", { timeZone: "Europe/Amsterdam" });

    const again = await ctx.signIn("001234.abc", { timeZone: "America/New_York" });

    expect(again.family.timeZone).toBe("Europe/Amsterdam");
  });

  it("accepts a token with a nonce when the request sends the raw nonce", async () => {
    const identityToken = await ctx.apple.token({ nonce: "raw-nonce" });

    const ok = await request("POST", "/api/auth/apple", {
      body: { identityToken, nonce: "raw-nonce" },
    });
    const wrong = await request("POST", "/api/auth/apple", {
      body: { identityToken, nonce: "other-nonce" },
    });

    expect(ok.status).toBe(200);
    expect(wrong.status).toBe(401);
  });

  it.each([
    ["from another issuer", { iss: "https://evil.example" }],
    ["for another app", { aud: "com.other.app" }],
    ["that has expired", { expiresIn: -60 }],
  ])("refuses an identity token %s and creates nothing", async (_name, claims) => {
    const identityToken = await ctx.apple.token(claims);

    const res = await request("POST", "/api/auth/apple", { body: { identityToken } });

    expect(res.status).toBe(401);
    expect(res.body).toEqual({
      error: { code: "invalid_token", message: expect.any(String) },
    });
    expect(await countRows(ctx.db)).toMatchObject({ family: 0, member: 0, baby: 0, device: 0 });
  });

  it.each([
    ["no identity token", {}],
    ["an identity token that is not text", { identityToken: 42 }],
    ["an unknown time zone", { identityToken: "x", timeZone: "Mars/Olympus" }],
    ["a UTC offset instead of a time zone", { identityToken: "x", timeZone: "+01:00" }],
    ["a display name Postgres cannot store", { identityToken: "x", displayName: "Sa\u0000m" }],
    ["an app build Postgres cannot store", { identityToken: "x", device: { appBuild: "1\u0000" } }],
    ["an unknown platform", { identityToken: "x", device: { platform: "android" } }],
    ["an APNs token that is not hex", { identityToken: "x", device: { apnsToken: "nope" } }],
  ])("answers 400 for %s", async (_name, body) => {
    const res = await request("POST", "/api/auth/apple", { body });

    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe("invalid_request");
  });

  it("answers 400 for a body that is not JSON", async () => {
    const res = await request("POST", "/api/auth/apple", { rawBody: "{not json" });

    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe("invalid_request");
  });

  describe("rate limiting", () => {
    it("allows requests 1..30 per IP and returns 429 on request 31 before readJson and apple.verify", async () => {
      const ip = "203.0.113.10";
      const identityToken = await ctx.apple.token({ sub: "rate-limit-sub" });

      for (let i = 0; i < 30; i += 1) {
        const res = await request("POST", "/api/auth/apple", {
          headers: { "x-forwarded-for": ip },
          body: { identityToken },
        });
        expect(res.status, `request ${i + 1}`).toBe(200);
      }

      const verifySpy = vi.spyOn(ctx.apple.verifier, "verify");
      try {
        const limited = await request("POST", "/api/auth/apple", {
          headers: { "x-forwarded-for": ip },
          body: { identityToken },
        });
        expect(limited.status).toBe(429);
        expect(limited.body).toEqual({
          error: { code: "rate_limited", message: expect.any(String) },
        });
        const retryAfter = limited.headers.get("retry-after");
        expect(retryAfter).toMatch(/^[1-9]\d*$/);
        expect(Number(retryAfter)).toBeGreaterThanOrEqual(1);
        expect(verifySpy).not.toHaveBeenCalled();

        // Also runs before readJson: malformed JSON still gets 429, not 400.
        const limitedBadJson = await request("POST", "/api/auth/apple", {
          headers: { "x-forwarded-for": ip },
          rawBody: "{not json",
        });
        expect(limitedBadJson.status).toBe(429);
        expect(limitedBadJson.body.error.code).toBe("rate_limited");
        expect(verifySpy).not.toHaveBeenCalled();
      } finally {
        verifySpy.mockRestore();
      }
    });

    it("does not affect a different x-forwarded-for IP", async () => {
      const identityToken = await ctx.apple.token({ sub: "rate-limit-ip-isolation" });

      for (let i = 0; i < 30; i += 1) {
        const res = await request("POST", "/api/auth/apple", {
          headers: { "x-forwarded-for": "203.0.113.20" },
          body: { identityToken },
        });
        expect(res.status).toBe(200);
      }

      const blocked = await request("POST", "/api/auth/apple", {
        headers: { "x-forwarded-for": "203.0.113.20" },
        body: { identityToken },
      });
      expect(blocked.status).toBe(429);

      const otherIp = await request("POST", "/api/auth/apple", {
        headers: { "x-forwarded-for": "203.0.113.21" },
        body: { identityToken },
      });
      expect(otherIp.status).toBe(200);
    });

    it("allows the original IP again after advancing the clock by 15 minutes", async () => {
      const ip = "203.0.113.30";
      const identityToken = await ctx.apple.token({ sub: "rate-limit-window" });

      for (let i = 0; i < 30; i += 1) {
        const res = await request("POST", "/api/auth/apple", {
          headers: { "x-forwarded-for": ip },
          body: { identityToken },
        });
        expect(res.status).toBe(200);
      }

      const blocked = await request("POST", "/api/auth/apple", {
        headers: { "x-forwarded-for": ip },
        body: { identityToken },
      });
      expect(blocked.status).toBe(429);

      await ctx.advance(15 * 60_000);
      const freshToken = await ctx.apple.token({ sub: "rate-limit-window" });
      const allowedAgain = await request("POST", "/api/auth/apple", {
        headers: { "x-forwarded-for": ip },
        body: { identityToken: freshToken },
      });
      expect(allowedAgain.status).toBe(200);
    });
  });
});

describe("device sessions", () => {
  const ctx = setupApi();

  const protectedRoutes: ["GET" | "POST" | "PATCH" | "DELETE", string][] = [
    ["POST", "/api/auth/signout"],
    ["PATCH", "/api/device"],
    ["PATCH", "/api/baby"],
    ["POST", "/api/events"],
    ["PATCH", `/api/events/${randomUUID()}`],
    ["DELETE", `/api/events/${randomUUID()}`],
    ["GET", "/api/sync"],
    ["DELETE", "/api/account"],
  ];

  it.each(protectedRoutes)("%s %s needs a device token", async (method, path) => {
    const body = method === "GET" || method === "DELETE" ? undefined : {};

    const none = await request(method, path, { body });
    const unknown = await request(method, path, { body, token: `lull_dt_${"x".repeat(43)}` });
    const basic = await request(method, path, {
      body,
      headers: { authorization: "Basic dXNlcjpwYXNz" },
    });

    for (const res of [none, unknown, basic]) {
      expect(res.status).toBe(401);
      expect(res.body).toEqual({ error: { code: "unauthorized", message: expect.any(String) } });
      expect(res.headers.get("www-authenticate")).toBe("Bearer");
    }
  });

  it("signs out one device and leaves the others signed in", async () => {
    const phone = await ctx.signIn();
    const other = await ctx.signIn();

    const out = await request("POST", "/api/auth/signout", { token: phone.token });

    expect(out.status).toBe(204);
    expect(out.body).toBeNull();
    expect((await request("GET", "/api/sync", { token: phone.token })).status).toBe(401);
    expect((await request("GET", "/api/sync", { token: other.token })).status).toBe(200);
    expect(await ctx.db.select().from(device).where(eq(device.id, phone.device.id))).toEqual([]);
    expect(await countRows(ctx.db)).toMatchObject({ family: 1, member: 1, baby: 1, device: 1 });
  });

  it("records when a device was last seen, at most once an hour", async () => {
    const session = await ctx.signIn();
    const lastSeen = async () => (await ctx.db.select().from(device))[0]!.lastSeenAt.toISOString();
    expect(await lastSeen()).toBe("2026-12-08T12:00:00.000Z");

    ctx.setNow("2026-12-08T12:30:00.000Z");
    await request("GET", "/api/sync", { token: session.token });
    expect(await lastSeen()).toBe("2026-12-08T12:00:00.000Z");

    ctx.setNow("2026-12-08T13:30:00.000Z");
    await request("GET", "/api/sync", { token: session.token });
    expect(await lastSeen()).toBe("2026-12-08T13:30:00.000Z");
  });
});
