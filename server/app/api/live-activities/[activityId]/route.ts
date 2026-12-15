import { authedRoute } from "@/lib/auth/session";
import { noContent } from "@/lib/http";
import { clearPendingPushToStart } from "@/lib/live-activities/sync";
import { deleteLiveActivityToken } from "@/lib/live-activities/tokens";

type Params = { activityId: string };

/** Removes a device's Live Activity token when the activity ends locally. Idempotent. */
export const DELETE = authedRoute<Params>(async (_request, { db, session }, params) => {
  await deleteLiveActivityToken(db, session, params.activityId);
  clearPendingPushToStart(session.deviceId);
  return noContent();
});
