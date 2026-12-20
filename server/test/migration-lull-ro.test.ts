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
  const grants = /GRANT\s+SELECT\s*\([^)]*\)\s+ON\s+(?:TABLE\s+)?[\w."]+\s+TO\s+[^;]*\blull_ro\b/i.test(code);
  const declined = /^--\s*lull_ro:\s*no\b/im.test(sql);
  return !grants && !declined;
}

/**
 * Secret material lull_ro must never read, in any migration. Any *_token column counts (the LLM
 * *_tokens counts end in "s" and don't match). watch_key (0026) is a pairing id, not a secret.
 */
const SECRET_COLUMN = /^(token_hash|.*_token|.*_encrypted|.*_secret|.*password.*)$/i;
/** The house guard around a lull_ro grant (0025, 0026, 0028). */
const GUARD =
  /^\s*DO\s+\$\$\s+BEGIN\s+IF\s+EXISTS\s*\(\s*SELECT\s+1\s+FROM\s+pg_roles\s+WHERE\s+rolname\s*=\s*'lull_ro'\s*\)\s+THEN\s+/i;
/** The only grant shape allowed for lull_ro: column-level SELECT on one table, to lull_ro alone. */
const ALLOWED_GRANT = /^GRANT\s+SELECT\s*\(([^)]*)\)\s+ON\s+(?:TABLE\s+)?[\w."]+\s+TO\s+"?lull_ro"?\s*$/i;

/**
 * Fails closed: every statement that grants anything to lull_ro (or changes default privileges
 * for it) must be the allowed column-level shape, and no granted column may be secret material.
 */
function lullRoGrantProblems(sql: string): string[] {
  const problems: string[] = [];
  const statements = withoutComments(sql).split(/;|--> statement-breakpoint/);
  for (const raw of statements) {
    const statement = raw.replace(GUARD, "").trim();
    const touchesRole = /(^|[^\w])"?lull_ro"?(?!\w)/i.test(statement.replace(/'lull_ro'/gi, ""));
    if (!touchesRole || !/\bGRANT\b|\bDEFAULT\s+PRIVILEGES\b/i.test(statement)) continue;
    const match = ALLOWED_GRANT.exec(statement);
    if (!match) {
      problems.push(`disallowed grant shape: ${statement.replace(/\s+/g, " ").slice(0, 80)}`);
      continue;
    }
    for (const column of match[1]!.split(",").map((c) => c.trim().replaceAll('"', ""))) {
      if (SECRET_COLUMN.test(column)) problems.push(column);
    }
  }
  return problems;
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
    expect(lullRoDecisionMissing(`ALTER TABLE "x" ADD COLUMN "y" text;\nGRANT SELECT (y) ON TABLE public.x TO lull_ro;`)).toBe(false);
  });

  it(`every migration from ${String(RULE_FROM).padStart(4, "0")} on that adds columns states a lull_ro decision`, () => {
    const missing = readdirSync(DIR)
      .filter((f) => /^\d{4}_.*\.sql$/.test(f) && Number(f.slice(0, 4)) >= RULE_FROM)
      .filter((f) => lullRoDecisionMissing(readFileSync(path.join(DIR, f), "utf8")));
    expect(missing).toEqual([]);
  });

  it("never grants lull_ro a secret column or anything but column-level SELECT, in any migration", () => {
    const guarded = (grant: string) =>
      `DO $$ BEGIN IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lull_ro') THEN ${grant}; END IF; END $$;`;
    expect(lullRoGrantProblems(guarded("GRANT SELECT (watch_key) ON public.device TO lull_ro"))).toEqual([]);
    expect(lullRoGrantProblems(guarded(`GRANT SELECT ("Watch_Key") ON TABLE "public"."device" TO "lull_ro"`))).toEqual([]);
    expect(lullRoGrantProblems(guarded("GRANT SELECT (id, token_hash) ON public.device TO lull_ro"))).toEqual(["token_hash"]);
    expect(lullRoGrantProblems("GRANT SELECT (openrouter_key_encrypted) ON public.family TO lull_ro;")).toEqual([
      "openrouter_key_encrypted",
    ]);
    expect(lullRoGrantProblems("GRANT SELECT (app_account_token) ON public.family_subscription TO lull_ro;")).toEqual([
      "app_account_token",
    ]);
    expect(lullRoGrantProblems("GRANT SELECT (token_hash) ON TABLE device TO lull_ro;")).toEqual(["token_hash"]);
    expect(lullRoGrantProblems("-- GRANT SELECT ON public.device TO lull_ro;")).toEqual([]);
    const disallowed = [
      "GRANT SELECT ON public.device TO lull_ro",
      "GRANT SELECT ON ALL TABLES IN SCHEMA public TO lull_ro",
      "GRANT ALL ON public.device TO lull_ro",
      "GRANT SELECT, INSERT ON public.device TO lull_ro",
      "GRANT SELECT ON public.a, public.b TO lull_ro",
      "GRANT SELECT (token_hash) ON device TO app, lull_ro",
      `GRANT SELECT (id) ON device TO "lull_ro" WITH GRANT OPTION`,
      "ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO lull_ro",
      "GRANT lull_admin TO lull_ro",
    ];
    for (const grant of disallowed) {
      expect(lullRoGrantProblems(guarded(grant)), grant).toHaveLength(1);
      expect(lullRoGrantProblems(guarded(grant))[0], grant).toMatch(/^disallowed grant shape/);
    }

    const offending = readdirSync(DIR)
      .filter((f) => /^\d{4}_.*\.sql$/.test(f))
      .flatMap((f) => lullRoGrantProblems(readFileSync(path.join(DIR, f), "utf8")).map((p) => `${f}: ${p}`));
    expect(offending).toEqual([]);
  });
});
