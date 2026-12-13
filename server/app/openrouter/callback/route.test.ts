import { afterEach, describe, expect, it } from "vitest";

import { GET } from "./route";

const call = (query: string) => GET(new Request(`https://lull.family/openrouter/callback${query}`));

describe("GET /openrouter/callback", () => {
  const originalLegacy = process.env.OPENROUTER_LEGACY_SCHEME;

  afterEach(() => {
    if (originalLegacy === undefined) delete process.env.OPENROUTER_LEGACY_SCHEME;
    else process.env.OPENROUTER_LEGACY_SCHEME = originalLegacy;
  });

  it.each([
    "?code=secret-code-123&state=secret-state-xyz",
    "?error=access_denied&state=secret-state-xyz",
    "?code=abc123&state=xyz&error=access_denied",
    "",
    "?code=abc123",
    "?state=xyz",
  ])("never redirects to lull:// and never reflects parameters (%s)", async (query) => {
    const res = await call(query);

    expect(res.status).toBe(200);
    expect(res.headers.get("location")).toBeNull();
    expect(res.headers.get("content-type")).toBe("text/html; charset=utf-8");
    const body = await res.text();
    expect(body).toContain("Lull");
    expect(body).not.toContain("lull://");
    expect(body).not.toContain("secret-code-123");
    expect(body).not.toContain("secret-state-xyz");
    expect(body).not.toContain("abc123");
    expect(body).not.toContain("access_denied");
  });

  it.each(["1", "true", "on"])(
    "ignores a leftover OPENROUTER_LEGACY_SCHEME=%s and still never redirects",
    async (flag) => {
      process.env.OPENROUTER_LEGACY_SCHEME = flag;

      const res = await call("?code=abc123&state=xyz");

      expect(res.status).toBe(200);
      expect(res.headers.get("location")).toBeNull();
      expect(await res.text()).not.toContain("lull://");
    },
  );

  it("never reflects markup in the fallback response", async () => {
    const res = await call("?code=%3Cscript%3Ealert(1)%3C%2Fscript%3E&state=st&evil=1");

    expect(res.status).toBe(200);
    const body = await res.text();
    expect(body).not.toContain("<script>");
    expect(body).not.toContain("alert(1)");
  });

  it("sets strict no-cache, no-referrer, no-framing, and CSP headers", async () => {
    const res = await call("?code=c&state=s");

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
  });
});
