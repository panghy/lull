import { existsSync, readFileSync } from "node:fs";
import path from "node:path";

import { sql } from "drizzle-orm";
import { generateDrizzleJson, generateMigration } from "drizzle-kit/api";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import * as schema from "@/lib/db/schema";

import {
  createTestDb,
  GLOBAL_TABLES,
  listTables,
  MIGRATIONS_FOLDER,
  rowsOf,
  type TestDb,
} from "./harness";

describe("migrations", () => {
  it("are in step with lib/db/schema.ts", async () => {
    // Fails when the schema file changed and `pnpm db:generate` was not run (or its output
    // was not committed): production would then run without the new tables or columns.
    const meta = path.join(MIGRATIONS_FOLDER, "meta");
    const journal = JSON.parse(readFileSync(path.join(meta, "_journal.json"), "utf8")) as {
      entries: { tag: string }[];
    };
    const latest = journal.entries.at(-1)!.tag.slice(0, 4);
    const snapshot = JSON.parse(readFileSync(path.join(meta, `${latest}_snapshot.json`), "utf8"));

    const pending = await generateMigration(snapshot, generateDrizzleJson(schema, snapshot.id));

    expect(pending, "run `pnpm db:generate` and commit the new migration").toEqual([]);
  });

  it("are listed in the order they were made, each later than the one before", () => {
    // Drizzle applies a migration only when its time in the journal is later than the last
    // one it applied. A migration from a branch that was made before the newest migration on
    // main, and merged after it, would be skipped without an error, and production would
    // miss its tables or columns. After a rebase, delete your migration, its snapshot and
    // its journal entry, and run `pnpm db:generate` again.
    const journal = JSON.parse(
      readFileSync(path.join(MIGRATIONS_FOLDER, "meta", "_journal.json"), "utf8"),
    ) as { entries: { idx: number; when: number; tag: string }[] };

    expect(journal.entries.length).toBeGreaterThan(0);
    journal.entries.forEach((entry, position) => {
      expect(entry.idx, entry.tag).toBe(position);
      expect(entry.tag.slice(0, 4), entry.tag).toBe(String(position).padStart(4, "0"));
      expect(existsSync(path.join(MIGRATIONS_FOLDER, `${entry.tag}.sql`)), entry.tag).toBe(true);
      if (position > 0) {
        expect(
          entry.when,
          `${entry.tag} must be later than the migration before it`,
        ).toBeGreaterThan(journal.entries[position - 1]!.when);
      }
    });
  });
});

