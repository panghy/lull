import { and, asc, eq, ne, or, sql } from "drizzle-orm";
import { z } from "zod";

import { newDeviceToken, type Session } from "./auth/session";
import type { Db, Tx } from "./db/client";
import { baby, device, family, member, type FeedingType } from "./db/schema";
import { badRequest, unauthorized } from "./http";
import { PRONOUNS } from "./pronoun";
import { isStorableText, UNSTORABLE_TEXT } from "./text";

/** Text that goes into a Postgres column. */
const storable = (schema: z.ZodString) => schema.refine(isStorableText, UNSTORABLE_TEXT);

const hexToken = z
  .string()
  .regex(/^[0-9a-fA-F]{64,200}$/, "must be 64 to 200 hex characters")
  .transform((value) => value.toLowerCase());

/** What the app tells the server about its install. Every field is optional. */
export const deviceFieldsSchema = z.strictObject({
  platform: z.enum(["iphone", "watch"]).optional(),
  appBuild: storable(z.string().min(1).max(64)).nullable().optional(),
  /** Tools this build supports, for example "update_plan@1" (spec 5.3). */
  toolManifest: z
    .array(storable(z.string().min(1).max(100)))
    .max(200)
    .optional(),
  apnsToken: hexToken.nullable().optional(),
  apnsEnvironment: z.enum(["production", "sandbox"]).optional(),
  liveActivityStartToken: hexToken.nullable().optional(),
});
export type DeviceFields = z.output<typeof deviceFieldsSchema>;

export const devicePatchSchema = deviceFieldsSchema.refine(
  (fields) => Object.values(fields).some((value) => value !== undefined),
  { message: "send at least one field" },
);

/** An IANA time zone name, stored the way the platform spells it ("Europe/Amsterdam"). */
const timeZone = z
  .string()
  .max(64)
  .transform((value, context) => {
    const official = officialTimeZone(value);
    if (official === undefined) {
      context.addIssue({
        code: "custom",
        message: "must be an IANA time zone such as Europe/Amsterdam",
      });
      return z.NEVER;
    }
    return official;
  });

export const signInSchema = z.object({
  identityToken: z.string().min(1).max(10_000),
  /** The raw nonce of this sign-in, when the app used one. */
  nonce: z.string().min(1).max(256).optional(),
  /**
   * The one-time authorization code Apple gave the app with the identity token. The server
   * trades it for a refresh token, to revoke the authorization at delete account.
   */
  authorizationCode: z.string().min(1).max(4096).optional(),
  /** Used when the family is created. A later sign-in does not change it. */
  timeZone: timeZone.optional(),
  displayName: storable(z.string().trim().min(1).max(100)).optional(),
  device: deviceFieldsSchema.optional(),
});
export type SignInInput = z.output<typeof signInSchema>;
/** What sign-in stores: the request without the parts that only prove who the user is. */
export type SignInDetails = Omit<SignInInput, "identityToken" | "nonce" | "authorizationCode">;

const FEEDING_TYPES = ["breast", "formula", "solids"] as const satisfies readonly FeedingType[];

/** A calendar date as YYYY-MM-DD. */
const calendarDate = z
  .string()
  .regex(/^\d{4}-\d{2}-\d{2}$/, "must be a date as YYYY-MM-DD")
  .refine((value) => {
    const parsed = new Date(`${value}T00:00:00Z`);
    return !Number.isNaN(parsed.getTime()) && parsed.toISOString().slice(0, 10) === value;
  }, "must be a real calendar date")
  .refine((value) => value >= "2000-01-01", "must be in the year 2000 or later");

export const babyPatchSchema = z
  .strictObject({
    name: storable(z.string().trim().min(1).max(100)).optional(),
    /** Null clears it: "not chosen yet", and the texts say "they". */
    pronoun: z.enum(PRONOUNS).nullable().optional(),
    birthDate: calendarDate.optional(),
    /** For corrected age. Null clears it. */
    dueDate: calendarDate.nullable().optional(),
    feedingTypes: z
      .array(z.enum(FEEDING_TYPES))
      .max(10)
      .transform((types) => [...new Set(types)])
      .optional(),
  })
  .refine((fields) => Object.values(fields).some((value) => value !== undefined), {
    message: "send at least one field",
  });
export type BabyPatch = z.output<typeof babyPatchSchema>;

