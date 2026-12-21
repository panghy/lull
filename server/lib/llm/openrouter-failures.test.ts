/**
 * LUL-119: what a failed OpenRouter call is taken for. The HTTP status alone is not enough:
 * OpenRouter sends passing routing and provider failures as 4xx too ("No endpoints found", an
 * upstream provider error), and those must not read as "pick another model".
 */
import { describe, expect, it } from "vitest";

import {
  classifyFailure,
  createOpenRouterClient,
  failureOutcome,
  isModelProblem,
  OpenRouterError,
  outcomeKind,
  RETRY_AFTER_CAP_MS,
  TRANSIENT_RETRY_MAX_MS,
  TRANSIENT_RETRY_MIN_BUDGET_MS,
  TRANSIENT_RETRY_MIN_MS,
  transientRetryDelayMs,
} from "./openrouter";

const KEY = "sk-or-v1-secret-key-0000000000000000000000";
const MODEL = "anthropic/claude-sonnet-5.5";

/** One answer of OpenRouter, sent through the real client, as the error it throws. */
async function failed(
  status: number,
  body: unknown,
  headers: Record<string, string> = {},
  key: string = KEY,
): Promise<OpenRouterError> {
  const openrouter = createOpenRouterClient({
    fetch: async () =>
      new Response(typeof body === "string" ? body : JSON.stringify(body), {
        status,
        headers: {
          "content-type": typeof body === "string" ? "text/html" : "application/json",
          ...headers,
        },
      }),
  });
  try {
    await openrouter.chat(key, { model: MODEL, messages: [{ role: "user", content: "hi" }] });
  } catch (error) {
    if (error instanceof OpenRouterError) return error;
    throw error;
  }
  throw new Error("expected the call to fail");
}

const error = (code: number | string, message: string, metadata?: Record<string, unknown>) => ({
  error: { code, message, ...(metadata ? { metadata } : {}) },
});

/** A provider failure as OpenRouter documents it: `metadata.provider_name` and `metadata.raw`. */
const PROVIDER = {
  provider_name: "Anthropic",
  raw: '{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}',
};
/** A moderation refusal as OpenRouter documents it: `metadata.reasons` and `flagged_input`. */
const MODERATION = {
  reasons: ["violence"],
  flagged_input: "the parent's words…",
  provider_name: "OpenAI",
  model_slug: "openai/gpt-6.1-sol",
};

