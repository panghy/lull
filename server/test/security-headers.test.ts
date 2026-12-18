import { describe, expect, it } from "vitest";

import nextConfig from "../next.config";

type HeaderEntry = { key: string; value: string };
type HeaderRule = { source: string; headers: HeaderEntry[] };

async function loadHeaderRules(): Promise<HeaderRule[]> {
  expect(typeof nextConfig.headers).toBe("function");
  return (await nextConfig.headers!()) as HeaderRule[];
}

/**
 * Matches a Next.js `headers()` `source` pattern against a pathname.
 * Supports the exact pattern subset used in `next.config.ts`:
 * - `/(.*)`
 * - `/((?!...).*)`
 * - `/api/:path*`
 */
function matchesSource(source: string, pathname: string): boolean {
  const regexSrc = source
    .replace(/:path\*/g, ".*")
    .replace(/:([A-Za-z0-9_]+)/g, "[^/]+");
  return new RegExp(`^${regexSrc}$`).test(pathname);
}

function headersForPath(rules: HeaderRule[], pathname: string): Map<string, string[]> {
  const out = new Map<string, string[]>();
  for (const rule of rules) {
    if (!matchesSource(rule.source, pathname)) continue;
    for (const { key, value } of rule.headers) {
      const k = key.toLowerCase();
      const existing = out.get(k) ?? [];
      existing.push(value);
      out.set(k, existing);
    }
  }
  return out;
}

describe("next.config.ts global security & CSP headers (LUL-4)", () => {
  it("disables X-Powered-By", () => {
    expect(nextConfig.poweredByHeader).toBe(false);
  });

  it("emits baseline HSTS, nosniff, DENY framing, and Permissions-Policy across all routes", async () => {
    const rules = await loadHeaderRules();

    for (const pathname of [
      "/",
      "/privacy",
      "/terms",
      "/support",
      "/join/lull_inv_abc123",
      "/openrouter/callback",
      "/api/health",
      "/.well-known/apple-app-site-association",
      "/apple-app-site-association",
    ]) {
      const h = headersForPath(rules, pathname);
      expect(h.get("strict-transport-security"), pathname).toEqual([
        "max-age=63072000; includeSubDomains",
      ]);
      expect(h.get("x-content-type-options"), pathname).toEqual(["nosniff"]);
      expect(h.get("x-frame-options"), pathname).toEqual(["DENY"]);
      const permissions = h.get("permissions-policy")?.[0] ?? "";
      expect(permissions, pathname).toContain("camera=()");
      expect(permissions, pathname).toContain("microphone=()");
      expect(permissions, pathname).toContain("geolocation=()");
    }
  });

  it("emits tight static-compatible CSP and Referrer-Policy on public pages without breaking RSC or /_vercel/* analytics", async () => {
    const rules = await loadHeaderRules();

    for (const pathname of ["/", "/privacy", "/terms", "/support"]) {
      const h = headersForPath(rules, pathname);
      expect(h.get("referrer-policy"), pathname).toEqual([
        "strict-origin-when-cross-origin",
      ]);
      expect(h.get("cross-origin-opener-policy"), pathname).toEqual(["same-origin"]);

      const csps = h.get("content-security-policy") ?? [];
      expect(csps, pathname).toHaveLength(1);
      const csp = csps[0]!;
      expect(csp).toContain("default-src 'self'");
      expect(csp).toContain("script-src 'self' 'unsafe-inline'");
      expect(csp).toContain("style-src 'self' 'unsafe-inline'");
      expect(csp).toContain("img-src 'self' data:");
      expect(csp).toContain("font-src 'self'");
      expect(csp).toContain("connect-src 'self'");
      expect(csp).toContain("object-src 'none'");
      expect(csp).toContain("frame-ancestors 'none'");
      expect(csp).toContain("base-uri 'self'");
      expect(csp).toContain("form-action 'self'");
      expect(csp).toContain("upgrade-insecure-requests");
      expect(csp).not.toContain("'unsafe-eval'");
    }
  });

  it("does NOT emit site CSP or Referrer-Policy over /join/[token] or /openrouter/callback so route-handler isolation stays sole authority", async () => {
    const rules = await loadHeaderRules();

    for (const pathname of [
      "/join/lull_inv_token123",
      "/join",
      "/openrouter/callback",
    ]) {
      const h = headersForPath(rules, pathname);
      expect(h.get("content-security-policy"), pathname).toBeUndefined();
      expect(h.get("referrer-policy"), pathname).toBeUndefined();
      expect(h.get("cross-origin-opener-policy"), pathname).toBeUndefined();
    }
  });

  it("emits strict default-src 'none' CSP and no-referrer on /api/* routes", async () => {
    const rules = await loadHeaderRules();

    for (const pathname of ["/api/health", "/api/sync", "/api/events/123"]) {
      const h = headersForPath(rules, pathname);
      expect(h.get("referrer-policy"), pathname).toEqual(["no-referrer"]);
      expect(h.get("content-security-policy"), pathname).toEqual([
        "default-src 'none'; frame-ancestors 'none'",
      ]);
    }
  });

  it("keeps /.well-known/apple-app-site-association clean without overriding its JSON response with HTML CSP", async () => {
    const rules = await loadHeaderRules();

    for (const pathname of [
      "/.well-known/apple-app-site-association",
      "/apple-app-site-association",
    ]) {
      const h = headersForPath(rules, pathname);
      expect(h.get("content-security-policy"), pathname).toBeUndefined();
      expect(h.get("x-content-type-options"), pathname).toEqual(["nosniff"]);
    }
  });
});
