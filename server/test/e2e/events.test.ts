import { randomUUID } from "node:crypto";

import { describe, expect, it } from "vitest";

import { event, family } from "@/lib/db/schema";

import { countRows, request, setupApi } from "../harness";

function sleep(over: Record<string, unknown> = {}) {
  return {
    id: randomUUID(),
    type: "sleep",
    startAt: "2026-12-07T22:10:00.000Z",
    endAt: "2026-12-08T05:40:00.000Z",
    payload: { location: "crib", settled: "pacifier" },
    source: "tap",
    updatedAt: "2026-12-08T05:41:00.000Z",
    ...over,
  };
}

function bottle(over: Record<string, unknown> = {}) {
  return {
    id: randomUUID(),
    type: "feed_bottle",
    startAt: "2026-12-08T03:48:00.000Z",
    payload: { milk: "formula", offeredMl: 150, takenMl: 130 },
    source: "tap",
    updatedAt: "2026-12-08T03:50:00.000Z",
    ...over,
  };
}

describe("POST /api/events", () => {
  const ctx = setupApi();

  const push = (token: string, events: unknown[]) =>
    request("POST", "/api/events", { token, body: { events } });
  const familyRev = async () => (await ctx.db.select().from(family))[0]!.rev;

  it("stores new events under the caller's baby", async () => {
    const session = await ctx.signIn();
    const nap = sleep();
    const feed = bottle();

    const res = await push(session.token, [nap, feed]);

    expect(res.status).toBe(200);
    expect(res.body).toEqual({
      results: [
        {
          id: nap.id,
          status: "created",
          event: {
            id: nap.id,
            babyId: session.baby.id,
            memberId: session.member.id,
            type: "sleep",
            startAt: "2026-12-07T22:10:00.000Z",
            endAt: "2026-12-08T05:40:00.000Z",
            payload: { location: "crib", settled: "pacifier" },
            source: "tap",
            rev: 1,
            createdAt: "2026-12-08T12:00:00.000Z",
            updatedAt: "2026-12-08T05:41:00.000Z",
            deletedAt: null,
          },
        },
        {
          id: feed.id,
          status: "created",
          event: expect.objectContaining({
            id: feed.id,
            type: "feed_bottle",
            endAt: null,
            payload: { milk: "formula", offeredMl: 150, takenMl: 130 },
          }),
        },
      ],
      // No key yet: there is no plan to send.
      update: { activeStatuses: [] },
      replanPending: false,
    });
    expect(await countRows(ctx.db)).toMatchObject({ event: 2 });
  });

  it("adds nothing when the same push is sent again", async () => {
    const session = await ctx.signIn();
    const events = [sleep(), bottle()];
    const first = await push(session.token, events);
    const rowsBefore = await ctx.db.select().from(event);
    const revBefore = await familyRev();

    ctx.setNow("2026-12-08T12:05:00.000Z");
    const second = await push(session.token, events);

    expect(second.status).toBe(200);
    expect(second.body.results.map((r: any) => r.status)).toEqual(["unchanged", "unchanged"]);
    expect(second.body.results.map((r: any) => r.event)).toEqual(
      first.body.results.map((r: any) => r.event),
    );
    expect(await countRows(ctx.db)).toMatchObject({ event: 2 });
    const byId = (a: { id: string }, b: { id: string }) => a.id.localeCompare(b.id);
    expect((await ctx.db.select().from(event)).sort(byId)).toEqual(rowsBefore.sort(byId));
    expect(await familyRev()).toBe(revBefore);
  });

  it("adds nothing for a repeat even when the app sends no client clock", async () => {
    const session = await ctx.signIn();
    const { updatedAt: _dropped, ...nap } = sleep();
    await push(session.token, [nap]);
    const revBefore = await familyRev();

    ctx.setNow("2026-12-08T12:05:00.000Z");
    const again = await push(session.token, [nap]);

    expect(again.body.results[0].status).toBe("unchanged");
    expect(again.body.results[0].event.updatedAt).toBe("2026-12-08T12:00:00.000Z");
    expect(await familyRev()).toBe(revBefore);
  });

  it("treats a payload with the same fields in another order as the same event", async () => {
    const session = await ctx.signIn();
    const nap = sleep({ payload: { location: "crib", settled: "pacifier" } });
    await push(session.token, [nap]);

    const again = await push(session.token, [
      { ...nap, payload: { settled: "pacifier", location: "crib" } },
    ]);

    expect(again.body.results[0].status).toBe("unchanged");
  });

  it("updates an event when a newer version is pushed", async () => {
    const session = await ctx.signIn();
    const nap = sleep({ endAt: null, updatedAt: "2026-12-07T22:11:00.000Z" });
    await push(session.token, [nap]);

    const res = await push(session.token, [
      { ...nap, endAt: "2026-12-08T05:40:00.000Z", updatedAt: "2026-12-08T05:41:00.000Z" },
    ]);

    expect(res.body.results[0]).toMatchObject({
      status: "updated",
      event: {
        endAt: "2026-12-08T05:40:00.000Z",
        updatedAt: "2026-12-08T05:41:00.000Z",
        createdAt: "2026-12-08T12:00:00.000Z",
      },
    });
    expect(await countRows(ctx.db)).toMatchObject({ event: 1 });
  });

  it("keeps the stored event when an older version arrives late (last write wins)", async () => {
    const session = await ctx.signIn();
    const nap = sleep({ endAt: "2026-12-08T05:40:00.000Z", updatedAt: "2026-12-08T05:41:00.000Z" });
    await push(session.token, [nap]);
    const revBefore = await familyRev();

    const res = await push(session.token, [
      { ...nap, endAt: "2026-12-08T04:00:00.000Z", updatedAt: "2026-12-08T04:01:00.000Z" },
    ]);

    expect(res.body.results[0]).toMatchObject({
      status: "stale",
      event: { endAt: "2026-12-08T05:40:00.000Z", updatedAt: "2026-12-08T05:41:00.000Z" },
    });
    expect(await familyRev()).toBe(revBefore);
  });

  it("keeps the stored event when a different version has the same clock time", async () => {
    const session = await ctx.signIn();
    const nap = sleep();
    await push(session.token, [nap]);

    const res = await push(session.token, [{ ...nap, endAt: "2026-12-08T06:00:00.000Z" }]);

    expect(res.body.results[0]).toMatchObject({
      status: "stale",
      event: { endAt: "2026-12-08T05:40:00.000Z" },
    });
  });

  it("never stores a client clock that is ahead of the server", async () => {
    const session = await ctx.signIn();
    const nap = sleep({ updatedAt: "2027-06-01T00:00:00.000Z" });

    const created = await push(session.token, [nap]);
    expect(created.body.results[0].event.updatedAt).toBe("2026-12-08T12:00:00.000Z");

    // A later edit from a correct clock must still win.
    ctx.setNow("2026-12-08T12:10:00.000Z");
    const edited = await push(session.token, [
      { ...nap, endAt: "2026-12-08T06:00:00.000Z", updatedAt: "2026-12-08T12:09:00.000Z" },
    ]);
    expect(edited.body.results[0]).toMatchObject({
      status: "updated",
      event: { endAt: "2026-12-08T06:00:00.000Z", updatedAt: "2026-12-08T12:09:00.000Z" },
    });
  });

  describe("with a phone clock ahead of the server", () => {
    // The server time is 12:00:00. Every updatedAt below is later than that.
    const v1 = { endAt: "2026-12-08T05:00:00.000Z", updatedAt: "2026-12-08T12:00:01.000Z" };
    const v2 = { endAt: "2026-12-08T06:00:00.000Z", updatedAt: "2026-12-08T12:00:02.000Z" };

    it("applies two versions of an event in one push in the order of the phone's clock", async () => {
      const session = await ctx.signIn();
      const nap = sleep();

      const res = await push(session.token, [
        { ...nap, ...v1 },
        { ...nap, ...v2 },
      ]);

      expect(res.body.results.map((r: any) => r.status)).toEqual(["created", "updated"]);
      expect(res.body.results[1].event.endAt).toBe(v2.endAt);
      const [row] = await ctx.db.select().from(event);
      expect(row!.endAt).toEqual(new Date(v2.endAt));
    });

    it("keeps the newer version when one push holds the older one last", async () => {
      const session = await ctx.signIn();
      const nap = sleep();

      const res = await push(session.token, [
        { ...nap, ...v2 },
        { ...nap, ...v1 },
      ]);

      expect(res.body.results.map((r: any) => r.status)).toEqual(["created", "stale"]);
      const [row] = await ctx.db.select().from(event);
      expect(row!.endAt).toEqual(new Date(v2.endAt));
    });

    it("applies a later push even when the server clock has not moved", async () => {
      const session = await ctx.signIn();
      const nap = sleep();
      await push(session.token, [{ ...nap, ...v1 }]);

      const res = await push(session.token, [{ ...nap, ...v2 }]);

      expect(res.body.results[0]).toMatchObject({ status: "updated", event: { endAt: v2.endAt } });
    });

    it("applies an edit sent with the phone's clock", async () => {
      const session = await ctx.signIn();
      const nap = sleep();
      await push(session.token, [{ ...nap, ...v1 }]);

      const res = await request("PATCH", `/api/events/${nap.id}`, {
        token: session.token,
        body: v2,
      });

      expect(res.status).toBe(200);
      expect(res.body.event.endAt).toBe(v2.endAt);
    });

    describe("when the newer version reaches the server first", () => {
      // The phone made v1, then v2. The request with v2 arrives first; the one with v1 is late
      // (a slow network, or a retry of a request that had timed out). Both are ahead of the
      // server, so only the phone's own clock can tell which is newer.
      async function storeNewerFirst() {
        const session = await ctx.signIn();
        const nap = sleep();
        const first = await push(session.token, [{ ...nap, ...v2 }]);
        expect(first.body.results[0].status).toBe("created");
        ctx.setNow("2026-12-08T12:00:00.500Z");
        return { session, nap };
      }
      const storedRow = async () => (await ctx.db.select().from(event))[0]!;

      it("keeps the newer version when the older push arrives late", async () => {
        const { session, nap } = await storeNewerFirst();

        const late = await push(session.token, [{ ...nap, ...v1 }]);

        expect(late.body.results[0]).toMatchObject({
          status: "stale",
          event: { endAt: v2.endAt, updatedAt: "2026-12-08T12:00:00.000Z" },
        });
        expect(await storedRow()).toMatchObject({
          endAt: new Date(v2.endAt),
          updatedAt: new Date("2026-12-08T12:00:00.000Z"),
        });
      });

      it("keeps the newer version however often the older push is retried", async () => {
        const { session, nap } = await storeNewerFirst();

        for (const now of ["12:00:01.000", "12:00:01.500", "12:00:01.999"]) {
          ctx.setNow(`2026-12-08T${now}Z`);
          const retry = await push(session.token, [
            { ...nap, ...v1, updatedAt: "2026-12-08T12:00:01.999Z" },
          ]);
          expect(retry.body.results[0].status).toBe("stale");
        }

        expect((await storedRow()).endAt).toEqual(new Date(v2.endAt));
        const sync = await request("GET", "/api/sync", { token: session.token });
        expect(sync.body.events).toHaveLength(1);
        expect(sync.body.events[0].endAt).toBe(v2.endAt);
      });

      it("refuses an older edit that arrives late", async () => {
        const { session, nap } = await storeNewerFirst();

        const late = await request("PATCH", `/api/events/${nap.id}`, {
          token: session.token,
          body: v1,
        });

        expect(late.status).toBe(409);
        expect(late.body.error.code).toBe("stale");
        expect((await storedRow()).endAt).toEqual(new Date(v2.endAt));
      });

      it("refuses an older delete that arrives late", async () => {
        const { session, nap } = await storeNewerFirst();

        const late = await request(
          "DELETE",
          `/api/events/${nap.id}?updatedAt=${encodeURIComponent(v1.updatedAt)}`,
          { token: session.token },
        );

        expect(late.status).toBe(409);
        expect((await storedRow()).deletedAt).toBeNull();
      });

      it("still applies a version that is newer on the phone's clock", async () => {
        const { session, nap } = await storeNewerFirst();
        const v3 = { endAt: "2026-12-08T07:00:00.000Z", updatedAt: "2026-12-08T12:00:02.001Z" };

        const res = await push(session.token, [{ ...nap, ...v3 }]);

        expect(res.body.results[0]).toMatchObject({
          status: "updated",
          event: { endAt: v3.endAt },
        });
        // From now on v3 is the one to beat. A tie goes to the stored version, as always.
        const tie = await push(session.token, [
          { ...nap, endAt: "2026-12-08T07:30:00.000Z", updatedAt: v3.updatedAt },
        ]);
        expect(tie.body.results[0]).toMatchObject({ status: "stale", event: { endAt: v3.endAt } });
      });
    });

    it("stops comparing phone times ten minutes after the stored write", async () => {
      // A late request is seconds or minutes late. After ten minutes an earlier phone time
      // more likely means the phone's clock was set back (and is still ahead). Without this
      // limit, an event written with a clock far in the future could not be edited for as
      // long as that old clock was ahead.
      const session = await ctx.signIn();
      const nap = sleep();
      await push(session.token, [{ ...nap, ...v1, updatedAt: "2027-06-01T00:00:00.000Z" }]);
      const smaller = { endAt: "2026-12-08T07:00:00.000Z", updatedAt: "2026-12-08T12:30:00.000Z" };

      ctx.setNow("2026-12-08T12:10:00.000Z");
      const inside = await push(session.token, [{ ...nap, ...smaller }]);
      expect(inside.body.results[0].status).toBe("stale");

      ctx.setNow("2026-12-08T12:10:00.001Z");
      const after = await push(session.token, [{ ...nap, ...smaller }]);
      expect(after.body.results[0]).toMatchObject({
        status: "updated",
        event: { endAt: smaller.endAt, updatedAt: "2026-12-08T12:10:00.001Z" },
      });
    });

    it("never moves updatedAt back when the server clock steps back", async () => {
      // Two server instances can disagree by a little. The stored time must not go backwards.
      const session = await ctx.signIn();
      const nap = sleep();
      ctx.setNow("2026-12-08T12:00:00.900Z");
      await push(session.token, [{ ...nap, ...v1 }]);
      ctx.setNow("2026-12-08T12:00:00.300Z");

      const res = await push(session.token, [{ ...nap, ...v2 }]);

      expect(res.body.results[0]).toMatchObject({
        status: "updated",
        event: { endAt: v2.endAt, updatedAt: "2026-12-08T12:00:00.900Z" },
      });
    });

    it("lets the phone win at once after its clock is corrected", async () => {
      // A fast clock must not win for ever: the stored time is the server's, so a change made
      // with a correct clock a few minutes later is newer.
      const session = await ctx.signIn();
      const nap = sleep();
      await push(session.token, [{ ...nap, ...v1, updatedAt: "2026-12-08T13:00:00.000Z" }]);
      ctx.setNow("2026-12-08T12:10:00.000Z");

      const res = await push(session.token, [
        { ...nap, endAt: "2026-12-08T07:30:00.000Z", updatedAt: "2026-12-08T12:09:00.000Z" },
      ]);

      expect(res.body.results[0]).toMatchObject({
        status: "updated",
        event: { endAt: "2026-12-08T07:30:00.000Z", updatedAt: "2026-12-08T12:09:00.000Z" },
      });
    });

    it("lets a change stamped by the server win, and the phone's next change win after it", async () => {
      const session = await ctx.signIn();
      const nap = sleep();
      await push(session.token, [{ ...nap, ...v1, updatedAt: "2026-12-08T13:00:00.000Z" }]);

      ctx.setNow("2026-12-08T12:05:00.000Z");
      const byServer = await request("PATCH", `/api/events/${nap.id}`, {
        token: session.token,
        body: { endAt: "2026-12-08T06:30:00.000Z" },
      });
      expect(byServer.status).toBe(200);
      expect(byServer.body.event.updatedAt).toBe("2026-12-08T12:05:00.000Z");

      // The phone's clock is still an hour ahead. Its time is earlier than the 13:00 it sent
      // before, but that older write was replaced by the server's, so it must not count.
      ctx.setNow("2026-12-08T12:06:00.000Z");
      const byPhone = await push(session.token, [
        { ...nap, endAt: "2026-12-08T07:00:00.000Z", updatedAt: "2026-12-08T12:59:00.000Z" },
      ]);
      expect(byPhone.body.results[0]).toMatchObject({
        status: "updated",
        event: { endAt: "2026-12-08T07:00:00.000Z" },
      });
    });
  });

  it("uses the server time when the app sends no client clock", async () => {
    const session = await ctx.signIn();
    const { updatedAt: _dropped, ...nap } = sleep();
    await push(session.token, [nap]);

    ctx.setNow("2026-12-08T12:10:00.000Z");
    const res = await push(session.token, [{ ...nap, endAt: "2026-12-08T06:00:00.000Z" }]);

    expect(res.body.results[0]).toMatchObject({
      status: "updated",
      event: { endAt: "2026-12-08T06:00:00.000Z", updatedAt: "2026-12-08T12:10:00.000Z" },
    });
  });

  it("keeps who created an event and how, when it is updated", async () => {
    const session = await ctx.signIn();
    const nap = sleep({ source: "widget", updatedAt: "2026-12-08T05:41:00.000Z" });
    await push(session.token, [nap]);

    const res = await push(session.token, [
      {
        ...nap,
        source: "chat",
        endAt: "2026-12-08T06:00:00.000Z",
        updatedAt: "2026-12-08T06:01:00.000Z",
      },
    ]);

    expect(res.body.results[0]).toMatchObject({ status: "updated", event: { source: "widget" } });
  });

  it("defaults the source to tap", async () => {
    const session = await ctx.signIn();
    const { source: _dropped, ...nap } = sleep();

    const res = await push(session.token, [nap]);

    expect(res.body.results[0].event.source).toBe("tap");
  });

  it("applies the newest version when one push holds an event twice", async () => {
    const session = await ctx.signIn();
    const id = randomUUID();
    const older = sleep({ id, endAt: null, updatedAt: "2026-12-07T22:11:00.000Z" });
    const newer = sleep({
      id,
      endAt: "2026-12-08T05:40:00.000Z",
      updatedAt: "2026-12-08T05:41:00.000Z",
    });

    const res = await push(session.token, [newer, older]);

    expect(res.body.results).toHaveLength(2);
    expect(res.body.results[0]).toMatchObject({ id, status: "created" });
    expect(res.body.results[1]).toMatchObject({ id, status: "stale" });
    for (const result of res.body.results) {
      expect(result.event.endAt).toBe("2026-12-08T05:40:00.000Z");
    }
    expect(await countRows(ctx.db)).toMatchObject({ event: 1 });
  });

  it("applies the last version in the list when one push holds an event twice without a client clock", async () => {
    const session = await ctx.signIn();
    const { updatedAt: _dropped, ...nap } = sleep();

    const res = await push(session.token, [
      { ...nap, endAt: "2026-12-08T05:00:00.000Z" },
      { ...nap, endAt: "2026-12-08T06:00:00.000Z" },
    ]);

    expect(res.body.results.map((r: any) => r.status)).toEqual(["created", "updated"]);
    const [row] = await ctx.db.select().from(event);
    expect(row!.endAt).toEqual(new Date("2026-12-08T06:00:00.000Z"));
  });

  it("lets the version without a client clock win over one with an earlier clock in the same push", async () => {
    // Without a clock a version is stamped "now", so a version with a clock just before now is
    // older. This is why an app must use one clock for an event (see the README).
    const session = await ctx.signIn();
    const { updatedAt: _dropped, ...nap } = sleep();

    const res = await push(session.token, [
      { ...nap, endAt: "2026-12-08T05:00:00.000Z" },
      { ...nap, endAt: "2026-12-08T06:00:00.000Z", updatedAt: "2026-12-08T11:59:59.999Z" },
    ]);

    expect(res.body.results.map((r: any) => r.status)).toEqual(["created", "stale"]);
    const [row] = await ctx.db.select().from(event);
    expect(row!.endAt).toEqual(new Date("2026-12-08T05:00:00.000Z"));
  });

  it("stores a deletion pushed from the offline queue, and a newer push restores the event", async () => {
    const session = await ctx.signIn();
    const nap = sleep({ updatedAt: "2026-12-08T05:41:00.000Z" });
    await push(session.token, [nap]);

    const deleted = await push(session.token, [
      { ...nap, deletedAt: "2026-12-08T06:00:00.000Z", updatedAt: "2026-12-08T06:00:00.000Z" },
    ]);
    expect(deleted.body.results[0]).toMatchObject({
      status: "updated",
      event: { deletedAt: "2026-12-08T06:00:00.000Z" },
    });

    const restored = await push(session.token, [{ ...nap, updatedAt: "2026-12-08T06:05:00.000Z" }]);
    expect(restored.body.results[0]).toMatchObject({
      status: "updated",
      event: { deletedAt: null },
    });
    expect(await countRows(ctx.db)).toMatchObject({ event: 1 });
  });

  it("rejects one bad event and still stores the others", async () => {
    const session = await ctx.signIn();
    const good = sleep();
    const bad = sleep({ payload: { location: "moon" } });

    const res = await push(session.token, [bad, good]);

    expect(res.status).toBe(200);
    expect(res.body.results).toEqual([
      {
        id: bad.id,
        status: "rejected",
        error: { code: "invalid_event", message: expect.stringContaining("payload") },
      },
      { id: good.id, status: "created", event: expect.objectContaining({ id: good.id }) },
    ]);
    expect(await countRows(ctx.db)).toMatchObject({ event: 1 });
  });

  it("never lets one family read or change another family's event", async () => {
    const a = await ctx.signIn("sub-a");
    const b = await ctx.signIn("sub-b");
    const nap = sleep();
    await push(a.token, [nap]);

    const res = await push(b.token, [
      { ...nap, endAt: "2026-12-08T07:00:00.000Z", updatedAt: "2026-12-08T11:00:00.000Z" },
    ]);

    expect(res.body.results).toEqual([
      { id: nap.id, status: "rejected", error: { code: "id_in_use", message: expect.any(String) } },
    ]);
    const rows = await ctx.db.select().from(event);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      babyId: a.baby.id,
      endAt: new Date("2026-12-08T05:40:00.000Z"),
    });
  });

  it.each([
    ["a NUL character in a text", { text: "bad \u0000 note" }],
    ["a NUL character in a field name", { text: "ok", "bad\u0000key": 1 }],
    ["half of a surrogate pair", { text: "broken \ud83d emoji" }],
    ["a NUL character deep inside", { text: "ok", extra: [{ deep: ["\u0000"] }] }],
  ])("rejects one event with %s and still stores the others", async (_name, payload) => {
    // Postgres cannot store these. Without the check the whole push would fail on every retry.
    const session = await ctx.signIn();
    const good = sleep();
    const bad = { id: randomUUID(), type: "note", startAt: "2026-12-08T10:00:00Z", payload };

    const res = await push(session.token, [bad, good]);

    expect(res.status).toBe(200);
    expect(res.body.results).toEqual([
      {
        id: bad.id,
        status: "rejected",
        error: { code: "invalid_event", message: expect.stringContaining("payload") },
      },
      { id: good.id, status: "created", event: expect.objectContaining({ id: good.id }) },
    ]);
    expect(await countRows(ctx.db)).toMatchObject({ event: 1 });
  });

  it("stores text that Postgres can hold: emoji, accents and line breaks", async () => {
    const session = await ctx.signIn();
    const text = "Slaapt 😴 — café\nnew line\ttab";
    const note = {
      id: randomUUID(),
      type: "note",
      startAt: "2026-12-08T10:00:00Z",
      payload: { text },
    };

    const res = await push(session.token, [note]);

    expect(res.body.results[0]).toMatchObject({ status: "created", event: { payload: { text } } });
  });

  it.each([
    ["no events list", {}],
    ["an events list that is not a list", { events: "all of them" }],
    ["an empty events list", { events: [] }],
    ["more than 500 events", { events: Array.from({ length: 501 }, () => sleep()) }],
    ["an event without a UUID id", { events: [sleep({ id: "nap-1" })] }],
    ["an event that is not an object", { events: ["sleep"] }],
  ])("answers 400 for %s and stores nothing", async (_name, body) => {
    const session = await ctx.signIn();

    const res = await request("POST", "/api/events", { token: session.token, body });

    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe("invalid_request");
    expect(await countRows(ctx.db)).toMatchObject({ event: 0 });
  });

  it("stores 500 events in one push", async () => {
    const session = await ctx.signIn();
    const events = Array.from({ length: 500 }, (_, i) =>
      bottle({
        startAt: new Date(Date.parse("2026-11-01T00:00:00Z") + i * 3_600_000).toISOString(),
      }),
    );

    const res = await push(session.token, events);

    expect(res.status).toBe(200);
    expect(res.body.results.every((r: any) => r.status === "created")).toBe(true);
    expect(await countRows(ctx.db)).toMatchObject({ event: 500 });
  });

  it("stores each event once when the same push is sent several times at once", async () => {
    const session = await ctx.signIn();
    const events = [sleep(), bottle(), bottle()];

    const results = await Promise.all(Array.from({ length: 4 }, () => push(session.token, events)));

    expect(results.map((r) => r.status)).toEqual([200, 200, 200, 200]);
    const statuses = results.flatMap((r) => r.body.results.map((x: any) => x.status));
    expect(statuses.filter((s) => s === "created")).toHaveLength(3);
    expect(statuses.filter((s) => s === "unchanged")).toHaveLength(9);
    expect(await countRows(ctx.db)).toMatchObject({ event: 3 });
  });
});

