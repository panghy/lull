import { authedRoute } from "@/lib/auth/session";
import { resolveEntitlement } from "@/lib/billing/entitlement";
import { isManagedTier } from "@/lib/billing/products";
import { getDeps } from "@/lib/deps";
import { badRequest, json, MAX_BODY_BYTES, HttpError, parse } from "@/lib/http";
import { acceptInvite, acceptInviteBodySchema } from "@/lib/invites";
import { clientIp, enforceRateLimit } from "@/lib/rate-limit";
import { babyJson, familyJson, memberJson, selfMemberJson } from "@/lib/serialize";

type Params = { id: string };

const ACCEPT_LIMIT = 10;
const ACCEPT_WINDOW_MS = 15 * 60_000;

async function readOptionalJson(request: Request): Promise<unknown> {
  const text = await request.text();
  if (Buffer.byteLength(text) > MAX_BODY_BYTES) {
    throw new HttpError(413, "payload_too_large", "The request body is too large.");
  }
  if (text.trim() === "") return {};
  try {
    return JSON.parse(text);
  } catch {
    throw badRequest("The request body must be JSON.");
  }
}

/** Accepts a single-use caregiver invite and moves the signed-in member into the target family. */
export const POST = authedRoute<Params>(async (request, { db, session, now }, params) => {
  enforceRateLimit(`invite:accept:member:${session.memberId}`, ACCEPT_LIMIT, ACCEPT_WINDOW_MS);
  enforceRateLimit(`invite:accept:ip:${clientIp(request)}`, ACCEPT_LIMIT, ACCEPT_WINDOW_MS);
  const body = parse(acceptInviteBodySchema, await readOptionalJson(request));
  const result = await acceptInvite(db, session, params.id, body, now, getDeps().qstash);
  const entitlement = await resolveEntitlement(db, result.family.id, now);
  return json({
    family: familyJson(result.family, {
      managed: isManagedTier(entitlement.tier) && !result.family.preferByok,
    }),
    member: selfMemberJson(result.member),
    members: result.members.map(memberJson),
    babies: result.babies.map(babyJson),
    ...(result.duplicateSubscriptionWarning ? { duplicateSubscriptionWarning: true } : {}),
  });
});
