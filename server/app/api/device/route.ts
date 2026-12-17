import { devicePatchSchema, updateDevice } from "@/lib/account";
import { authedRoute, watchScopeForbidden } from "@/lib/auth/session";
import { HttpError, json, parse, readJson } from "@/lib/http";
import { scheduleFamilyLiveActivityJobSync } from "@/lib/live-activities/sync";
import { deviceJson } from "@/lib/serialize";

/**
 * Registers this device's APNs token, app build and tool manifest. `platform` is fixed when
 * the device is minted: a body that names a different one is refused. A Watch token may
 * change `appBuild` and nothing else.
 */
export const PATCH = authedRoute(
  async (request, { db, session }) => {
    const body = await readJson(request);
    if (session.platform === "watch") {
      const keys = body !== null && typeof body === "object" ? Object.keys(body) : [];
      if (keys.some((key) => key !== "appBuild")) throw watchScopeForbidden();
    }
    const fields = parse(devicePatchSchema, body);
    // The shipped iPhone app re-sends `platform: "iphone"`; only a change is refused.
    if (fields.platform !== undefined && fields.platform !== session.platform) {
      throw new HttpError(403, "platform_immutable", "A device's platform cannot be changed.");
    }
    const updated = await updateDevice(db, session, fields);
    if (fields.liveActivityStartToken !== undefined) {
      scheduleFamilyLiveActivityJobSync(session.familyId);
    }
    return json({ device: deviceJson(updated) });
  },
  { allowWatch: true },
);
