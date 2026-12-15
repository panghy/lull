import { and, desc, eq, gt, isNull, or } from "drizzle-orm";

import type { Db } from "../db/client";
import {
  entitlementOverride,
  type OverrideReason,
  type PaidTier,
} from "../db/schema";

const VALID_TIERS: readonly PaidTier[] = ["byok", "standard", "pro"];
const VALID_REASONS: readonly OverrideReason[] = [
  "founder",
  "friends_family",
  "beta_tester",
  "support",
];
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export type CompCommand =
  | {
      command: "set";
      familyId?: string;
      appleSub?: string;
      tier: PaidTier;
      reason: OverrideReason;
      expiresAt: Date | null;
      note?: string;
    }
  | {
      command: "list";
      activeOnly: boolean;
    }
  | {
      command: "revoke";
      id?: string;
      familyId?: string;
      appleSub?: string;
    };

function flagValue(args: string[], flag: string): string | undefined {
  const idx = args.indexOf(flag);
  if (idx === -1) return undefined;
  const val = args[idx + 1];
  if (!val || val.startsWith("--")) {
    throw new Error(`Flag ${flag} requires a value.`);
  }
  return val;
}

export function parseCompArgs(argv: string[]): CompCommand {
  const [sub, ...rest] = argv;
  if (sub === "set") {
    const familyId = flagValue(rest, "--family");
    const appleSub = flagValue(rest, "--apple-sub");
    if (!familyId && !appleSub) {
      throw new Error("Provide at least one of --family <uuid> or --apple-sub <sub>.");
    }
    if (familyId && !UUID_RE.test(familyId)) {
      throw new Error(`Invalid --family UUID: ${familyId}`);
    }
    const tier = flagValue(rest, "--tier") as PaidTier | undefined;
    if (!tier || !VALID_TIERS.includes(tier)) {
      throw new Error(`--tier must be one of: ${VALID_TIERS.join(", ")}`);
    }
    const reason = flagValue(rest, "--reason") as OverrideReason | undefined;
    if (!reason || !VALID_REASONS.includes(reason)) {
      throw new Error(`--reason must be one of: ${VALID_REASONS.join(", ")}`);
    }
    const rawExpires = flagValue(rest, "--expires");
    let expiresAt: Date | null = null;
    if (rawExpires) {
      const parsed = new Date(rawExpires);
      if (Number.isNaN(parsed.getTime())) {
        throw new Error(`Invalid --expires ISO timestamp: ${rawExpires}`);
      }
      expiresAt = parsed;
    }
    const note = flagValue(rest, "--note");
    return {
      command: "set",
      familyId,
      appleSub,
      tier,
      reason,
      expiresAt,
      ...(note !== undefined ? { note } : {}),
    };
  }

  if (sub === "list") {
    return {
      command: "list",
      activeOnly: rest.includes("--active-only"),
    };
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
    return { command: "revoke", id, familyId, appleSub };
  }

  throw new Error(
    "Usage: comp <set|list|revoke> [flags]\n" +
      "  comp set (--family <uuid> | --apple-sub <sub>) --tier <byok|standard|pro> --reason <founder|friends_family|beta_tester|support> [--expires <ISO>] [--note <text>]\n" +
      "  comp list [--active-only]\n" +
      "  comp revoke (--id <uuid> | --family <uuid> | --apple-sub <sub>)",
  );
}

export async function setCompOverride(
  db: Db,
  input: {
    familyId?: string;
    appleSub?: string;
    tier: PaidTier;
    reason: OverrideReason;
    expiresAt?: Date | null;
    note?: string;
    now?: Date;
  },
) {
  if (!input.familyId && !input.appleSub) {
    throw new Error("At least one of familyId or appleSub is required.");
  }
  const now = input.now ?? new Date();
  const [row] = await db
    .insert(entitlementOverride)
    .values({
      familyId: input.familyId ?? null,
      appleSub: input.appleSub ?? null,
      tier: input.tier,
      reason: input.reason,
      expiresAt: input.expiresAt ?? null,
      note: input.note ?? null,
      createdAt: now,
      updatedAt: now,
    })
    .returning();
  return row!;
}

export async function listCompOverrides(
  db: Db,
  options: { activeOnly?: boolean; now?: Date } = {},
) {
  const now = options.now ?? new Date();
  if (options.activeOnly) {
    return db
      .select()
      .from(entitlementOverride)
      .where(or(isNull(entitlementOverride.expiresAt), gt(entitlementOverride.expiresAt, now)))
      .orderBy(desc(entitlementOverride.createdAt));
  }
  return db
    .select()
    .from(entitlementOverride)
    .orderBy(desc(entitlementOverride.createdAt));
}

export async function revokeCompOverride(
  db: Db,
  target: { id?: string; familyId?: string; appleSub?: string },
): Promise<number> {
  const conditions = [];
  if (target.id) conditions.push(eq(entitlementOverride.id, target.id));
  if (target.familyId) conditions.push(eq(entitlementOverride.familyId, target.familyId));
  if (target.appleSub) conditions.push(eq(entitlementOverride.appleSub, target.appleSub));
  if (conditions.length === 0) {
    throw new Error("Specify id, familyId, or appleSub to revoke.");
  }
  const deleted = await db
    .delete(entitlementOverride)
    .where(and(...conditions))
    .returning({ id: entitlementOverride.id });
  return deleted.length;
}
