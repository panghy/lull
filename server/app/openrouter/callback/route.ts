export const dynamic = "force-dynamic";

/**
 * Callback page for `https://lull.family/openrouter/callback`.
 *
 * On iOS builds using `ASWebAuthenticationSession.Callback.https(host: "lull.family", path: "/openrouter/callback")`
 * (verified via `/.well-known/apple-app-site-association`), iOS intercepts this URL inside the sign-in
 * sheet before the browser ever requests this route.
 *
 * While older TestFlight builds using `.customScheme("lull")` are still installed, setting
 * `OPENROUTER_LEGACY_SCHEME` (default ON; disable with `0`/`false`/`off`/`no` once the HTTPS callback
 * build ships) keeps the 302 redirect to `lull://openrouter?code=…&state=…` when both `code` and
 * `state` are present, or `lull://openrouter?error=<allow-listed code or denied>&state=…` when an
 * `error` arrives with a valid `state` (never reflecting free text or extra parameters).
 *
 * When `OPENROUTER_LEGACY_SCHEME` is disabled (or when `code`/`state` are missing or invalid), this
 * route returns a static, non-cached HTML fallback page that never redirects to a custom scheme and
 * never reflects query parameters.
 */

/** OpenRouter's codes and our state are short. Anything longer is ignored. */
const MAX_LENGTH = 2048;
const DISABLED_VALUES = new Set(["0", "false", "off", "no"]);
/** Fixed allow-list of OAuth error codes forwarded in legacy mode; anything else becomes "denied". */
const ALLOWED_LEGACY_ERRORS = new Set([
  "access_denied",
  "invalid_request",
  "unauthorized_client",
  "unsupported_response_type",
  "invalid_scope",
  "server_error",
  "temporarily_unavailable",
  "missing_code",
  "denied",
]);

const BASE_HEADERS = {
  "cache-control": "no-store",
  pragma: "no-cache",
  "referrer-policy": "no-referrer",
  "x-robots-tag": "noindex, nofollow",
  "x-content-type-options": "nosniff",
  "x-frame-options": "DENY",
} as const;

const FALLBACK_HTML = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="referrer" content="no-referrer">
  <title>Return to Lull</title>
  <style>
    body {
      margin: 0;
      min-height: 100vh;
      display: grid;
      place-items: center;
      background: #0d1016;
      color: #f3f1ec;
      font: 16px/1.5 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
      padding: 24px;
      text-align: center;
    }
    main { max-width: 360px; }
    h1 { font-size: 20px; margin: 0 0 10px; }
    p { margin: 0; color: #b7bcc6; }
  </style>
</head>
<body>
  <main>
    <h1>Return to Lull</h1>
    <p>Open the Lull app to finish connecting OpenRouter. If this page opened outside the app, close it and tap Connect with OpenRouter in Lull, or paste a key in Settings.</p>
  </main>
</body>
</html>`;

function legacySchemeEnabled(): boolean {
  const raw = process.env.OPENROUTER_LEGACY_SCHEME?.trim().toLowerCase();
  return !raw || !DISABLED_VALUES.has(raw);
}

function validSingleParam(params: URLSearchParams, name: string): string | null {
  const values = params.getAll(name);
  if (values.length !== 1) return null;
  const value = values[0]!;
  if (value.length === 0 || value.length > MAX_LENGTH || /[\r\n\0]/.test(value)) return null;
  return value;
}

function legacyErrorCode(params: URLSearchParams): string {
  const values = params.getAll("error");
  if (values.length === 1 && ALLOWED_LEGACY_ERRORS.has(values[0]!)) return values[0]!;
  return "denied";
}

export function GET(request: Request): Response {
  if (legacySchemeEnabled()) {
    const params = new URL(request.url).searchParams;
    const state = validSingleParam(params, "state");
    if (state) {
      if (params.has("error")) {
        const out = new URLSearchParams({ error: legacyErrorCode(params), state });
        return new Response("Returning to Lull…", {
          status: 302,
          headers: {
            ...BASE_HEADERS,
            location: `lull://openrouter?${out.toString()}`,
          },
        });
      }
      const code = validSingleParam(params, "code");
      if (code) {
        const out = new URLSearchParams({ code, state });
        return new Response("Returning to Lull…", {
          status: 302,
          headers: {
            ...BASE_HEADERS,
            location: `lull://openrouter?${out.toString()}`,
          },
        });
      }
    }
  }

  return new Response(FALLBACK_HTML, {
    status: 200,
    headers: {
      ...BASE_HEADERS,
      "content-type": "text/html; charset=utf-8",
      "cross-origin-opener-policy": "same-origin",
      "content-security-policy":
        "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
    },
  });
}
