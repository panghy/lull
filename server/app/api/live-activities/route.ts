import { authedRoute } from "@/lib/auth/session";
import { getDeps } from "@/lib/deps";
import { json, parse, readJson } from "@/lib/http";
import { clearPendingPushToStart, syncLiveActivityJobs } from "@/lib/live-activities/sync";
import { liveActivityUpsertSchema, upsertLiveActivityToken } from "@/lib/live-activities/tokens";

/** Registers or refreshes the per-activity APNs Live Activity push token for one baby on this device. */
export const PUT = authedRoute(async (request, { db, session, now }) => {
  const input = parse(liveActivityUpsertSchema, await readJson(request));
  const row = await upsertLiveActivityToken(db, session, input, now);
  clearPendingPushToStart(session.deviceId, row.babyId);
  getDeps().defer(async () => {
    await syncLiveActivityJobs(row.babyId).catch((error) => {
      console.error("live activity job sync after token upsert failed", { babyId: row.babyId }, error);
    });
  }, 0);
  return json({
    liveActivity: {
      id: row.id,
      babyId: row.babyId,
      activityId: row.activityId,
      apnsEnvironment: row.apnsEnvironment,
      updatedAt: row.updatedAt.toISOString(),
    },
  });
});
