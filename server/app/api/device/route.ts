import { devicePatchSchema, updateDevice } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { json, parse, readJson } from "@/lib/http";
import { deviceJson } from "@/lib/serialize";

/** Registers this device's APNs token, app build and tool manifest. */
export const PATCH = authedRoute(async (request, { db, session }) => {
  const fields = parse(devicePatchSchema, await readJson(request));
  return json({ device: deviceJson(await updateDevice(db, session, fields)) });
});
