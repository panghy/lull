import { and, asc, eq, isNotNull, ne, or, sql } from "drizzle-orm";
import { z } from "zod";

import { newDeviceToken, requireOwner, type Session } from "./auth/session";
import type { Db, Tx } from "./db/client";
import {
  baby,
  device,
  family,
  liveActivityJob,
  liveActivityToken,
  member,
  nudge,
  type DreamFeedPreference,
  type FeedingType,
} from "./db/schema";
import { parseEventId } from "./events/validation";
import { badRequest, HttpError, unauthorized } from "./http";
import {
  endDeletedBabyLiveActivities,
  scheduleFamilyLiveActivitySync,
  scheduleLiveActivitySync,
  type DeletedBabyTokenSnapshot,
} from "./live-activities/sync";
import { invalidateUndoCheckpoint } from "./planner/state";
import { VOLUME_UNITS } from "./planner/volume";
import { PRONOUNS } from "./pronoun";
import type { QStashClient } from "./qstash";
import { isStorableText, UNSTORABLE_TEXT } from "./text";

/** Maximum number of babies allowed in a single family. */
export const MAX_BABIES_PER_FAMILY = 4;
/** Maximum length of a member's editable display name. */
export const MAX_DISPLAY_NAME_CHARS = 40;
/** Allowed lead times (in minutes) before a predicted bottle feed for `feed_prep` reminders. */
export const FEED_PREP_LEAD_OPTIONS = [5, 10, 15, 20, 30, 45] as const;
export type FeedPrepLeadMin = (typeof FEED_PREP_LEAD_OPTIONS)[number];

/** Text that goes into a Postgres column. */
const storable = (schema: z.ZodString) => schema.refine(isStorableText, UNSTORABLE_TEXT);

export const accountPatchSchema = z
  .strictObject({
    displayName: z
      .string()
      .refine((value) => !/\p{Cc}/u.test(value), "must not contain control characters")
      .transform((value) => value.trim())
      .refine((value) => value.length >= 1, "must not be empty")
      .refine(
        (value) => value.length <= MAX_DISPLAY_NAME_CHARS,
        `must be at most ${MAX_DISPLAY_NAME_CHARS} characters`,
      )
      .refine(isStorableText, UNSTORABLE_TEXT)
      .optional(),
    feedPrepEnabled: z.boolean().optional(),
    feedPrepLeadMin: z
      .number()
      .int()
      .refine(
        (value): value is FeedPrepLeadMin =>
          (FEED_PREP_LEAD_OPTIONS as readonly number[]).includes(value),
        `must be one of ${FEED_PREP_LEAD_OPTIONS.join(", ")}`,
      )
      .optional(),
  })
  .refine((fields) => Object.values(fields).some((value) => value !== undefined), {
    message: "send at least one field",
  });
export type AccountPatch = z.output<typeof accountPatchSchema>;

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
  /** Used when the family is created. A later sign-in does not change it. */
  volumeUnit: z.enum(VOLUME_UNITS).optional(),
  displayName: storable(z.string().trim().min(1).max(100)).optional(),
  device: deviceFieldsSchema.optional(),
});
export type SignInInput = z.output<typeof signInSchema>;
/** What sign-in stores: the request without the parts that only prove who the user is. */
export type SignInDetails = Omit<SignInInput, "identityToken" | "nonce" | "authorizationCode">;

export const FEEDING_TYPES = [
  "breast",
  "pumped",
  "formula",
  "solids",
] as const satisfies readonly FeedingType[];
export const DREAM_FEED_PREFERENCES = [
  "open",
  "off",
] as const satisfies readonly DreamFeedPreference[];

/** Optional header identifying the client marketing version (e.g. `1.1` or `1.1 (2612220900)`). */
export const LULL_APP_VERSION_HEADER = "x-lull-app-version";

const MAX_APP_VERSION_HEADER_LEN = 40;
/** Strict bounded match for `major.minor[.patch]` with an optional parenthesised build number. */
const APP_VERSION_PATTERN = /^(\d{1,4})\.(\d{1,4})(?:\.\d{1,4})?(?: \(\d{1,16}\))?$/;

/**
 * Returns true when `X-Lull-App-Version` is a valid version `>= 1.1`, meaning the client knows
 * about `"pumped"` in `feedingTypes` and can intentionally remove it. Missing, `< 1.1`,
 * oversized, or malformed headers fail closed (`false`, legacy client).
 */
