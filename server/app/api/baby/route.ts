import { babyPatchSchema, updateBaby } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { json, parse, readJson } from "@/lib/http";
import { scheduleSyncPush } from "@/lib/push/sync";
import { babyJson } from "@/lib/serialize";

/** Fills in or changes the baby's profile. Sign-in created the baby with an empty one. */
export const PATCH = authedRoute(async (request, { db, session, now }) => {
  const patch = parse(babyPatchSchema, await readJson(request));
  const updated = await updateBaby(db, session, patch, now);
  scheduleSyncPush(session.familyId, {
    excludeDevice: session.deviceHeader,
    excludeDeviceId: session.deviceId,
    babyIds: [updated.id],
    babiesChanged: true,
  });
  return json({ baby: babyJson(updated) });
});
