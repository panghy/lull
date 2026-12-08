import { afterEach, describe, expect, it, vi } from "vitest";

import { GET } from "./route";

describe("GET /api/health", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
  });

  it("returns ok with the service name", async () => {
    const res = GET();

    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ ok: true, service: "lull-server" });
  });

  it("reports the deployed commit so a deploy can be matched to a push", async () => {
    vi.stubEnv("VERCEL_GIT_COMMIT_SHA", "abc1234");

    expect(await GET().json()).toMatchObject({ commit: "abc1234" });
  });

  it("reports a null commit outside Vercel", async () => {
    vi.stubEnv("VERCEL_GIT_COMMIT_SHA", "");

    expect(await GET().json()).toMatchObject({ commit: null });
  });

  it("is never cached", () => {
    expect(GET().headers.get("cache-control")).toBe("no-store");
  });
});
