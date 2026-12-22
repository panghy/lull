import {
  babyPatchSchema,
  deleteBabyById,
  LULL_APP_VERSION_HEADER,
  updateBabyById,
} from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { getDeps } from "@/lib/deps";
import { json, noContent, parse, readJson } from "@/lib/http";
import { syncNudges } from "@/lib/nudges/sync";
import { scheduleProfileReplan } from "@/lib/planner";
import { dropDreamFeedFromPlan } from "@/lib/planner/settle";
import { scheduleSyncPush } from "@/lib/push/sync";
import { babyJson } from "@/lib/serialize";

/** Changing `dreamFeed` schedules a deferred re-plan in `after()`, up to 90 s total + debounce. */
export const maxDuration = 120;

type Params = { id: string };

/** Changes one baby's profile by id. Answers `404 baby_not_found` if unknown or foreign. */
export const PATCH = authedRoute<Params>(async (request, { db, session, now }, params) => {
  const patch = parse(babyPatchSchema, await readJson(request));
  const appVersion = request.headers.get(LULL_APP_VERSION_HEADER);
  const { baby: updated, previousDreamFeed } = await updateBabyById(
    db,
    session,
    params.id,
    patch,
    now,
    { appVersion },
  );
  let replanAt: string | undefined;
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
    if ((previousDreamFeed === "open") !== (updated.dreamFeed === "open")) {
      replanAt = await scheduleProfileReplan(
        session.familyId,
        updated.id,
        session.deviceId,
        updated.dreamFeed === "open" ? "profile: dream feed on" : "profile: dream feed off",
      );
    }
  }
  scheduleSyncPush(session.familyId, {
    excludeDevice: session.deviceHeader,
    excludeDeviceId: session.deviceId,
    babyIds: [updated.id],
    babiesChanged: true,
  });
  return json({ baby: babyJson(updated), ...(replanAt ? { replanAt } : {}) });
});

/**
 * Hard-deletes a baby and cascades their data (keeping family-wide `llm_call` rows, owner only).
 * Refuses deleting the family's last baby (`409 last_baby`). Idempotent: deleting an
 * already-deleted, unknown, or foreign baby UUID returns `204` without touching other families.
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
  return noContent();
});
