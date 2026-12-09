import { authedRoute } from "@/lib/auth/session";
import { json } from "@/lib/http";
import { recentCalls } from "@/lib/llm/calls";

/** The last 50 model calls of the family, newest first (Settings -> Debug). Never the key. */
export const GET = authedRoute(async (_request, { db, session }) => {
  return json(await recentCalls(db, session.familyId));
});
