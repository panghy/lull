import { describe, expect, it } from "vitest";

import { GET } from "./route";

const APP_STORE_URL = "https://apps.apple.com/app/id6844405353";
const ESCAPED_APP_STORE_URL = APP_STORE_URL.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
const SAMPLE_TOKEN = "lull_inv_AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde";

const call = (pathSuffix: string) => GET(new Request(`https://lull.family/join/${pathSuffix}`));

describe("GET /join/[token]", () => {
  it("renders a static fallback page with App Store CTA and Smart App Banner", async () => {
    const res = call(SAMPLE_TOKEN);

    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toBe("text/html; charset=utf-8");

    const html = await res.text();
    expect(html).toContain("<title>Join a family on Lull</title>");
    expect(html).toContain('<meta name="referrer" content="no-referrer">');
    expect(html).toContain('<meta name="apple-itunes-app" content="app-id=6844405353">');
    expect(html).not.toContain("app-argument");
    expect(html).toContain(`href="${APP_STORE_URL}"`);
    expect(html).toMatch(
      new RegExp(
        `<a[^>]*href="${ESCAPED_APP_STORE_URL}"[^>]*rel="noopener noreferrer"|<a[^>]*rel="noopener noreferrer"[^>]*href="${ESCAPED_APP_STORE_URL}"`,
      ),
    );
  });

  it.each([
    SAMPLE_TOKEN,
    `${SAMPLE_TOKEN}?next=evil&utm_source=leak`,
    "%3Cscript%3Ealert(1)%3C%2Fscript%3E",
    "secret-invite-token-987654321",
  ])("never reflects the invite token or query parameters (%s)", async (suffix) => {
    const res = call(suffix);

    expect(res.status).toBe(200);
    const html = await res.text();
    expect(html).not.toContain(SAMPLE_TOKEN);
    expect(html).not.toContain("lull_inv_");
    expect(html).not.toContain("secret-invite-token-987654321");
    expect(html).not.toContain("utm_source");
    expect(html).not.toContain("alert(1)");
    expect(html).not.toContain("<script>");
  });

  it("returns byte-identical HTML regardless of token", async () => {
    const [first, second] = await Promise.all([
      call(SAMPLE_TOKEN).text(),
      call("different-token-xyz?foo=bar").text(),
    ]);
    expect(first).toBe(second);
  });

  it("preserves strict no-store, no-referrer, noindex, no-framing, and CSP headers", () => {
    const res = call(SAMPLE_TOKEN);

    expect(res.headers.get("cache-control")).toBe("no-store");
    expect(res.headers.get("pragma")).toBe("no-cache");
    expect(res.headers.get("referrer-policy")).toBe("no-referrer");
    expect(res.headers.get("x-robots-tag")).toBe("noindex, nofollow");
    expect(res.headers.get("x-content-type-options")).toBe("nosniff");
    expect(res.headers.get("x-frame-options")).toBe("DENY");
    expect(res.headers.get("cross-origin-opener-policy")).toBe("same-origin");

    const csp = res.headers.get("content-security-policy") ?? "";
    expect(csp).toContain("default-src 'none'");
    expect(csp).toContain("frame-ancestors 'none'");
    expect(csp).toContain("base-uri 'none'");
    expect(csp).toContain("form-action 'none'");
  });

  it("uses border-box 100svh mobile layout, >=44px CTA touch target, and midnight/lavender Lull theme", async () => {
    const html = await call(SAMPLE_TOKEN).text();

    expect(html).toContain("box-sizing: border-box");
    expect(html).toContain("min-height: 100svh");
    expect(html).toContain("background: #05060e");
    expect(html).toContain("background: #b5abf7");
    expect(html).toContain("min-height: 44px");
    // Standalone static HTML route must never load Vercel Analytics or Speed Insights (no invite-token leakage).
    expect(html).not.toContain("/_vercel/insights");
    expect(html).not.toContain("/_vercel/speed-insights");
    expect(html).not.toContain("speed-insights");
  });
});
