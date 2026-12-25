/**
 * Applies the SQL migrations in drizzle/ to the database.
 *
 *   node scripts/migrate.mts              apply now, to DATABASE_URL_UNPOOLED or DATABASE_URL
 *   node scripts/migrate.mts --on-deploy  what `pnpm build` runs: applies only in a Vercel
 *                                         production build that has DATABASE_URL_UNPOOLED
 *
 * `--on-deploy` never migrates in a preview build, in CI or on a developer machine, whatever
 * database URLs are set there: preview builds can see the production database, and a branch
 * must not change its schema before it is merged.
 *
 * Node 24 runs this TypeScript file directly. Keep it free of imports from the app code.
 */
import path from "node:path";

import { drizzle } from "drizzle-orm/node-postgres";
import { migrate } from "drizzle-orm/node-postgres/migrator";
import { Pool } from "pg";

import { normalizeDatabaseUrl } from "../lib/db/url.mjs";

/** Which database to migrate, or why not to. */
function target(): { connectionString: string } | { skip: string } {
  // Migrations use the direct connection. The pooled one (DATABASE_URL) is for the app.
  const direct = process.env.DATABASE_URL_UNPOOLED;

  if (!process.argv.includes("--on-deploy")) {
    const connectionString = direct || process.env.DATABASE_URL;
    if (!connectionString) {
      throw new Error("set DATABASE_URL_UNPOOLED (or DATABASE_URL) to the database to migrate");
    }
    return { connectionString };
  }

  if (process.env.VERCEL_ENV !== "production") {
    return { skip: "skipped (not a Vercel production build)" };
  }
  if (!direct) {
    return {
      skip:
        "SKIPPED. DATABASE_URL_UNPOOLED is not set for Production, so the schema was not " +
        "updated. /api/health reports the database state.",
    };
  }
  return { connectionString: direct };
}

async function main(): Promise<void> {
  const decision = target();
  if ("skip" in decision) {
    console.log(`migrate: ${decision.skip}`);
    return;
  }

  const pool = new Pool({
    connectionString: normalizeDatabaseUrl(decision.connectionString),
    max: 1,
  });
  try {
    await migrate(drizzle(pool), {
      migrationsFolder: path.resolve(import.meta.dirname, "../drizzle"),
    });
    console.log("migrate: the database is up to date");
  } finally {
    await pool.end();
  }
}

main().catch((error: unknown) => {
  console.error("migrate: failed", error);
  process.exit(1);
});
