import { authedRoute } from "@/lib/auth/session";
import { json, parse, readJson } from "@/lib/http";
import { patchSettings, settingsJson, settingsPatchSchema } from "@/lib/settings";

/** The key (masked), credit left, model, reasoning level, tool support and today's cost. */
export const GET = authedRoute(async (_request, { db, session, now }) => {
  return json(await settingsJson(db, session.familyId, now));
});

/** Changes the model, reasoning level, optional BYOK or volume unit (owner only). Any OpenRouter model id is allowed. */
export const PATCH = authedRoute(async (request, { db, session, now }) => {
  const patch = parse(settingsPatchSchema, await readJson(request));
  return json(await patchSettings(db, session, patch, now));
});
