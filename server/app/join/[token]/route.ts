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
  <meta name="apple-itunes-app" content="app-id=6844405353">
  <title>Join a family on Lull</title>
  <style>
    *, *::before, *::after { box-sizing: border-box; }
    body {
      margin: 0;
      min-height: 100vh;
      min-height: 100svh;
      display: grid;
      place-items: center;
      background: #05060e;
      color: #bdb6cc;
      font: 16px/1.5 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
      padding: 24px;
      text-align: center;
    }
    main { max-width: 360px; }
    h1 { font-size: 20px; margin: 0 0 10px; color: #bdb6cc; }
    p { margin: 0; color: #8a85a6; }
    a.cta {
      display: inline-flex;
      align-items: center;
      justify-content: center;
      min-height: 44px;
      margin-top: 20px;
      padding: 12px 20px;
      border-radius: 16px;
      background: #b5abf7;
      color: #0e1030;
      font-weight: 600;
      text-decoration: none;
    }
  </style>
</head>
<body>
  <main>
    <h1>Join a family on Lull</h1>
    <p>Install Lull on your iPhone, then open this invite link again or scan the QR code from the sign-in screen.</p>
    <a class="cta" href="https://apps.apple.com/app/id6844405353" rel="noopener noreferrer">Download Lull on the App Store</a>
  </main>
</body>
</html>`;

export function GET(_request: Request): Response {
  return new Response(JOIN_HTML, { status: 200, headers: HEADERS });
}
