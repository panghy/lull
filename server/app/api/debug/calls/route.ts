import { authedRoute } from "@/lib/auth/session";
import { resolveEntitlement } from "@/lib/billing/entitlement";
import { isManagedTier } from "@/lib/billing/products";
import { json } from "@/lib/http";
import { recentCalls } from "@/lib/llm/calls";

/** The last 50 model calls of the family, newest first (Settings -> Debug). Never the key. */
export const GET = authedRoute(async (_request, { db, session, now }) => {
  const entitlement = await resolveEntitlement(db, session.familyId, now);
  const allowManagedDetails =
    entitlement.source === "override" && entitlement.overrideReason === "founder";
  const redactAll = isManagedTier(entitlement.tier) && !allowManagedDetails;
  return json(
    await recentCalls(db, session.familyId, 50, {
      redactAll,
      allowManagedDetails,
    }),
  );
});
