/**
 * LUL-93 (push half): the time in a push follows the 12/24-hour setting of the device it goes
 * to. The app sends the setting on every request (`X-Lull-Hour-Cycle`, LUL-75); the server
 * keeps the last one each device sent (`device.hour_cycle`) and writes "Wake him by 15:00" for
 * an h23 device, "Wake him by 3:00 PM" for an h12 one and for a device it never heard from.
 */
import { randomUUID } from "node:crypto";

import { eq, sql } from "drizzle-orm";
import { beforeEach, describe, expect, it, vi } from "vitest";

import { device, nudge } from "@/lib/db/schema";

import { fakePlanner, savePlan } from "../fake-planner";
import { grantTestSubscription, request, rowsOf, setupApi } from "../harness";
import { setupNudges } from "../nudges-harness";

vi.mock("@/lib/planner", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/planner")>()),
  ...(await import("../fake-planner")),
}));

const TOKEN_A = "a1".repeat(32);
const TOKEN_B = "b2".repeat(32);
const H23 = { "X-Lull-Hour-Cycle": "h23" };
const H12 = { "X-Lull-Hour-Cycle": "h12" };
const SUB = "hour-cycle-sub";
const t = (clock: string) => `2026-12-08T${clock}:00.000Z`;

const TWELVE = "Wake him by 3:00 PM";
const TWENTY_FOUR = "Wake him by 15:00";

