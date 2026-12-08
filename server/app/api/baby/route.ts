import { babyPatchSchema, updateBaby } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { json, parse, readJson } from "@/lib/http";
import { babyJson } from "@/lib/serialize";

/** Fills in or changes the baby's profile. Sign-in created the baby with an empty one. */
export const PATCH = authedRoute(async (request, { db, session, now }) => {
  const patch = parse(babyPatchSchema, await readJson(request));
  return json({ baby: babyJson(await updateBaby(db, session, patch, now)) });
});
