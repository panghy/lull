import { babyPatchSchema, resolveBaby, updateBaby } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { json, parse, readJson } from "@/lib/http";
import { syncNudges } from "@/lib/nudges/sync";
import { dropDreamFeedFromPlan } from "@/lib/planner/settle";
import { scheduleSyncPush } from "@/lib/push/sync";
import { babyJson } from "@/lib/serialize";

/** Returns the baby selected by `X-Lull-Baby` (or the family's oldest baby). */
export const GET = authedRoute(async (_request, { db, session }) => {
  const row = await resolveBaby(db, session.familyId, { babyHeader: session.babyHeader });
  return json({ baby: babyJson(row) });
});

/** Fills in or changes the baby's profile. Sign-in created the baby with an empty one. */
export const PATCH = authedRoute(async (request, { db, session, now }) => {
  const patch = parse(babyPatchSchema, await readJson(request));
  const updated = await updateBaby(db, session, patch, now);
  if (patch.dreamFeed !== undefined) {
    if (updated.dreamFeed !== "open") {
      await dropDreamFeedFromPlan(
        db,
        session.familyId,
        updated.id,
        now,
        session.deviceId,
        session.deviceHeader,
      );
    }
    await syncNudges(updated.id);
  }
  scheduleSyncPush(session.familyId, {
    excludeDevice: session.deviceHeader,
    excludeDeviceId: session.deviceId,
    babyIds: [updated.id],
    babiesChanged: true,
  });
  return json({ baby: babyJson(updated) });
});
