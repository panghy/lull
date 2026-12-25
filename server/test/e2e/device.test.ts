import { asc, eq, sql } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { signIn, updateDevice } from "@/lib/account";
import type { Db, Tx } from "@/lib/db/client";
import { device } from "@/lib/db/schema";
import { resetRateLimitsForTests } from "@/lib/rate-limit";

import { request, setupApi } from "../harness";

const APNS_A = "0123456789abcdef".repeat(4);
const APNS_B = "fedcba9876543210".repeat(4);
const START_A = "a0b1c2d3e4f50617".repeat(4);
const START_B = "71605f4e3d2c1b0a".repeat(4);

interface RecordedStatement {
  sql: string;
  params: unknown[];
}

function recordTransactionSql(db: Db): { db: Db; statements: RecordedStatement[] } {
  const statements: RecordedStatement[] = [];
  const wrapped = new Proxy(db, {
    get(target, prop, receiver) {
      if (prop === "transaction") {
        return <T>(
          fn: (tx: Tx) => Promise<T>,
          config?: Parameters<Db["transaction"]>[1],
        ): Promise<T> =>
          target.transaction(async (tx) => {
            const session = (
              tx as unknown as {
                session: {
                  prepareQuery: (
                    query: { sql: string; params: unknown[] },
                    ...rest: unknown[]
                  ) => unknown;
                };
              }
            ).session;
            const origPrepare = session.prepareQuery.bind(session);
            session.prepareQuery = (query, ...rest) => {
              statements.push({ sql: query.sql, params: [...query.params] });
              return origPrepare(query, ...rest);
            };
            return fn(tx);
          }, config);
      }
      const value = Reflect.get(target, prop, receiver);
      return typeof value === "function" ? value.bind(target) : value;
    },
  });
  return { db: wrapped, statements };
}