/**
 * The official spelling of a time zone name, or undefined when it is not one. A UTC offset
 * such as "+01:00" is refused: it does not say when daylight saving starts.
 */
function officialTimeZone(value: string): string | undefined {
  if (!/^[A-Za-z]/.test(value)) return undefined;
  try {
    return new Intl.DateTimeFormat("en-US", { timeZone: value }).resolvedOptions().timeZone;
  } catch {
    return undefined;
  }
}

function addDays(date: Date, days: number): string {
  return new Date(date.getTime() + days * 86_400_000).toISOString().slice(0, 10);
}

/** Thrown inside the sign-in transaction to roll it back and look the member up again. */
class SignInRaced extends Error {}

export interface SignInResult {
  token: string;
  created: boolean;
  family: typeof family.$inferSelect;
  member: typeof member.$inferSelect;
  device: typeof device.$inferSelect;
  baby: typeof baby.$inferSelect;
}

/**
 * Signs a verified Apple account in on one device.
 *
 * The first sign-in creates the family, its one member and its one baby (with an empty
 * profile). Every sign-in creates a Device row, which is the session.
 */
export async function signIn(
  db: Db,
  appleSub: string,
  input: SignInDetails,
  now: Date,
): Promise<SignInResult> {
  for (let attempt = 0; ; attempt += 1) {
    try {
      return await db.transaction((tx) => signInOnce(tx, appleSub, input, now));
    } catch (error) {
      // Two first sign-ins of one Apple account ran at once and the other one won.
      if (error instanceof SignInRaced && attempt < 3) continue;
      throw error;
    }
  }
}

async function signInOnce(
  tx: Tx,
  appleSub: string,
  input: SignInDetails,
  now: Date,
): Promise<SignInResult> {
  // The lock stops a concurrent delete-account until this sign-in has finished.
  let [memberRow] = await tx
    .select()
    .from(member)
    .where(eq(member.appleSub, appleSub))
    .limit(1)
    .for("key share");
  const created = !memberRow;

  if (!memberRow) {
    const [familyRow] = await tx
      .insert(family)
      .values({ timeZone: input.timeZone ?? "UTC", createdAt: now })
      .returning();
    [memberRow] = await tx
      .insert(member)
      .values({
        familyId: familyRow!.id,
        appleSub,
        displayName: input.displayName ?? null,
        createdAt: now,
      })
      .onConflictDoNothing({ target: member.appleSub })
      .returning();
    if (!memberRow) throw new SignInRaced();
    await tx.insert(baby).values({ familyId: familyRow!.id, createdAt: now });
  }

  const fields = input.device ?? {};
  if (fields.apnsToken) await releaseApnsToken(tx, fields.apnsToken, undefined);
  const { token, tokenHash } = newDeviceToken();
  const [deviceRow] = await tx
    .insert(device)
    .values({
      memberId: memberRow.id,
      tokenHash,
      platform: fields.platform ?? "iphone",
      appBuild: fields.appBuild ?? null,
      toolManifest: fields.toolManifest ?? [],
      apnsToken: fields.apnsToken ?? null,
      apnsEnvironment: fields.apnsEnvironment ?? "production",
      liveActivityStartToken: fields.liveActivityStartToken ?? null,
      createdAt: now,
      lastSeenAt: now,
    })
    .returning();

  const [familyRow] = await tx.select().from(family).where(eq(family.id, memberRow.familyId));
  const babyRow = await findBaby(tx, memberRow.familyId);
  return {
    token,
    created,
    family: familyRow!,
    member: memberRow,
    device: deviceRow!,
    baby: babyRow,
  };
}

/**
 * An APNs token names one app install, so only one Device row may hold it. The row that
 * registers it last keeps it; an older row (the same install, signed in before) loses it.
 * Call this before writing the token to a row, in the same transaction.
 */
async function releaseApnsToken(tx: Tx, apnsToken: string, exceptDeviceId: string | undefined) {
  // Two requests that register one token at once must take turns, or the second would hit the
  // unique index. The lock is held to the end of the transaction (safe behind PgBouncer).
  await tx.execute(sql`SELECT pg_advisory_xact_lock(hashtextextended(${apnsToken}, 0))`);
  // Lock every device row this transaction will write, in id order: the row that holds the
  // token and the caller's own row. Two devices that take each other's token at once would
  // otherwise each hold one row and wait for the other.
  await tx
    .select({ id: device.id })
    .from(device)
    .where(
      exceptDeviceId === undefined
        ? eq(device.apnsToken, apnsToken)
        : or(eq(device.apnsToken, apnsToken), eq(device.id, exceptDeviceId)),
    )
    .orderBy(asc(device.id))
    .for("update");
  await tx
    .update(device)
    .set({ apnsToken: null })
    .where(
      exceptDeviceId === undefined
        ? eq(device.apnsToken, apnsToken)
        : and(eq(device.apnsToken, apnsToken), ne(device.id, exceptDeviceId)),
    );
}

