import { randomUUID } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
import path from "node:path";

import { PGlite } from "@electric-sql/pglite";
import { describe, expect, it } from "vitest";

import { MIGRATIONS_FOLDER, request, setupApi } from "../harness";

describe("baby colorIndex", () => {
  const ctx = setupApi();

  it("assigns lowest unused index (0-7), never shifts on delete, and exposes colorIndex across baby DTOs", async () => {
    const familyA = await ctx.signIn("sub-a");
    const familyB = await ctx.signIn("sub-b");

    // Sign-in baby gets colorIndex 0 in auth, sync, and GET /api/babies.
    expect(familyA.baby.colorIndex).toBe(0);
    expect(familyB.baby.colorIndex).toBe(0);

    const syncA = await request("GET", "/api/sync", { token: familyA.token });
    expect(syncA.status).toBe(200);
    expect(syncA.body.baby.colorIndex).toBe(0);

    // Adding babies 2..4 assigns 1, 2, 3.
    await ctx.advance(1_000);
    const b1 = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { name: "Mia", pronoun: "she" },
    });
    expect(b1.status).toBe(201);
    expect(b1.body.baby.colorIndex).toBe(1);

    await ctx.advance(1_000);
    const b2 = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { name: "Leo", pronoun: "he" },
    });
    expect(b2.status).toBe(201);
    expect(b2.body.baby.colorIndex).toBe(2);

    await ctx.advance(1_000);
    const b3 = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { name: "Nora", pronoun: "she" },
    });
    expect(b3.status).toBe(201);
    expect(b3.body.baby.colorIndex).toBe(3);

    // Editing a baby keeps its colorIndex unchanged; client cannot set colorIndex.
    const edited = await request("PATCH", `/api/babies/${b2.body.baby.id}`, {
      token: familyA.token,
      body: { name: "Leonard" },
    });
    expect(edited.status).toBe(200);
    expect(edited.body.baby.colorIndex).toBe(2);

    const badPatch = await request("PATCH", `/api/babies/${b2.body.baby.id}`, {
      token: familyA.token,
      body: { name: "Leonard", colorIndex: 5 },
    });
    expect(badPatch.status).toBe(400);

    const badCreate = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { name: "Invalid", colorIndex: 6 },
    });
    expect(badCreate.status).toBe(400);

    // Removing baby 1 (Mia) does NOT shift Leo (2) or Nora (3).
    const delMia = await request("DELETE", `/api/babies/${b1.body.baby.id}`, {
      token: familyA.token,
    });
    expect(delMia.status).toBe(204);

    const afterDelMia = await request("GET", "/api/babies", { token: familyA.token });
    expect(afterDelMia.status).toBe(200);
    expect(
      afterDelMia.body.babies.map((b: { id: string; colorIndex: number }) => ({
        id: b.id,
        colorIndex: b.colorIndex,
      })),
    ).toEqual([
      { id: familyA.baby.id, colorIndex: 0 },
      { id: b2.body.baby.id, colorIndex: 2 },
      { id: b3.body.baby.id, colorIndex: 3 },
    ]);

    // Adding a new baby reuses the lowest unused slot (1).
    await ctx.advance(1_000);
    const reuseId = randomUUID();
    const reused = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { id: reuseId, name: "Sam" },
    });
    expect(reused.status).toBe(201);
    expect(reused.body.baby.colorIndex).toBe(1);

    // Idempotent retry returns the same colorIndex without consuming another slot.
    const retry = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { id: reuseId, name: "Sam" },
    });
    expect(retry.status).toBe(200);
    expect(retry.body.baby.colorIndex).toBe(1);

    // Deleting the oldest baby (colorIndex 0) leaves others untouched and next baby gets 0.
    const delOldest = await request("DELETE", `/api/babies/${familyA.baby.id}`, {
      token: familyA.token,
    });
    expect(delOldest.status).toBe(204);

    const afterDelOldest = await request("GET", "/api/babies", { token: familyA.token });
    expect(
      afterDelOldest.body.babies.map((b: { colorIndex: number }) => b.colorIndex),
    ).toEqual([2, 3, 1]);

    const takesZero = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { name: "Zoe" },
    });
    expect(takesZero.status).toBe(201);
    expect(takesZero.body.baby.colorIndex).toBe(0);

    // Full at 4 babies -> indices are 0..3 with no duplicates, and a 5th is refused.
    const full = await request("GET", "/api/babies", { token: familyA.token });
    expect(
      full.body.babies
        .map((b: { colorIndex: number }) => b.colorIndex)
        .sort((a: number, b: number) => a - b),
    ).toEqual([0, 1, 2, 3]);

    const fifth = await request("POST", "/api/babies", {
      token: familyA.token,
      body: { name: "Extra 0" },
    });
    expect(fifth.status).toBe(409);
    expect(fifth.body.error.code).toBe("baby_limit");

    // Family B's palette is independent of Family A.
    const famBSecond = await request("POST", "/api/babies", {
      token: familyB.token,
      body: { name: "Eli" },
    });
    expect(famBSecond.status).toBe(201);
    expect(famBSecond.body.baby.colorIndex).toBe(1);
  });

  it("backfills existing babies by creation order in the migration and enforces 0..7 uniqueness", async () => {
    const files = readdirSync(MIGRATIONS_FOLDER)
      .filter((name) => name.endsWith(".sql"))
      .sort();
    const colorFile = files.find((name) => name.includes("color_index"));
    expect(colorFile, "expected a baby color_index migration in drizzle/").toBeDefined();

    const colorIdx = files.indexOf(colorFile!);
    const priorFiles = files.slice(0, colorIdx);

    const client = new PGlite();
    try {
      for (const file of priorFiles) {
        const sqlText = readFileSync(path.join(MIGRATIONS_FOLDER, file), "utf8");
        for (const stmt of sqlText.split("--> statement-breakpoint")) {
          if (stmt.trim()) await client.exec(stmt);
        }
      }

      const famA = "00000000-0000-4000-8000-0000000000a1";
      const famB = "00000000-0000-4000-8000-0000000000b1";
      await client.exec(`
        INSERT INTO family (id) VALUES ('${famA}'), ('${famB}');
        INSERT INTO baby (id, family_id, name, created_at) VALUES
          ('00000000-0000-4000-8000-000000000003', '${famA}', 'Third',  '2026-12-01T12:00:00Z'),
          ('00000000-0000-4000-8000-000000000001', '${famA}', 'First',  '2026-12-01T10:00:00Z'),
          ('00000000-0000-4000-8000-000000000002', '${famA}', 'Second', '2026-12-01T10:00:00Z'),
          ('00000000-0000-4000-8000-000000000012', '${famB}', 'B2',     '2026-12-02T11:00:00Z'),
          ('00000000-0000-4000-8000-000000000011', '${famB}', 'B1',     '2026-12-02T09:00:00Z');
      `);

      const migrationSql = readFileSync(path.join(MIGRATIONS_FOLDER, colorFile!), "utf8");
      for (const stmt of migrationSql.split("--> statement-breakpoint")) {
        if (stmt.trim()) await client.exec(stmt);
      }

      const rows = await client.query<{ family_id: string; name: string; color_index: number }>(`
        SELECT family_id, name, color_index
        FROM baby
        ORDER BY family_id ASC, created_at ASC, id ASC
      `);
      expect(rows.rows).toEqual([
        { family_id: famA, name: "First", color_index: 0 },
        { family_id: famA, name: "Second", color_index: 1 },
        { family_id: famA, name: "Third", color_index: 2 },
        { family_id: famB, name: "B1", color_index: 0 },
        { family_id: famB, name: "B2", color_index: 1 },
      ]);

      // DB check constraint rejects out-of-range values and unique index rejects duplicates per family.
      await expect(
        client.exec(
          `INSERT INTO baby (family_id, name, color_index) VALUES ('${famA}', 'BadHigh', 8)`,
        ),
      ).rejects.toThrow();
      await expect(
        client.exec(
          `INSERT INTO baby (family_id, name, color_index) VALUES ('${famA}', 'BadLow', -1)`,
        ),
      ).rejects.toThrow();
      await expect(
        client.exec(
          `INSERT INTO baby (family_id, name, color_index) VALUES ('${famA}', 'Dup', 0)`,
        ),
      ).rejects.toThrow();
    } finally {
      await client.close();
    }
  });
});
