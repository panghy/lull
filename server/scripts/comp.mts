/**
 * Lightweight admin CLI for managing server-side `entitlement_override` rows without raw SQL.
 *
 *   pnpm comp:set --apple-sub <sub> --tier pro --reason founder --note "Founder"
 *   pnpm comp:list [--active-only]
 *   pnpm comp:revoke --apple-sub <sub>
 *
 * Node 24 runs this TypeScript file directly. Keep it free of imports from the app code.
 */
import { Pool } from "pg";

import { normalizeDatabaseUrl } from "../lib/db/url.mjs";

const VALID_TIERS = ["byok", "standard", "pro"] as const;
const VALID_REASONS = ["founder", "friends_family", "beta_tester", "support"] as const;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function flagValue(args: string[], flag: string): string | undefined {
  const idx = args.indexOf(flag);
  if (idx === -1) return undefined;
  const val = args[idx + 1];
  if (!val || val.startsWith("--")) {
    throw new Error(`Flag ${flag} requires a value.`);
  }
  return val;
}

async function main(): Promise<void> {
  const [sub, ...rest] = process.argv.slice(2);
  const connectionString = process.env.DATABASE_URL_UNPOOLED || process.env.DATABASE_URL;
  if (!connectionString) {
    throw new Error("Set DATABASE_URL_UNPOOLED or DATABASE_URL before running comp CLI.");
  }

  const pool = new Pool({ connectionString: normalizeDatabaseUrl(connectionString), max: 1 });
  try {
    if (sub === "set") {
      const familyId = flagValue(rest, "--family");
      const appleSub = flagValue(rest, "--apple-sub");
      if (!familyId && !appleSub) {
        throw new Error("Provide at least one of --family <uuid> or --apple-sub <sub>.");
      }
      if (familyId && !UUID_RE.test(familyId)) {
        throw new Error(`Invalid --family UUID: ${familyId}`);
      }
      const tier = flagValue(rest, "--tier");
      if (!tier || !(VALID_TIERS as readonly string[]).includes(tier)) {
        throw new Error(`--tier must be one of: ${VALID_TIERS.join(", ")}`);
      }
      const reason = flagValue(rest, "--reason");
      if (!reason || !(VALID_REASONS as readonly string[]).includes(reason)) {
        throw new Error(`--reason must be one of: ${VALID_REASONS.join(", ")}`);
      }
      const rawExpires = flagValue(rest, "--expires");
      let expiresAt: string | null = null;
      if (rawExpires) {
        const parsed = new Date(rawExpires);
        if (Number.isNaN(parsed.getTime())) {
          throw new Error(`Invalid --expires ISO timestamp: ${rawExpires}`);
        }
        expiresAt = parsed.toISOString();
      }
      const note = flagValue(rest, "--note") ?? null;

      const res = await pool.query(
        `INSERT INTO entitlement_override (family_id, apple_sub, tier, reason, expires_at, note)
         VALUES ($1, $2, $3, $4, $5, $6)
         RETURNING id, family_id, apple_sub, tier, reason, expires_at, note, created_at`,
        [familyId ?? null, appleSub ?? null, tier, reason, expiresAt, note],
      );
      console.log(JSON.stringify(res.rows[0], null, 2));
      return;
    }

    if (sub === "list") {
      const activeOnly = rest.includes("--active-only");
      const query = activeOnly
        ? `SELECT id, family_id, apple_sub, tier, reason, expires_at, note, created_at
           FROM entitlement_override
           WHERE expires_at IS NULL OR expires_at > NOW()
           ORDER BY created_at DESC`
        : `SELECT id, family_id, apple_sub, tier, reason, expires_at, note, created_at
           FROM entitlement_override
           ORDER BY created_at DESC`;
      const res = await pool.query(query);
      console.log(JSON.stringify(res.rows, null, 2));
      return;
    }

    if (sub === "revoke") {
      const id = flagValue(rest, "--id");
      const familyId = flagValue(rest, "--family");
      const appleSub = flagValue(rest, "--apple-sub");
      if (!id && !familyId && !appleSub) {
        throw new Error("Provide --id <uuid>, --family <uuid>, or --apple-sub <sub>.");
      }
      if (id && !UUID_RE.test(id)) throw new Error(`Invalid --id UUID: ${id}`);
      if (familyId && !UUID_RE.test(familyId)) throw new Error(`Invalid --family UUID: ${familyId}`);

      const clauses: string[] = [];
      const params: string[] = [];
      if (id) {
        params.push(id);
        clauses.push(`id = $${params.length}`);
      }
      if (familyId) {
        params.push(familyId);
        clauses.push(`family_id = $${params.length}`);
      }
      if (appleSub) {
        params.push(appleSub);
        clauses.push(`apple_sub = $${params.length}`);
      }
      const res = await pool.query(
        `DELETE FROM entitlement_override WHERE ${clauses.join(" AND ")} RETURNING id`,
        params,
      );
      console.log(`Revoked ${res.rowCount ?? 0} override(s).`);
      return;
    }

    throw new Error(
      "Usage: comp <set|list|revoke> [flags]\n" +
        "  pnpm comp:set (--family <uuid> | --apple-sub <sub>) --tier <byok|standard|pro> --reason <founder|friends_family|beta_tester|support> [--expires <ISO>] [--note <text>]\n" +
        "  pnpm comp:list [--active-only]\n" +
        "  pnpm comp:revoke (--id <uuid> | --family <uuid> | --apple-sub <sub>)",
    );
  } finally {
    await pool.end();
  }
}

main().catch((error: unknown) => {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(1);
});
