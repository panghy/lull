import { readFileSync } from "node:fs";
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
});

describe("database schema", () => {
  let testDb: TestDb;

  beforeAll(async () => {
    testDb = await createTestDb();
  }, 60_000);

  afterAll(async () => {
    await testDb.close();
  });

  it("has the tables of the data model (spec 5.5), without Invite and Attachment", async () => {
    expect(await listTables(testDb.db)).toEqual([
      "baby",
      "chat_message",
      "device",
      "event",
      "family",
      "import_job",
      "llm_call",
      "member",
      "model_price",
      "nudge",
      "plan",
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
});
