import { randomUUID } from "node:crypto";

import { sql } from "drizzle-orm";
import { afterEach, describe, expect, it, vi } from "vitest";

import { productEvent } from "@/lib/db/schema";
import { MAX_TELEMETRY_BODY_BYTES } from "@/lib/telemetry";

import { request, rowsOf, setupApi } from "../harness";

const ANON = "3f1c2a4b-8d7e-4f60-9a1b-2c3d4e5f6a7b";

function body(overrides: Record<string, unknown> = {}) {
  return {
    anonId: ANON,
    event: "paywall_viewed",
    properties: { source: "onboarding", billing_period: "annual" },
    appVersion: "1.0 (28)",
    osVersion: "iOS 26.2",
    ...overrides,
  };
}

describe("POST /api/telemetry", () => {
  const ctx = setupApi();

  afterEach(() => {
    vi.restoreAllMocks();
  });

  async function rows() {
    return ctx.db.select().from(productEvent);
  }

  it("answers 401 without a device token and stores nothing", async () => {
    const res = await request("POST", "/api/telemetry", { body: body() });
    expect(res.status).toBe(401);
    expect(await rows()).toEqual([]);
  });

  it("stores only the unlinked anon id, event, properties and versions, and answers 204 no-store", async () => {
    const session = await ctx.signIn("sub-telemetry");
    const res = await request("POST", "/api/telemetry", {
      token: session.token,
      body: body(),
      headers: {
        "x-forwarded-for": "203.0.113.9",
        "user-agent": "Lull/1.0 CFNetwork",
      },
    });

    expect(res.status).toBe(204);
    expect(res.body).toBeNull();
    expect(res.headers.get("cache-control")).toBe("no-store");

    const stored = await ctx.db.execute(sql`SELECT * FROM product_event`);
    const [row] = rowsOf<Record<string, unknown>>(stored);
    expect(Object.keys(row!).sort()).toEqual(
      ["anon_id", "app_version", "created_at", "event_name", "id", "os_version", "properties"].sort(),
    );
    expect(row).toMatchObject({
      anon_id: ANON,
      event_name: "paywall_viewed",
      properties: { source: "onboarding", billing_period: "annual" },
      app_version: "1.0 (28)",
      os_version: "iOS 26.2",
    });
    const flat = JSON.stringify(row);
    for (const secret of [
      session.family.id,
      session.member.id,
      session.device.id,
      session.token,
      "203.0.113.9",
      "CFNetwork",
      "sub-telemetry",
    ]) {
      expect(flat).not.toContain(secret);
    }
  });

  it("accepts every active event with its closed properties", async () => {
    const session = await ctx.signIn();
    const events: [string, Record<string, unknown>][] = [
      ["sign_in_completed", { source: "sign_in", is_new_family: true }],
      ["onboarding_started", { step: "baby" }],
      ["baby_added", { source: "add_baby" }],
      ["paywall_viewed", { source: "chat", billing_period: "monthly" }],
      ["paywall_plan_tapped", { source: "home", tier: "free" }],
      ["paywall_plan_tapped", { source: "settings", tier: "pro", billing_period: "annual" }],
      ["purchase_started", { source: "home", tier: "standard", billing_period: "annual" }],
      [
        "purchase_completed",
        { source: "home", tier: "standard", billing_period: "annual", is_trial: true },
      ],
      [
        "purchase_cancelled",
        { source: "chat", tier: "byok", billing_period: "monthly", reason: "pending" },
      ],
      ["first_event_logged", { event_type: "feed_bottle", source: "tap" }],
      ["qr_invite_shared", { method: "share_link" }],
      ["rating_prompt_shown", {}],
    ];
    for (const [event, properties] of events) {
      const res = await request("POST", "/api/telemetry", {
        token: session.token,
        body: body({ event, properties }),
      });
      expect(res.status, event).toBe(204);
    }
    expect((await rows()).map((r) => r.eventName)).toEqual(events.map(([e]) => e));
  });

  it("accepts a body without versions", async () => {
    const session = await ctx.signIn();
    const res = await request("POST", "/api/telemetry", {
      token: session.token,
      body: { anonId: ANON, event: "onboarding_started", properties: { step: "baby" } },
    });
    expect(res.status).toBe(204);
    const [row] = await rows();
    expect(row!.appVersion).toBeNull();
    expect(row!.osVersion).toBeNull();
  });

  it.each([
    ["an unknown event", body({ event: "screen_viewed", properties: {} })],
    ["an unknown property key", body({ properties: { source: "home", billing_period: "annual", email: "a@b.c" } })],
    ["free text in an enum property", body({ properties: { source: "Jane Doe", billing_period: "annual" } })],
    ["a missing required property", body({ properties: { source: "home" } })],
    ["the decision event type", body({ event: "first_event_logged", properties: { event_type: "decision", source: "tap" } })],
    ["a non-boolean flag", body({ event: "sign_in_completed", properties: { source: "sign_in", is_new_family: "yes" } })],
    ["an unknown top-level key", body({ familyId: randomUUID() })],
    ["a non-UUID anon id", body({ anonId: "clement@example.com" })],
    ["an invalid app version", body({ appVersion: "1.0; DROP TABLE" })],
    ["an over-long app version", body({ appVersion: "1".repeat(41) })],
    ["an invalid OS version", body({ osVersion: "Android 14" })],
    ["properties on the reserved event", body({ event: "rating_prompt_shown", properties: { stars: true } })],
  ])("answers 400 for %s and stores nothing", async (_label, payload) => {
    const session = await ctx.signIn();
    const res = await request("POST", "/api/telemetry", { token: session.token, body: payload });
    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe("invalid_request");
    expect(await rows()).toEqual([]);
  });

  it("answers 400 for a body that is not JSON", async () => {
    const session = await ctx.signIn();
    const res = await request("POST", "/api/telemetry", {
      token: session.token,
      rawBody: "not json",
    });
    expect(res.status).toBe(400);
  });

  it("refuses a body over 4096 bytes before parsing it", async () => {
    const session = await ctx.signIn();
    expect(MAX_TELEMETRY_BODY_BYTES).toBe(4096);
    const padded = JSON.stringify(body({ pad: "x".repeat(MAX_TELEMETRY_BODY_BYTES) }));
    const parse = vi.spyOn(JSON, "parse");
    const res = await request("POST", "/api/telemetry", {
      token: session.token,
      rawBody: padded,
    });
    expect(res.status).toBe(413);
    expect(res.body.error.code).toBe("payload_too_large");
    // Only the harness parses the error answer; the route never parsed the oversized body.
    expect(parse.mock.calls.filter(([text]) => text === padded)).toEqual([]);
    expect(await rows()).toEqual([]);
  });

  it("counts multi-byte characters toward the byte cap", async () => {
    const session = await ctx.signIn();
    const text = JSON.stringify(body({ pad: "é".repeat(2100) }));
    expect(text.length).toBeLessThan(4096 + 300);
    expect(Buffer.byteLength(text)).toBeGreaterThan(4096);
    const res = await request("POST", "/api/telemetry", { token: session.token, rawBody: text });
    expect(res.status).toBe(413);
  });

  it("rate limits each device to 60 events an hour", async () => {
    const session = await ctx.signIn("sub-rate");
    const other = await ctx.signIn("sub-rate-other");
    for (let i = 0; i < 60; i += 1) {
      const res = await request("POST", "/api/telemetry", { token: session.token, body: body() });
      expect(res.status).toBe(204);
    }
    const limited = await request("POST", "/api/telemetry", {
      token: session.token,
      body: body(),
    });
    expect(limited.status).toBe(429);
    expect(limited.headers.get("retry-after")).toBeTruthy();

    const otherDevice = await request("POST", "/api/telemetry", {
      token: other.token,
      body: body(),
    });
    expect(otherDevice.status).toBe(204);

    ctx.setNow(new Date(ctx.now().getTime() + 60 * 60_000 + 1).toISOString());
    const later = await request("POST", "/api/telemetry", { token: session.token, body: body() });
    expect(later.status).toBe(204);
    expect(await rows()).toHaveLength(62);
  });

  it("prunes events older than 90 days on a sampled write", async () => {
    const session = await ctx.signIn();
    const now = ctx.now().getTime();
    const day = 86_400_000;
    await ctx.db.insert(productEvent).values([
      { anonId: randomUUID(), eventName: "baby_added", properties: { source: "onboarding" }, createdAt: new Date(now - 91 * day) },
      { anonId: randomUUID(), eventName: "baby_added", properties: { source: "onboarding" }, createdAt: new Date(now - 200 * day) },
      { anonId: randomUUID(), eventName: "baby_added", properties: { source: "onboarding" }, createdAt: new Date(now - 89 * day) },
    ]);

    vi.spyOn(Math, "random").mockReturnValue(0.5);
    await request("POST", "/api/telemetry", { token: session.token, body: body() });
    expect(await rows()).toHaveLength(4);

    vi.spyOn(Math, "random").mockReturnValue(0.001);
    const res = await request("POST", "/api/telemetry", { token: session.token, body: body() });
    expect(res.status).toBe(204);
    const left = await rows();
    expect(left).toHaveLength(3);
    expect(left.every((r) => r.createdAt.getTime() > now - 90 * day)).toBe(true);
  });

  it("still answers 204 and keeps the event when the sampled prune fails", async () => {
    const session = await ctx.signIn();
    vi.spyOn(Math, "random").mockReturnValue(0.001);
    const remove = vi.spyOn(ctx.db, "delete").mockImplementation(() => {
      throw new Error("connection reset");
    });
    const logged = vi.spyOn(console, "error");
    const res = await request("POST", "/api/telemetry", { token: session.token, body: body() });
    expect(remove).toHaveBeenCalled();
    expect(res.status).toBe(204);
    expect(logged).not.toHaveBeenCalled();
    remove.mockRestore();
    expect(await rows()).toHaveLength(1);
  });

  it("keeps events when the family deletes its account", async () => {
    const session = await ctx.signIn("sub-delete");
    await request("POST", "/api/telemetry", { token: session.token, body: body() });
    const res = await request("DELETE", "/api/account", { token: session.token });
    expect(res.status).toBe(204);
    expect(await rows()).toHaveLength(1);
  });
});