describe("database schema", () => {
  let testDb: TestDb;

  beforeAll(async () => {
    testDb = await createTestDb();
  }, 60_000);

  afterAll(async () => {
    await testDb.close();
  });

  it("has the tables of the data model (spec 5.5 + monetization billing), without Attachment", async () => {
    expect(await listTables(testDb.db)).toEqual([
      "apple_notification_log",
      "baby",
      "chat_message",
      "device",
      "entitlement_override",
      "event",
      "family",
      "family_subscription",
      "import_job",
      "invite",
      "live_activity_job",
      "live_activity_token",
      "llm_call",
      "member",
      "model_price",
      "nudge",
      "plan",
      "planner_state",
      "product_event",
      "profile_fact",
      "question",
    ]);
  });

  it("removes every family-owned row when the family row is deleted", async () => {
    // Guards delete account for tables added later: a new table must either reach `family`
    // through ON DELETE CASCADE foreign keys or be listed in GLOBAL_TABLES (harness.ts).
    const result = await testDb.db.execute(sql`
      SELECT child.relname AS child, parent.relname AS parent, con.confdeltype AS on_delete
      FROM pg_constraint con
      JOIN pg_class child ON child.oid = con.conrelid
      JOIN pg_class parent ON parent.oid = con.confrelid
      JOIN pg_namespace ns ON ns.oid = child.relnamespace
      WHERE con.contype = 'f' AND ns.nspname = 'public'
    `);
    const cascades = rowsOf<{ child: string; parent: string; on_delete: string }>(result).filter(
      (fk) => fk.on_delete === "c",
    );

    const reached = new Set(["family"]);
    let grew = true;
    while (grew) {
      grew = false;
      for (const fk of cascades) {
        if (reached.has(fk.parent) && !reached.has(fk.child)) {
          reached.add(fk.child);
          grew = true;
        }
      }
    }

    const orphans = (await listTables(testDb.db)).filter(
      (table) => !reached.has(table) && !GLOBAL_TABLES.includes(table),
    );
    expect(orphans).toEqual([]);
  });

  it("allows one Apple account to be one member only", async () => {
    const insert = (id: string) =>
      testDb.db.execute(sql`
        WITH f AS (INSERT INTO family (id) VALUES (${id}) RETURNING id)
        INSERT INTO member (family_id, apple_sub) SELECT id, 'same-sub' FROM f
      `);

    await insert("00000000-0000-4000-8000-000000000001");
    await expect(insert("00000000-0000-4000-8000-000000000002")).rejects.toThrow();
  });

  it("keeps family_subscription ownership proof when family or member is deleted (ON DELETE SET NULL)", async () => {
    const famId = "00000000-0000-4000-8000-000000000010";
    const memberId = "00000000-0000-4000-8000-000000000011";
    await testDb.db.execute(sql`INSERT INTO family (id) VALUES (${famId})`);
    await testDb.db.execute(sql`
      INSERT INTO member (id, family_id, apple_sub) VALUES (${memberId}, ${famId}, 'payer-sub-del')
    `);
    await testDb.db.execute(sql`
      INSERT INTO family_subscription (
        original_transaction_id, family_id, subscriber_member_id, subscriber_apple_sub,
        product_id, tier, status, environment
      ) VALUES (
        'orig-tx-del-1', ${famId}, ${memberId}, 'payer-sub-del',
        'baby.lull.sub.standard.monthly', 'standard', 'active', 'production'
      )
    `);

    await testDb.db.execute(sql`DELETE FROM family WHERE id = ${famId}`);

    const remaining = rowsOf<{
      family_id: string | null;
      subscriber_member_id: string | null;
      subscriber_apple_sub: string | null;
    }>(
      await testDb.db.execute(sql`
        SELECT family_id, subscriber_member_id, subscriber_apple_sub
        FROM family_subscription WHERE original_transaction_id = 'orig-tx-del-1'
      `),
    );
    expect(remaining).toEqual([
      {
        family_id: null,
        subscriber_member_id: null,
        subscriber_apple_sub: "payer-sub-del",
      },
    ]);
  });

  it("enforces unique original_transaction_id on family_subscription and defaults llm_call.billing_mode to byok", async () => {
    const famId = "00000000-0000-4000-8000-000000000020";
    await testDb.db.execute(sql`INSERT INTO family (id) VALUES (${famId})`);
    await testDb.db.execute(sql`
      INSERT INTO family_subscription (
        original_transaction_id, family_id, product_id, tier, status, environment
      ) VALUES (
        'orig-tx-uniq-1', ${famId}, 'baby.lull.sub.byok.monthly', 'byok', 'trial', 'sandbox'
      )
    `);
    await expect(
      testDb.db.execute(sql`
        INSERT INTO family_subscription (
          original_transaction_id, family_id, product_id, tier, status, environment
        ) VALUES (
          'orig-tx-uniq-1', ${famId}, 'baby.lull.sub.pro.monthly', 'pro', 'active', 'sandbox'
        )
      `),
    ).rejects.toThrow();

    await testDb.db.execute(sql`
      INSERT INTO llm_call (family_id, purpose, model) VALUES (${famId}, 'plan', 'test/model')
    `);
    const rows = rowsOf<{ billing_mode: string }>(
      await testDb.db.execute(sql`SELECT billing_mode FROM llm_call WHERE family_id = ${famId}`),
    );
    expect(rows).toEqual([{ billing_mode: "byok" }]);
  });

  it("migration 0025 defaults family.volume_unit to ml, enforces CHECK ('ml','oz'), and guards lull_ro column-level SELECT grant", async () => {
    const famDefault = "00000000-0000-4000-8000-000000000030";
    const famOz = "00000000-0000-4000-8000-000000000031";
    const famBad = "00000000-0000-4000-8000-000000000032";

    await testDb.db.execute(sql`INSERT INTO family (id) VALUES (${famDefault})`);
    await testDb.db.execute(sql`INSERT INTO family (id, volume_unit) VALUES (${famOz}, 'oz')`);

    const rows = rowsOf<{ id: string; volume_unit: string }>(
      await testDb.db.execute(
        sql`SELECT id, volume_unit FROM family WHERE id IN (${famDefault}, ${famOz}) ORDER BY id`,
      ),
    );
    expect(rows).toEqual([
      { id: famDefault, volume_unit: "ml" },
      { id: famOz, volume_unit: "oz" },
    ]);

    await expect(
      testDb.db.execute(sql`INSERT INTO family (id, volume_unit) VALUES (${famBad}, 'cups')`),
    ).rejects.toThrow();
    await expect(
      testDb.db.execute(sql`UPDATE family SET volume_unit = 'fl_oz' WHERE id = ${famDefault}`),
    ).rejects.toThrow();

    // Verify 0025_family_volume_unit.sql applies safely both when `lull_ro` does NOT exist
    // (the main testDb above) and when `lull_ro` DOES exist, granting ONLY `volume_unit`
    // and never `openrouter_key_encrypted`.
    const { PGlite } = await import("@electric-sql/pglite");
    const { drizzle } = await import("drizzle-orm/pglite");
    const { migrate } = await import("drizzle-orm/pglite/migrator");

    const roClient = new PGlite();
    try {
      const roDb = drizzle(roClient, { schema });
      await roDb.execute(sql`CREATE ROLE lull_ro`);
      await migrate(roDb, { migrationsFolder: MIGRATIONS_FOLDER });

      const privs = rowsOf<{ can_volume_unit: boolean; can_key: boolean }>(
        await roDb.execute(sql`
          SELECT
            has_column_privilege('lull_ro', 'public.family', 'volume_unit', 'SELECT') AS can_volume_unit,
            has_column_privilege('lull_ro', 'public.family', 'openrouter_key_encrypted', 'SELECT') AS can_key
        `),
      );
      expect(privs).toEqual([{ can_volume_unit: true, can_key: false }]);
    } finally {
      await roClient.close();
    }
  });

  it("migration 0026 grants lull_ro SELECT on device.watch_key but never token_hash or apns_token", async () => {
    const { PGlite } = await import("@electric-sql/pglite");
    const { drizzle } = await import("drizzle-orm/pglite");
    const { migrate } = await import("drizzle-orm/pglite/migrator");

    const roClient = new PGlite();
    try {
      const roDb = drizzle(roClient, { schema });
      await roDb.execute(sql`CREATE ROLE lull_ro`);
      await migrate(roDb, { migrationsFolder: MIGRATIONS_FOLDER });
      const privs = rowsOf<{ can_key: boolean; can_hash: boolean; can_apns: boolean }>(
        await roDb.execute(sql`
          SELECT
            has_column_privilege('lull_ro', 'public.device', 'watch_key', 'SELECT') AS can_key,
            has_column_privilege('lull_ro', 'public.device', 'token_hash', 'SELECT') AS can_hash,
            has_column_privilege('lull_ro', 'public.device', 'apns_token', 'SELECT') AS can_apns
        `),
      );
      expect(privs).toEqual([{ can_key: true, can_hash: false, can_apns: false }]);
    } finally {
      await roClient.close();
    }
  });
  it("migration 0028 grants lull_ro SELECT on llm_call turn_id, step and retry_reason but never an LLM token-count column (no secrets are on llm_call)", async () => {
    const { PGlite } = await import("@electric-sql/pglite");
    const { drizzle } = await import("drizzle-orm/pglite");
    const { migrate } = await import("drizzle-orm/pglite/migrator");

    const roClient = new PGlite();
    try {
      const roDb = drizzle(roClient, { schema });
      await roDb.execute(sql`CREATE ROLE lull_ro`);
      await migrate(roDb, { migrationsFolder: MIGRATIONS_FOLDER });
      const privs = rowsOf<Record<string, boolean>>(
        await roDb.execute(sql`
          SELECT
            has_column_privilege('lull_ro', 'public.llm_call', 'turn_id', 'SELECT') AS turn_id,
            has_column_privilege('lull_ro', 'public.llm_call', 'step', 'SELECT') AS step,
            has_column_privilege('lull_ro', 'public.llm_call', 'retry_reason', 'SELECT') AS retry_reason,
            has_column_privilege('lull_ro', 'public.llm_call', 'prompt_tokens', 'SELECT') AS prompt_tokens,
            has_column_privilege('lull_ro', 'public.llm_call', 'completion_tokens', 'SELECT') AS completion_tokens,
            has_column_privilege('lull_ro', 'public.llm_call', 'reasoning_tokens', 'SELECT') AS reasoning_tokens,
            has_column_privilege('lull_ro', 'public.llm_call', 'cached_tokens', 'SELECT') AS cached_tokens,
            has_column_privilege('lull_ro', 'public.llm_call', 'cache_write_tokens', 'SELECT') AS cache_write_tokens,
            has_table_privilege('lull_ro', 'public.llm_call', 'SELECT') AS whole_table,
            has_table_privilege('lull_ro', 'public.llm_call', 'INSERT, UPDATE, DELETE') AS writes
        `),
      );
      expect(privs).toEqual([
        {
          turn_id: true,
          step: true,
          retry_reason: true,
          prompt_tokens: false,
          completion_tokens: false,
          reasoning_tokens: false,
          cached_tokens: false,
          cache_write_tokens: false,
          whole_table: false,
          writes: false,
        },
      ]);
    } finally {
      await roClient.close();
    }
  });

  it("migration 0028 applies when lull_ro does not exist", async () => {
    const { PGlite } = await import("@electric-sql/pglite");
    const { drizzle } = await import("drizzle-orm/pglite");
    const { migrate } = await import("drizzle-orm/pglite/migrator");

    const client = new PGlite();
    try {
      const db = drizzle(client, { schema });
      await expect(migrate(db, { migrationsFolder: MIGRATIONS_FOLDER })).resolves.toBeUndefined();
      const roles = rowsOf<{ n: number }>(
        await db.execute(sql`SELECT count(*)::int AS n FROM pg_roles WHERE rolname = 'lull_ro'`),
      );
      expect(roles).toEqual([{ n: 0 }]);
    } finally {
      await client.close();
    }
  });

  it("feed prep migration defaults member columns, enforces lead_min CHECK, cascades nudge.member_id, and guards lull_ro grants", async () => {
    const famId = "00000000-0000-4000-8000-000000000040";
    const babyId = "00000000-0000-4000-8000-000000000041";
    const memberA = "00000000-0000-4000-8000-000000000042";
    const memberB = "00000000-0000-4000-8000-000000000043";
    const memberBad = "00000000-0000-4000-8000-000000000044";

    await testDb.db.execute(sql`INSERT INTO family (id) VALUES (${famId})`);
    await testDb.db.execute(sql`INSERT INTO baby (id, family_id) VALUES (${babyId}, ${famId})`);
    await testDb.db.execute(sql`
      INSERT INTO member (id, family_id, apple_sub) VALUES (${memberA}, ${famId}, 'prep-sub-a')
    `);
    await testDb.db.execute(sql`
      INSERT INTO member (id, family_id, apple_sub, feed_prep_enabled, feed_prep_lead_min)
      VALUES (${memberB}, ${famId}, 'prep-sub-b', true, 30)
    `);

    const memberRows = rowsOf<{
      id: string;
      feed_prep_enabled: boolean | null;
      feed_prep_lead_min: number;
    }>(
      await testDb.db.execute(sql`
        SELECT id, feed_prep_enabled, feed_prep_lead_min
        FROM member
        WHERE id IN (${memberA}, ${memberB})
        ORDER BY id
      `),
    );
    expect(memberRows).toEqual([
      { id: memberA, feed_prep_enabled: null, feed_prep_lead_min: 15 },
      { id: memberB, feed_prep_enabled: true, feed_prep_lead_min: 30 },
    ]);

    // Allowed lead times succeed; disallowed values fail CHECK on INSERT and UPDATE.
    for (const valid of [5, 10, 15, 20, 30, 45]) {
      await testDb.db.execute(sql`
        UPDATE member SET feed_prep_lead_min = ${valid} WHERE id = ${memberA}
      `);
    }
    for (const invalid of [-5, 0, 12, 60]) {
      await expect(
        testDb.db.execute(sql`
          INSERT INTO member (id, family_id, feed_prep_lead_min)
          VALUES (${memberBad}, ${famId}, ${invalid})
        `),
      ).rejects.toThrow();
      await expect(
        testDb.db.execute(sql`
          UPDATE member SET feed_prep_lead_min = ${invalid} WHERE id = ${memberA}
        `),
      ).rejects.toThrow();
    }

    // ON DELETE CASCADE on nudge.member_id deletes only memberA's nudges, preserving
    // family-wide (member_id IS NULL) and memberB's nudges.
    const fireAt = new Date("2026-12-08T15:00:00.000Z");
    await testDb.db.execute(sql`
      INSERT INTO nudge (baby_id, member_id, fire_at, kind, text, status)
      VALUES
        (${babyId}, NULL, ${fireAt}, 'must_put_down', 'family-wide', 'pending'),
        (${babyId}, ${memberA}, ${fireAt}, 'feed_prep', 'member-a', 'pending'),
        (${babyId}, ${memberB}, ${fireAt}, 'feed_prep', 'member-b', 'pending')
    `);

    await testDb.db.execute(sql`DELETE FROM member WHERE id = ${memberA}`);

    const remainingNudges = rowsOf<{ member_id: string | null; text: string }>(
      await testDb.db.execute(sql`
        SELECT member_id, text FROM nudge WHERE baby_id = ${babyId} ORDER BY text
      `),
    );
    expect(remainingNudges).toEqual([
      { member_id: null, text: "family-wide" },
      { member_id: memberB, text: "member-b" },
    ]);

    // Guarded lull_ro column-level SELECT grants when lull_ro exists (never secrets, never writes).
    const { PGlite } = await import("@electric-sql/pglite");
    const { drizzle } = await import("drizzle-orm/pglite");
    const { migrate } = await import("drizzle-orm/pglite/migrator");

    const roClient = new PGlite();
    try {
      const roDb = drizzle(roClient, { schema });
      await roDb.execute(sql`CREATE ROLE lull_ro`);
      await migrate(roDb, { migrationsFolder: MIGRATIONS_FOLDER });

      const privs = rowsOf<Record<string, boolean>>(
        await roDb.execute(sql`
          SELECT
            has_column_privilege('lull_ro', 'public.member', 'feed_prep_enabled', 'SELECT') AS member_enabled,
            has_column_privilege('lull_ro', 'public.member', 'feed_prep_lead_min', 'SELECT') AS member_lead,
            has_column_privilege('lull_ro', 'public.member', 'apple_refresh_token_encrypted', 'SELECT') AS member_secret,
            has_table_privilege('lull_ro', 'public.member', 'SELECT') AS member_whole_table,
            has_table_privilege('lull_ro', 'public.member', 'INSERT, UPDATE, DELETE') AS member_writes,
            has_column_privilege('lull_ro', 'public.nudge', 'member_id', 'SELECT') AS nudge_member_id,
            has_table_privilege('lull_ro', 'public.nudge', 'SELECT') AS nudge_whole_table,
            has_table_privilege('lull_ro', 'public.nudge', 'INSERT, UPDATE, DELETE') AS nudge_writes
        `),
      );
      expect(privs).toEqual([
        {
          member_enabled: true,
          member_lead: true,
          member_secret: false,
          member_whole_table: false,
          member_writes: false,
          nudge_member_id: true,
          nudge_whole_table: false,
          nudge_writes: false,
        },
      ]);
    } finally {
      await roClient.close();
    }

    // Also verifies migration applies cleanly when lull_ro does NOT exist.
    const noRoClient = new PGlite();
    try {
      const noRoDb = drizzle(noRoClient, { schema });
      await expect(migrate(noRoDb, { migrationsFolder: MIGRATIONS_FOLDER })).resolves.toBeUndefined();
    } finally {
      await noRoClient.close();
    }
  });
});
