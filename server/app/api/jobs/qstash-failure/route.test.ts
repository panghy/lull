import { readFileSync } from "node:fs";
import path from "node:path";

import { SignJWT } from "jose";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { setDepsForTests, type Deps } from "@/lib/deps";
import { bodyHash, createQStashClient } from "@/lib/qstash";

import { maxDuration, POST } from "./route";

const NOW = new Date("2026-12-08T12:00:00.000Z");
const PUBLIC_BASE_URL = "https://lull.test";
const FAILURE_URL = `${PUBLIC_BASE_URL}/api/jobs/qstash-failure`;
const CURRENT_KEY = "sig_current_failure_test";
const NEXT_KEY = "sig_next_failure_test";

async function sign(
  body: string,
  options: { key?: string; url?: string; issuedAt?: Date } = {},
): Promise<string> {
  const now = Math.floor((options.issuedAt ?? NOW).getTime() / 1000);
  return new SignJWT({ body: bodyHash(body) })
    .setProtectedHeader({ alg: "HS256", typ: "JWT" })
    .setIssuer("Upstash")
    .setSubject(options.url ?? FAILURE_URL)
    .setIssuedAt(now)
    .setNotBefore(now)
    .setExpirationTime(now + 300)
    .sign(new TextEncoder().encode(options.key ?? CURRENT_KEY));
}

function callRoute(body: string, signature?: string): Promise<Response> {
  const headers = new Headers({ "content-type": "application/json" });
  if (signature !== undefined) headers.set("upstash-signature", signature);
  const req = new Request(FAILURE_URL, { method: "POST", headers, body });
  return POST(req, { params: Promise.resolve({}) });
}

