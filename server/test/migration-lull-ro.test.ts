/**
 * Every migration that adds columns must say whether the read-only ops role `lull_ro` may read
 * them: either a guarded column-level GRANT SELECT to lull_ro (the 0025/0026/0028 style) or a
 * `-- lull_ro: no (<reason>)` line. Migrations up to 0028 predate the rule.
 */
import { readdirSync, readFileSync } from "node:fs";
import path from "node:path";

import { describe, expect, it } from "vitest";

const DIR = path.resolve(import.meta.dirname, "../drizzle");
const RULE_FROM = 29;

function lullRoDecisionMissing(sql: string): boolean {
  if (!/\bADD\s+COLUMN\b/i.test(sql) && !/\bCREATE\s+TABLE\b/i.test(sql)) return false;
  const grants = /GRANT\s+SELECT\s*\([^)]*\)\s+ON\s+[\w."]+\s+TO\s+lull_ro/i.test(sql);
  const declined = /^--\s*lull_ro:\s*no\b/im.test(sql);
  return !grants && !declined;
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
  });

  it(`every migration from ${String(RULE_FROM).padStart(4, "0")} on that adds columns states a lull_ro decision`, () => {
    const missing = readdirSync(DIR)
      .filter((f) => /^\d{4}_.*\.sql$/.test(f) && Number(f.slice(0, 4)) >= RULE_FROM)
      .filter((f) => lullRoDecisionMissing(readFileSync(path.join(DIR, f), "utf8")));
    expect(missing).toEqual([]);
  });
});
