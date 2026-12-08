import { afterEach, describe, expect, it, vi } from "vitest";

import type { Db } from "@/lib/db/client";
import { setDepsForTests, type Deps } from "@/lib/deps";
import { createTestDb } from "@/test/harness";

import { GET } from "./route";

function useDb(db: Db) {
  setDepsForTests({ db, now: () => new Date() } as Deps);
}

describe("GET /api/health", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
    setDepsForTests(undefined);
  });

  it("returns ok with the service name", async () => {
    const res = await GET();

    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ ok: true, service: "lull-server" });
  });

  it("reports the deployed commit so a deploy can be matched to a push", async () => {
    vi.stubEnv("VERCEL_GIT_COMMIT_SHA", "abc1234");

    expect(await (await GET()).json()).toMatchObject({ commit: "abc1234" });
  });

  it("reports a null commit outside Vercel", async () => {
    vi.stubEnv("VERCEL_GIT_COMMIT_SHA", "");

    expect(await (await GET()).json()).toMatchObject({ commit: null });
  });

  it("is never cached", async () => {
    expect((await GET()).headers.get("cache-control")).toBe("no-store");
  });

  describe("database", () => {
    it("says unconfigured when there is no DATABASE_URL", async () => {
      vi.stubEnv("DATABASE_URL", "");

      expect(await (await GET()).json()).toMatchObject({ ok: true, db: "unconfigured" });
    });

    it("says ok when the database answers and has the schema", async () => {
      const testDb = await createTestDb();
      useDb(testDb.db);

      expect(await (await GET()).json()).toMatchObject({ ok: true, db: "ok" });
      await testDb.close();
    }, 60_000);

    it("says error, and stays up, when the database fails", async () => {
      vi.spyOn(console, "error").mockImplementation(() => {});
      useDb({ execute: () => Promise.reject(new Error("connection refused")) } as unknown as Db);

      const res = await GET();

      expect(res.status).toBe(200);
      expect(await res.json()).toMatchObject({ ok: true, db: "error" });
    });
  });
});