export function clientKnowsPumped(appVersionHeader: string | null | undefined): boolean {
  if (typeof appVersionHeader !== "string" || appVersionHeader.length > MAX_APP_VERSION_HEADER_LEN) {
    return false;
  }
  const match = APP_VERSION_PATTERN.exec(appVersionHeader.trim());
  if (!match) return false;
  const major = Number(match[1]);
  const minor = Number(match[2]);
  return major > 1 || (major === 1 && minor >= 1);
}

/**
 * Computes the deduplicated `feedingTypes` to persist on PATCH, preserving `"pumped"` when a
 * legacy client (`< 1.1` or missing/malformed `X-Lull-App-Version`) saves feeding types without
 * knowing about `"pumped"`.
 */
export function resolvePatchedFeedingTypes(
  before: readonly FeedingType[],
  incoming: readonly FeedingType[],
  appVersionHeader: string | null | undefined,
): FeedingType[] {
  const deduped = [...new Set(incoming)];
  if (
    before.includes("pumped") &&
    !deduped.includes("pumped") &&
    !clientKnowsPumped(appVersionHeader)
  ) {
    return [...deduped, "pumped"];
  }
  return deduped;
}

/** A calendar date as YYYY-MM-DD. */
const calendarDate = z
  .string()
  .regex(/^\d{4}-\d{2}-\d{2}$/, "must be a date as YYYY-MM-DD")
  .refine((value) => {
    const parsed = new Date(`${value}T00:00:00Z`);
    return !Number.isNaN(parsed.getTime()) && parsed.toISOString().slice(0, 10) === value;
  }, "must be a real calendar date")
  .refine((value) => value >= "2000-01-01", "must be in the year 2000 or later");

const babyUuid = z
  .string()
  .regex(
    /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/,
    "must be a UUID",
  )
  .transform((value) => value.toLowerCase());

const babyProfileFields = {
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
  /** Parent's dream-feed preference: "open", "off", or null to clear. */
  dreamFeed: z.enum(DREAM_FEED_PREFERENCES).nullable().optional(),
};

export const babyCreateSchema = z.strictObject({
  /** Optional client-generated UUID so retries return the same baby without duplicating. */
  id: babyUuid.optional(),
  ...babyProfileFields,
});
export type BabyCreate = z.output<typeof babyCreateSchema>;

export const babyPatchSchema = z
  .strictObject(babyProfileFields)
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
      .values({
        timeZone: input.timeZone ?? "UTC",
        volumeUnit: input.volumeUnit ?? "ml",
        createdAt: now,
      })
      .returning();
    [memberRow] = await tx
      .insert(member)
      .values({
        familyId: familyRow!.id,
        appleSub,
        displayName: input.displayName ?? null,
        role: "owner",
        createdAt: now,
      })
      .onConflictDoNothing({ target: member.appleSub })
      .returning();
    if (!memberRow) throw new SignInRaced();
    await tx.insert(baby).values({ familyId: familyRow!.id, colorIndex: 0, createdAt: now });
  }

  const fields = input.device ?? {};
  if (fields.apnsToken || fields.liveActivityStartToken) {
    await releaseDeviceTokens(
      tx,
      {
        apnsToken: fields.apnsToken,
        liveActivityStartToken: fields.liveActivityStartToken,
      },
      undefined,
    );
  }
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

interface DeviceTokensToRelease {
  apnsToken?: string | null;
  liveActivityStartToken?: string | null;
}

/**
 * Releases unique push tokens (`apnsToken` and/or `liveActivityStartToken`) from any other
 * `device` row before writing them to the caller's row in the same transaction.
 *
 * Uses a strict two-phase canonical lock order so concurrent registrations on the same or
 * overlapping devices cannot form an ABBA deadlock (`40P01`):
 * 1. Acquire every required `pg_advisory_xact_lock` first, deduplicated and sorted in
 *    deterministic code-point order (`apnsToken` as-is; `'la_start:' + liveActivityStartToken`).
 * 2. Lock the union of affected `device` rows (`apns_token`, `live_activity_start_token`, and
 *    `exceptDeviceId` when present) in one `ORDER BY device.id ASC FOR UPDATE` query, then clear
 *    prior token holders.
 */
