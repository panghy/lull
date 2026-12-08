import { signIn, signInSchema } from "@/lib/account";
import { getDeps } from "@/lib/deps";
import { json, parse, readJson, route } from "@/lib/http";
import { babyJson, deviceJson, familyJson, memberJson } from "@/lib/serialize";

/**
 * Sign in with Apple. The app sends the identity token Apple gave it. The answer carries the
 * device token for every later request; it is shown once and stored only as a hash.
 */
export const POST = route(async (request) => {
  const { identityToken, nonce, ...input } = parse(signInSchema, await readJson(request));
  const deps = getDeps();

  const identity = await deps.apple.verify(identityToken, { nonce });
  const result = await signIn(deps.db, identity.sub, input, deps.now());

  return json({
    token: result.token,
    created: result.created,
    family: familyJson(result.family),
    member: memberJson(result.member),
    device: deviceJson(result.device),
    baby: babyJson(result.baby),
  });
});
