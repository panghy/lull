import { describe, expect, it } from "vitest";

import { GET } from "./route";

const call = (query: string) => GET(new Request(`https://lull.family/openrouter/callback${query}`));

describe("GET /openrouter/callback", () => {
  it("returns a static HTML fallback page and never redirects to a custom URL scheme", async () => {
    const res = await call("?code=secret-code-123&state=secret-state-xyz");

    expect(res.status).toBe(200);
    expect(res.headers.get("location")).toBeNull();
    expect(res.headers.get("content-type")).toBe("text/html; charset=utf-8");

    const body = await res.text();
    expect(body).toContain("Lull");
    expect(body).not.toContain("lull://");
    expect(body).not.toContain("secret-code-123");
    expect(body).not.toContain("secret-state-xyz");
  });

  it("never reflects query parameters or markup in the response", async () => {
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

  it("handles missing code and state with the same non-redirecting fallback", async () => {
    const res = await call("");

    expect(res.status).toBe(200);
    expect(res.headers.get("location")).toBeNull();
    expect(await res.text()).not.toContain("lull://");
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
