import { authedRoute } from "@/lib/auth/session";
import { billingSyncBodySchema, syncSubscription } from "@/lib/billing/sync";
import { json, parse, readJson } from "@/lib/http";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

/**
 * Verifies StoreKit 2 `signedTransactionInfo` and `signedRenewalInfo` (owner only) and updates
 * the family's authoritative subscription record.
 */
export const POST = authedRoute(async (request, { db, session, now }) => {
  const body = parse(billingSyncBodySchema, await readJson(request));
  return json(await syncSubscription(db, session, body, now));
});
