import type { NextConfig } from "next";

/**
 * Global security & Content-Security-Policy headers for `lull.family` (LUL-4).
 *
 * - Public pages (`/`, `/privacy`, `/terms`, `/support`) stay statically generated and
 *   edge-cached while permitting Next.js RSC hydration scripts, inline styles, self-hosted
 *   `next/font` (`Fraunces` & `Inter`), and same-origin cookie-less Vercel Web Analytics
 *   (`/_vercel/insights/*`) & Speed Insights (`/_vercel/speed-insights/*`).
 * - `/join/[token]` and `/openrouter/callback` are excluded from the HTML site CSP and
 *   Referrer-Policy rule so their route handlers remain the sole authority (`default-src 'none'`,
 *   `referrer-policy: no-referrer`, zero duplicate/weakened CSP headers).
 * - `/api/*` receives strict `default-src 'none'; frame-ancestors 'none'` and `no-referrer`.
 * - `/.well-known/apple-app-site-association` & `/apple-app-site-association` keep clean JSON
 *   responses with baseline transport/sniff protection only.
 */
export const PUBLIC_SITE_CSP = [
  "default-src 'self'",
  "script-src 'self' 'unsafe-inline'",
  "style-src 'self' 'unsafe-inline'",
  "img-src 'self' data:",
  "font-src 'self'",
  "connect-src 'self'",
  "object-src 'none'",
  "frame-ancestors 'none'",
  "base-uri 'self'",
  "form-action 'self'",
  "upgrade-insecure-requests",
].join("; ");

export const API_CSP = "default-src 'none'; frame-ancestors 'none'";

const BASELINE_SECURITY_HEADERS = [
  {
    key: "Strict-Transport-Security",
    value: "max-age=63072000; includeSubDomains",
  },
  {
    key: "X-Content-Type-Options",
    value: "nosniff",
  },
  {
    key: "X-Frame-Options",
    value: "DENY",
  },
  {
    key: "Permissions-Policy",
    value: "camera=(), microphone=(), geolocation=(), interest-cohort=()",
  },
];

const PUBLIC_SITE_HEADERS = [
  {
    key: "Referrer-Policy",
    value: "strict-origin-when-cross-origin",
  },
  {
    key: "Cross-Origin-Opener-Policy",
    value: "same-origin",
  },
  {
    key: "Content-Security-Policy",
    value: PUBLIC_SITE_CSP,
  },
];

const API_SECURITY_HEADERS = [
  {
    key: "Referrer-Policy",
    value: "no-referrer",
  },
  {
    key: "Content-Security-Policy",
    value: API_CSP,
  },
];

const nextConfig: NextConfig = {
  poweredByHeader: false,
  async headers() {
    return [
      {
        source: "/(.*)",
        headers: BASELINE_SECURITY_HEADERS,
      },
      {
        source:
          "/((?!join(?:/|$)|openrouter/callback(?:/|$)|api(?:/|$)|\\.well-known(?:/|$)|apple-app-site-association(?:/|$)).*)",
        headers: PUBLIC_SITE_HEADERS,
      },
      {
        source: "/api/:path*",
        headers: API_SECURITY_HEADERS,
      },
    ];
  },
};

export default nextConfig;
