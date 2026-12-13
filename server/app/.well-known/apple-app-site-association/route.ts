import { aasaResponse } from "@/lib/aasa";

export const dynamic = "force-dynamic";

/**
 * Apple App Site Association for `lull.family`.
 * Required for `ASWebAuthenticationSession.Callback.https(host: "lull.family", path: "/openrouter/callback")`.
 */
export function GET(): Response {
  return aasaResponse();
}
