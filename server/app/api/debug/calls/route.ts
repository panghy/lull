import { authedRoute } from "@/lib/auth/session";
import { findFamily } from "@/lib/account";
import { resolveEntitlement } from "@/lib/billing/entitlement";
import { isManagedTier } from "@/lib/billing/products";
import { json } from "@/lib/http";
import { recentCalls, recentTurns } from "@/lib/llm/calls";

/**
 * The last 50 model calls of the family, newest first (Settings -> Debug). Never the key.
 *
 * `?group=turn` answers `{ turns }` instead: the last 50 planner turns of the last 30 days,
 * each with its model calls and their sums (LUL-68). Without it the answer stays the flat list that older app
 * builds decode; its rows also carry `turnId`, `step` and `retryReason`.
 */
export const GET = authedRoute(async (request, { db, session, now }) => {
  const [entitlement, { preferByok }] = await Promise.all([
    resolveEntitlement(db, session.familyId, now),
    findFamily(db, session.familyId),
  ]);
  const allowManagedDetails =
    entitlement.source === "override" && entitlement.overrideReason === "founder";
  // With optional BYOK on, the family sees its own BYOK rows; recentCalls() still redacts every
  // row with billingMode "managed", so earlier included-AI calls never reveal the managed model.
  const redactAll = isManagedTier(entitlement.tier) && !preferByok && !allowManagedDetails;
  const options = { redactAll, allowManagedDetails };
  if (new URL(request.url).searchParams.get("group") === "turn") {
    return json({ turns: await recentTurns(db, session.familyId, now, 50, options) });
  }
  return json(await recentCalls(db, session.familyId, 50, options));
});
