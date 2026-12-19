import { and, asc, eq, isNull, sql } from "drizzle-orm";
import { z } from "zod";

import { authedRoute, newDeviceToken, watchScopeForbidden } from "@/lib/auth/session";
import { device } from "@/lib/db/schema";
import { badRequest, json, noContent, parse, readJson, unauthorized } from "@/lib/http";
import { enforceRateLimit } from "@/lib/rate-limit";
import { deviceJson } from "@/lib/serialize";
import { isStorableText, UNSTORABLE_TEXT } from "@/lib/text";

const MINTS_PER_HOUR = 10;
const HOUR_MS = 3_600_000;
/** Most Watches one iPhone may keep paired; minting past it evicts the least recently seen. */
export const MAX_WATCHES_PER_PHONE = 5;

const watchKeySchema = z.string().uuid();

const watchMintSchema = z.strictObject({
  appBuild: z.string().min(1).max(64).refine(isStorableText, UNSTORABLE_TEXT).optional(),
  watchKey: watchKeySchema.optional(),
});

/**
 * An iPhone mints the device token for one of its paired Apple Watches. The Watch row is a child
 * of the calling iPhone row (`parent_device_id`, ON DELETE CASCADE), so signing the phone out ends
 * every Watch session. Minting again replaces only the row with the same `watchKey` (or, for a
 * legacy Watch that sends none, only the rows without one). At most MAX_WATCHES_PER_PHONE stay.
 * iPhone-only and rate limited.
 */
export const POST = authedRoute(async (request, { db, session }) => {
  enforceRateLimit(`device-watch:${session.deviceId}`, MINTS_PER_HOUR, HOUR_MS);
  const text = await request.clone().text();
  const body = parse(watchMintSchema, text.trim() === "" ? {} : await readJson(request));
  const watchKey = body.watchKey?.toLowerCase() ?? null;

  const { token, tokenHash } = newDeviceToken();
  const row = await db.transaction(async (tx) => {
    const [caller] = await tx
      .select({
        id: device.id,
        platform: device.platform,
        parentDeviceId: device.parentDeviceId,
      })
      .from(device)
      .where(eq(device.id, session.deviceId))
      .for("update");
    if (!caller) throw unauthorized();
    if (caller.platform !== "iphone" || caller.parentDeviceId !== null) {
      throw watchScopeForbidden();
    }
    await tx
      .delete(device)
      .where(
        and(
          eq(device.parentDeviceId, caller.id),
          eq(device.platform, "watch"),
          watchKey === null ? isNull(device.watchKey) : eq(device.watchKey, watchKey),
        ),
      );
    const remaining = await tx
      .select({ id: device.id })
      .from(device)
      .where(and(eq(device.parentDeviceId, caller.id), eq(device.platform, "watch")))
      .orderBy(asc(sql`COALESCE(${device.lastSeenAt}, ${device.createdAt})`), asc(device.id));
    const evict = remaining.slice(0, Math.max(0, remaining.length - (MAX_WATCHES_PER_PHONE - 1)));
    for (const old of evict) {
      await tx.delete(device).where(eq(device.id, old.id));
    }
    const [created] = await tx
      .insert(device)
      .values({
        memberId: session.memberId,
        parentDeviceId: caller.id,
        platform: "watch",
        tokenHash,
        appBuild: body.appBuild ?? null,
        watchKey,
      })
      .returning();
    return created!;
  });
  return json({ token, device: deviceJson(row) }, 201);
});

/**
 * Revokes this iPhone's paired Watch tokens without signing the iPhone out. With `?watchKey=<uuid>`
 * only that Watch is revoked. Fail-closed: if the parameter is present at all (even empty) it must
 * be a valid UUID, otherwise 400 and nothing is revoked. Without the parameter every Watch goes.
 * A Watch token is refused by `authedRoute`, so a Watch cannot revoke its siblings.
 */
export const DELETE = authedRoute(async (request, { db, session }) => {
  const params = new URL(request.url).searchParams;
  if (params.has("watchKey")) {
    const parsed = watchKeySchema.safeParse(params.get("watchKey"));
    if (!parsed.success) {
      throw badRequest("watchKey must be a UUID.");
    }
    await db
      .delete(device)
      .where(
        and(
          eq(device.parentDeviceId, session.deviceId),
          eq(device.platform, "watch"),
          eq(device.watchKey, parsed.data.toLowerCase()),
        ),
      );
    return noContent();
  }
  await db
    .delete(device)
    .where(and(eq(device.parentDeviceId, session.deviceId), eq(device.platform, "watch")));
  return noContent();
});
