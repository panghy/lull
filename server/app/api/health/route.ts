import { sql } from "drizzle-orm";

import journal from "@/drizzle/meta/_journal.json";
import { DbUnconfiguredError } from "@/lib/db/client";
import { getDeps } from "@/lib/deps";
import { nudgeServices } from "@/lib/nudges/sync";

export const dynamic = "force-dynamic";

/**
 * - `ok`: the database answers and has every migration this code was built with.
 * - `outdated`: the database answers but is missing a migration, for example after a deploy
 *   whose migration step was skipped. Routes that need the new tables or columns fail.
 * - `unconfigured`: `DATABASE_URL` is not set.
 * - `error`: the database cannot be reached, or was never migrated. See the logs.
 */
type DbStatus = "ok" | "outdated" | "unconfigured" | "error";

/**
 * - `ok`: QStash, the APNs key and the public URL are all set, so nudges are scheduled and sent.
 * - `unconfigured`: one of them is missing. The server then schedules and sends nothing.
 *
 * It says the variables are there, not that Upstash or Apple accept them.
 */
type PushStatus = "ok" | "unconfigured";

/**
 * - `ok`: the Production StoreKit 2 / ASSN v2 verifier is active (with Sandbox fallback).
 * - `sandbox_only`: no Production verifier is active; Production receipts and notifications fail closed.
 */
type BillingStatus = "ok" | "sandbox_only";

function pushStatus(): PushStatus {
  return nudgeServices(getDeps()) ? "ok" : "unconfigured";
}

function billingStatus(): BillingStatus {
  return getDeps().storeKit.productionEnabled ? "ok" : "sandbox_only";
}

/** How many migrations this build of the server expects (drizzle/meta/_journal.json). */
const EXPECTED_MIGRATIONS = journal.entries.length;

async function dbStatus(): Promise<DbStatus> {
  try {
    const db = getDeps().db;
    await db.execute(sql`SELECT 1 FROM family LIMIT 1`);
    const result = await db.execute(
      sql`SELECT count(*)::int AS applied FROM drizzle.__drizzle_migrations`,
    );
    const applied = (result as unknown as { rows: { applied: number }[] }).rows[0]?.applied ?? 0;
    return applied >= EXPECTED_MIGRATIONS ? "ok" : "outdated";
  } catch (error) {
    if (error instanceof DbUnconfiguredError) return "unconfigured";
    console.error("health: database check failed", error);
    return "error";
  }
}

export async function GET(): Promise<Response> {
  const db = await dbStatus();
  const ok = db !== "error" && db !== "outdated";
  return Response.json(
    {
      ok,
      service: "lull-server",
      commit: process.env.VERCEL_GIT_COMMIT_SHA || null,
      db,
      push: pushStatus(),
      billing: billingStatus(),
    },
    { status: ok ? 200 : 503, headers: { "cache-control": "no-store" } },
  );
}
