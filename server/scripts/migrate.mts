/**
 * Applies the SQL migrations in drizzle/ to the database.
 *
 *   node scripts/migrate.mts              apply now; fails without a database URL
 *   node scripts/migrate.mts --on-deploy  what `pnpm build` runs: applies only in a Vercel
 *                                         production build, and skips anywhere else
 *
 * Node 24 runs this TypeScript file directly. Keep it free of imports from the app code.
 */
import path from "node:path";

import { drizzle } from "drizzle-orm/node-postgres";
import { migrate } from "drizzle-orm/node-postgres/migrator";
import { Pool } from "pg";

const onDeploy = process.argv.includes("--on-deploy");
// Neon gives two URLs. Migrations use the direct one; the pooled one is for the app.
const connectionString = process.env.DATABASE_URL_UNPOOLED || process.env.DATABASE_URL;

async function main(): Promise<void> {
  if (onDeploy && process.env.VERCEL_ENV !== "production") {
    console.log("migrate: skipped (not a Vercel production build)");
    return;
  }
  if (!connectionString) {
    if (onDeploy) {
      console.warn(
        "migrate: SKIPPED. DATABASE_URL is not set, so this deploy has no database and the API answers 503.",
      );
      return;
    }
    throw new Error("set DATABASE_URL (or DATABASE_URL_UNPOOLED) to the database to migrate");
  }

  const pool = new Pool({ connectionString, max: 1 });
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
