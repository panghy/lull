import { describe, expect, it } from "vitest";

import { GET } from "./route";

const call = (query: string) => GET(new Request(`https://lull.family/openrouter/callback${query}`));

describe("GET /openrouter/callback", () => {
  it("hands the code and state back to the app through its own scheme", async () => {
    const res = await call("?code=abc123&state=xyz");

    expect(res.status).toBe(302);
    expect(res.headers.get("location")).toBe("lull://openrouter?code=abc123&state=xyz");
  });

  it("passes the code alone when there is no state", async () => {
    const res = await call("?code=abc123");

    expect(res.headers.get("location")).toBe("lull://openrouter?code=abc123");
  });

  it("says error=missing_code when OpenRouter sent no code", async () => {
    const res = await call("");

    expect(res.status).toBe(302);
    expect(res.headers.get("location")).toBe("lull://openrouter?error=missing_code");
  });

  it("passes nothing else on: only code and state go to the app", async () => {
    const res = await call("?code=c&state=s&evil=1&redirect=https://x.test");

    expect(res.headers.get("location")).toBe("lull://openrouter?code=c&state=s");
  });

  it("encodes the values", async () => {
    const res = await call("?code=a%26b%3Dc");

    expect(res.headers.get("location")).toBe("lull://openrouter?code=a%26b%3Dc");
  });

  it("does not pass on a code or state that is too long", async () => {
    const res = await call(`?code=${"a".repeat(2049)}&state=s`);

    expect(res.headers.get("location")).toBe("lull://openrouter?error=missing_code");
    const noState = await call(`?code=c&state=${"s".repeat(2049)}`);
    expect(noState.headers.get("location")).toBe("lull://openrouter?code=c");
    expect((await call(`?code=${"a".repeat(2048)}`)).headers.get("location")).toContain("code=");
  });

  it("is never cached and is not indexed", async () => {
    const res = await call("?code=c");

    expect(res.headers.get("cache-control")).toBe("no-store");
    expect(res.headers.get("x-robots-tag")).toBe("noindex");
  });

  it("does not leak the code in a referrer", async () => {
    expect((await call("?code=c")).headers.get("referrer-policy")).toBe("no-referrer");
  });
});
