import { attachDatabasePool } from "@vercel/functions";
import { drizzle } from "drizzle-orm/node-postgres";
import type { PgDatabase, PgQueryResultHKT } from "drizzle-orm/pg-core";
import { Pool } from "pg";

import * as schema from "./schema";
import { normalizeDatabaseUrl } from "./url.mjs";

export { normalizeDatabaseUrl };

/**
 * The database handle the app code uses. Production backs it with `pg`; tests back it with
 * PGlite. Both are Drizzle Postgres databases, so the code is the same.
 */
export type Db = PgDatabase<PgQueryResultHKT, typeof schema>;
export type Tx = Parameters<Parameters<Db["transaction"]>[0]>[0];

/** Thrown when the server has no database yet. The API answers 503. */
export class DbUnconfiguredError extends Error {
  constructor() {
    super("DATABASE_URL is not set");
    this.name = "DbUnconfiguredError";
  }
}

// One pool per server instance. `globalThis` keeps it across hot reloads in `next dev`.
const globalForDb = globalThis as typeof globalThis & { __lullDb?: Db };

export function isDbConfigured(): boolean {
  return Boolean(process.env.DATABASE_URL);
}

export function getDb(): Db {
  if (!globalForDb.__lullDb) {
    const connectionString = process.env.DATABASE_URL;
    if (!connectionString) throw new DbUnconfiguredError();

    const pool = new Pool({
      connectionString: normalizeDatabaseUrl(connectionString),
      max: 5,
      idleTimeoutMillis: 5_000,
      connectionTimeoutMillis: 10_000,
    });
    // On Vercel a function is frozen between requests. This lets idle connections close
    // first, so a thawed function does not reuse a connection the database already dropped.
    // It does nothing outside Vercel.
    attachDatabasePool(pool);
    // Without a listener, an error on an idle connection would crash the process.
    pool.on("error", (error) => {
      console.error("idle database connection failed", error);
    });
    globalForDb.__lullDb = drizzle(pool, { schema });
  }
  return globalForDb.__lullDb;
}
