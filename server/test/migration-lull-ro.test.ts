/**
 * Every migration that adds columns must say whether the read-only ops role `lull_ro` may read
 * them: either a guarded column-level GRANT SELECT to lull_ro (the 0025/0026/0028 style) or a
 * `-- lull_ro: no (<reason>)` line. The decision covers the whole file, so a migration that
 * touches several tables should grant or decline for each. Migrations up to 0028 predate the rule.
 */
import { readdirSync, readFileSync } from "node:fs";
import path from "node:path";

import { describe, expect, it } from "vitest";

const DIR = path.resolve(import.meta.dirname, "../drizzle");
const RULE_FROM = 29;

/** SQL with its "--" comment lines removed, so a commented-out GRANT does not count. */
function withoutComments(sql: string): string {
  return sql
    .split("\n")
    .filter((line) => !line.trim().startsWith("--"))
    .join("\n");
}

function lullRoDecisionMissing(sql: string): boolean {
  if (!/\bADD\s+COLUMN\b/i.test(sql) && !/\bCREATE\s+TABLE\b/i.test(sql)) return false;
  const code = withoutComments(sql);
  const grants = /GRANT\s+SELECT\s*\([^)]*\)\s+ON\s+[\w."]+\s+TO\s+[^;]*\blull_ro\b/i.test(code);
  const declined = /^--\s*lull_ro:\s*no\b/im.test(sql);
  return !grants && !declined;
}

/** Secret material lull_ro must never read, in any migration. watch_key (0026) is a pairing id, not a secret. */
const SECRET_COLUMN = /^(token_hash|apns_token|push_token|live_activity_start_token|.*_encrypted|.*_secret|.*password.*)$/i;

function secretColumnsGrantedToLullRo(sql: string): string[] {
  const found: string[] = [];
  const code = withoutComments(sql);
  for (const match of code.matchAll(/GRANT\s+SELECT\s*\(([^)]*)\)\s+ON\s+[\w."]+\s+TO\s+[^;]*\blull_ro\b/gi)) {
    for (const column of match[1]!.split(",").map((c) => c.trim().replaceAll('"', ""))) {
      if (SECRET_COLUMN.test(column)) found.push(column);
    }
  }
  if (/GRANT\s+SELECT\s+ON\s+(TABLE\s+)?[\w."]+\s+TO\s+[^;]*\blull_ro\b/i.test(code)) found.push("(whole table)");
  return found;
}

describe("lull_ro decision on new columns", () => {
  it("flags a migration that adds a column without a decision, and accepts either form", () => {
    expect(lullRoDecisionMissing(`ALTER TABLE "x" ADD COLUMN "y" text;`)).toBe(true);
    expect(lullRoDecisionMissing(`CREATE TABLE "x" ("id" uuid);`)).toBe(true);
    expect(
      lullRoDecisionMissing(
        `ALTER TABLE "x" ADD COLUMN "y" text;--> statement-breakpoint\nDO $$ BEGIN IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lull_ro') THEN GRANT SELECT (y) ON public.x TO lull_ro; END IF; END $$;`,
      ),
    ).toBe(false);
    expect(
      lullRoDecisionMissing(`-- lull_ro: no (secret material)\nALTER TABLE "x" ADD COLUMN "k" text;`),
    ).toBe(false);
    expect(lullRoDecisionMissing(`CREATE INDEX "i" ON "x" ("y");`)).toBe(false);
    expect(lullRoDecisionMissing(`ALTER TABLE "x" ADD COLUMN "y" text;\nGRANT SELECT (y) ON public.x TO lull_ro_admin;`)).toBe(true);
    expect(lullRoDecisionMissing(`ALTER TABLE "x" ADD COLUMN "y" text;\n-- GRANT SELECT (y) ON public.x TO lull_ro;`)).toBe(true);
    expect(lullRoDecisionMissing(`ALTER TABLE "x" ADD COLUMN "y" text;\nGRANT SELECT (y) ON public.x TO app, lull_ro;`)).toBe(false);
  });

  it(`every migration from ${String(RULE_FROM).padStart(4, "0")} on that adds columns states a lull_ro decision`, () => {
    const missing = readdirSync(DIR)
      .filter((f) => /^\d{4}_.*\.sql$/.test(f) && Number(f.slice(0, 4)) >= RULE_FROM)
      .filter((f) => lullRoDecisionMissing(readFileSync(path.join(DIR, f), "utf8")));
    expect(missing).toEqual([]);
  });

  it("never grants lull_ro a secret column or a whole table, in any migration", () => {
    expect(
      secretColumnsGrantedToLullRo(
        `DO $$ BEGIN IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lull_ro') THEN GRANT SELECT (id, token_hash) ON public.device TO lull_ro; END IF; END $$;`,
      ),
    ).toEqual(["token_hash"]);
    expect(secretColumnsGrantedToLullRo(`GRANT SELECT (openrouter_key_encrypted) ON public.family TO lull_ro;`)).toEqual([
      "openrouter_key_encrypted",
    ]);
    expect(secretColumnsGrantedToLullRo(`GRANT SELECT ON public.device TO lull_ro;`)).toEqual(["(whole table)"]);
    expect(secretColumnsGrantedToLullRo(`GRANT SELECT (watch_key) ON public.device TO lull_ro;`)).toEqual([]);

    const offending = readdirSync(DIR)
      .filter((f) => /^\d{4}_.*\.sql$/.test(f))
      .flatMap((f) =>
        secretColumnsGrantedToLullRo(readFileSync(path.join(DIR, f), "utf8")).map((c) => `${f}: ${c}`),
      );
    expect(offending).toEqual([]);
  });
});
