export const dynamic = "force-dynamic";

/**
 * The page OpenRouter sends the parent back to after "Connect with OpenRouter" (its OAuth PKCE flow,
 * `callback_url=https://lull.family/openrouter/callback`). OpenRouter documents https and localhost callbacks,
 * not custom schemes, so the callback is a normal https page. It redirects to `lull://openrouter?code=…&state=…`,
 * which the iOS app's ASWebAuthenticationSession picks up. The server keeps nothing: the app exchanges the code itself.
 */
/** OpenRouter's codes and our state are short. Anything longer is not passed on. */
const MAX_LENGTH = 2048;

export function GET(request: Request): Response {
  const params = new URL(request.url).searchParams;
  const out = new URLSearchParams();
  const code = params.get("code");
  if (code && code.length <= MAX_LENGTH) {
    out.set("code", code);
    const state = params.get("state");
    if (state && state.length <= MAX_LENGTH) out.set("state", state);
  } else {
    out.set("error", "missing_code");
  }
  return new Response("Returning to Lull…", {
    status: 302,
    headers: {
      location: `lull://openrouter?${out.toString()}`,
      "cache-control": "no-store",
      "x-robots-tag": "noindex",
      "referrer-policy": "no-referrer",
    },
  });
}
