import { randomUUID } from "node:crypto";

import { describe, expect, it } from "vitest";

import { countRows, request, setupApi } from "../harness";

/**
 * The task's Definition of Done as one story: a parent signs in with Apple, logs a night,
 * the app pushes its queue twice, and later the parent deletes the account.
 */
describe("a first day with the app", () => {
  const ctx = setupApi();

  it("goes from sign-in to delete account", async () => {
    // Sign in with Apple creates a family with one member and one baby.
    const identityToken = await ctx.apple.token({ sub: "000123.parent", nonce: "nonce-1" });
    const signIn = await request("POST", "/api/auth/apple", {
      body: {
        identityToken,
        nonce: "nonce-1",
        timeZone: "Europe/Amsterdam",
        device: { platform: "iphone", appBuild: "1.0 (1)", toolManifest: ["update_plan@1"] },
      },
    });
    expect(signIn.status).toBe(200);
    const { token, baby } = signIn.body;
    expect(await countRows(ctx.db)).toMatchObject({ family: 1, member: 1, baby: 1, device: 1 });

    // Onboarding fills in the baby; the app registers for pushes.
    await request("PATCH", "/api/baby", {
      token,
      body: { name: "Milo", birthDate: "2026-09-01", feedingTypes: ["breast", "formula"] },
    });
    await request("PATCH", "/api/device", { token, body: { apnsToken: "ab".repeat(32) } });

    // The app pushes the night it has queued: events are stored by their client UUID.
    const night = [
      {
        id: randomUUID(),
        type: "sleep",
        startAt: "2026-12-07T19:10:00+01:00",
        endAt: "2026-12-08T06:40:00+01:00",
        payload: { location: "crib", settled: "fed" },
        updatedAt: "2026-12-08T05:41:00Z",
      },
      {
        id: randomUUID(),
        type: "feed_bottle",
        startAt: "2026-12-08T03:48:00+01:00",
        payload: { milk: "formula", offeredMl: 150, takenMl: 130 },
        updatedAt: "2026-12-08T02:50:00Z",
      },
      {
        id: randomUUID(),
        type: "cue",
        startAt: "2026-12-08T09:30:00+01:00",
        payload: { kind: "yawning" },
        updatedAt: "2026-12-08T08:30:00Z",
      },
    ];
    const first = await request("POST", "/api/events", { token, body: { events: night } });
    expect(first.body.results.map((r: any) => r.status)).toEqual(["created", "created", "created"]);
    const afterFirst = await request("GET", "/api/sync", { token });
    expect(afterFirst.body.events.map((e: any) => e.id)).toEqual(night.map((e) => e.id));
    expect(afterFirst.body.baby).toMatchObject({ id: baby.id, name: "Milo" });

    // The response was lost, so the app pushes the same queue again: nothing is added.
    const repeat = await request("POST", "/api/events", { token, body: { events: night } });
    expect(repeat.body.results.map((r: any) => r.status)).toEqual([
      "unchanged",
      "unchanged",
      "unchanged",
    ]);
    expect(await countRows(ctx.db)).toMatchObject({ event: 3 });
    const afterRepeat = await request("GET", `/api/sync?since=${afterFirst.body.cursor}`, {
      token,
    });
    expect(afterRepeat.body).toMatchObject({ events: [], cursor: afterFirst.body.cursor });

    // Delete account removes every row of the family.
    const deleted = await request("DELETE", "/api/account", { token });
    expect(deleted.status).toBe(204);
    const counts = await countRows(ctx.db);
    expect(
      Object.values(counts).every((n) => n === 0),
      JSON.stringify(counts),
    ).toBe(true);
    expect((await request("GET", "/api/sync", { token })).status).toBe(401);
  });
});
