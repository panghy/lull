import { signIn, signInSchema } from "@/lib/account";
import { storeAppleRefreshToken } from "@/lib/auth/apple-grant";
import { resolveEntitlement } from "@/lib/billing/entitlement";
import { isManagedTier } from "@/lib/billing/products";
import { getDeps } from "@/lib/deps";
import { json, parse, readJson, route } from "@/lib/http";
import { clientIp, enforceRateLimit } from "@/lib/rate-limit";
import { babyJson, deviceJson, familyJson, selfMemberJson } from "@/lib/serialize";

const AUTH_APPLE_LIMIT = 30;
const AUTH_APPLE_WINDOW_MS = 15 * 60_000;

/**
 * Sign in with Apple. The app sends the identity token Apple gave it. The answer carries the
 * device token for every later request; it is shown once and stored only as a hash.
 *
 * With an authorization code the server also asks Apple for a refresh token and stores it
 * encrypted, to revoke the authorization at delete account. That step never fails a sign-in.
 */
export const POST = route(async (request) => {
  enforceRateLimit(`auth:apple:ip:${clientIp(request)}`, AUTH_APPLE_LIMIT, AUTH_APPLE_WINDOW_MS);
  const { identityToken, nonce, authorizationCode, ...input } = parse(
    signInSchema,
    await readJson(request),
  );
  const deps = getDeps();

  const identity = await deps.apple.verify(identityToken, { nonce });
  const now = deps.now();
  const result = await signIn(deps.db, identity.sub, input, now);
  if (authorizationCode !== undefined) {
    await storeAppleRefreshToken(deps, result.member.id, authorizationCode, identity.audience);
  }
  const entitlement = await resolveEntitlement(deps.db, result.family.id, now);

  return json({
    token: result.token,
    created: result.created,
    family: familyJson(result.family, {
      managed: isManagedTier(entitlement.tier) && !result.family.preferByok,
    }),
    member: selfMemberJson(result.member),
    device: deviceJson(result.device),
    baby: babyJson(result.baby),
  });
});
