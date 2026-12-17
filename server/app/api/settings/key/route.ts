import { authedRoute } from "@/lib/auth/session";
import { json, parse, readJson } from "@/lib/http";
import { deleteKey, keyBodySchema, saveKey } from "@/lib/settings";

/** Checks the family's OpenRouter key with OpenRouter and stores it encrypted (owner only). */
export const PUT = authedRoute(async (request, { db, session, now }) => {
  const { key } = parse(keyBodySchema, await readJson(request));
  return json(await saveKey(db, session, key, now));
});

/**
 * Deletes the family's OpenRouter key and turns optional BYOK off in one step (owner only).
 * On Standard / Pro this switches the family back to Lull's included AI.
 */
export const DELETE = authedRoute(async (_request, { db, session, now }) => {
  return json(await deleteKey(db, session, now));
});
