import { z } from "zod";

import { authedRoute } from "@/lib/auth/session";
import { getDeps } from "@/lib/deps";
import { json, parse } from "@/lib/http";
import { pickerModels, refreshModelsIfStale } from "@/lib/llm/models";

// Other query values are ignored: the app may send one this server does not know yet.
const querySchema = z.object({ q: z.string().max(100).default("") });

/**
 * The model picker's list: every OpenRouter model that can call tools, the recommended ones
 * first, then by name. `?q=` filters by what the parent typed.
 *
 * The list comes from the server's copy of OpenRouter's list, which is refreshed once a day.
 * It has a few hundred rows, so it is sent whole: no paging.
 */
export const GET = authedRoute(async (request, { db, now }) => {
  const { q } = parse(querySchema, Object.fromEntries(new URL(request.url).searchParams));
  await refreshModelsIfStale(db, getDeps().openrouter, now);
  return json({ models: await pickerModels(db, q) });
});
