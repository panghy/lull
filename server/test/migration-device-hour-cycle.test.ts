/**
 * LUL-93: migration 0029 adds one nullable column, `device.hour_cycle`, and nothing else. A
 * device row that was there before reads NULL (12-hour pushes, as before) and is otherwise
 * unchanged; the rollback (`DROP COLUMN`) gives the table back as it was.
 */
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

import { sql } from "drizzle-orm";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { createTestDb, MIGRATIONS_FOLDER, rowsOf, type TestDb } from "./harness";

const TAG = "0029_device_hour_cycle";
const FILE = path.join(MIGRATIONS_FOLDER, `${TAG}.sql`);
/** The rollback in the PR body. */
const ROLLBACK = `ALTER TABLE "device" DROP COLUMN "hour_cycle";`;

const statements = () =>
  readFileSync(FILE, "utf8")
    .split("--> statement-breakpoint")
    .map((statement) => statement.trim())
    .filter(Boolean);

describe("migration 0029: device.hour_cycle", () => {
  let folder: string;
  let testDb: TestDb;

  /** The database as it is before 0029: every earlier migration, and one device row. */
  beforeAll(async () => {
    folder = mkdtempSync(path.join(tmpdir(), "lull-0029-"));
    mkdirSync(path.join(folder, "meta"));
    const journal = JSON.parse(
      readFileSync(path.join(MIGRATIONS_FOLDER, "meta", "_journal.json"), "utf8"),
    ) as { entries: { idx: number; tag: string }[] };
    const earlier = journal.entries.filter((entry) => entry.idx < 29);
    expect(earlier).toHaveLength(29);
    for (const entry of earlier) {
      cpSync(path.join(MIGRATIONS_FOLDER, `${entry.tag}.sql`), path.join(folder, `${entry.tag}.sql`));
    }
    writeFileSync(
      path.join(folder, "meta", "_journal.json"),
      JSON.stringify({ ...journal, entries: earlier }),
    );
    testDb = await createTestDb(folder);
    await testDb.db.execute(sql`
      WITH f AS (INSERT INTO family (id) VALUES ('00000000-0000-4000-8000-000000000093') RETURNING id),
           m AS (INSERT INTO member (family_id, apple_sub) SELECT id, 'sub-0029' FROM f RETURNING id)
      INSERT INTO device (member_id, token_hash, apns_token, app_build)
      SELECT id, 'hash-0029', 'apns-0029', '1.4 (40)' FROM m
    `);
  }, 60_000);

  afterAll(async () => {
    await testDb?.close();
    rmSync(folder, { recursive: true, force: true });
  });

  const columns = async () =>
    rowsOf<{ column_name: string; data_type: string; is_nullable: string; column_default: string | null }>(
      await testDb.db.execute(sql`
        SELECT column_name, data_type, is_nullable, column_default
        FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'device'
        ORDER BY ordinal_position
      `),
    );
  const deviceRows = async () =>
    rowsOf<{ row: Record<string, unknown> }>(
      await testDb.db.execute(sql`SELECT to_jsonb(device) AS row FROM device`),
    ).map(({ row }) => row);

  it("is one ADD COLUMN, nullable with no default, plus the guarded lull_ro grant", () => {
    expect(statements()).toEqual([
      `ALTER TABLE "device" ADD COLUMN "hour_cycle" text;`,
      `DO $$ BEGIN IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lull_ro') THEN GRANT SELECT (hour_cycle) ON public.device TO lull_ro; END IF; END $$;`,
    ]);
  });

  it("adds the column, leaves the existing row as it was, and rolls back cleanly", async () => {
    const columnsBefore = await columns();
    const rowsBefore = await deviceRows();
    expect(columnsBefore.map((column) => column.column_name)).not.toContain("hour_cycle");
    expect(rowsBefore).toHaveLength(1);

    for (const statement of statements()) await testDb.db.execute(sql.raw(statement));

    // One new column at the end: nullable text with no default. Every other column is as before.
    const columnsAfter = await columns();
    expect(columnsAfter.slice(0, -1)).toEqual(columnsBefore);
    expect(columnsAfter.at(-1)).toEqual({
      column_name: "hour_cycle",
      data_type: "text",
      is_nullable: "YES",
      column_default: null,
    });
    // The existing row: NULL in the new column (no backfill), nothing else changed.
    expect(await deviceRows()).toEqual([{ ...rowsBefore[0], hour_cycle: null }]);

    // The rollback from the PR body gives the table back as it was.
    await testDb.db.execute(sql.raw(ROLLBACK));
    expect(await columns()).toEqual(columnsBefore);
    expect(await deviceRows()).toEqual(rowsBefore);
  });
});
