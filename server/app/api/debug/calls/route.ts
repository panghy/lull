import { authedRoute } from "@/lib/auth/session";
import { findFamily } from "@/lib/account";
import { resolveEntitlement } from "@/lib/billing/entitlement";
import { isManagedTier } from "@/lib/billing/products";
import { json } from "@/lib/http";
import { recentCalls } from "@/lib/llm/calls";

/** The last 50 model calls of the family, newest first (Settings -> Debug). Never the key. */
export const GET = authedRoute(async (_request, { db, session, now }) => {
  const [entitlement, { preferByok }] = await Promise.all([
    resolveEntitlement(db, session.familyId, now),
    findFamily(db, session.familyId),
  ]);
  const allowManagedDetails =
    entitlement.source === "override" && entitlement.overrideReason === "founder";
  // With optional BYOK on, the family sees its own BYOK rows; recentCalls() still redacts every
  // row with billingMode "managed", so earlier included-AI calls never reveal the managed model.
  const redactAll = isManagedTier(entitlement.tier) && !preferByok && !allowManagedDetails;
  return json(
    await recentCalls(db, session.familyId, 50, {
      redactAll,
      allowManagedDetails,
    }),
  );
});
