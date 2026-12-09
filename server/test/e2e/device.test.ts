import { asc } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { device } from "@/lib/db/schema";

import { request, setupApi } from "../harness";

const APNS_A = "0123456789abcdef".repeat(4);
const APNS_B = "fedcba9876543210".repeat(4);

describe("PATCH /api/device", () => {
  const ctx = setupApi();

  it("registers the APNs token and the app's tool manifest for this device", async () => {
    const session = await ctx.signIn();

    const res = await request("PATCH", "/api/device", {
      token: session.token,
      body: {
        apnsToken: APNS_A,
        apnsEnvironment: "sandbox",
        appBuild: "1.0 (43)",
        toolManifest: ["update_plan@1", "show_decision@1"],
      },
    });

    expect(res.status).toBe(200);
    expect(res.body).toEqual({
      device: {
        id: session.device.id,
        platform: "iphone",
        appBuild: "1.0 (43)",
        toolManifest: ["update_plan@1", "show_decision@1"],
        apnsToken: APNS_A,
        apnsEnvironment: "sandbox",
      },
    });
    const [row] = await ctx.db.select().from(device);
    expect(row).toMatchObject({ apnsToken: APNS_A, apnsEnvironment: "sandbox" });
  });

  it("changes only the fields that are sent, and null clears the APNs token", async () => {
    const session = await ctx.signIn("apple-sub-1", {
      device: { appBuild: "1.0 (42)", apnsToken: APNS_A, toolManifest: ["reply@1"] },
    });

    const build = await request("PATCH", "/api/device", {
      token: session.token,
      body: { appBuild: "1.0 (43)" },
    });
    expect(build.body.device).toMatchObject({
      appBuild: "1.0 (43)",
      apnsToken: APNS_A,
      toolManifest: ["reply@1"],
    });

    const cleared = await request("PATCH", "/api/device", {
      token: session.token,
      body: { apnsToken: null },
    });
    expect(cleared.body.device).toMatchObject({ appBuild: "1.0 (43)", apnsToken: null });
  });

  it("stores the APNs token in lower case", async () => {
    const session = await ctx.signIn();

    const res = await request("PATCH", "/api/device", {
      token: session.token,
      body: { apnsToken: APNS_A.toUpperCase() },
    });

    expect(res.body.device.apnsToken).toBe(APNS_A);
  });

  it("moves an APNs token to the device that registered it last", async () => {
    // The same app install signed in again: the old device row must stop getting pushes.
    const old = await ctx.signIn("apple-sub-1", { device: { apnsToken: APNS_A } });
    const fresh = await ctx.signIn("apple-sub-1");

    const res = await request("PATCH", "/api/device", {
      token: fresh.token,
      body: { apnsToken: APNS_A },
    });

    expect(res.status).toBe(200);
    const rows = await ctx.db.select().from(device).orderBy(asc(device.createdAt), asc(device.id));
    expect(rows.find((r) => r.id === old.device.id)!.apnsToken).toBeNull();
    expect(rows.find((r) => r.id === fresh.device.id)!.apnsToken).toBe(APNS_A);
  });

  it("moves an APNs token at sign-in too", async () => {
    const old = await ctx.signIn("apple-sub-1", { device: { apnsToken: APNS_A } });
    const fresh = await ctx.signIn("apple-sub-2", { device: { apnsToken: APNS_A } });

    const rows = await ctx.db.select().from(device);
    expect(rows.find((r) => r.id === old.device.id)!.apnsToken).toBeNull();
    expect(rows.find((r) => r.id === fresh.device.id)!.apnsToken).toBe(APNS_A);
  });

  it("lets one device keep an APNs token when several register it at once", async () => {
    // Runs truly at once on Postgres (CI). The in-process database runs them in turn.
    const sessions = [];
    for (let i = 0; i < 8; i += 1) sessions.push(await ctx.signIn(`sub-${i}`));

    const results = await Promise.all(
      sessions.map((s) =>
        request("PATCH", "/api/device", { token: s.token, body: { apnsToken: APNS_A } }),
      ),
    );

    expect(results.map((r) => r.status)).toEqual(Array(8).fill(200));
    const holders = (await ctx.db.select().from(device)).filter((r) => r.apnsToken === APNS_A);
    expect(holders).toHaveLength(1);
  });

  it("lets one device keep an APNs token when several sign in with it at once", async () => {
    const results = await Promise.all(
      Array.from({ length: 8 }, async (_, i) => {
        const identityToken = await ctx.apple.token({ sub: `sub-${i % 2}` });
        return request("POST", "/api/auth/apple", {
          body: { identityToken, device: { apnsToken: APNS_A } },
        });
      }),
    );

    expect(results.map((r) => r.status)).toEqual(Array(8).fill(200));
    const rows = await ctx.db.select().from(device);
    expect(rows).toHaveLength(8);
    expect(rows.filter((r) => r.apnsToken === APNS_A)).toHaveLength(1);
  });

  it("does not touch another device", async () => {
    const a = await ctx.signIn("sub-a", { device: { apnsToken: APNS_A } });
    const b = await ctx.signIn("sub-b");

    await request("PATCH", "/api/device", { token: b.token, body: { apnsToken: APNS_B } });

    const rows = await ctx.db.select().from(device);
    expect(rows.find((r) => r.id === a.device.id)!.apnsToken).toBe(APNS_A);
    expect(rows.find((r) => r.id === b.device.id)!.apnsToken).toBe(APNS_B);
  });

  it.each([
    ["an APNs token that is not hex", { apnsToken: "not-a-token" }],
    ["an APNs token that is too short", { apnsToken: "abcd" }],
    ["an unknown APNs environment", { apnsEnvironment: "staging" }],
    ["an unknown platform", { platform: "android" }],
    ["a tool manifest that is not a list of names", { toolManifest: [1, 2] }],
    ["a tool manifest that is too long", { toolManifest: Array(300).fill("tool@1") }],
    ["a tool name Postgres cannot store", { toolManifest: ["update\u0000plan@1"] }],
    ["an unknown field", { tokenHash: "abc" }],
    ["no fields", {}],
  ])("answers 400 for %s and changes nothing", async (_name, body) => {
    const session = await ctx.signIn("apple-sub-1", { device: { apnsToken: APNS_A } });

    const res = await request("PATCH", "/api/device", { token: session.token, body });

    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe("invalid_request");
    const [row] = await ctx.db.select().from(device);
    expect(row).toMatchObject({ apnsToken: APNS_A, platform: "iphone" });
  });
});
