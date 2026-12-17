import { and, eq } from "drizzle-orm";
import { z } from "zod";

import { authedRoute, newDeviceToken, watchScopeForbidden } from "@/lib/auth/session";
import { device } from "@/lib/db/schema";
import { json, noContent, parse, readJson, unauthorized } from "@/lib/http";
import { enforceRateLimit } from "@/lib/rate-limit";
import { deviceJson } from "@/lib/serialize";
import { isStorableText, UNSTORABLE_TEXT } from "@/lib/text";

const MINTS_PER_HOUR = 10;
const HOUR_MS = 3_600_000;

const watchMintSchema = z.strictObject({
  appBuild: z.string().min(1).max(64).refine(isStorableText, UNSTORABLE_TEXT).optional(),
});

/**
 * An iPhone mints the device token for its paired Apple Watch. The Watch row is a child of the
 * calling iPhone row (`parent_device_id`, ON DELETE CASCADE), so signing the phone out ends the
 * Watch session. Minting again replaces the previous Watch row. iPhone-only and rate limited.
 */
export const POST = authedRoute(async (request, { db, session }) => {
  enforceRateLimit(`device-watch:${session.deviceId}`, MINTS_PER_HOUR, HOUR_MS);
  const text = await request.clone().text();
  const body = parse(watchMintSchema, text.trim() === "" ? {} : await readJson(request));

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
      .where(and(eq(device.parentDeviceId, caller.id), eq(device.platform, "watch")));
    const [created] = await tx
      .insert(device)
      .values({
        memberId: session.memberId,
        parentDeviceId: caller.id,
        platform: "watch",
        tokenHash,
        appBuild: body.appBuild ?? null,
      })
      .returning();
    return created!;
  });
  return json({ token, device: deviceJson(row) }, 201);
});

/** Revokes this iPhone's paired Watch token without signing the iPhone out. */
export const DELETE = authedRoute(async (_request, { db, session }) => {
  await db
    .delete(device)
    .where(and(eq(device.parentDeviceId, session.deviceId), eq(device.platform, "watch")));
  return noContent();
});
