import { SignJWT } from "jose";
import { describe, expect, it } from "vitest";

import {
  bodyHash,
  createQStashClient,
  failureCallbackUrl,
  publicBaseUrl,
  QStashError,
  qstashFromEnv,
  type QStashConfig,
} from "./qstash";

const NOW = new Date("2026-12-08T12:00:00.000Z");
const URL = "https://lull.family/api/jobs/nudge";
const BODY = '{"nudgeId":"7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11"}';

interface Sent {
  url: string;
  method: string;
  headers: Record<string, string>;
  body: string | undefined;
}

/** A client whose requests go to `answer` and are recorded. */
function clientWith(
  answer: (sent: Sent) => Response | Promise<Response>,
  config: Partial<QStashConfig> = {},
) {
  const sent: Sent[] = [];
  const client = createQStashClient({
    token: "token-1",
    currentSigningKey: "sig_current",
    nextSigningKey: "sig_next",
    now: () => NOW,
    fetch: async (input, init) => {
      const request: Sent = {
        url: String(input),
        method: init?.method ?? "GET",
        headers: Object.fromEntries(new Headers(init?.headers)),
        body: typeof init?.body === "string" ? init.body : undefined,
      };
      sent.push(request);
      return answer(request);
    },
    ...config,
  });
  return { client, sent };
}

/** A signature like QStash's. Any claim can be changed. */
function sign(
  options: {
    key?: string;
    iss?: string;
    sub?: string;
    body?: string | null;
    issuedAt?: Date;
    alg?: "HS256" | "HS512";
  } = {},
): Promise<string> {
  const now = Math.floor((options.issuedAt ?? NOW).getTime() / 1000);
  const claims = options.body === null ? {} : { body: options.body ?? bodyHash(BODY) };
  return new SignJWT(claims)
    .setProtectedHeader({ alg: options.alg ?? "HS256", typ: "JWT" })
    .setIssuer(options.iss ?? "Upstash")
    .setSubject(options.sub ?? URL)
    .setIssuedAt(now)
    .setNotBefore(now)
    .setExpirationTime(now + 300)
    .sign(new TextEncoder().encode(options.key ?? "sig_current"));
}

describe("QStash client: publish", () => {
  it("posts the body to /v2/publish/<destination> with the delivery time in seconds", async () => {
    const { client, sent } = clientWith(() => Response.json({ messageId: "msg_1" }));

    const id = await client.publish({
      url: URL,
      body: BODY,
      notBefore: new Date("2026-12-08T15:00:00.900Z"),
      deduplicationId: "nudge-1",
    });

    expect(id).toBe("msg_1");
    expect(sent).toEqual([
      {
        url: `https://qstash.upstash.io/v2/publish/${URL}`,
        method: "POST",
        headers: {
          authorization: "Bearer token-1",
          "content-type": "application/json",
          "upstash-method": "POST",
          "upstash-not-before": "1796742000",
          "upstash-deduplication-id": "nudge-1",
          "upstash-retries": "3",
        },
        body: BODY,
      },
    ]);
  });

  it("sends Upstash-Failure-Callback when failureCallback is provided", async () => {
    const { client, sent } = clientWith(() => Response.json({ messageId: "msg_fc" }));

    const id = await client.publish({
      url: URL,
      body: BODY,
      notBefore: NOW,
      deduplicationId: "nudge-fc",
      failureCallback: "https://lull.family/api/jobs/qstash-failure",
    });

    expect(id).toBe("msg_fc");
    expect(sent[0]!.headers["upstash-failure-callback"]).toBe(
      "https://lull.family/api/jobs/qstash-failure",
    );
  });

  it("omits Upstash-Failure-Callback when failureCallback is not provided", async () => {
    const { client, sent } = clientWith(() => Response.json({ messageId: "msg_nofc" }));

    await client.publish({ url: URL, body: BODY, notBefore: NOW, deduplicationId: "n" });

    expect(sent[0]!.headers["upstash-failure-callback"]).toBeUndefined();
  });

  it("uses the regional URL Upstash gives with the token", async () => {
    const { client, sent } = clientWith(() => Response.json({ messageId: "msg_1" }), {
      baseUrl: "https://qstash-eu-central-1.upstash.io/",
    });

    await client.publish({ url: URL, body: BODY, notBefore: NOW, deduplicationId: "n" });

    expect(sent[0]!.url).toBe(`https://qstash-eu-central-1.upstash.io/v2/publish/${URL}`);
  });

  it("throws a QStashError that names the status and not the token", async () => {
    const { client } = clientWith(() => Response.json({ error: "quota" }, { status: 429 }));

    const error = await client
      .publish({ url: URL, body: BODY, notBefore: NOW, deduplicationId: "n" })
      .catch((caught: unknown) => caught);

    expect(error).toBeInstanceOf(QStashError);
    expect((error as QStashError).status).toBe(429);
    expect((error as Error).message).toBe("QStash publish failed (429)");
  });

  it("throws when the answer has no message id, or the request fails", async () => {
    const noId = clientWith(() => Response.json({}));
    await expect(
      noId.client.publish({ url: URL, body: BODY, notBefore: NOW, deduplicationId: "n" }),
    ).rejects.toThrow("QStash publish failed (200, no message id in the answer)");

    const offline = clientWith(() => {
      throw new TypeError("fetch failed for Bearer token-1");
    });
    await expect(
      offline.client.publish({ url: URL, body: BODY, notBefore: NOW, deduplicationId: "n" }),
    ).rejects.toThrow("QStash publish failed (TypeError)");
  });
});

