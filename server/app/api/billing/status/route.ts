import { authedRoute } from "@/lib/auth/session";
import { billingStatusJson, resolveEntitlement } from "@/lib/billing/entitlement";
import { isManagedSteppedDown } from "@/lib/billing/routing";
import { json } from "@/lib/http";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

/** Authoritative billing and entitlement status for the signed-in family member. */
export const GET = authedRoute(async (_request, { db, session, now }) => {
  const entitlement = await resolveEntitlement(db, session.familyId, now);
  const steppedDown = await isManagedSteppedDown(db, session.familyId, entitlement, now);
  return json(await billingStatusJson(db, session, now, { steppedDown }));
});
