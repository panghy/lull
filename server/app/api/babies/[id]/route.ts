import { babyPatchSchema, deleteBabyById, updateBabyById } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { getDeps } from "@/lib/deps";
import { json, parse, readJson } from "@/lib/http";
import { syncNudges } from "@/lib/nudges/sync";
import { dropDreamFeedFromPlan } from "@/lib/planner/settle";
import { scheduleSyncPush } from "@/lib/push/sync";
import { babyJson } from "@/lib/serialize";

type Params = { id: string };

/** Changes one baby's profile by id. Answers `404 baby_not_found` if unknown or foreign. */
export const PATCH = authedRoute<Params>(async (request, { db, session, now }, params) => {
  const patch = parse(babyPatchSchema, await readJson(request));
  const updated = await updateBabyById(db, session, params.id, patch, now);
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

/**
 * Hard-deletes a baby and cascades their data (keeping family-wide `llm_call` rows). Refuses
 * deleting the family's last baby (`409 last_baby`). Idempotent: deleting an already-deleted
 * baby returns `204`.
 */
export const DELETE = authedRoute<Params>(async (_request, { db, session }, params) => {
  const { deleted, id } = await deleteBabyById(db, session, params.id, getDeps().qstash);
  if (deleted) {
    scheduleSyncPush(session.familyId, {
      excludeDevice: session.deviceHeader,
      excludeDeviceId: session.deviceId,
      babyIds: [id],
      babiesChanged: true,
    });
  }
  return new Response(null, { status: 204 });
});