describe("LUL-119: what a failed OpenRouter answer is taken for", () => {
  it.each<
    [
      what: string,
      status: number,
      body: unknown,
      kind: string,
      transient: boolean,
      outcome: string,
      modelProblem: boolean,
    ]
  >([
    // Passing: tried once more, and never "pick another model".
    [
      "404 no endpoints found",
      404,
      error(404, `No endpoints found for ${MODEL}.`),
      "unavailable",
      true,
      "unavailable:404:no_endpoints",
      false,
    ],
    [
      "404 no allowed providers",
      404,
      error(404, "No allowed providers are available for the selected model."),
      "unavailable",
      true,
      "unavailable:404:no_endpoints",
      false,
    ],
    [
      "400 with provider metadata",
      400,
      error(400, "Provider returned error", PROVIDER),
      "unavailable",
      true,
      "unavailable:400:provider_error",
      false,
    ],
    [
      "422 with provider metadata",
      422,
      error(422, "Provider returned error", PROVIDER),
      "unavailable",
      true,
      "unavailable:422:provider_error",
      false,
    ],
    ["429 rate limited", 429, error(429, "Rate limit exceeded"), "unavailable", true, "unavailable:429", false],
    ["408 timed out", 408, error(408, "Request timed out"), "timeout", true, "timeout:408", false],
    ["502 bad gateway", 502, error(502, "Bad gateway"), "unavailable", true, "unavailable:502", false],
    [
      "502 with provider metadata",
      502,
      error(502, "Provider returned error", PROVIDER),
      "unavailable",
      true,
      "unavailable:502:provider_error",
      false,
    ],
    [
      "503 no provider available",
      503,
      error(503, "No available model provider that meets your routing requirements"),
      "unavailable",
      true,
      "unavailable:503:no_endpoints",
      false,
    ],
    [
      "404 with a body that is not JSON",
      404,
      "<html><body><h1>404 Not Found</h1></body></html>",
      "unavailable",
      true,
      "unavailable:404",
      false,
    ],
    [
      "502 with a body that is not JSON",
      502,
      "<html><body>Bad gateway</body></html>",
      "unavailable",
      true,
      "unavailable:502",
      false,
    ],
    // Unsure: a 4xx that names nothing. Tried once more, then the calm line.
    ["400 that names nothing", 400, error(400, "Bad request"), "unavailable", true, "unavailable:400", false],
    // Lasting, and the model (or what the parent's OpenRouter settings leave of it) is the
    // problem: no provider of this model can do what Lull needs. No retry, the model line.
    [
      "404 no endpoints found that support tool use",
      404,
      error(404, "No endpoints found that support tool use."),
      "rejected",
      false,
      "rejected:404:no_tool_endpoints",
      true,
    ],
    [
      "404 no endpoints found that support another parameter",
      404,
      error(404, "No endpoints found that support the provided 'reasoning' parameter."),
      "rejected",
      false,
      "rejected:404:no_capable_endpoints",
      true,
    ],
    [
      "404 no endpoints found matching the data policy",
      404,
      error(
        404,
        "No endpoints found matching your data policy (Paid model training). Configure: https://openrouter.ai/settings/privacy",
      ),
      "rejected",
      false,
      "rejected:404:data_policy",
      true,
    ],
    // Lasting, and trying again cannot help (the same request is as long the next time), but
    // it is not the model id: no retry, no backoff, the calm line.
    [
      "400 over the model's context length",
      400,
      error(
        400,
        "This endpoint's maximum context length is 200000 tokens. However, you requested about 250000 tokens.",
      ),
      "rejected",
      false,
      "rejected:400:context_length",
      false,
    ],
    // Lasting, and the model is the problem: no retry, "pick another model".
    [
      "400 invalid model id",
      400,
      error(400, "anthropic/claude-nope is not a valid model ID"),
      "rejected",
      false,
      "rejected:400:invalid_model",
      true,
    ],
    [
      "404 model not found",
      404,
      error(404, "Model anthropic/claude-nope not found"),
      "rejected",
      false,
      "rejected:404:model_not_found",
      true,
    ],
    [
      "404 the model does not exist",
      404,
      error(404, "The model `anthropic/claude-nope` does not exist"),
      "rejected",
      false,
      "rejected:404:model_not_found",
      true,
    ],
    [
      "403 no access to the model",
      403,
      error(403, "You do not have access to the model openai/gpt-6.1-sol"),
      "rejected",
      false,
      "rejected:403:model_no_access",
      true,
    ],
    [
      "403 the model is not available in the region",
      403,
      error(403, "This model is not available in your region."),
      "rejected",
      false,
      "rejected:403:model_no_access",
      true,
    ],
    // Lasting, but about this message, not the key and not the model: no retry, the calm line.
    [
      "403 moderation",
      403,
      error(403, "Your chosen model requires moderation and your input was flagged", MODERATION),
      "rejected",
      false,
      "rejected:403:moderation",
      false,
    ],
    // Lasting, the key or the credit: as before.
    ["403 about the key", 403, error(403, "Key disabled"), "invalid_key", false, "invalid_key:403", false],
    ["401", 401, error(401, "No auth credentials found"), "invalid_key", false, "invalid_key:401", false],
    ["402", 402, error(402, "Insufficient credits"), "no_credit", false, "no_credit:402", false],
  ])("%s", async (_what, status, body, kind, transient, outcome, modelProblem) => {
    const thrown = await failed(status, body);

    expect(thrown.kind).toBe(kind);
    expect(thrown.status).toBe(status);
    expect(thrown.transient).toBe(transient);
    expect(failureOutcome(thrown)).toBe(outcome);
    expect(isModelProblem(thrown)).toBe(modelProblem);
    // The same answer from the function alone, as the table of the PR says it.
    const parsed = typeof body === "string" ? undefined : (body as { error: unknown }).error;
    expect(classifyFailure(status, parsed)).toMatchObject({ kind, transient });
  });

  it("reads a 200 answer with an error body, and a string code, the same way", async () => {
    const provider = await failed(200, error(502, "Provider returned error", PROVIDER));
    expect(provider.kind).toBe("unavailable");
    expect(provider.transient).toBe(true);
    expect(failureOutcome(provider)).toBe("unavailable:502:provider_error");

    const named = await failed(200, error("server_error", "Provider disconnected"));
    expect(named.kind).toBe("unavailable");
    expect(failureOutcome(named)).toBe("unavailable:502:server_error");
  });

  it("keeps the plain kinds for failures without an HTTP status", () => {
    expect(failureOutcome(new OpenRouterError("unavailable", "OpenRouter could not be reached"))).toBe(
      "unavailable",
    );
    expect(
      failureOutcome(new OpenRouterError("timeout", "no data", undefined, "idle_timeout")),
    ).toBe("timeout");
    expect(failureOutcome(new OpenRouterError("cancelled", "cancelled"))).toBe("cancelled");
    // A network failure passes; a time-out has used its time and is not tried again in the turn.
    expect(new OpenRouterError("unavailable", "OpenRouter could not be reached").transient).toBe(true);
    expect(new OpenRouterError("timeout", "no data", undefined, "idle_timeout").transient).toBe(false);
    expect(new OpenRouterError("cancelled", "cancelled").transient).toBe(false);
  });

  it("sanitizes the code to [a-z0-9_], at most 40 characters, and never holds the message", async () => {
    const thrown = await failed(
      500,
      error(
        `Server Error!! ${KEY} <b>Bold</b> ${"x".repeat(80)}`,
        "SECRETWORD the parent said something private about Mila",
        { raw: "SECRETRAW from the provider", provider_name: "Secret Provider" },
      ),
    );

    const outcome = failureOutcome(thrown);
    expect(outcome).toMatch(/^unavailable:500:[a-z0-9_]{1,40}$/);
    expect(outcome).not.toContain("secret_key_0000");
    expect(outcome.toLowerCase()).not.toContain("secretword");
    expect(outcome.toLowerCase()).not.toContain("secretraw");
    expect(outcome.toLowerCase()).not.toContain("secret_provider");
    expect(outcome).not.toContain("Mila");
    expect(outcome).not.toContain(KEY);

    // Every outcome of the table above has the same shape.
    for (const [status, body] of [
      [404, error(404, "No endpoints found for a/b: with SECRETWORD inside")],
      [400, error(400, "SECRETWORD is not a valid model ID")],
      [403, error(403, "flagged", MODERATION)],
    ] as const) {
      const text = failureOutcome(await failed(status, body));
      expect(text).toMatch(/^[a-z_]+:\d{3}(:[a-z0-9_]{1,40})?$/);
      expect(text.toLowerCase()).not.toContain("secretword");
    }
  });

  it("drops a code that is only digits: the status is there already", async () => {
    expect(failureOutcome(await failed(400, error("400", "Bad request")))).toBe("unavailable:400");
    expect(failureOutcome(await failed(200, error("502", "Bad gateway")))).toBe("unavailable:502");
    expect(classifyFailure(400, { code: "0042", message: "Bad request" }).code).toBeNull();
    expect(classifyFailure(400, { code: "e42", message: "Bad request" }).code).toBe("e42");
  });

  it("strips the caller's key from the code, whatever the key looks like", async () => {
    // Not shaped like an OpenRouter key, so only knowing the key itself can take it out.
    const oddKey = "customkey-ABC123456789";
    const thrown = await failed(500, error(`upstream ${oddKey} failed`, "down"), {}, oddKey);
    const outcome = failureOutcome(thrown);
    expect(outcome).toMatch(/^unavailable:500:[a-z0-9_]{1,40}$/);
    expect(outcome).not.toContain("customkey");
    expect(outcome).not.toContain("abc123456789");
    expect(classifyFailure(500, { code: `x ${oddKey} y` }, oddKey).code).toBe("x_key_y");
  });

  it("gives the kind of an outcome back, with or without the detail", () => {
    expect(outcomeKind("ok")).toBe("ok");
    expect(outcomeKind(null)).toBe("ok");
    expect(outcomeKind("timeout")).toBe("timeout");
    expect(outcomeKind("unavailable:429")).toBe("unavailable");
    expect(outcomeKind("rejected:404:no_endpoints")).toBe("rejected");
    expect(outcomeKind("unavailable:404:no_endpoints")).toBe("unavailable");
  });
});

