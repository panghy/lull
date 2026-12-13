export const dynamic = "force-dynamic";

/**
 * Static fallback page for `https://lull.family/join/<token>`.
 *
 * When Lull is installed, iOS intercepts `/join/*` via Associated Domains
 * (`/.well-known/apple-app-site-association`) and opens the app directly. When opened in a
 * browser on a device without Lull, this returns a non-cached static page that never reflects
 * the invite token.
 */
const HEADERS = {
  "cache-control": "no-store",
  pragma: "no-cache",
  "referrer-policy": "no-referrer",
  "x-robots-tag": "noindex, nofollow",
  "x-content-type-options": "nosniff",
  "x-frame-options": "DENY",
  "content-type": "text/html; charset=utf-8",
  "cross-origin-opener-policy": "same-origin",
  "content-security-policy":
    "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
} as const;

const JOIN_HTML = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="referrer" content="no-referrer">
  <title>Join a family on Lull</title>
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
    <h1>Join a family on Lull</h1>
    <p>Install Lull on your iPhone, then open this invite link again or scan the QR code from the sign-in screen.</p>
  </main>
</body>
</html>`;

export function GET(_request: Request): Response {
  return new Response(JOIN_HTML, { status: 200, headers: HEADERS });
}