describe("PATCH /api/events/:id", () => {
  const ctx = setupApi();

  async function seed(over: Record<string, unknown> = {}) {
    const session = await ctx.signIn();
    const nap = sleep(over);
    await request("POST", "/api/events", { token: session.token, body: { events: [nap] } });
    return { session, nap };
  }

  it("edits the fields that are sent, also back across midnight", async () => {
    const { session, nap } = await seed({
      startAt: "2026-12-08T00:10:00.000Z",
      endAt: "2026-12-08T05:40:00.000Z",
    });
    ctx.setNow("2026-12-08T12:10:00.000Z");

    const res = await request("PATCH", `/api/events/${nap.id}`, {
      token: session.token,
      body: { startAt: "2026-12-07T23:50:00.000Z", payload: { location: "contact" } },
    });

    expect(res.status).toBe(200);
    expect(res.body).toEqual({
      event: {
        id: nap.id,
        babyId: session.baby.id,
        memberId: session.member.id,
        type: "sleep",
        startAt: "2026-12-07T23:50:00.000Z",
        endAt: "2026-12-08T05:40:00.000Z",
        payload: { location: "contact" },
        source: "tap",
        rev: 2,
        createdAt: "2026-12-08T12:00:00.000Z",
        updatedAt: "2026-12-08T12:10:00.000Z",
        deletedAt: null,
      },
      update: { activeStatuses: [] },
      replanPending: false,
    });
  });

  it("accepts the id in upper case", async () => {
    const { session, nap } = await seed();

    const res = await request("PATCH", `/api/events/${nap.id.toUpperCase()}`, {
      token: session.token,
      body: { endAt: null },
    });

    expect(res.status).toBe(200);
    expect(res.body.event.endAt).toBeNull();
  });

  it("checks the edited event as a whole", async () => {
    const { session, nap } = await seed();

    const endBeforeStart = await request("PATCH", `/api/events/${nap.id}`, {
      token: session.token,
      body: { endAt: "2026-12-07T20:00:00.000Z" },
    });
    const wrongPayloadForNewType = await request("PATCH", `/api/events/${nap.id}`, {
      token: session.token,
      body: { type: "diaper" },
    });

    for (const res of [endBeforeStart, wrongPayloadForNewType]) {
      expect(res.status).toBe(400);
      expect(res.body.error.code).toBe("invalid_request");
    }
    const [row] = await ctx.db.select().from(event);
    expect(row).toMatchObject({ type: "sleep", endAt: new Date("2026-12-08T05:40:00.000Z") });
  });

  it("answers 400 for a payload Postgres cannot store", async () => {
    const { session, nap } = await seed();

    const res = await request("PATCH", `/api/events/${nap.id}`, {
      token: session.token,
      body: { payload: { location: "crib", comment: "bad \u0000" } },
    });

    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe("invalid_request");
  });

  it("answers 409 with the stored event when the edit is older than the stored one", async () => {
    const { session, nap } = await seed({ updatedAt: "2026-12-08T05:41:00.000Z" });

    const res = await request("PATCH", `/api/events/${nap.id}`, {
      token: session.token,
      body: { endAt: "2026-12-08T04:00:00.000Z", updatedAt: "2026-12-08T04:01:00.000Z" },
    });

    expect(res.status).toBe(409);
    expect(res.body).toEqual({
      error: { code: "stale", message: expect.any(String) },
      event: expect.objectContaining({ id: nap.id, endAt: "2026-12-08T05:40:00.000Z" }),
    });
  });

  it("writes nothing when the edit changes nothing", async () => {
    const { session, nap } = await seed();
    const [before] = await ctx.db.select().from(event);
    ctx.setNow("2026-12-08T12:10:00.000Z");

    const res = await request("PATCH", `/api/events/${nap.id}`, {
      token: session.token,
      body: { endAt: "2026-12-08T05:40:00.000Z" },
    });

    expect(res.status).toBe(200);
    expect(await ctx.db.select().from(event)).toEqual([before]);
  });

  it("answers 404 for an unknown event, another family's event and a deleted event", async () => {
    const { session, nap } = await seed();
    const other = await ctx.signIn("sub-other");
    const body = { endAt: "2026-12-08T06:00:00.000Z" };

    const unknown = await request("PATCH", `/api/events/${randomUUID()}`, {
      token: session.token,
      body,
    });
    const foreign = await request("PATCH", `/api/events/${nap.id}`, { token: other.token, body });
    await request("DELETE", `/api/events/${nap.id}`, { token: session.token });
    const deleted = await request("PATCH", `/api/events/${nap.id}`, { token: session.token, body });

    for (const res of [unknown, foreign, deleted]) {
      expect(res.status).toBe(404);
      expect(res.body.error.code).toBe("not_found");
    }
    const [row] = await ctx.db.select().from(event);
    expect(row!.endAt).toEqual(new Date("2026-12-08T05:40:00.000Z"));
  });

  it("answers 400 for an id that is not a UUID or a body with unknown fields", async () => {
    const { session, nap } = await seed();

    const badId = await request("PATCH", "/api/events/nap-1", {
      token: session.token,
      body: { endAt: null },
    });
    const badBody = await request("PATCH", `/api/events/${nap.id}`, {
      token: session.token,
      body: { babyId: randomUUID() },
    });

    expect(badId.status).toBe(400);
    expect(badBody.status).toBe(400);
  });
});