describe("LUL-119: Retry-After and the wait before the one retry", () => {
  it("reads Retry-After in seconds, and leaves it out when OpenRouter sends none", async () => {
    expect((await failed(429, error(429, "Rate limit exceeded"), { "retry-after": "2" })).retryAfterMs).toBe(
      2_000,
    );
    expect((await failed(429, error(429, "Rate limit exceeded"))).retryAfterMs).toBeUndefined();
    expect(
      (await failed(503, error(503, "Service unavailable"), { "retry-after": "nonsense" })).retryAfterMs,
    ).toBeUndefined();
  });

  it("reads Retry-After as an HTTP date", async () => {
    const inFour = new Date(Date.now() + 4_000).toUTCString();
    const thrown = await failed(429, error(429, "Rate limit exceeded"), { "retry-after": inFour });
    expect(thrown.retryAfterMs).toBeGreaterThan(2_000);
    expect(thrown.retryAfterMs).toBeLessThanOrEqual(4_000);
  });

  const transient = (retryAfterMs?: number) =>
    new OpenRouterError("unavailable", "OpenRouter answered 429: slow down", 429, undefined, {
      transient: true,
      ...(retryAfterMs === undefined ? {} : { retryAfterMs }),
    });

  it("waits a short jittered while, between 300 and 900 ms", () => {
    expect(TRANSIENT_RETRY_MIN_MS).toBe(300);
    expect(TRANSIENT_RETRY_MAX_MS).toBe(900);
    expect(transientRetryDelayMs(transient(), 90_000, () => 0)).toBe(300);
    expect(transientRetryDelayMs(transient(), 90_000, () => 0.5)).toBe(600);
    expect(transientRetryDelayMs(transient(), 90_000, () => 0.999999)).toBeLessThanOrEqual(900);
  });

  it("honours Retry-After when it is longer than the jitter", () => {
    expect(transientRetryDelayMs(transient(2_000), 90_000, () => 0.5)).toBe(2_000);
    expect(transientRetryDelayMs(transient(100), 90_000, () => 0.5)).toBe(600);
  });

  it("skips the retry when Retry-After is over the cap, or the turn has too little time left", () => {
    expect(transientRetryDelayMs(transient(RETRY_AFTER_CAP_MS), 90_000, () => 0)).toBe(RETRY_AFTER_CAP_MS);
    expect(transientRetryDelayMs(transient(RETRY_AFTER_CAP_MS + 1), 90_000, () => 0)).toBeNull();
    expect(transientRetryDelayMs(transient(120_000), 90_000, () => 0)).toBeNull();
    // After the wait the second call still needs its time.
    expect(transientRetryDelayMs(transient(), TRANSIENT_RETRY_MIN_BUDGET_MS + 299, () => 0)).toBeNull();
    expect(transientRetryDelayMs(transient(), TRANSIENT_RETRY_MIN_BUDGET_MS + 300, () => 0)).toBe(300);
    expect(transientRetryDelayMs(transient(2_000), TRANSIENT_RETRY_MIN_BUDGET_MS + 1_000, () => 0)).toBeNull();
  });

  it("never retries what does not pass on its own", () => {
    const lasting = new OpenRouterError("rejected", "not a valid model ID", 400, undefined, {
      code: "invalid_model",
      transient: false,
    });
    expect(transientRetryDelayMs(lasting, 90_000, () => 0)).toBeNull();
    expect(
      transientRetryDelayMs(new OpenRouterError("cancelled", "cancelled"), 90_000, () => 0),
    ).toBeNull();
    expect(
      transientRetryDelayMs(
        new OpenRouterError("timeout", "no data", undefined, "idle_timeout"),
        90_000,
        () => 0,
      ),
    ).toBeNull();
  });
});
