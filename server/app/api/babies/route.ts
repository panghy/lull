import { babyCreateSchema, createBaby, listBabies, MAX_BABIES_PER_FAMILY } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { json, parse, readJson } from "@/lib/http";
import { scheduleSyncPush } from "@/lib/push/sync";
import { babyJson } from "@/lib/serialize";

/** Lists every baby of the family, oldest first (`createdAt`, then `id`), plus the family baby limit. */
export const GET = authedRoute(
  async (_request, { db, session }) => {
    const rows = await listBabies(db, session.familyId);
    return json({
      babies: rows.map(babyJson),
      maxBabies: MAX_BABIES_PER_FAMILY,
    });
  },
  { allowWatch: true },
);

/**
 * Adds a baby to the family (up to 4, enforced atomically). Accepts an optional client-generated
 * `id` so retries return `200` with the existing baby instead of creating a duplicate.
 */
export const POST = authedRoute(async (request, { db, session, now }) => {
  const text = await request.clone().text();
  const body = parse(babyCreateSchema, text.trim() === "" ? {} : await readJson(request));
  const { baby, created } = await createBaby(db, session, body, now);
  if (created) {
    scheduleSyncPush(session.familyId, {
      excludeDevice: session.deviceHeader,
      excludeDeviceId: session.deviceId,
      babyIds: [baby.id],
      babiesChanged: true,
    });
  }
  return json({ baby: babyJson(baby) }, created ? 201 : 200);
});