function assertTwoPhaseCanonicalLockOrder(
  statements: RecordedStatement[],
  expectedAdvisoryKeys: string[],
  expectedRowLockColumns: string[] = [],
) {
  const advisoryLocks = statements
    .map((statement, index) => ({ statement, index }))
    .filter(({ statement }) => /pg_advisory_xact_lock\s*\(/i.test(statement.sql));

  const deviceRowLocks = statements
    .map((statement, index) => ({ statement, index }))
    .filter(
      ({ statement }) =>
        /from\s+"device"/i.test(statement.sql) && /\bfor\s+update\b/i.test(statement.sql),
    );

  const deviceWrites = statements
    .map((statement, index) => ({ statement, index }))
    .filter(({ statement }) => /^\s*(update|insert\s+into)\s+"device"/i.test(statement.sql));

  expect(advisoryLocks.map(({ statement }) => statement.params[0])).toEqual(expectedAdvisoryKeys);
  expect(deviceRowLocks.length).toBeGreaterThanOrEqual(1);
  const firstRowLockIndex = deviceRowLocks[0]!.index;
  for (const lock of advisoryLocks) {
    expect(lock.index).toBeLessThan(firstRowLockIndex);
  }
  expect(deviceRowLocks).toHaveLength(1);
  const rowLockSql = deviceRowLocks[0]!.statement.sql.toLowerCase();
  expect(rowLockSql).toContain('order by "device"."id" asc');
  for (const column of expectedRowLockColumns) {
    expect(rowLockSql).toContain(`"device"."${column}"`);
  }

  expect(deviceWrites.length).toBeGreaterThan(0);
  for (const write of deviceWrites) {
    expect(write.index).toBeGreaterThan(firstRowLockIndex);
  }
}

describe("PATCH /api/device", () => {
  const ctx = setupApi();

  it("registers the APNs token and the app's tool manifest for this device", async () => {
    const session = await ctx.signIn();

    const res = await request("PATCH", "/api/device", {
      token: session.token,
      body: {
        apnsToken: APNS_A,
        apnsEnvironment: "sandbox",
        appBuild: "1.0 (43)",
        toolManifest: ["update_plan@1", "show_decision@1"],
      },
    });

    expect(res.status).toBe(200);
    expect(res.body).toEqual({
      device: {
        id: session.device.id,
        platform: "iphone",
        appBuild: "1.0 (43)",
        toolManifest: ["update_plan@1", "show_decision@1"],
        apnsToken: APNS_A,
        apnsEnvironment: "sandbox",
      },
    });
    const [row] = await ctx.db.select().from(device);
    expect(row).toMatchObject({ apnsToken: APNS_A, apnsEnvironment: "sandbox" });
  });

  it("changes only the fields that are sent, and null clears the APNs token", async () => {
    const session = await ctx.signIn("apple-sub-1", {
      device: { appBuild: "1.0 (42)", apnsToken: APNS_A, toolManifest: ["reply@1"] },
    });

    const build = await request("PATCH", "/api/device", {
      token: session.token,
      body: { appBuild: "1.0 (43)" },
    });
    expect(build.body.device).toMatchObject({
      appBuild: "1.0 (43)",
      apnsToken: APNS_A,
      toolManifest: ["reply@1"],
    });

    const cleared = await request("PATCH", "/api/device", {
      token: session.token,
      body: { apnsToken: null },
    });
    expect(cleared.body.device).toMatchObject({ appBuild: "1.0 (43)", apnsToken: null });
  });

  it("stores the APNs token in lower case", async () => {
    const session = await ctx.signIn();

    const res = await request("PATCH", "/api/device", {
      token: session.token,
      body: { apnsToken: APNS_A.toUpperCase() },
    });

    expect(res.body.device.apnsToken).toBe(APNS_A);
  });

  it("moves an APNs token to the device that registered it last", async () => {
    // The same app install signed in again: the old device row must stop getting pushes.
    const old = await ctx.signIn("apple-sub-1", { device: { apnsToken: APNS_A } });
    const fresh = await ctx.signIn("apple-sub-1");

    const res = await request("PATCH", "/api/device", {
      token: fresh.token,
      body: { apnsToken: APNS_A },
    });

    expect(res.status).toBe(200);
    const rows = await ctx.db.select().from(device).orderBy(asc(device.createdAt), asc(device.id));
    expect(rows.find((r) => r.id === old.device.id)!.apnsToken).toBeNull();
    expect(rows.find((r) => r.id === fresh.device.id)!.apnsToken).toBe(APNS_A);
  });

  it("moves an APNs token at sign-in too", async () => {
    const old = await ctx.signIn("apple-sub-1", { device: { apnsToken: APNS_A } });
    const fresh = await ctx.signIn("apple-sub-2", { device: { apnsToken: APNS_A } });

    const rows = await ctx.db.select().from(device);
    expect(rows.find((r) => r.id === old.device.id)!.apnsToken).toBeNull();
    expect(rows.find((r) => r.id === fresh.device.id)!.apnsToken).toBe(APNS_A);
  });

  it("lets one device keep an APNs token when several register it at once", async () => {
    // Runs truly at once on Postgres (CI). The in-process database runs them in turn.
    const sessions = [];
    for (let i = 0; i < 8; i += 1) sessions.push(await ctx.signIn(`sub-${i}`));

    const results = await Promise.all(
      sessions.map((s) =>
        request("PATCH", "/api/device", { token: s.token, body: { apnsToken: APNS_A } }),
      ),
    );

    expect(results.map((r) => r.status)).toEqual(Array(8).fill(200));
    const holders = (await ctx.db.select().from(device)).filter((r) => r.apnsToken === APNS_A);
    expect(holders).toHaveLength(1);
  });

  it("lets one device keep an APNs token when several sign in with it at once", async () => {
    const results = await Promise.all(
      Array.from({ length: 8 }, async (_, i) => {
        const identityToken = await ctx.apple.token({ sub: `sub-${i % 2}` });
        return request("POST", "/api/auth/apple", {
          body: { identityToken, device: { apnsToken: APNS_A } },
        });
      }),
    );

    expect(results.map((r) => r.status)).toEqual(Array(8).fill(200));
    const rows = await ctx.db.select().from(device);
    expect(rows).toHaveLength(8);
    expect(rows.filter((r) => r.apnsToken === APNS_A)).toHaveLength(1);
  });

  describe("locking (shows on Postgres; the in-process database runs requests in turn)", () => {
    const ROUNDS = 25;

    it("never fails when two devices register each other's APNs token at once", async () => {
      // Each request clears the token on the other device's row and writes its own row. Without
      // a fixed order for those two row locks, the requests can wait on each other for ever;
      // Postgres then stops one of them, and that one answered 500.
      const a = await ctx.signIn("sub-a", { device: { apnsToken: APNS_A } });
      const b = await ctx.signIn("sub-b", { device: { apnsToken: APNS_B } });

      for (let round = 0; round < ROUNDS; round += 1) {
        const [forA, forB] = round % 2 === 0 ? [APNS_B, APNS_A] : [APNS_A, APNS_B];
        const results = await Promise.all([
          request("PATCH", "/api/device", { token: a.token, body: { apnsToken: forA } }),
          request("PATCH", "/api/device", { token: b.token, body: { apnsToken: forB } }),
        ]);

        expect(
          results.map((r) => r.status),
          `round ${round}`,
        ).toEqual([200, 200]);
        const rows = await ctx.db.select().from(device);
        expect(rows.find((r) => r.id === a.device.id)!.apnsToken, `round ${round}`).toBe(forA);
        expect(rows.find((r) => r.id === b.device.id)!.apnsToken, `round ${round}`).toBe(forB);
      }
    }, 120_000);

    it("never fails when the account is deleted while one device takes over another's token", async () => {
      // Delete account removes the member's device rows one after the other. The other request
      // clears the token on one of those rows and then writes its own row. Whichever order the
      // rows come in, the two requests must take turns.
      for (let round = 0; round < ROUNDS; round += 1) {
        resetRateLimitsForTests();
        const older = await ctx.signIn("sub-a");
        const newer = await ctx.signIn("sub-a");
        const [holder, taker] = round % 2 === 0 ? [newer, older] : [older, newer];
        await request("PATCH", "/api/device", { token: holder.token, body: { apnsToken: APNS_A } });

        const [removed, registered] = await Promise.all([
          request("DELETE", "/api/account", { token: holder.token }),
          request("PATCH", "/api/device", { token: taker.token, body: { apnsToken: APNS_A } }),
        ]);

        expect(removed.status, `round ${round}`).toBe(204);
        // 200 when it ran before the delete, 401 when the account was already gone.
        expect([200, 401], `round ${round}`).toContain(registered.status);
        expect(await ctx.db.select().from(device), `round ${round}`).toEqual([]);
      }
    }, 120_000);

    // Needs two database sessions at once, which the in-process database does not have.
    it.skipIf(!process.env.TEST_DATABASE_URL)(
      "makes delete account wait for a device update of the same member that is under way",
      async () => {
        // The interleaving that used to deadlock, held in place by a row lock taken here.
        // The device update locks device rows by id and is made to wait on its first one.
        // Without the fix, delete account meanwhile removes the member and locks the device
        // rows oldest first: it gets the other row and then waits on the same one. Once the
        // row is free, the update takes it and each waits for the other. With the fix, the
        // update holds a lock on the member row, so the delete never reaches the device rows.
        const waiting = async () => {
          const result = await ctx.db.execute(sql`
            SELECT count(*)::int AS n FROM pg_stat_activity
            WHERE datname = current_database() AND wait_event_type = 'Lock'
          `);
          return (result as unknown as { rows: { n: number }[] }).rows[0]!.n;
        };
        const until = async (count: number) => {
          for (let i = 0; i < 200 && (await waiting()) < count; i += 1) {
            await new Promise((resolve) => setTimeout(resolve, 25));
          }
          expect(await waiting()).toBe(count);
        };

        // Delete account reaches the device rows oldest first. The update locks them by id.
        // The two orders differ when the older row has the greater id.
        let holder = await ctx.signIn("sub-a", { device: { apnsToken: APNS_A } });
        let taker = await ctx.signIn("sub-a");
        for (let i = 0; i < 40 && holder.device.id < taker.device.id; i += 1) {
          await request("DELETE", "/api/account", { token: holder.token });
          holder = await ctx.signIn("sub-a", { device: { apnsToken: APNS_A } });
          taker = await ctx.signIn("sub-a");
        }
        expect(holder.device.id > taker.device.id).toBe(true);

        let update!: Promise<{ status: number }>;
        let removal!: Promise<{ status: number }>;
        await ctx.db.transaction(async (tx) => {
          await tx.select().from(device).where(eq(device.id, taker.device.id)).for("update");
          update = request("PATCH", "/api/device", {
            token: taker.token,
            body: { apnsToken: APNS_A },
          });
          await until(1);
          removal = request("DELETE", "/api/account", { token: holder.token });
          await until(2);
        });

        expect((await update).status).toBe(200);
        expect((await removal).status).toBe(204);
        expect(await ctx.db.select().from(device)).toEqual([]);
      },
      60_000,
    );

    it("acquires all advisory locks in canonical code-point order before locking device rows in updateDevice", async () => {
      const signed = await ctx.signIn("sub-lock-order");
      const session = {
        deviceId: signed.device.id,
        memberId: signed.member.id,
        familyId: signed.family.id,
        role: "owner" as const,
        platform: "iphone" as const,
      };

      // Both tokens in standard hex order: APNS_A ('0'...) < 'la_start:' + START_A ('l'...)
      const both = recordTransactionSql(ctx.db);
      await updateDevice(both.db, session, {
        apnsToken: APNS_A,
        liveActivityStartToken: START_A,
      });
      assertTwoPhaseCanonicalLockOrder(
        both.statements,
        [APNS_A, `la_start:${START_A}`],
        ["apns_token", "live_activity_start_token", "id"],
      );

      // Reverse code-point order ('la_start:' + START_B < 'z'...) proves canonical sorting,
      // not merely hardcoded apnsToken-before-liveActivityStartToken ordering.
      const reversedKey = "z".repeat(64);
      const reversed = recordTransactionSql(ctx.db);
      await updateDevice(reversed.db, session, {
        apnsToken: reversedKey,
        liveActivityStartToken: START_B,
      });
      assertTwoPhaseCanonicalLockOrder(
        reversed.statements,
        [`la_start:${START_B}`, reversedKey],
        ["apns_token", "live_activity_start_token", "id"],
      );

      // Single-token updates preserve their exact advisory lock namespaces (including null-clear + set).
      const apnsOnly = recordTransactionSql(ctx.db);
      await updateDevice(apnsOnly.db, session, { apnsToken: APNS_B, liveActivityStartToken: null });
      assertTwoPhaseCanonicalLockOrder(apnsOnly.statements, [APNS_B], ["apns_token", "id"]);

      const startOnly = recordTransactionSql(ctx.db);
      await updateDevice(startOnly.db, session, { apnsToken: null, liveActivityStartToken: START_A });
      assertTwoPhaseCanonicalLockOrder(
        startOnly.statements,
        [`la_start:${START_A}`],
        ["live_activity_start_token", "id"],
      );
    });

    it("acquires all advisory locks in canonical code-point order before locking device rows in signIn", async () => {
      const now = new Date("2026-12-08T12:00:00.000Z");

      const both = recordTransactionSql(ctx.db);
      await signIn(
        both.db,
        "sub-signin-lock-order",
        { device: { apnsToken: APNS_A, liveActivityStartToken: START_A } },
        now,
      );
      assertTwoPhaseCanonicalLockOrder(
        both.statements,
        [APNS_A, `la_start:${START_A}`],
        ["apns_token", "live_activity_start_token"],
      );

      const reversedKey = "z".repeat(64);
      const reversed = recordTransactionSql(ctx.db);
      await signIn(
        reversed.db,
        "sub-signin-lock-order-2",
        { device: { apnsToken: reversedKey, liveActivityStartToken: START_B } },
        now,
      );
      assertTwoPhaseCanonicalLockOrder(
        reversed.statements,
        [`la_start:${START_B}`, reversedKey],
        ["apns_token", "live_activity_start_token"],
      );
    });

    it("takes over apnsToken and liveActivityStartToken from two distinct prior holders without disturbing their other tokens", async () => {
      const holderApns = await ctx.signIn("sub-split-1", {
        device: { apnsToken: APNS_A, liveActivityStartToken: START_B },
      });
      const holderStart = await ctx.signIn("sub-split-2", {
        device: { apnsToken: APNS_B, liveActivityStartToken: START_A },
      });
      const taker = await ctx.signIn("sub-split-3");

      const res = await request("PATCH", "/api/device", {
        token: taker.token,
        body: { apnsToken: APNS_A, liveActivityStartToken: START_A },
      });
      expect(res.status).toBe(200);

      const rows = await ctx.db.select().from(device);
      expect(rows.find((r) => r.id === holderApns.device.id)).toMatchObject({
        apnsToken: null,
        liveActivityStartToken: START_B,
      });
      expect(rows.find((r) => r.id === holderStart.device.id)).toMatchObject({
        apnsToken: APNS_B,
        liveActivityStartToken: null,
      });
      expect(rows.find((r) => r.id === taker.device.id)).toMatchObject({
        apnsToken: APNS_A,
        liveActivityStartToken: START_A,
      });
    });

    it("never deadlocks when concurrent PATCH /api/device calls register apnsToken + liveActivityStartToken alongside liveActivityStartToken alone on the same device", async () => {
      // Cold-launch race: one request registers both APNs + ActivityKit push-to-start tokens
      // while a concurrent request on the same device registers only liveActivityStartToken.
      const signed = await ctx.signIn("sub-cold-launch");

      for (let round = 0; round < ROUNDS; round += 1) {
        const apns = round % 2 === 0 ? APNS_A : APNS_B;
        const start = round % 2 === 0 ? START_A : START_B;
        const results = await Promise.all([
          request("PATCH", "/api/device", {
            token: signed.token,
            body: { apnsToken: apns, liveActivityStartToken: start },
          }),
          request("PATCH", "/api/device", {
            token: signed.token,
            body: { liveActivityStartToken: start },
          }),
        ]);

        expect(
          results.map((r) => r.status),
          `round ${round}`,
        ).toEqual([200, 200]);
        const [row] = await ctx.db.select().from(device).where(eq(device.id, signed.device.id));
        expect(row!.apnsToken, `round ${round}`).toBe(apns);
        expect(row!.liveActivityStartToken, `round ${round}`).toBe(start);
      }
    }, 120_000);

    it("never deadlocks on cross-device multi-token takeover and swap across PATCH /api/device and signIn", async () => {
      const a = await ctx.signIn("sub-multi-a", {
        device: { apnsToken: APNS_A, liveActivityStartToken: START_B },
      });
      const b = await ctx.signIn("sub-multi-b", {
        device: { apnsToken: APNS_B, liveActivityStartToken: START_A },
      });

      for (let round = 0; round < ROUNDS; round += 1) {
        const [apnsForA, startForA, apnsForB, startForB] =
          round % 2 === 0
            ? [APNS_B, START_A, APNS_A, START_B]
            : [APNS_A, START_B, APNS_B, START_A];
        const results = await Promise.all([
          request("PATCH", "/api/device", {
            token: a.token,
            body: { apnsToken: apnsForA, liveActivityStartToken: startForA },
          }),
          request("PATCH", "/api/device", {
            token: b.token,
            body: { apnsToken: apnsForB, liveActivityStartToken: startForB },
          }),
        ]);

        expect(
          results.map((r) => r.status),
          `round ${round}`,
        ).toEqual([200, 200]);
        const rows = await ctx.db.select().from(device);
        const rowA = rows.find((r) => r.id === a.device.id)!;
        const rowB = rows.find((r) => r.id === b.device.id)!;
        expect(rowA.apnsToken, `round ${round}`).toBe(apnsForA);
        expect(rowA.liveActivityStartToken, `round ${round}`).toBe(startForA);
        expect(rowB.apnsToken, `round ${round}`).toBe(apnsForB);
        expect(rowB.liveActivityStartToken, `round ${round}`).toBe(startForB);
      }

      // Concurrent signIn with both tokens racing against PATCH /api/device claiming the same tokens.
      const identityToken = await ctx.apple.token({ sub: "sub-multi-c" });
      const [signInRes, patchRes] = await Promise.all([
        request("POST", "/api/auth/apple", {
          body: {
            identityToken,
            device: { apnsToken: APNS_A, liveActivityStartToken: START_A },
          },
        }),
        request("PATCH", "/api/device", {
          token: a.token,
          body: { apnsToken: APNS_A, liveActivityStartToken: START_A },
        }),
      ]);
      expect([signInRes.status, patchRes.status]).toEqual([200, 200]);
      const allDevices = await ctx.db.select().from(device);
      expect(allDevices.filter((r) => r.apnsToken === APNS_A)).toHaveLength(1);
      expect(allDevices.filter((r) => r.liveActivityStartToken === START_A)).toHaveLength(1);
    }, 120_000);

    // Needs multiple Postgres connections; verifies the exact ABBA hold-and-wait hazard is gone.
    it.skipIf(!process.env.TEST_DATABASE_URL)(
      "does not hold a device row lock while waiting for the liveActivityStartToken advisory lock",
      async () => {
        const waiting = async () => {
          const result = await ctx.db.execute(sql`
            SELECT count(*)::int AS n FROM pg_stat_activity
            WHERE datname = current_database() AND wait_event_type = 'Lock'
          `);
          return (result as unknown as { rows: { n: number }[] }).rows[0]!.n;
        };
        const until = async (count: number) => {
          for (let i = 0; i < 200 && (await waiting()) < count; i += 1) {
            await new Promise((resolve) => setTimeout(resolve, 25));
          }
          expect(await waiting()).toBe(count);
        };

        const signed = await ctx.signIn("sub-pg-abba");
        let patch!: Promise<{ status: number }>;

        await ctx.db.transaction(async (tx) => {
          // Hold the second advisory lock (`la_start:...`) so PATCH blocks in Phase 1.
          await tx.execute(
            sql`SELECT pg_advisory_xact_lock(hashtextextended(${`la_start:${START_A}`}, 0))`,
          );
          patch = request("PATCH", "/api/device", {
            token: signed.token,
            body: { apnsToken: APNS_A, liveActivityStartToken: START_A },
          });
          await until(1);

          // If PATCH already locked the caller's device row before acquiring la_start,
          // FOR UPDATE NOWAIT here throws 55P03 (the exact ABBA hold-and-wait condition).
          const locked = await tx.execute(
            sql`SELECT id FROM "device" WHERE id = ${signed.device.id} FOR UPDATE NOWAIT`,
          );
          expect((locked as unknown as { rows: { id: string }[] }).rows).toHaveLength(1);
        });

        expect((await patch).status).toBe(200);
        const [row] = await ctx.db.select().from(device).where(eq(device.id, signed.device.id));
        expect(row!.apnsToken).toBe(APNS_A);
        expect(row!.liveActivityStartToken).toBe(START_A);
      },
      60_000,
    );
  });

  it("does not touch another device", async () => {
    const a = await ctx.signIn("sub-a", { device: { apnsToken: APNS_A } });
    const b = await ctx.signIn("sub-b");

    await request("PATCH", "/api/device", { token: b.token, body: { apnsToken: APNS_B } });

    const rows = await ctx.db.select().from(device);
    expect(rows.find((r) => r.id === a.device.id)!.apnsToken).toBe(APNS_A);
    expect(rows.find((r) => r.id === b.device.id)!.apnsToken).toBe(APNS_B);
  });

  it.each([
    ["an APNs token that is not hex", { apnsToken: "not-a-token" }],
    ["an APNs token that is too short", { apnsToken: "abcd" }],
    ["an unknown APNs environment", { apnsEnvironment: "staging" }],
    ["an unknown platform", { platform: "android" }],
    ["a tool manifest that is not a list of names", { toolManifest: [1, 2] }],
    ["a tool manifest that is too long", { toolManifest: Array(300).fill("tool@1") }],
    ["a tool name Postgres cannot store", { toolManifest: ["update\u0000plan@1"] }],
    ["an unknown field", { tokenHash: "abc" }],
    ["no fields", {}],
  ])("answers 400 for %s and changes nothing", async (_name, body) => {
    const session = await ctx.signIn("apple-sub-1", { device: { apnsToken: APNS_A } });

    const res = await request("PATCH", "/api/device", { token: session.token, body });

    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe("invalid_request");
    const [row] = await ctx.db.select().from(device);
    expect(row).toMatchObject({ apnsToken: APNS_A, platform: "iphone" });
  });
});