describe("QStash client: cancel", () => {
  it("deletes the message", async () => {
    const { client, sent } = clientWith(() => new Response(null, { status: 202 }));

    await client.cancel("msg_1/a");

    expect(sent).toEqual([
      {
        url: "https://qstash.upstash.io/v2/messages/msg_1%2Fa",
        method: "DELETE",
        headers: { authorization: "Bearer token-1" },
        body: undefined,
      },
    ]);
  });

  it("is fine with a message that is already gone, and throws for another refusal", async () => {
    const gone = clientWith(() => Response.json({ error: "not found" }, { status: 404 }));
    await expect(gone.client.cancel("msg_1")).resolves.toBeUndefined();

    const refused = clientWith(() => Response.json({ error: "no" }, { status: 401 }));
    await expect(refused.client.cancel("msg_1")).rejects.toThrow("QStash cancel failed (401)");
  });
});

describe("QStash client: verify", () => {
  const { client } = clientWith(() => new Response(null));
  const verify = (signature: string | null, body = BODY, url = URL) =>
    client.verify({ signature, body, url });

  it("accepts QStash's signature for this body and this URL", async () => {
    expect(await verify(await sign())).toBe(true);
  });

  it("accepts a body hash with base64 padding, as some QStash versions send", async () => {
    expect(await verify(await sign({ body: `${bodyHash(BODY)}=` }))).toBe(true);
  });

  it("accepts the next signing key", async () => {
    expect(await verify(await sign({ key: "sig_next" }))).toBe(true);
  });

  it.each([
    ["no signature", async () => null],
    ["text that is not a JWT", async () => "not-a-jwt"],
    ["another key", () => sign({ key: "sig_other" })],
    ["another issuer", () => sign({ iss: "Someone" })],
    ["another URL", () => sign({ sub: "https://lull.family/api/jobs/other" })],
    ["another body", () => sign({ body: bodyHash("{}") })],
    ["no body claim", () => sign({ body: null })],
    ["an expired signature", () => sign({ issuedAt: new Date("2026-12-08T11:54:00.000Z") })],
    ["a signature from the future", () => sign({ issuedAt: new Date("2026-12-08T12:02:00.000Z") })],
    ["another algorithm", () => sign({ alg: "HS512" })],
  ])("refuses %s", async (_name, make) => {
    expect(await verify(await make())).toBe(false);
  });

  it("allows half a minute between QStash's clock and ours", async () => {
    expect(await verify(await sign({ issuedAt: new Date("2026-12-08T12:00:20.000Z") }))).toBe(true);
    expect(await verify(await sign({ issuedAt: new Date("2026-12-08T11:54:40.000Z") }))).toBe(true);
  });

  it("refuses the next key when none is configured", async () => {
    const single = clientWith(() => new Response(null), { nextSigningKey: undefined });
    const signature = await sign({ key: "sig_next" });
    expect(await single.client.verify({ signature, body: BODY, url: URL })).toBe(false);
  });
});