describe("pushes follow each device's 12/24-hour setting (LUL-93)", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);

  beforeEach(() => fakePlanner.reset());

  /** A parent whose phone takes pushes. No request here carries the hour-cycle header. */
  async function parent() {
    const session = await ctx.signIn(SUB, { device: { apnsToken: TOKEN_A } });
    await grantTestSubscription(ctx, session, "byok", SUB);
    await request("PATCH", "/api/baby", { token: session.token, body: { pronoun: "he" } });
    return {
      token: session.token as string,
      deviceId: session.device.id as string,
      familyId: session.family.id as string,
    };
  }

  /** A second phone of the same parent. */
  async function secondPhone() {
    const session = await ctx.signIn(SUB, { device: { apnsToken: TOKEN_B } });
    return { token: session.token as string, deviceId: session.device.id as string };
  }

  /** Any authenticated request: the app sends the header on all of them. */
  const ping = (token: string, headers: Record<string, string> = {}) =>
    request("GET", "/api/plan", { token, headers });

  const stored = async (deviceId: string) => {
    const [row] = await ctx.db
      .select({ hourCycle: device.hourCycle })
      .from(device)
      .where(eq(device.id, deviceId));
    return row!.hourCycle;
  };

  /** Postgres changes a row's `xmin` on every write to it: the same value means no write. */
  const version = async (deviceId: string) =>
    rowsOf<{ xmin: string }>(
      await ctx.db.execute(sql`SELECT xmin::text AS xmin FROM device WHERE id = ${deviceId}`),
    )[0]!.xmin;

  /** He falls asleep at 13:40 and the plan says "should wake by 15:00"; then 15:00 comes. */
  async function shouldWakeAtThree(token: string, familyId: string) {
    ctx.setNow(t("13:40"));
    const res = await request("POST", "/api/events", {
      token,
      body: { events: [{ id: randomUUID(), type: "sleep", startAt: t("13:40"), payload: {} }] },
    });
    expect(res.body.results[0].status).toBe("created");
    await savePlan(familyId, [
      {
        id: "nap-2",
        kind: "nap",
        earliest: t("13:25"),
        likely: t("13:40"),
        latest: t("13:55"),
        why: "From today's wake windows.",
        gradient: { idealDown: t("13:40"), shouldWakeBy: t("15:00"), ladder: [] },
      },
    ]);
    await nudges.advanceTo(t("15:00"));
    return Object.fromEntries(
      nudges.apns.pushes.map((push) => [push.deviceToken, push.payload.aps.alert.title]),
    );
  }

  it("a device the server never heard a setting from keeps an empty field and gets 12-hour", async () => {
    const { token, deviceId, familyId } = await parent();
    expect(await stored(deviceId)).toBeNull();

    expect(await shouldWakeAtThree(token, familyId)).toEqual({ [TOKEN_A]: TWELVE });
    expect(await stored(deviceId)).toBeNull();
  });

  it("an h23 device gets the 24-hour title", async () => {
    const { token, deviceId, familyId } = await parent();
    await ping(token, H23);
    expect(await stored(deviceId)).toBe("h23");

    expect(await shouldWakeAtThree(token, familyId)).toEqual({ [TOKEN_A]: TWENTY_FOUR });
  });

  it("an h12 device gets the 12-hour title with AM/PM", async () => {
    const { token, deviceId, familyId } = await parent();
    await ping(token, H12);
    expect(await stored(deviceId)).toBe("h12");

    expect(await shouldWakeAtThree(token, familyId)).toEqual({ [TOKEN_A]: TWELVE });
  });

  it("writes the field when the header's value changes, and not on every request", async () => {
    const { token, deviceId } = await parent();
    const untouched = await version(deviceId);

    // No header (older apps), an empty one and an unknown value: nothing is written.
    await ping(token);
    await ping(token, { "X-Lull-Hour-Cycle": "" });
    await ping(token, { "X-Lull-Hour-Cycle": "h99" });
    expect(await stored(deviceId)).toBeNull();
    expect(await version(deviceId)).toBe(untouched);

    // The first h23: one write.
    await ping(token, H23);
    expect(await stored(deviceId)).toBe("h23");
    const afterFirst = await version(deviceId);
    expect(afterFirst).not.toBe(untouched);

    // The same value again, in any spelling the server reads as h23: no write.
    await ping(token, H23);
    await ping(token, { "X-Lull-Hour-Cycle": " H23 " });
    await ping(token, { "X-Lull-Hour-Cycle": "h24" });
    expect(await version(deviceId)).toBe(afterFirst);

    // A request without the header, or with an unknown value, never clears it.
    await ping(token);
    await ping(token, { "X-Lull-Hour-Cycle": "h99" });
    expect(await stored(deviceId)).toBe("h23");
    expect(await version(deviceId)).toBe(afterFirst);

    // The parent changes the phone's setting: one more write.
    await ping(token, H12);
    expect(await stored(deviceId)).toBe("h12");
    const afterChange = await version(deviceId);
    expect(afterChange).not.toBe(afterFirst);
    await ping(token, H12);
    expect(await version(deviceId)).toBe(afterChange);
  });

  it("a burst of parallel first requests with the same setting writes the row once", async () => {
    const { token, deviceId } = await parent();
    // Counts the rows that UPDATEs of `device` really change, for this test only.
    await ctx.db.execute(sql`CREATE TABLE lul93_device_writes (id uuid)`);
    await ctx.db.execute(sql.raw(`
      CREATE FUNCTION lul93_count_write() RETURNS trigger AS $$
      BEGIN INSERT INTO lul93_device_writes VALUES (NEW.id); RETURN NEW; END $$ LANGUAGE plpgsql`));
    await ctx.db.execute(sql.raw(`
      CREATE TRIGGER lul93_count_write AFTER UPDATE ON device
      FOR EACH ROW EXECUTE FUNCTION lul93_count_write()`));
    try {
      // The app's first launch after the deploy: several requests at once, all saying h23,
      // and each reads the still-empty field before any of them has written it.
      const answers = await Promise.all(Array.from({ length: 6 }, () => ping(token, H23)));
      expect(answers.map((res) => res.status)).toEqual(Array(6).fill(200));
      expect(await stored(deviceId)).toBe("h23");
      const writes = rowsOf<{ n: number }>(
        await ctx.db.execute(sql`SELECT count(*)::int AS n FROM lul93_device_writes`),
      );
      expect(writes).toEqual([{ n: 1 }]);
    } finally {
      await ctx.db.execute(sql`DROP TRIGGER lul93_count_write ON device`);
      await ctx.db.execute(sql`DROP FUNCTION lul93_count_write()`);
      await ctx.db.execute(sql`DROP TABLE lul93_device_writes`);
    }
  });

  it("two devices of one parent with different settings each get their own", async () => {
    const first = await parent();
    const second = await secondPhone();
    await ping(first.token, H23);
    await ping(second.token, H12);

    expect(await shouldWakeAtThree(first.token, first.familyId)).toEqual({
      [TOKEN_A]: TWENTY_FOUR,
      [TOKEN_B]: TWELVE,
    });
    // Apart from the title, both devices got the same push.
    const [a, b] = nudges.apns.pushes;
    expect({ ...a!.payload, aps: { ...a!.payload.aps, alert: null } }).toEqual({
      ...b!.payload,
      aps: { ...b!.payload.aps, alert: null },
    });
    expect(a!.headers["apns-collapse-id"]).toBe(b!.headers["apns-collapse-id"]);
    // The stored words stay 12-hour, like the stored card text (LUL-75).
    const [sent] = await ctx.db.select().from(nudge).where(eq(nudge.status, "sent"));
    expect(sent!.title).toBe(TWELVE);
  });

  it("a 24-hour phone and one never heard from: 24-hour and 12-hour", async () => {
    const first = await parent();
    await secondPhone();
    await ping(first.token, H23);

    expect(await shouldWakeAtThree(first.token, first.familyId)).toEqual({
      [TOKEN_A]: TWENTY_FOUR,
      [TOKEN_B]: TWELVE,
    });
  });

  it("the Watch, which sends no header, never changes its phone's setting", async () => {
    const { token, deviceId, familyId } = await parent();
    await ping(token, H23);
    const before = await version(deviceId);

    const paired = await request("POST", "/api/device/watch", { token, body: {} });
    expect(paired.status).toBe(201);
    const watch = paired.body as { token: string; device: { id: string } };
    expect((await request("GET", "/api/sync", { token: watch.token })).status).toBe(200);
    expect((await request("GET", "/api/babies", { token: watch.token })).status).toBe(200);

    expect(await stored(deviceId)).toBe("h23");
    expect(await version(deviceId)).toBe(before);
    expect(await stored(watch.device.id)).toBeNull();

    // Even a Watch that did send a setting would write its own row, never the phone's.
    await request("GET", "/api/sync", { token: watch.token, headers: H12 });
    expect(await stored(deviceId)).toBe("h23");
    expect(await version(deviceId)).toBe(before);

    expect(await shouldWakeAtThree(token, familyId)).toEqual({ [TOKEN_A]: TWENTY_FOUR });
  });
});
