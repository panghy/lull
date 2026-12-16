import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

import { afterEach, describe, expect, it, vi } from "vitest";

import { createAppleStoreKitVerifier } from "@/lib/billing/apple-verifier";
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
    it("says unconfigured with HTTP 200 when there is no DATABASE_URL", async () => {
      vi.stubEnv("DATABASE_URL", "");

      const res = await GET();
      expect(res.status).toBe(200);
      expect(await res.json()).toMatchObject({ ok: true, db: "unconfigured", billing: "ok" });
    });

    it("says ok with HTTP 200 when the database answers and has the schema", async () => {
      const testDb = await createTestDb();
      useDb(testDb.db);

      const res = await GET();
      expect(res.status).toBe(200);
      expect(await res.json()).toMatchObject({ ok: true, db: "ok", billing: "ok" });
      await testDb.close();
    }, 60_000);

    it("returns HTTP 503 and ok: false when the database is missing a migration the code needs", async () => {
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

      expect(res.status).toBe(503);
      expect(await res.json()).toMatchObject({ ok: false, db: "outdated" });
      await testDb.close();
      rmSync(path.dirname(behind), { recursive: true, force: true });
    }, 60_000);

    it("returns HTTP 503 and ok: false when the database was never migrated", async () => {
      vi.spyOn(console, "error").mockImplementation(() => {});
      const empty = path.join(mkdtempSync(path.join(tmpdir(), "lull-migrations-")), "drizzle");
      mkdirSync(path.join(empty, "meta"), { recursive: true });
      writeFileSync(
        path.join(empty, "meta", "_journal.json"),
        JSON.stringify({ version: "7", dialect: "postgresql", entries: [] }),
      );
      const testDb = await createTestDb(empty);
      useDb(testDb.db);

      const res = await GET();

      expect(res.status).toBe(503);
      expect(await res.json()).toMatchObject({ ok: false, db: "error" });
      await testDb.close();
      rmSync(path.dirname(empty), { recursive: true, force: true });
    }, 60_000);

    it("returns HTTP 503 and ok: false when the database fails", async () => {
      vi.spyOn(console, "error").mockImplementation(() => {});
      useDb({ execute: () => Promise.reject(new Error("connection refused")) } as unknown as Db);

      const res = await GET();

      expect(res.status).toBe(503);
      expect(await res.json()).toMatchObject({ ok: false, db: "error" });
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

  describe("billing", () => {
    const db = { execute: () => Promise.resolve({ rows: [{ applied: 99 }] }) } as unknown as Db;

    it("reports ok when Production StoreKit verification is active (including with AASA APPLE_APP_ID set)", async () => {
      vi.stubEnv("APPLE_APP_STORE_ID", "");
      vi.stubEnv("APPLE_APP_ID", "6947A73B2N.baby.lull.app");
      useDb(db);

      const res = await GET();
      const body = (await res.json()) as Record<string, unknown>;

      expect(res.status).toBe(200);
      expect(body).toMatchObject({ ok: true, db: "ok", billing: "ok" });
      expect(Object.keys(body).sort()).toEqual([
        "billing",
        "commit",
        "db",
        "ok",
        "push",
        "service",
      ]);
    });

    it("reports sandbox_only when the StoreKit verifier has no Production verifier", async () => {
      setDepsForTests({
        db,
        now: () => new Date(),
        storeKit: createAppleStoreKitVerifier({ enableOnlineChecks: false }),
      } as Deps);

      const res = await GET();
      expect(res.status).toBe(200);
      expect(await res.json()).toMatchObject({ ok: true, db: "ok", billing: "sandbox_only" });
    });
  });
});
