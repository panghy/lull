import { randomUUID } from "node:crypto";

import { describe, expect, it } from "vitest";

import { request, setupApi } from "../harness";

function note(text: string, over: Record<string, unknown> = {}) {
  return {
    id: randomUUID(),
    type: "note",
    startAt: "2026-12-08T10:00:00.000Z",
    payload: { text },
    updatedAt: "2026-12-08T10:00:00.000Z",
    ...over,
  };
}

describe("GET /api/sync", () => {
  const ctx = setupApi();

  const push = (token: string, events: unknown[]) =>
    request("POST", "/api/events", { token, body: { events } });
  const pull = (token: string, query = "") => request("GET", `/api/sync${query}`, { token });
  const texts = (res: { body: any }) => res.body.events.map((e: any) => e.payload.text);

  it("returns the family, the baby and no events for a new account", async () => {
    const session = await ctx.signIn("apple-sub-1", { timeZone: "Europe/Amsterdam" });

    const res = await pull(session.token);

    expect(res.status).toBe(200);
    expect(res.headers.get("cache-control")).toBe("no-store");
    expect(res.body).toEqual({
      family: {
        id: session.family.id,
        timeZone: "Europe/Amsterdam",
        volumeUnit: "ml",
        model: null,
        reasoningLevel: "medium",
        hasOpenRouterKey: false,
        preferByok: false,
      },
      baby: {
        id: session.baby.id,
        name: null,
        pronoun: null,
        birthDate: null,
        dueDate: null,
        feedingTypes: [],
        dreamFeed: null,
        colorIndex: 0,
      },
      events: [],
      cursor: "0",
      hasMore: false,
      update: { activeStatuses: [] },
      serverTime: "2026-12-08T12:00:00.000Z",
    });
  });

  it("returns every event on the first pull, in the order they were stored", async () => {
    const session = await ctx.signIn();
    await push(session.token, [note("one"), note("two")]);
    await push(session.token, [note("three")]);

    const res = await pull(session.token);

    expect(texts(res)).toEqual(["one", "two", "three"]);
    expect(res.body.events[0]).toEqual({
      id: expect.any(String),
      babyId: session.baby.id,
      memberId: session.member.id,
      type: "note",
      startAt: "2026-12-08T10:00:00.000Z",
      endAt: null,
      payload: { text: "one" },
      source: "tap",
      rev: 1,
      createdAt: "2026-12-08T12:00:00.000Z",
      updatedAt: "2026-12-08T10:00:00.000Z",
      deletedAt: null,
    });
    expect(res.body.cursor).toBe("3");
    expect(res.body.hasMore).toBe(false);
  });

  it("returns only what changed after the cursor", async () => {
    const session = await ctx.signIn();
    const one = note("one");
    await push(session.token, [one, note("two")]);
    const first = await pull(session.token);

    const nothingNew = await pull(session.token, `?since=${first.body.cursor}`);
    expect(nothingNew.body).toMatchObject({
      events: [],
      cursor: first.body.cursor,
      hasMore: false,
    });

    await push(session.token, [
      note("three"),
      { ...one, payload: { text: "one, edited" }, updatedAt: "2026-12-08T11:00:00.000Z" },
    ]);
    const next = await pull(session.token, `?since=${first.body.cursor}`);

    expect(texts(next).sort()).toEqual(["one, edited", "three"]);
    expect(next.body.cursor).not.toBe(first.body.cursor);
  });

  it("does not move the cursor when a repeat push changed nothing", async () => {
    const session = await ctx.signIn();
    const events = [note("one"), note("two")];
    await push(session.token, events);
    const first = await pull(session.token);

    await push(session.token, events);
    const next = await pull(session.token, `?since=${first.body.cursor}`);

    expect(next.body).toMatchObject({ events: [], cursor: first.body.cursor });
  });

  it("sends a deletion as the event with its deletion time, on every pull", async () => {
    const session = await ctx.signIn();
    const one = note("one");
    await push(session.token, [one, note("two")]);
    const first = await pull(session.token);
    ctx.setNow("2026-12-08T12:10:00.000Z");
    await request("DELETE", `/api/events/${one.id}`, { token: session.token });

    const incremental = await pull(session.token, `?since=${first.body.cursor}`);
    const fresh = await pull(session.token);

    expect(incremental.body.events).toEqual([
      expect.objectContaining({ id: one.id, deletedAt: "2026-12-08T12:10:00.000Z" }),
    ]);
    expect(fresh.body.events.map((e: any) => [e.payload.text, e.deletedAt])).toEqual([
      ["two", null],
      ["one", "2026-12-08T12:10:00.000Z"],
    ]);
    expect(fresh.body.cursor).toBe(incremental.body.cursor);
  });

  it("pages through a long history without losing or repeating an event", async () => {
    const session = await ctx.signIn();
    const all = Array.from({ length: 7 }, (_, i) => note(`n${i}`));
    await push(session.token, all);

    const seen: string[] = [];
    let cursor: string | undefined;
    let pages = 0;
    for (;;) {
      const query = `?limit=3${cursor === undefined ? "" : `&since=${cursor}`}`;
      const res = await pull(session.token, query);
      seen.push(...texts(res));
      cursor = res.body.cursor;
      pages += 1;
      if (!res.body.hasMore) break;
      expect(res.body.events).toHaveLength(3);
    }

    expect(seen).toEqual(all.map((e) => e.payload.text));
    expect(pages).toBe(3);
  });

  it("returns only the caller's family", async () => {
    const a = await ctx.signIn("sub-a");
    const b = await ctx.signIn("sub-b");
    await push(a.token, [note("a1"), note("a2")]);
    await push(b.token, [note("b1")]);

    const forA = await pull(a.token);
    const forB = await pull(b.token);

    expect(texts(forA)).toEqual(["a1", "a2"]);
    expect(forA.body.baby.id).toBe(a.baby.id);
    expect(texts(forB)).toEqual(["b1"]);
    expect(forB.body.cursor).toBe("1");
  });

  it.each([
    ["a cursor that is not a number", "?since=abc"],
    ["a negative cursor", "?since=-1"],
    ["a limit of zero", "?limit=0"],
    ["a limit above 1000", "?limit=1001"],
    ["a limit that is not a number", "?limit=many"],
  ])("answers 400 for %s", async (_name, query) => {
    const session = await ctx.signIn();

    const res = await pull(session.token, query);

    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe("invalid_request");
  });
});
