import { devicePatchSchema, updateDevice } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { json, parse, readJson } from "@/lib/http";
import { scheduleFamilyLiveActivityJobSync } from "@/lib/live-activities/sync";
import { deviceJson } from "@/lib/serialize";

/** Registers this device's APNs token, app build and tool manifest. */
export const PATCH = authedRoute(async (request, { db, session }) => {
  const fields = parse(devicePatchSchema, await readJson(request));
  const updated = await updateDevice(db, session, fields);
  if (fields.liveActivityStartToken !== undefined) {
    scheduleFamilyLiveActivityJobSync(session.familyId);
  }
  return json({ device: deviceJson(updated) });
});
