// Writes real answers of the server's routes to a JSON file, for the iOS decoder tests
// (ios/LullTests/Fixtures/server-responses.json). Not part of the server's test run.
//
//   cp contract/dump-responses.test.ts ../server/test/ios-dump.test.ts
//   cd ../server && LULL_DUMP_FILE=../ios/LullTests/Fixtures/server-responses.json pnpm vitest run test/ios-dump.test.ts
import { randomUUID } from "node:crypto";
import { writeFileSync } from "node:fs";

import { describe, expect, it } from "vitest";

import { request, setupApi } from "./harness";

const out = process.env.LULL_DUMP_FILE;

describe.skipIf(!out)("dump server answers", () => {
  const ctx = setupApi();

  it("writes them", async () => {
    const session = await ctx.signIn("apple-sub-1", { timeZone: "Europe/Amsterdam", displayName: "Sam" });
    const t = session.token;
    const sleepId = randomUUID();
    const bottleId = randomUUID();
    const notes = Array.from({ length: 3 }, (_, i) => ({
      id: randomUUID(), type: "note", startAt: `2026-12-08T10:0${i}:00.000Z`,
      payload: { text: `n${i}` }, updatedAt: `2026-12-08T10:0${i}:00.000Z`,
    }));
    const sleep = { id: sleepId, type: "sleep", startAt: "2026-12-07T22:10:00.000Z", endAt: "2026-12-08T05:40:00.000Z",
      payload: { location: "crib" }, source: "tap", updatedAt: "2026-12-08T05:41:00.000Z" };
    const bottle = { id: bottleId, type: "feed_bottle", startAt: "2026-12-08T03:48:00.000Z",
      payload: { milk: "formula", offeredMl: 150, takenMl: 130.5 }, updatedAt: "2026-12-08T03:50:00.000Z" };

    const push = await request("POST", "/api/events", { token: t, body: { events: [sleep, bottle, ...notes, { ...notes[0], payload: { text: "changed" }, updatedAt: "2026-12-08T09:00:00.000Z" }, { id: randomUUID(), type: "diaper", startAt: "2026-12-08T11:00:00.000Z", payload: { kind: "green" } }] } });
    const repeat = await request("POST", "/api/events", { token: t, body: { events: [sleep] } });
    const stale = await request("POST", "/api/events", { token: t, body: { events: [{ ...sleep, endAt: "2026-12-08T05:50:00.000Z", updatedAt: "2026-12-08T05:00:00.000Z" }] } });
    const page1 = await request("GET", "/api/sync?limit=3", { token: t });
    const page2 = await request("GET", `/api/sync?since=${page1.body.cursor}&limit=3`, { token: t });
    const page3 = await request("GET", `/api/sync?since=${page2.body.cursor}&limit=3`, { token: t });
    const del = await request("DELETE", `/api/events/${notes[1].id}?updatedAt=2026-12-08T12:30:00.123Z`, { token: t });
    const delStale = await request("DELETE", `/api/events/${notes[2].id}?updatedAt=2026-12-08T01:00:00.000Z`, { token: t });
    const delUnknown = await request("DELETE", `/api/events/${randomUUID()}`, { token: t });
    // PATCH: an edit, an edit of the event deleted above, and an edit older than the stored one
    const patch = await request("PATCH", `/api/events/${bottleId}`, { token: t, body: { type: "feed_bottle", startAt: "2026-12-08T03:48:00.000Z", endAt: null, payload: { milk: "formula", offeredMl: 150, takenMl: 140 }, updatedAt: "2026-12-08T13:00:00.000Z" } });
    const patchDeleted = await request("PATCH", `/api/events/${notes[1].id}`, { token: t, body: { type: "note", startAt: "2026-12-08T10:01:00.000Z", endAt: null, payload: { text: "edit after delete" }, updatedAt: "2026-12-08T13:30:00.000Z" } });
    const patchStale = await request("PATCH", `/api/events/${bottleId}`, { token: t, body: { type: "feed_bottle", startAt: "2026-12-08T03:48:00.000Z", endAt: null, payload: { milk: "formula" }, updatedAt: "2026-12-08T03:00:00.000Z" } });
    const patchEmpty = await request("PATCH", `/api/events/${notes[0].id}`, { token: t, body: { type: "note", startAt: "2026-12-08T10:00:00.000Z", endAt: null, payload: { text: " " }, updatedAt: "2026-12-08T14:00:00.000Z" } });
    const babyPatch = await request("PATCH", "/api/baby", { token: t, body: { name: "Mika", birthDate: "2026-10-01", feedingTypes: ["breast", "solids"] } });
    const babyFuture = await request("PATCH", "/api/baby", { token: t, body: { birthDate: "2099-01-01" } });
    const device = await request("PATCH", "/api/device", { token: t, body: { apnsToken: "ab".repeat(32), apnsEnvironment: "sandbox", platform: "iphone", appBuild: "1.0 (42)", toolManifest: [] } });
    const unauthorized = await request("GET", "/api/sync", { token: "nope" });
    const refused = await request("POST", "/api/events", { token: t, body: { events: [{ ...sleep, id: undefined }] } });

    expect(push.status).toBe(200);
    const doc = {
      signIn: { status: 200, body: { token: session.token, created: true, family: session.family, member: session.member, device: session.device, baby: session.baby } },
      push: push.body, pushStatuses: push.body.results.map((r: any) => r.status), repeat: repeat.body, stale: stale.body,
      page1: page1.body, page2: page2.body, page3: page3.body,
      delete: del.body, deleteStale: { status: delStale.status, body: delStale.body }, deleteUnknown: { status: delUnknown.status, body: delUnknown.body },
      patch: patch.body, patchDeleted: { status: patchDeleted.status, body: patchDeleted.body },
      patchStale: { status: patchStale.status, body: patchStale.body }, patchEmpty: { status: patchEmpty.status, body: patchEmpty.body },
      babyPatch: babyPatch.body, babyFuture: { status: babyFuture.status, body: babyFuture.body },
      device: device.body, unauthorized: { status: unauthorized.status, body: unauthorized.body },
      refused: { status: refused.status, body: refused.body },
    };
    writeFileSync(out!, JSON.stringify(doc, null, 2));
  });
});