async function releaseDeviceTokens(
  tx: Tx,
  tokens: DeviceTokensToRelease,
  exceptDeviceId: string | undefined,
): Promise<void> {
  const apnsToken = tokens.apnsToken || undefined;
  const liveActivityStartToken = tokens.liveActivityStartToken || undefined;
  if (!apnsToken && !liveActivityStartToken) return;

  // Phase 1: acquire all advisory locks in canonical code-point order before any device row lock.
  // Two requests registering the same token take turns without colliding on unique indexes, and
  // no request holds a device row lock while waiting on another token's advisory lock.
  const lockKeys = [
    ...(apnsToken ? [apnsToken] : []),
    ...(liveActivityStartToken ? [`la_start:${liveActivityStartToken}`] : []),
  ];
  const canonicalLockKeys = [...new Set(lockKeys)].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  for (const key of canonicalLockKeys) {
    await tx.execute(sql`SELECT pg_advisory_xact_lock(hashtextextended(${key}, 0))`);
  }

  // Phase 2: lock every device row this transaction will write in a single id-ordered query.
  const lockPredicates = [
    ...(apnsToken ? [eq(device.apnsToken, apnsToken)] : []),
    ...(liveActivityStartToken ? [eq(device.liveActivityStartToken, liveActivityStartToken)] : []),
    ...(exceptDeviceId !== undefined ? [eq(device.id, exceptDeviceId)] : []),
  ];
  await tx
    .select({ id: device.id })
    .from(device)
    .where(lockPredicates.length === 1 ? lockPredicates[0]! : or(...lockPredicates))
    .orderBy(asc(device.id))
    .for("update");

  if (apnsToken) {
    await tx
      .update(device)
      .set({ apnsToken: null })
      .where(
        exceptDeviceId === undefined
          ? eq(device.apnsToken, apnsToken)
          : and(eq(device.apnsToken, apnsToken), ne(device.id, exceptDeviceId)),
      );
  }
  if (liveActivityStartToken) {
    await tx
      .update(device)
      .set({ liveActivityStartToken: null })
      .where(
        exceptDeviceId === undefined
          ? eq(device.liveActivityStartToken, liveActivityStartToken)
          : and(
              eq(device.liveActivityStartToken, liveActivityStartToken),
              ne(device.id, exceptDeviceId),
            ),
      );
  }
}

/** The family's oldest baby (`createdAt`, then `id`). */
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

/** Lists every baby of the family, oldest first (`createdAt`, then `id`). */
export async function listBabies(
  db: Db | Tx,
  familyId: string,
): Promise<(typeof baby.$inferSelect)[]> {
  return db
    .select()
    .from(baby)
    .where(eq(baby.familyId, familyId))
    .orderBy(asc(baby.createdAt), asc(baby.id));
}

/** Looks up a specific baby inside a family, returning undefined if it no longer exists. */
export async function findBabyById(
  db: Db | Tx,
  familyId: string,
  babyId: string,
): Promise<typeof baby.$inferSelect | undefined> {
  const [row] = await db
    .select()
    .from(baby)
    .where(and(eq(baby.id, babyId), eq(baby.familyId, familyId)))
    .limit(1);
  return row;
}

export function babyNotFound(): HttpError {
  return new HttpError(404, "baby_not_found", "There is no such baby.");
}

/**
 * Resolves the target baby for a baby-scoped request:
 * - When `babyHeader` (`X-Lull-Baby`) is given, verifies it is a UUID in this family (`404 baby_not_found` otherwise).
 * - When omitted: reads fall back to the family's oldest baby; writes also fall back while the
 *   family has 1 baby, and answer `409 app_update_required` once the family has 2+ babies.
 */
