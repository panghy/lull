import { afterEach, describe, expect, it, vi } from "vitest";

import { getDb, type Db } from "@/lib/db/client";
import { setDepsForTests } from "@/lib/deps";
import { createFakeApple, request } from "@/test/harness";

import { HttpError, MAX_BODY_BYTES, readJson, redactLogPath, route } from "./http";

describe("route", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
    setDepsForTests(undefined);
  });

  const call = (handler: () => Promise<Response>) =>
    route(handler)(new Request("http://lull.test/"), { params: Promise.resolve({}) });

  it("answers an HttpError with its status, code and message", async () => {
    const res = await call(async () => {
      throw new HttpError(409, "stale", "Too old.", { event: { id: "e1" } });
    });

    expect(res.status).toBe(409);
    expect(res.headers.get("cache-control")).toBe("no-store");
    expect(await res.json()).toEqual({
      error: { code: "stale", message: "Too old." },
      event: { id: "e1" },
    });
  });

  it("answers an unexpected error with a 500 that hides the cause, and logs it", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});

    const res = await call(async () => {
      throw new Error("password=hunter2 at 10.0.0.5");
    });

    expect(res.status).toBe(500);
    expect(await res.json()).toEqual({
      error: { code: "internal", message: "Something went wrong." },
    });
    expect(log).toHaveBeenCalledOnce();
  });

  it("redacts invite token path segments and raw invite tokens in error logs", async () => {
    const token = `lull_inv_${"A".repeat(43)}`;
    expect(redactLogPath(`https://lull.family/api/invites/${token}/preview`)).toBe(
      "/api/invites/[redacted]/preview",
    );
    expect(redactLogPath(`https://lull.family/api/invites/${token}/accept`)).toBe(
      "/api/invites/[redacted]/accept",
    );
    expect(redactLogPath(`https://lull.family/join/${token}`)).toBe("/join/[redacted]");
    expect(redactLogPath("https://lull.family/api/invites/not-a-prefixed-token/preview")).toBe(
      "/api/invites/[redacted]/preview",
    );
    expect(redactLogPath("https://lull.family/api/sync?since=4")).toBe("/api/sync");

    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    const res = await route(async () => {
      throw new Error(`boom handling ${token}`);
    })(new Request(`https://lull.family/api/invites/${token}/accept`, { method: "POST" }), {
      params: Promise.resolve({}),
    });

    expect(res.status).toBe(500);
    expect(log).toHaveBeenCalledOnce();
    const logged = JSON.stringify(log.mock.calls);
    expect(logged).toContain("/api/invites/[redacted]/accept");
    expect(logged).not.toContain(token);
  });

  it("answers 503 on a data route while the server has no database", async () => {
    vi.stubEnv("DATABASE_URL", "");
    const apple = await createFakeApple(() => new Date());
    setDepsForTests({
      get db(): Db {
        return getDb();
      },
      apple: apple.verifier,
      now: () => new Date(),
    });

    const signIn = await request("POST", "/api/auth/apple", {
      body: { identityToken: await apple.token() },
    });
    const sync = await request("GET", "/api/sync", { token: `lull_dt_${"x".repeat(43)}` });

    for (const res of [signIn, sync]) {
      expect(res.status).toBe(503);
      expect(res.body).toEqual({
        error: { code: "db_unavailable", message: expect.any(String) },
      });
    }
  });
});

describe("readJson", () => {
  const post = (body: string) => new Request("http://lull.test/", { method: "POST", body });

  it("parses a JSON body", async () => {
    expect(await readJson(post('{"a":1}'))).toEqual({ a: 1 });
  });

  it("refuses a body that is not JSON with a 400", async () => {
    await expect(readJson(post("{nope"))).rejects.toMatchObject({
      status: 400,
      code: "invalid_request",
    });
    await expect(readJson(post(""))).rejects.toMatchObject({ status: 400 });
  });

  it("refuses a huge body with a 413", async () => {
    await expect(readJson(post("x".repeat(MAX_BODY_BYTES + 1)))).rejects.toMatchObject({
      status: 413,
      code: "payload_too_large",
    });
  });
});
