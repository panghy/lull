import { afterEach, describe, expect, it } from "vitest";

import { GET } from "./route";

const call = (query: string) => GET(new Request(`https://lull.family/openrouter/callback${query}`));

describe("GET /openrouter/callback", () => {
  const originalLegacy = process.env.OPENROUTER_LEGACY_SCHEME;

  afterEach(() => {
    if (originalLegacy === undefined) delete process.env.OPENROUTER_LEGACY_SCHEME;
    else process.env.OPENROUTER_LEGACY_SCHEME = originalLegacy;
  });

  describe("when OPENROUTER_LEGACY_SCHEME is enabled (default)", () => {
    it("redirects to lull://openrouter with only code and state when both are present", async () => {
      delete process.env.OPENROUTER_LEGACY_SCHEME;

      const res = await call("?code=abc123&state=xyz&evil=1&redirect=https://x.test");

      expect(res.status).toBe(302);
      expect(res.headers.get("location")).toBe("lull://openrouter?code=abc123&state=xyz");
      expect(res.headers.get("cache-control")).toBe("no-store");
      expect(res.headers.get("pragma")).toBe("no-cache");
      expect(res.headers.get("referrer-policy")).toBe("no-referrer");
      expect(res.headers.get("x-robots-tag")).toBe("noindex, nofollow");
      expect(res.headers.get("x-content-type-options")).toBe("nosniff");
      expect(res.headers.get("x-frame-options")).toBe("DENY");
    });

    it("URL-encodes code and state values in the legacy redirect", async () => {
      process.env.OPENROUTER_LEGACY_SCHEME = "1";

      const res = await call("?code=a%26b%3Dc&state=s%2Bt");

      expect(res.status).toBe(302);
      expect(res.headers.get("location")).toBe("lull://openrouter?code=a%26b%3Dc&state=s%2Bt");
    });

    it("redirects allow-listed error codes with a valid state and normalizes unknown error text to denied", async () => {
      delete process.env.OPENROUTER_LEGACY_SCHEME;

      for (const code of [
        "access_denied",
        "invalid_request",
        "unauthorized_client",
        "unsupported_response_type",
        "invalid_scope",
        "server_error",
        "temporarily_unavailable",
        "missing_code",
        "denied",
      ]) {
        const res = await call(`?error=${code}&state=st1&evil=1`);
        expect(res.status, code).toBe(302);
        expect(res.headers.get("location"), code).toBe(`lull://openrouter?error=${code}&state=st1`);
        expect(res.headers.get("cache-control"), code).toBe("no-store");
        expect(res.headers.get("referrer-policy"), code).toBe("no-referrer");
      }

      // Even if code was also sent alongside error, error wins (never forwards code).
      const both = await call("?code=abc123&state=xyz&error=access_denied");
      expect(both.status).toBe(302);
      expect(both.headers.get("location")).toBe("lull://openrouter?error=access_denied&state=xyz");

      // Free text, markup, empty, or duplicated error values normalize to "denied".
      for (const query of [
        "?error=user+clicked+cancel&state=xyz",
        "?error=%3Cscript%3Ealert(1)%3C%2Fscript%3E&state=xyz",
        "?error=&state=xyz",
        "?error=access_denied&error=server_error&state=xyz",
      ]) {
        const res = await call(query);
        expect(res.status, query).toBe(302);
        expect(res.headers.get("location"), query).toBe("lull://openrouter?error=denied&state=xyz");
      }
    });

    it("serves the fallback page without redirecting when state or code is missing, oversized, or duplicated", async () => {
      delete process.env.OPENROUTER_LEGACY_SCHEME;

      const rejected = [
        "",
        "?code=abc123",
        "?state=xyz",
        "?code=&state=xyz",
        "?code=abc123&state=",
        "?error=access_denied",
        "?error=access_denied&state=",
        "?error=access_denied&state=a&state=b",
        `?error=access_denied&state=${"s".repeat(2049)}`,
        `?code=${"a".repeat(2049)}&state=xyz`,
        `?code=abc123&state=${"s".repeat(2049)}`,
        "?code=a&code=b&state=xyz",
        "?code=abc123&state=x&state=y",
      ];

      for (const query of rejected) {
        const res = await call(query);
        expect(res.status, query).toBe(200);
        expect(res.headers.get("location"), query).toBeNull();
        expect(res.headers.get("content-type"), query).toBe("text/html; charset=utf-8");
        const body = await res.text();
        expect(body, query).not.toContain("lull://");
        expect(body, query).not.toContain("abc123");
        expect(body, query).not.toContain("access_denied");
      }
    });
  });

  describe("when OPENROUTER_LEGACY_SCHEME is disabled", () => {
    it.each(["0", "false", "FALSE", "off", "no"])(
      "returns the static HTML fallback page and never redirects when set to %s",
      async (flag) => {
        process.env.OPENROUTER_LEGACY_SCHEME = flag;

        const res = await call("?code=secret-code-123&state=secret-state-xyz");

        expect(res.status).toBe(200);
        expect(res.headers.get("location")).toBeNull();
        expect(res.headers.get("content-type")).toBe("text/html; charset=utf-8");

        const body = await res.text();
        expect(body).toContain("Lull");
        expect(body).not.toContain("lull://");
        expect(body).not.toContain("secret-code-123");
        expect(body).not.toContain("secret-state-xyz");
      },
    );

    it("never reflects query parameters or markup in the fallback response", async () => {
      process.env.OPENROUTER_LEGACY_SCHEME = "false";

      const res = await call(
        "?code=%3Cscript%3Ealert(1)%3C%2Fscript%3E&state=st&error=access_denied&evil=1",
      );

      expect(res.status).toBe(200);
      expect(res.headers.get("location")).toBeNull();
      const body = await res.text();
      expect(body).not.toContain("<script>");
      expect(body).not.toContain("alert(1)");
      expect(body).not.toContain("access_denied");
      expect(body).not.toContain("lull://");
    });

    it("sets strict no-cache, no-referrer, no-framing, and CSP headers on the fallback page", async () => {
      process.env.OPENROUTER_LEGACY_SCHEME = "false";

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
});
