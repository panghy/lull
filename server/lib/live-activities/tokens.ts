import { and, eq, inArray, ne, sql } from "drizzle-orm";
import { z } from "zod";

import type { Session, WidgetAction } from "../auth/session";
import type { Db, Tx } from "../db/client";
import { baby, device, liveActivityToken, type ApnsEnvironment } from "../db/schema";
import { HttpError, unauthorized } from "../http";
import { isStorableText, UNSTORABLE_TEXT } from "../text";

export const WIDGET_SUPPRESS_MS = 12_000;

const uuidText = z
  .string()
  .regex(
    /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/,
    "must be a UUID",
  )
  .transform((value) => value.toLowerCase());

const hexToken = z
  .string()
  .regex(/^[0-9a-fA-F]{64,200}$/, "must be 64 to 200 hex characters")
  .transform((value) => value.toLowerCase());

const storable = (schema: z.ZodString) => schema.refine(isStorableText, UNSTORABLE_TEXT);

export const liveActivityUpsertSchema = z.strictObject({
  activityId: storable(z.string().trim().min(1).max(200)),
  babyId: uuidText,
  pushToken: hexToken,
  apnsEnvironment: z.enum(["production", "sandbox"]).optional(),
});
export type LiveActivityUpsert = z.output<typeof liveActivityUpsertSchema>;

export type LiveActivityTokenRow = typeof liveActivityToken.$inferSelect;

export async function upsertLiveActivityToken(
  db: Db,
  session: Session,
  input: LiveActivityUpsert,
  now: Date,
): Promise<LiveActivityTokenRow> {
  const [targetBaby] = await db
    .select({ id: baby.id })
    .from(baby)
    .where(and(eq(baby.id, input.babyId), eq(baby.familyId, session.familyId)))
    .limit(1);
  if (!targetBaby) throw new HttpError(404, "baby_not_found", "There is no such baby.");

  return db.transaction(async (tx) => {
    const [dev] = await tx
      .select({ id: device.id, apnsEnvironment: device.apnsEnvironment })
      .from(device)
      .where(eq(device.id, session.deviceId))
      .limit(1);
    if (!dev) throw unauthorized();

    const apnsEnvironment: ApnsEnvironment = input.apnsEnvironment ?? dev.apnsEnvironment;

    // One active Live Activity per (device, baby): drop any older activityId for this baby on this device.
    await tx
      .delete(liveActivityToken)
      .where(
        and(
          eq(liveActivityToken.deviceId, session.deviceId),
          eq(liveActivityToken.babyId, input.babyId),
          ne(liveActivityToken.activityId, input.activityId),
        ),
      );

    const [row] = await tx
      .insert(liveActivityToken)
      .values({
        deviceId: session.deviceId,
        babyId: input.babyId,
        activityId: input.activityId,
        pushToken: input.pushToken,
        apnsEnvironment,
        updatedAt: now,
      })
      .onConflictDoUpdate({
        target: [liveActivityToken.deviceId, liveActivityToken.activityId],
        set: {
          babyId: input.babyId,
          pushToken: input.pushToken,
          apnsEnvironment,
          updatedAt: now,
        },
      })
      .returning();
    if (!row) throw unauthorized();
    return row;
  });
}

export async function deleteLiveActivityToken(
  db: Db,
  session: Session,
  activityId: string,
): Promise<boolean> {
  const trimmed = activityId.trim();
  if (!trimmed) return false;
  const deleted = await db
    .delete(liveActivityToken)
    .where(
      and(
        eq(liveActivityToken.deviceId, session.deviceId),
        eq(liveActivityToken.activityId, trimmed),
      ),
    )
    .returning({ id: liveActivityToken.id });
  return deleted.length > 0;
}

/**
 * Applies `X-Lull-Widget-Action` suppression semantics across POST/PATCH/DELETE event writes:
 * - `commit`: stamps `suppressUpdatesUntil = now + 12s` on `(sourceDeviceId, babyId)` and clears
 *   any suppression on other devices for the affected babies.
 * - `undo` or non-widget write: clears `suppressUpdatesUntil` immediately for all devices on the
 *   affected babies.
 */
export async function applyWidgetActionSuppression(
  db: Db,
  babyIds: string[],
  sourceDeviceId: string | undefined,
  widgetAction: WidgetAction | undefined,
  now: Date,
): Promise<void> {
  if (babyIds.length === 0) return;
  if (widgetAction === "commit" && sourceDeviceId) {
    const until = new Date(now.getTime() + WIDGET_SUPPRESS_MS);
    await Promise.all([
      db
        .update(liveActivityToken)
        .set({ suppressUpdatesUntil: until })
        .where(
          and(
            eq(liveActivityToken.deviceId, sourceDeviceId),
            inArray(liveActivityToken.babyId, babyIds),
          ),
        ),
      db
        .update(liveActivityToken)
        .set({ suppressUpdatesUntil: null })
        .where(
          and(
            ne(liveActivityToken.deviceId, sourceDeviceId),
            inArray(liveActivityToken.babyId, babyIds),
          ),
        ),
    ]);
    return;
  }

  await db
    .update(liveActivityToken)
    .set({ suppressUpdatesUntil: null })
    .where(inArray(liveActivityToken.babyId, babyIds));
}

/**
 * Atomically bumps `live_activity_token.last_push_timestamp` in Postgres so concurrent Vercel
 * lambdas always emit strictly rising `aps.timestamp` values.
 */
export async function atomicBumpTokenTimestamp(
  db: Db | Tx,
  tokenId: string,
  now: Date,
): Promise<number | undefined> {
  const nowSec = Math.floor(now.getTime() / 1000);
  const [row] = await db
    .update(liveActivityToken)
    .set({
      lastPushTimestamp: sql`GREATEST(${nowSec}::bigint, ${liveActivityToken.lastPushTimestamp} + 1)`,
    })
    .where(eq(liveActivityToken.id, tokenId))
    .returning({ ts: liveActivityToken.lastPushTimestamp });
  return row?.ts;
}

/**
 * Atomically bumps `device.last_live_activity_start_ts` in Postgres before every `push-to-start`.
 */
export async function atomicBumpDeviceStartTimestamp(
  db: Db | Tx,
  deviceId: string,
  now: Date,
): Promise<number | undefined> {
  const nowSec = Math.floor(now.getTime() / 1000);
  const [row] = await db
    .update(device)
    .set({
      lastLiveActivityStartTs: sql`GREATEST(${nowSec}::bigint, ${device.lastLiveActivityStartTs} + 1)`,
    })
    .where(eq(device.id, deviceId))
    .returning({ ts: device.lastLiveActivityStartTs });
  return row?.ts;
}