describe("qstashFromEnv", () => {
  it("needs the token and the current signing key", () => {
    expect(qstashFromEnv({})).toBeUndefined();
    expect(qstashFromEnv({ QSTASH_TOKEN: "t" })).toBeUndefined();
    expect(qstashFromEnv({ QSTASH_CURRENT_SIGNING_KEY: "k" })).toBeUndefined();
    expect(qstashFromEnv({ QSTASH_TOKEN: " ", QSTASH_CURRENT_SIGNING_KEY: "k" })).toBeUndefined();
    expect(qstashFromEnv({ QSTASH_TOKEN: "t", QSTASH_CURRENT_SIGNING_KEY: "k" })).toBeDefined();
  });

  it("reads QSTASH_URL and trims the values", async () => {
    const sent: string[] = [];
    const client = qstashFromEnv(
      {
        QSTASH_TOKEN: " t \n",
        QSTASH_CURRENT_SIGNING_KEY: "k",
        QSTASH_URL: "https://qstash-us-east-1.upstash.io ",
      },
      {
        fetch: async (input, init) => {
          sent.push(`${String(input)} ${new Headers(init?.headers).get("authorization")}`);
          return Response.json({ messageId: "m" });
        },
      },
    )!;

    await client.publish({ url: URL, body: BODY, notBefore: NOW, deduplicationId: "n" });

    expect(sent).toEqual([`https://qstash-us-east-1.upstash.io/v2/publish/${URL} Bearer t`]);
  });
});

describe("publicBaseUrl", () => {
  it("is PUBLIC_BASE_URL, without a trailing slash", () => {
    expect(publicBaseUrl({ PUBLIC_BASE_URL: "https://lull.family/" })).toBe("https://lull.family");
  });

  it("is the production domain on a Vercel production deploy", () => {
    expect(
      publicBaseUrl({ VERCEL_ENV: "production", VERCEL_PROJECT_PRODUCTION_URL: "lull.family" }),
    ).toBe("https://lull.family");
  });

  it("is nothing on a preview deploy or a developer machine, so they schedule no jobs", () => {
    expect(
      publicBaseUrl({ VERCEL_ENV: "preview", VERCEL_PROJECT_PRODUCTION_URL: "lull.family" }),
    ).toBeUndefined();
    expect(publicBaseUrl({})).toBeUndefined();
  });

  it("is nothing for a value that is not an origin", () => {
    expect(publicBaseUrl({ PUBLIC_BASE_URL: "lull.family" })).toBeUndefined();
    expect(publicBaseUrl({ PUBLIC_BASE_URL: "https://lull.family/api" })).toBeUndefined();
  });
});

describe("failureCallbackUrl", () => {
  it("builds the failure callback route from a base URL with or without trailing slashes", () => {
    expect(failureCallbackUrl("https://lull.family")).toBe(
      "https://lull.family/api/jobs/qstash-failure",
    );
    expect(failureCallbackUrl("https://lull.family/")).toBe(
      "https://lull.family/api/jobs/qstash-failure",
    );
    expect(failureCallbackUrl("https://lull.family///")).toBe(
      "https://lull.family/api/jobs/qstash-failure",
    );
  });
});
