import { authedRoute } from "@/lib/auth/session";
import { billingStatusJson } from "@/lib/billing/entitlement";
import { json } from "@/lib/http";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

/** Authoritative billing and entitlement status for the signed-in family member. */
export const GET = authedRoute(async (_request, { db, session, now }) => {
  return json(await billingStatusJson(db, session, now));
});