describe("DELETE /api/events/:id", () => {
  const ctx = setupApi();

  it("marks the event deleted and keeps the row for sync", async () => {
    const session = await ctx.signIn();
    const nap = sleep();
    await request("POST", "/api/events", { token: session.token, body: { events: [nap] } });
    ctx.setNow("2026-12-08T12:10:00.000Z");

    const res = await request("DELETE", `/api/events/${nap.id}`, { token: session.token });

    expect(res.status).toBe(200);
    expect(res.body.event).toMatchObject({
      id: nap.id,
      deletedAt: "2026-12-08T12:10:00.000Z",
      updatedAt: "2026-12-08T12:10:00.000Z",
    });
    expect(await countRows(ctx.db)).toMatchObject({ event: 1 });
  });

  it("is safe to repeat", async () => {
    const session = await ctx.signIn();
    const nap = sleep();
    await request("POST", "/api/events", { token: session.token, body: { events: [nap] } });
    ctx.setNow("2026-12-08T12:10:00.000Z");
    const first = await request("DELETE", `/api/events/${nap.id}`, { token: session.token });
    const [before] = await ctx.db.select().from(event);

    ctx.setNow("2026-12-08T12:20:00.000Z");
    const second = await request("DELETE", `/api/events/${nap.id}`, { token: session.token });

    expect(second.status).toBe(200);
    expect(second.body).toEqual(first.body);
    expect(await ctx.db.select().from(event)).toEqual([before]);
  });

  it("uses the phone's clock when the app sends one, so a later undo is not stale", async () => {
    // The phone's clock is 1 s behind the server's.
    const session = await ctx.signIn();
    const nap = sleep({ updatedAt: "2026-12-08T11:00:00.000Z" });
    await request("POST", "/api/events", { token: session.token, body: { events: [nap] } });

    ctx.setNow("2026-12-08T12:10:00.000Z");
    const deleted = await request(
      "DELETE",
      `/api/events/${nap.id}?updatedAt=${encodeURIComponent("2026-12-08T12:09:59.000Z")}`,
      { token: session.token },
    );
    expect(deleted.status).toBe(200);
    expect(deleted.body.event).toMatchObject({
      deletedAt: "2026-12-08T12:09:59.000Z",
      updatedAt: "2026-12-08T12:09:59.000Z",
    });

    ctx.setNow("2026-12-08T12:10:00.500Z");
    const undo = await request("POST", "/api/events", {
      token: session.token,
      body: { events: [{ ...nap, deletedAt: null, updatedAt: "2026-12-08T12:09:59.500Z" }] },
    });
    expect(undo.body.results[0]).toMatchObject({ status: "updated", event: { deletedAt: null } });
  });

  it("reads an offset whose plus sign was not percent-encoded", async () => {
    // In a query string "+" means a space, so "+01:00" arrives as " 01:00".
    const session = await ctx.signIn();
    const nap = sleep({ updatedAt: "2026-12-08T11:00:00.000Z" });
    await request("POST", "/api/events", { token: session.token, body: { events: [nap] } });
    ctx.setNow("2026-12-08T12:10:00.000Z");

    const res = await request(
      "DELETE",
      `/api/events/${nap.id}?updatedAt=2026-12-08T13:09:59.000+01:00`,
      { token: session.token },
    );

    expect(res.status).toBe(200);
    expect(res.body.event).toMatchObject({
      deletedAt: "2026-12-08T12:09:59.000Z",
      updatedAt: "2026-12-08T12:09:59.000Z",
    });
  });

  it("answers 409 when the delete is older than the stored event", async () => {
    const session = await ctx.signIn();
    const nap = sleep({ updatedAt: "2026-12-08T11:00:00.000Z" });
    await request("POST", "/api/events", { token: session.token, body: { events: [nap] } });

    const res = await request(
      "DELETE",
      `/api/events/${nap.id}?updatedAt=${encodeURIComponent("2026-12-08T10:00:00.000Z")}`,
      { token: session.token },
    );

    expect(res.status).toBe(409);
    expect(res.body).toEqual({
      error: { code: "stale", message: expect.any(String) },
      event: expect.objectContaining({ id: nap.id, deletedAt: null }),
    });
  });

  it("answers 400 for an updatedAt that is not a time", async () => {
    const session = await ctx.signIn();
    const nap = sleep();
    await request("POST", "/api/events", { token: session.token, body: { events: [nap] } });

    const res = await request("DELETE", `/api/events/${nap.id}?updatedAt=yesterday`, {
      token: session.token,
    });

    expect(res.status).toBe(400);
    expect((await ctx.db.select().from(event))[0]!.deletedAt).toBeNull();
  });

  it("answers 404 for an unknown event and for another family's event", async () => {
    const session = await ctx.signIn();
    const other = await ctx.signIn("sub-other");
    const nap = sleep();
    await request("POST", "/api/events", { token: session.token, body: { events: [nap] } });

    const unknown = await request("DELETE", `/api/events/${randomUUID()}`, {
      token: session.token,
    });
    const foreign = await request("DELETE", `/api/events/${nap.id}`, { token: other.token });

    expect(unknown.status).toBe(404);
    expect(foreign.status).toBe(404);
    const [row] = await ctx.db.select().from(event);
    expect(row!.deletedAt).toBeNull();
  });
});
