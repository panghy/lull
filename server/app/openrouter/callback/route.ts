export const dynamic = "force-dynamic";

/**
 * Fallback page for `https://lull.family/openrouter/callback`.
 *
 * On iOS, `ASWebAuthenticationSession` with `.https(host: "lull.family", path: "/openrouter/callback")`
 * (verified via `/.well-known/apple-app-site-association`) intercepts this URL inside the sign-in sheet
 * before the browser ever requests this route, so the OAuth PKCE code never leaves the session and
 * cannot be hijacked by another app claiming a custom URL scheme.
 *
 * If this route is reached directly (for example, opened in Safari or replayed outside the app), it
 * returns a static, non-cached HTML page that never redirects to a custom scheme and never reflects
 * query parameters (`code`, `state`, `error`).
 */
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

export function GET(_request: Request): Response {
  return new Response(FALLBACK_HTML, {
    status: 200,
    headers: {
      "content-type": "text/html; charset=utf-8",
      "cache-control": "no-store",
      pragma: "no-cache",
      "referrer-policy": "no-referrer",
      "x-robots-tag": "noindex, nofollow",
      "x-content-type-options": "nosniff",
      "x-frame-options": "DENY",
      "cross-origin-opener-policy": "same-origin",
      "content-security-policy":
        "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
    },
  });
}