export async function resolveBaby(
  db: Db | Tx,
  familyId: string,
  options: { babyHeader?: string; write?: boolean } = {},
): Promise<typeof baby.$inferSelect> {
  if (options.babyHeader !== undefined) {
    const id = parseEventId(options.babyHeader);
    if (!id) throw babyNotFound();
    const [row] = await db
      .select()
      .from(baby)
      .where(and(eq(baby.id, id), eq(baby.familyId, familyId)))
      .limit(1);
    if (!row) throw babyNotFound();
    return row;
  }
  const rows = await db
    .select()
    .from(baby)
    .where(eq(baby.familyId, familyId))
    .orderBy(asc(baby.createdAt), asc(baby.id))
    .limit(2);
  if (rows.length === 0) throw unauthorized();
  if (options.write && rows.length > 1) {
    throw new HttpError(
      409,
      "app_update_required",
      "Update Lull to use more than one baby.",
    );
  }
  return rows[0]!;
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
    if (fields.apnsToken || fields.liveActivityStartToken) {
      // Taking over a token also writes to another device row. Delete account removes this
      // member's device rows too, in its own order, so the two must take turns: this lock on
      // the member row makes the delete wait, or shows that the account is already gone.
      const [owner] = await tx
        .select({ id: member.id })
        .from(member)
        .where(eq(member.id, session.memberId))
        .for("key share");
      if (!owner) throw unauthorized();
      await releaseDeviceTokens(
        tx,
        {
          apnsToken: fields.apnsToken,
          liveActivityStartToken: fields.liveActivityStartToken,
        },
        session.deviceId,
      );
    }
    const [row] = await tx
      .update(device)
      .set({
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

function validateBabyDates(
  fields: Pick<BabyPatch, "birthDate" | "dueDate">,
  now: Date,
): void {
  // One day of slack: the family's "today" can be ahead of the server's UTC date.
  if (fields.birthDate !== undefined && fields.birthDate > addDays(now, 1)) {
    throw badRequest("birthDate: must not be after today");
  }
  if (fields.dueDate != null && fields.dueDate > addDays(now, 366)) {
    throw badRequest("dueDate: must be within a year from today");
  }
}

/**
 * Adds a baby to the family (up to `MAX_BABIES_PER_FAMILY`, enforced atomically under a family
 * row lock). When `fields.id` is provided, retrying with the same id inside the same family
 * returns the existing baby (`created: false`); an id owned by another family answers `409 id_in_use`.
 */
export async function createBaby(
  db: Db,
  session: Session,
  fields: BabyCreate,
  now: Date,
): Promise<{ baby: typeof baby.$inferSelect; created: boolean }> {
  validateBabyDates(fields, now);
  const result = await db.transaction(async (tx) => {
    const [owner] = await tx
      .select({ id: family.id })
      .from(family)
      .where(eq(family.id, session.familyId))
      .for("no key update");
    if (!owner) throw unauthorized();
    await requireOwner(tx, session);

    if (fields.id) {
      const [existingById] = await tx
        .select()
        .from(baby)
        .where(eq(baby.id, fields.id))
        .limit(1);
      if (existingById) {
        if (existingById.familyId === session.familyId) {
          return { baby: existingById, created: false };
        }
        throw new HttpError(409, "id_in_use", "That baby id is already in use.");
      }
    }

    const existing = await tx
      .select({ id: baby.id, colorIndex: baby.colorIndex })
      .from(baby)
      .where(eq(baby.familyId, session.familyId));
    if (existing.length >= MAX_BABIES_PER_FAMILY) {
      throw new HttpError(
        409,
        "baby_limit",
        `A family can have up to ${MAX_BABIES_PER_FAMILY} babies.`,
      );
    }

    const usedColors = new Set(existing.map((row) => row.colorIndex));
    let colorIndex = 0;
    while (colorIndex < MAX_BABIES_PER_FAMILY && usedColors.has(colorIndex)) colorIndex += 1;

    const [created] = await tx
      .insert(baby)
      .values({
        ...(fields.id ? { id: fields.id } : {}),
        familyId: session.familyId,
        name: fields.name ?? null,
        pronoun: fields.pronoun ?? null,
        birthDate: fields.birthDate ?? null,
        dueDate: fields.dueDate ?? null,
        feedingTypes: fields.feedingTypes ?? [],
        dreamFeed: fields.dreamFeed ?? null,
        colorIndex,
        createdAt: now,
      })
      .onConflictDoNothing({ target: baby.id })
      .returning();
    if (!created) {
      throw new HttpError(409, "id_in_use", "That baby id is already in use.");
    }
    return { baby: created, created: true };
  });
  if (result.created) {
    scheduleFamilyLiveActivitySync(session.familyId, {
      priority: 5,
      syncJobs: false,
      allowStart: false,
    });
  }
  return result;
}

export interface BabyUpdateResult {
  baby: typeof baby.$inferSelect;
  previousDreamFeed: DreamFeedPreference | null;
}

export interface BabyUpdateOptions {
  /** Value of `X-Lull-App-Version`, when present. */
  appVersion?: string | null;
}

/** Changes one baby's profile by id. Answers `404 baby_not_found` if unknown or in another family. */
export async function updateBabyById(
  db: Db,
  session: Session,
  babyId: string,
  patch: BabyPatch,
  now: Date,
  options: BabyUpdateOptions = {},
): Promise<BabyUpdateResult> {
  validateBabyDates(patch, now);
  const id = parseEventId(babyId);
  if (!id) throw babyNotFound();

  const result = await db.transaction(async (tx) => {
    const [before] = await tx
      .select({ dreamFeed: baby.dreamFeed, feedingTypes: baby.feedingTypes })
      .from(baby)
      .where(and(eq(baby.id, id), eq(baby.familyId, session.familyId)))
      .for("no key update");
    if (!before) throw babyNotFound();

    const nextFeedingTypes =
      patch.feedingTypes !== undefined
        ? resolvePatchedFeedingTypes(before.feedingTypes, patch.feedingTypes, options.appVersion)
        : undefined;

    const [row] = await tx
      .update(baby)
      .set({
        ...(patch.name !== undefined && { name: patch.name }),
        ...(patch.pronoun !== undefined && { pronoun: patch.pronoun }),
        ...(patch.birthDate !== undefined && { birthDate: patch.birthDate }),
        ...(patch.dueDate !== undefined && { dueDate: patch.dueDate }),
        ...(nextFeedingTypes !== undefined && { feedingTypes: nextFeedingTypes }),
        ...(patch.dreamFeed !== undefined && { dreamFeed: patch.dreamFeed }),
      })
      .where(and(eq(baby.id, id), eq(baby.familyId, session.familyId)))
      .returning();
    if (!row) throw babyNotFound();
    await invalidateUndoCheckpoint(tx, id);
    return { baby: row, previousDreamFeed: before.dreamFeed };
  });
  if (patch.name !== undefined || patch.dreamFeed !== undefined) {
    scheduleLiveActivitySync(result.baby.id, {
      priority: 5,
      syncJobs: patch.dreamFeed !== undefined,
      allowStart: patch.dreamFeed !== undefined,
    });
  }
  return result;
}

/** Changes the baby selected by `X-Lull-Baby` (or the sole baby). Backwards-compatible alias. */
export async function updateBaby(
  db: Db,
  session: Session,
  patch: BabyPatch,
  now: Date,
  options: BabyUpdateOptions = {},
): Promise<BabyUpdateResult> {
  validateBabyDates(patch, now);
  const current = await resolveBaby(db, session.familyId, {
    babyHeader: session.babyHeader,
    write: true,
  });
  return updateBabyById(db, session, current.id, patch, now, options);
}

/**
 * Hard-deletes a baby and cascades their data (events, profile facts, plans, planner state,
 * questions, chat, nudges), while keeping family-wide `llm_call` rows (owner only). Refuses
 * deleting the family's last remaining baby (`409 last_baby`). Idempotent: deleting an
 * already-deleted, unknown, or other-family UUID returns without error and without disclosing
 * cross-family existence.
 */
export async function deleteBabyById(
  db: Db,
  session: Session,
  babyId: string,
  qstash?: QStashClient,
): Promise<{ deleted: boolean; id: string }> {
  const id = parseEventId(babyId);
  if (!id) throw badRequest("The baby id must be a UUID.");

  const { deleted, qstashIds, tokenSnapshots, remainingSiblingId } = await db.transaction(async (tx) => {
    const [owner] = await tx
      .select({ id: family.id })
      .from(family)
      .where(eq(family.id, session.familyId))
      .for("no key update");
    if (!owner) throw unauthorized();
    await requireOwner(tx, session);

    const babies = await tx
      .select({ id: baby.id, name: baby.name, colorIndex: baby.colorIndex })
      .from(baby)
      .where(eq(baby.familyId, session.familyId));
    const target = babies.find((row) => row.id === id);
    if (!target) {
      return {
        deleted: false,
        qstashIds: [] as string[],
        tokenSnapshots: [] as DeletedBabyTokenSnapshot[],
        remainingSiblingId: undefined as string | undefined,
      };
    }
    if (babies.length <= 1) {
      throw new HttpError(409, "last_baby", "You cannot remove the only baby in the family.");
    }

    const pendingNudges = await tx
      .select({ qstashId: nudge.qstashId })
      .from(nudge)
      .where(and(eq(nudge.babyId, id), eq(nudge.status, "pending"), isNotNull(nudge.qstashId)));
    const pendingLaJobs = await tx
      .select({ qstashId: liveActivityJob.qstashId })
      .from(liveActivityJob)
      .where(
        and(
          eq(liveActivityJob.babyId, id),
          eq(liveActivityJob.status, "pending"),
          isNotNull(liveActivityJob.qstashId),
        ),
      );
    const activeTokens = await tx
      .select({
        deviceId: liveActivityToken.deviceId,
        pushToken: liveActivityToken.pushToken,
        apnsEnvironment: liveActivityToken.apnsEnvironment,
        lastPushTimestamp: liveActivityToken.lastPushTimestamp,
      })
      .from(liveActivityToken)
      .where(eq(liveActivityToken.babyId, id));

    const ids = [
      ...pendingNudges.flatMap((row) => (row.qstashId ? [row.qstashId] : [])),
      ...pendingLaJobs.flatMap((row) => (row.qstashId ? [row.qstashId] : [])),
    ];
    const snapshots: DeletedBabyTokenSnapshot[] = activeTokens.map((tok) => ({
      deviceId: tok.deviceId,
      pushToken: tok.pushToken,
      apnsEnvironment: tok.apnsEnvironment,
      lastPushTimestamp: tok.lastPushTimestamp,
      babyName: target.name?.trim() || "Baby",
      babyColorIndex: Math.max(0, Math.min(7, target.colorIndex)),
      showBabyName: true,
    }));
    const remainingSiblingId =
      babies.length === 2 ? babies.find((row) => row.id !== id)?.id : undefined;

    await tx.delete(baby).where(and(eq(baby.id, id), eq(baby.familyId, session.familyId)));
    return { deleted: true, qstashIds: ids, tokenSnapshots: snapshots, remainingSiblingId };
  });

  if (deleted && qstash && qstashIds.length > 0) {
    await Promise.all(
      qstashIds.map((messageId) =>
        qstash.cancel(messageId).catch((error) => {
          console.error("could not cancel QStash job for deleted baby", { babyId: id }, error);
        }),
      ),
    );
  }
  if (deleted && tokenSnapshots.length > 0) {
    await endDeletedBabyLiveActivities(tokenSnapshots).catch((error) => {
      console.error("could not end Live Activities for deleted baby", { babyId: id }, error);
    });
  }
  if (deleted && remainingSiblingId) {
    scheduleLiveActivitySync(remainingSiblingId, {
      priority: 5,
      syncJobs: false,
      allowStart: false,
    });
  }
  return { deleted, id };
}

/** Lists every member of the family, oldest first (`createdAt`, then `id`). */
export async function listMembers(
  db: Db | Tx,
  familyId: string,
): Promise<(typeof member.$inferSelect)[]> {
  return db
    .select()
    .from(member)
    .where(eq(member.familyId, familyId))
    .orderBy(asc(member.createdAt), asc(member.id));
}

/** Returns the signed-in member and every member of their family. */
export async function getAccount(
  db: Db,
  session: Session,
): Promise<{ member: typeof member.$inferSelect; members: (typeof member.$inferSelect)[] }> {
  const members = await listMembers(db, session.familyId);
  const self = members.find((row) => row.id === session.memberId);
  if (!self) throw unauthorized();
  return { member: self, members };
}

/**
 * Updates only the signed-in member's own profile/notification preferences and returns the
 * updated member, family member list, and whether any feed prep preference changed.
 */
export async function patchAccount(
  db: Db,
  session: Session,
  patch: AccountPatch,
): Promise<{
  member: typeof member.$inferSelect;
  members: (typeof member.$inferSelect)[];
  feedPrepChanged: boolean;
}> {
  const { updated, feedPrepChanged } = await db.transaction(async (tx) => {
    const [before] = await tx
      .select({
        feedPrepEnabled: member.feedPrepEnabled,
        feedPrepLeadMin: member.feedPrepLeadMin,
      })
      .from(member)
      .where(and(eq(member.id, session.memberId), eq(member.familyId, session.familyId)))
      .for("update");
    if (!before) throw unauthorized();

    const [row] = await tx
      .update(member)
      .set({
        ...(patch.displayName !== undefined ? { displayName: patch.displayName } : {}),
        ...(patch.feedPrepEnabled !== undefined ? { feedPrepEnabled: patch.feedPrepEnabled } : {}),
        ...(patch.feedPrepLeadMin !== undefined ? { feedPrepLeadMin: patch.feedPrepLeadMin } : {}),
      })
      .where(and(eq(member.id, session.memberId), eq(member.familyId, session.familyId)))
      .returning();
    if (!row) throw unauthorized();

    return {
      updated: row,
      feedPrepChanged:
        before.feedPrepEnabled !== row.feedPrepEnabled ||
        before.feedPrepLeadMin !== row.feedPrepLeadMin,
    };
  });
  const members = await listMembers(db, session.familyId);
  return { member: updated, members, feedPrepChanged };
}

/** Signs one device out. */
export async function signOut(db: Db, session: Session): Promise<void> {
  await db.delete(device).where(eq(device.id, session.deviceId));
}
