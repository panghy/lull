import { authedRoute } from "@/lib/auth/session";
import { json, parse, readJson } from "@/lib/http";
import { keyBodySchema, saveKey } from "@/lib/settings";

/** Checks the family's OpenRouter key with OpenRouter and stores it encrypted (owner only). */
export const PUT = authedRoute(async (request, { db, session, now }) => {
  const { key } = parse(keyBodySchema, await readJson(request));
  return json(await saveKey(db, session, key, now));
});
