import { describe, expect, it } from "vitest";

import { baby } from "@/lib/db/schema";

import { request, setupApi } from "../harness";

describe("PATCH /api/baby", () => {
  const ctx = setupApi();

  it("fills in the baby that sign-in created", async () => {
    const session = await ctx.signIn();

    const res = await request("PATCH", "/api/baby", {
      token: session.token,
      body: {
        name: "Milo",
        birthDate: "2026-09-01",
        dueDate: "2026-09-10",
        feedingTypes: ["breast", "formula"],
      },
    });

    expect(res.status).toBe(200);
    expect(res.body).toEqual({
      baby: {
        id: session.baby.id,
        name: "Milo",
        pronoun: null,
        birthDate: "2026-09-01",
        dueDate: "2026-09-10",
        feedingTypes: ["breast", "formula"],
        dreamFeed: null,
        colorIndex: 0,
      },
    });
    const sync = await request("GET", "/api/sync", { token: session.token });
    expect(sync.body.baby).toEqual(res.body.baby);
  });

  it("changes only the fields that are sent, and null clears the due date", async () => {
    const session = await ctx.signIn();
    await request("PATCH", "/api/baby", {
      token: session.token,
      body: { name: "Milo", birthDate: "2026-09-01", dueDate: "2026-09-10" },
    });

    const res = await request("PATCH", "/api/baby", {
      token: session.token,
      body: { dueDate: null, feedingTypes: ["solids", "breast", "solids"] },
    });

    expect(res.body.baby).toEqual({
      id: session.baby.id,
      name: "Milo",
      pronoun: null,
      birthDate: "2026-09-01",
      dueDate: null,
      feedingTypes: ["solids", "breast"],
      dreamFeed: null,
      colorIndex: 0,
    });
  });

  it("sets and clears dreamFeed on PATCH /api/baby and exposes it on GET /api/baby, sync, and GET /api/babies", async () => {
    const session = await ctx.signIn();
    expect(session.baby.dreamFeed).toBeNull();

    const opened = await request("PATCH", "/api/baby", {
      token: session.token,
      body: { dreamFeed: "open" },
    });
    expect(opened.status).toBe(200);
    expect(opened.body.baby.dreamFeed).toBe("open");

    const gotBaby = await request("GET", "/api/baby", { token: session.token });
    expect(gotBaby.status).toBe(200);
    expect(gotBaby.body.baby.dreamFeed).toBe("open");

    const sync = await request("GET", "/api/sync", { token: session.token });
    expect(sync.body.baby.dreamFeed).toBe("open");

    const list = await request("GET", "/api/babies", { token: session.token });
    expect(list.body.babies[0].dreamFeed).toBe("open");

    const turnedOff = await request("PATCH", "/api/baby", {
      token: session.token,
      body: { dreamFeed: "off" },
    });
    expect(turnedOff.status).toBe(200);
    expect(turnedOff.body.baby.dreamFeed).toBe("off");

    const cleared = await request("PATCH", "/api/baby", {
      token: session.token,
      body: { dreamFeed: null },
    });
    expect(cleared.status).toBe(200);
    expect(cleared.body.baby.dreamFeed).toBeNull();
  });

  it("trims the name", async () => {
    const session = await ctx.signIn();

    const res = await request("PATCH", "/api/baby", {
      token: session.token,
      body: { name: "  Milo " },
    });

    expect(res.body.baby.name).toBe("Milo");
  });

  it("changes only the caller's baby", async () => {
    const a = await ctx.signIn("sub-a");
    const b = await ctx.signIn("sub-b");

    await request("PATCH", "/api/baby", { token: a.token, body: { name: "Milo" } });

    const rows = await ctx.db.select().from(baby);
    expect(rows.find((r) => r.id === a.baby.id)!.name).toBe("Milo");
    expect(rows.find((r) => r.id === b.baby.id)!.name).toBeNull();
  });

  it.each([
    ["an empty name", { name: "   " }],
    ["a name that is too long", { name: "x".repeat(200) }],
    ["a name Postgres cannot store", { name: "Mi\u0000lo" }],
    ["a name with half of a surrogate pair", { name: "Milo \ud83d" }],
    ["a birth date that is not a calendar date", { birthDate: "2026-02-30" }],
    ["a birth date with a time", { birthDate: "2026-09-01T10:00:00Z" }],
    ["a birth date after today", { birthDate: "2026-12-10" }],
    ["a birth date that cannot be cleared", { birthDate: null }],
    ["an unknown feeding type", { feedingTypes: ["breast", "air"] }],
    ["pumped mixed with an unknown feeding type", { feedingTypes: ["pumped", "air"] }],
    ["an unknown dreamFeed value", { dreamFeed: "always" }],
    ["an unknown field", { familyId: "abc" }],
    ["no fields", {}],
  ])("answers 400 for %s", async (_name, body) => {
    const session = await ctx.signIn();

    const res = await request("PATCH", "/api/baby", { token: session.token, body });

    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe("invalid_request");
  });

  it("accepts and deduplicates 'pumped' in feedingTypes on PATCH /api/baby and exposes it on GET", async () => {
    const session = await ctx.signIn();

    const patched = await request("PATCH", "/api/baby", {
      token: session.token,
      headers: { "X-Lull-App-Version": "1.1 (2612220900)" },
      body: { feedingTypes: ["pumped", "breast", "pumped"] },
    });
    expect(patched.status).toBe(200);
    expect(patched.body.baby.feedingTypes).toEqual(["pumped", "breast"]);

    const got = await request("GET", "/api/baby", { token: session.token });
    expect(got.status).toBe(200);
    expect(got.body.baby.feedingTypes).toEqual(["pumped", "breast"]);

    const sync = await request("GET", "/api/sync", { token: session.token });
    expect(sync.body.baby.feedingTypes).toEqual(["pumped", "breast"]);
  });

  it.each([
    ["no X-Lull-App-Version header", {}],
    ["X-Lull-App-Version: 1.0.2", { "X-Lull-App-Version": "1.0.2" }],
    ["malformed X-Lull-App-Version header", { "X-Lull-App-Version": "not-a-version" }],
  ])(
    "preserves stored 'pumped' when legacy PATCH /api/baby omits it (%s)",
    async (_label, headers) => {
      const session = await ctx.signIn();

      const seed = await request("PATCH", "/api/baby", {
        token: session.token,
        headers: { "X-Lull-App-Version": "1.1" },
        body: { feedingTypes: ["breast", "pumped"] },
      });
      expect(seed.status).toBe(200);
      expect(seed.body.baby.feedingTypes).toEqual(["breast", "pumped"]);

      const legacyPatch = await request("PATCH", "/api/baby", {
        token: session.token,
        headers,
        body: { feedingTypes: ["breast", "formula"] },
      });
      expect(legacyPatch.status).toBe(200);
      expect(legacyPatch.body.baby.feedingTypes).toEqual(["breast", "formula", "pumped"]);

      const got = await request("GET", "/api/baby", { token: session.token });
      expect(got.body.baby.feedingTypes).toEqual(["breast", "formula", "pumped"]);
    },
  );

  it("leaves feedingTypes untouched when omitted and keeps 'pumped' when legacy client includes it", async () => {
    const session = await ctx.signIn();

    const seed = await request("PATCH", "/api/baby", {
      token: session.token,
      headers: { "X-Lull-App-Version": "1.1" },
      body: { feedingTypes: ["pumped"] },
    });
    expect(seed.status).toBe(200);

    const nameOnly = await request("PATCH", "/api/baby", {
      token: session.token,
      body: { name: "Milo" },
    });
    expect(nameOnly.status).toBe(200);
    expect(nameOnly.body.baby.feedingTypes).toEqual(["pumped"]);

    const legacyWithPumped = await request("PATCH", "/api/baby", {
      token: session.token,
      headers: { "X-Lull-App-Version": "1.0.2" },
      body: { feedingTypes: ["pumped", "formula"] },
    });
    expect(legacyWithPumped.status).toBe(200);
    expect(legacyWithPumped.body.baby.feedingTypes).toEqual(["pumped", "formula"]);
  });

  it.each(["1.1", "1.1 (2612220900)"])(
    "allows X-Lull-App-Version %s on PATCH /api/baby to remove 'pumped'",
    async (version) => {
      const session = await ctx.signIn();

      const seed = await request("PATCH", "/api/baby", {
        token: session.token,
        headers: { "X-Lull-App-Version": version },
        body: { feedingTypes: ["breast", "pumped"] },
      });
      expect(seed.status).toBe(200);

      const removed = await request("PATCH", "/api/baby", {
        token: session.token,
        headers: { "X-Lull-App-Version": version },
        body: { feedingTypes: ["formula"] },
      });
      expect(removed.status).toBe(200);
      expect(removed.body.baby.feedingTypes).toEqual(["formula"]);

      const got = await request("GET", "/api/baby", { token: session.token });
      expect(got.body.baby.feedingTypes).toEqual(["formula"]);
    },
  );
});
