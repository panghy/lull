import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

import { afterEach, describe, expect, it, vi } from "vitest";

import type { Db } from "@/lib/db/client";
import { setDepsForTests, type Deps } from "@/lib/deps";
import { createTestDb, MIGRATIONS_FOLDER } from "@/test/harness";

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

    it("says outdated when the database is missing a migration the code needs", async () => {
      // Every migration but the last, as after a deploy whose migration step was skipped.
      const behind = path.join(mkdtempSync(path.join(tmpdir(), "lull-migrations-")), "drizzle");
      cpSync(MIGRATIONS_FOLDER, behind, { recursive: true });
      const journalFile = path.join(behind, "meta", "_journal.json");
      const journal = JSON.parse(readFileSync(journalFile, "utf8")) as { entries: unknown[] };
      expect(journal.entries.length).toBeGreaterThan(1);
      journal.entries.pop();
      writeFileSync(journalFile, JSON.stringify(journal));
      const testDb = await createTestDb(behind);
      useDb(testDb.db);

      const res = await GET();

      expect(res.status).toBe(200);
      expect(await res.json()).toMatchObject({ ok: true, db: "outdated" });
      await testDb.close();
      rmSync(path.dirname(behind), { recursive: true, force: true });
    }, 60_000);

    it("says error when the database was never migrated", async () => {
      vi.spyOn(console, "error").mockImplementation(() => {});
      const empty = path.join(mkdtempSync(path.join(tmpdir(), "lull-migrations-")), "drizzle");
      mkdirSync(path.join(empty, "meta"), { recursive: true });
      writeFileSync(
        path.join(empty, "meta", "_journal.json"),
        JSON.stringify({ version: "7", dialect: "postgresql", entries: [] }),
      );
      const testDb = await createTestDb(empty);
      useDb(testDb.db);

      expect(await (await GET()).json()).toMatchObject({ ok: true, db: "error" });
      await testDb.close();
      rmSync(path.dirname(empty), { recursive: true, force: true });
    }, 60_000);

    it("says error, and stays up, when the database fails", async () => {
      vi.spyOn(console, "error").mockImplementation(() => {});
      useDb({ execute: () => Promise.reject(new Error("connection refused")) } as unknown as Db);

      const res = await GET();

      expect(res.status).toBe(200);
      expect(await res.json()).toMatchObject({ ok: true, db: "error" });
    });
  });

  describe("push", () => {
    const db = { execute: () => Promise.resolve({ rows: [{ applied: 99 }] }) } as unknown as Db;
    const push = { qstash: {}, apns: {}, publicBaseUrl: "https://lull.test" };
    const useDeps = (deps: object) =>
      setDepsForTests({ db, now: () => new Date(), ...deps } as Deps);

    it("says ok when QStash, the APNs key and the public URL are all set", async () => {
      useDeps(push);

      expect(await (await GET()).json()).toMatchObject({ ok: true, push: "ok" });
    });

    it.each(["qstash", "apns", "publicBaseUrl"] as const)(
      "says unconfigured without %s: the server then sends no nudges",
      async (missing) => {
        useDeps({ ...push, [missing]: undefined });

        expect(await (await GET()).json()).toMatchObject({ ok: true, push: "unconfigured" });
      },
    );
  });
});
