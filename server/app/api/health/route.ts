import { sql } from "drizzle-orm";

import { DbUnconfiguredError } from "@/lib/db/client";
import { getDeps } from "@/lib/deps";

export const dynamic = "force-dynamic";

/**
 * - `ok`: the database answers and has the schema.
 * - `unconfigured`: `DATABASE_URL` is not set.
 * - `error`: the database cannot be reached, or the migrations have not run. See the logs.
 */
type DbStatus = "ok" | "unconfigured" | "error";

async function dbStatus(): Promise<DbStatus> {
  try {
    await getDeps().db.execute(sql`SELECT 1 FROM family LIMIT 1`);
    return "ok";
  } catch (error) {
    if (error instanceof DbUnconfiguredError) return "unconfigured";
    console.error("health: database check failed", error);
    return "error";
  }
}

export async function GET(): Promise<Response> {
  return Response.json(
    {
      ok: true,
      service: "lull-server",
      commit: process.env.VERCEL_GIT_COMMIT_SHA || null,
      db: await dbStatus(),
    },
    { headers: { "cache-control": "no-store" } },
  );
}
