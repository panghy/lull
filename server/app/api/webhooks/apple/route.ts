import { appleWebhookBodySchema, handleAppleWebhook } from "@/lib/billing/webhook";
import { getDeps } from "@/lib/deps";
import { json, parse, readJson, route } from "@/lib/http";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

/**
 * App Store Server Notifications v2 webhook.
 * Unauthenticated HTTP endpoint protected by cryptographic Apple JWS verification.
 */
export const POST = route(async (request) => {
  const { db, now } = getDeps();
  const body = parse(appleWebhookBodySchema, await readJson(request));
  return json(await handleAppleWebhook(db, body, now()));
});