/** The family's baby. The MVP has exactly one per family, created at sign-in. */
export async function findBaby(db: Db | Tx, familyId: string): Promise<typeof baby.$inferSelect> {
  const [row] = await db
    .select()
    .from(baby)
    .where(eq(baby.familyId, familyId))
    .orderBy(asc(baby.createdAt), asc(baby.id))
    .limit(1);
  // No baby means the family was deleted after this request was authenticated.
  if (!row) throw unauthorized();
  return row;
}

export async function findFamily(
  db: Db | Tx,
  familyId: string,
): Promise<typeof family.$inferSelect> {
  const [row] = await db.select().from(family).where(eq(family.id, familyId)).limit(1);
  if (!row) throw unauthorized();
  return row;
}

/** Changes the fields that are present. `null` clears a token. */
export async function updateDevice(
  db: Db,
  session: Session,
  fields: DeviceFields,
): Promise<typeof device.$inferSelect> {
  return db.transaction(async (tx) => {
    if (fields.apnsToken) {
      // Taking over a token also writes to another device row. Delete account removes this
      // member's device rows too, in its own order, so the two must take turns: this lock on
      // the member row makes the delete wait, or shows that the account is already gone.
      const [owner] = await tx
        .select({ id: member.id })
        .from(member)
        .where(eq(member.id, session.memberId))
        .for("key share");
      if (!owner) throw unauthorized();
      await releaseApnsToken(tx, fields.apnsToken, session.deviceId);
    }
    const [row] = await tx
      .update(device)
      .set({
        ...(fields.platform !== undefined && { platform: fields.platform }),
        ...(fields.appBuild !== undefined && { appBuild: fields.appBuild }),
        ...(fields.toolManifest !== undefined && { toolManifest: fields.toolManifest }),
        ...(fields.apnsToken !== undefined && { apnsToken: fields.apnsToken }),
        ...(fields.apnsEnvironment !== undefined && { apnsEnvironment: fields.apnsEnvironment }),
        ...(fields.liveActivityStartToken !== undefined && {
          liveActivityStartToken: fields.liveActivityStartToken,
        }),
      })
      .where(eq(device.id, session.deviceId))
      .returning();
    if (!row) throw unauthorized();
    return row;
  });
}

/** Changes the baby's profile. Dates are checked against `now`. */
export async function updateBaby(
  db: Db,
  session: Session,
  patch: BabyPatch,
  now: Date,
): Promise<typeof baby.$inferSelect> {
  // One day of slack: the family's "today" can be ahead of the server's UTC date.
  if (patch.birthDate !== undefined && patch.birthDate > addDays(now, 1)) {
    throw badRequest("birthDate: must not be after today");
  }
  if (patch.dueDate != null && patch.dueDate > addDays(now, 366)) {
    throw badRequest("dueDate: must be within a year from today");
  }

  const current = await findBaby(db, session.familyId);
  const [row] = await db
    .update(baby)
    .set({
      ...(patch.name !== undefined && { name: patch.name }),
      ...(patch.pronoun !== undefined && { pronoun: patch.pronoun }),
      ...(patch.birthDate !== undefined && { birthDate: patch.birthDate }),
      ...(patch.dueDate !== undefined && { dueDate: patch.dueDate }),
      ...(patch.feedingTypes !== undefined && { feedingTypes: patch.feedingTypes }),
    })
    .where(eq(baby.id, current.id))
    .returning();
  if (!row) throw unauthorized();
  return row;
}

/** Signs one device out. */
export async function signOut(db: Db, session: Session): Promise<void> {
  await db.delete(device).where(eq(device.id, session.deviceId));
}

/**
 * Deletes the account: the family row goes, and every table that holds family data follows
 * through ON DELETE CASCADE (see lib/db/schema.ts and test/schema.test.ts).
 */
export async function deleteAccount(db: Db, session: Session): Promise<void> {
  await db.delete(family).where(eq(family.id, session.familyId));
}