describe("POST /api/jobs/qstash-failure", () => {
  let errorSpy: ReturnType<typeof vi.spyOn>;

  beforeEach(() => {
    errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
    const qstash = createQStashClient({
      token: "test-token",
      currentSigningKey: CURRENT_KEY,
      nextSigningKey: NEXT_KEY,
      now: () => NOW,
    });
    setDepsForTests({
      qstash,
      publicBaseUrl: PUBLIC_BASE_URL,
      now: () => NOW,
    } as Deps);
  });

  afterEach(() => {
    errorSpy.mockRestore();
    setDepsForTests(undefined);
  });

  it("exports maxDuration = 15 and has zero database imports", () => {
    expect(maxDuration).toBe(15);
    const routeSource = readFileSync(path.resolve(import.meta.dirname, "route.ts"), "utf8");
    expect(routeSource).not.toMatch(/@\/lib\/db|drizzle-orm|from\s+["']pg["']/);
  });

  it("returns 503 with zero logs when QStash or publicBaseUrl is unconfigured", async () => {
    setDepsForTests({ now: () => NOW } as Deps);
    const body = JSON.stringify({ status: 500 });
    const res = await callRoute(body, await sign(body));

    expect(res.status).toBe(503);
    expect(await res.json()).toMatchObject({ error: { code: "push_unavailable" } });
    expect(errorSpy).not.toHaveBeenCalled();
  });

  it.each([
    ["missing signature", async () => undefined],
    ["wrong signing key", async (b: string) => sign(b, { key: "sig_wrong_key" })],
    ["wrong destination URL", async (b: string) => sign(b, { url: `${PUBLIC_BASE_URL}/api/jobs/nudge` })],
    ["signature for a different body", async () => sign('{"other":true}')],
  ])("returns 401 with zero logs on %s", async (_label, makeSig) => {
    const body = JSON.stringify({ status: 503, sourceMessageId: "msg_1" });
    const res = await callRoute(body, await makeSig(body));

    expect(res.status).toBe(401);
    expect(await res.json()).toMatchObject({ error: { code: "invalid_signature" } });
    expect(errorSpy).not.toHaveBeenCalled();
  });

  it("logs strictly allowlisted structured fields and never logs body, headers, callerIP, query strings, or free text", async () => {
    const nudgeId = "7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11";
    const sensitiveSourceBody = Buffer.from(
      JSON.stringify({
        nudgeId,
        babyId: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
        babyName: "SECRET_BABY_NAME",
        freeText: "SENSITIVE_FREE_TEXT_SHOULD_NEVER_LOG",
      }),
      "utf8",
    ).toString("base64");

    const payload = {
      status: 503,
      body: Buffer.from("SECRET_RESPONSE_BODY_TEXT", "utf8").toString("base64"),
      header: {
        "set-cookie": ["session=SECRET_COOKIE_VALUE"],
        authorization: ["Bearer SECRET_RESPONSE_AUTH"],
      },
      retried: 3,
      maxRetries: 3,
      sourceMessageId: "msg_dead_123",
      dlqId: "dlq_abc_999",
      url: "https://lull.test/api/jobs/nudge?secretQuery=DO_NOT_LOG_QUERY",
      method: "POST",
      sourceHeader: {
        "upstash-signature": ["SECRET_UPSTASH_JWT"],
        "x-api-key": ["SECRET_SOURCE_HEADER"],
      },
      sourceBody: sensitiveSourceBody,
      callerIP: "203.0.113.42",
    };
    const raw = JSON.stringify(payload);

    const res = await callRoute(raw, await sign(raw));

    expect(res.status).toBe(200);
    expect(errorSpy).toHaveBeenCalledTimes(1);
    expect(errorSpy).toHaveBeenCalledWith("qstash job failed permanently", {
      event: "qstash_job_failed",
      sourceMessageId: "msg_dead_123",
      dlqId: "dlq_abc_999",
      jobPath: "/api/jobs/nudge",
      status: 503,
      retried: 3,
      maxRetries: 3,
      nudgeId,
    });

    const logged = JSON.stringify(errorSpy.mock.calls);
    for (const forbidden of [
      "SECRET_RESPONSE_BODY_TEXT",
      "SECRET_COOKIE_VALUE",
      "SECRET_RESPONSE_AUTH",
      "SECRET_UPSTASH_JWT",
      "SECRET_SOURCE_HEADER",
      "DO_NOT_LOG_QUERY",
      "203.0.113.42",
      "SECRET_BABY_NAME",
      "SENSITIVE_FREE_TEXT_SHOULD_NEVER_LOG",
      "lull.test",
      "sourceHeader",
      "callerIP",
      "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
    ]) {
      expect(logged).not.toContain(forbidden);
    }
  });

  it("extracts valid jobId UUID for live-activity failures and supports the next signing key", async () => {
    const jobId = "12345678-9abc-4def-8012-3456789abcde";
    const payload = {
      status: 500,
      retried: 3,
      maxRetries: 3,
      sourceMessageId: "msg_la_1",
      dlqId: "dlq_la_1",
      url: "https://lull.test/api/jobs/live-activity?foo=bar",
      sourceBody: Buffer.from(JSON.stringify({ jobId }), "utf8").toString("base64"),
    };
    const raw = JSON.stringify(payload);

    const res = await callRoute(raw, await sign(raw, { key: NEXT_KEY }));

    expect(res.status).toBe(200);
    expect(errorSpy).toHaveBeenCalledWith("qstash job failed permanently", {
      event: "qstash_job_failed",
      sourceMessageId: "msg_la_1",
      dlqId: "dlq_la_1",
      jobPath: "/api/jobs/live-activity",
      status: 500,
      retried: 3,
      maxRetries: 3,
      jobId,
    });
  });

  it("always returns 200 on valid signature even when body JSON is malformed", async () => {
    const raw = "{not valid json at all";
    const res = await callRoute(raw, await sign(raw));

    expect(res.status).toBe(200);
    expect(errorSpy).toHaveBeenCalledTimes(1);
    expect(errorSpy).toHaveBeenCalledWith("qstash job failed permanently", {
      event: "qstash_job_failed",
      sourceMessageId: null,
      dlqId: null,
      jobPath: null,
      status: null,
      retried: null,
      maxRetries: null,
    });
    expect(JSON.stringify(errorSpy.mock.calls)).not.toContain("not valid json");
  });

  it("always returns 200 and omits jobId/nudgeId when sourceBody is malformed or contains non-UUIDs", async () => {
    const payload = {
      status: 502,
      retried: 3,
      maxRetries: 3,
      sourceMessageId: "msg_bad_src",
      dlqId: "dlq_bad_src",
      url: "not-a-valid-url",
      sourceBody: Buffer.from(
        JSON.stringify({ jobId: "not-a-uuid-secret", nudgeId: "also-not-a-uuid" }),
        "utf8",
      ).toString("base64"),
    };
    const raw = JSON.stringify(payload);
    const res = await callRoute(raw, await sign(raw));

    expect(res.status).toBe(200);
    expect(errorSpy).toHaveBeenCalledWith("qstash job failed permanently", {
      event: "qstash_job_failed",
      sourceMessageId: "msg_bad_src",
      dlqId: "dlq_bad_src",
      jobPath: null,
      status: 502,
      retried: 3,
      maxRetries: 3,
    });
    const logged = JSON.stringify(errorSpy.mock.calls);
    expect(logged).not.toContain("not-a-uuid-secret");
    expect(logged).not.toContain("also-not-a-uuid");
    expect(logged).not.toContain("not-a-valid-url");
  });
});
