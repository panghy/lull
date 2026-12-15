import { createServer, type Http2Server } from "node:http2";
import type { AddressInfo } from "node:net";

import { exportPKCS8, generateKeyPair, jwtVerify } from "jose";
import { afterEach, beforeAll, describe, expect, it } from "vitest";

import {
  apnsFromEnv,
  createApnsClient,
  http2Transport,
  type ApnsRequest,
  type ApnsResponse,
} from "./apns";

const TOKEN = "ab".repeat(32);
let privateKey: string;
let publicKey: CryptoKey;

beforeAll(async () => {
  const pair = await generateKeyPair("ES256", { extractable: true });
  privateKey = await exportPKCS8(pair.privateKey);
  publicKey = pair.publicKey;
});

/** A client whose requests go to `answer` and are recorded. The clock can be moved. */
function clientWith(answer: (sent: ApnsRequest) => ApnsResponse | Promise<ApnsResponse>) {
  const sent: ApnsRequest[] = [];
  const clock = { now: new Date("2026-12-08T12:00:00.000Z") };
  const client = createApnsClient({
    teamId: "TEAM123456",
    keyId: "KEY1234567",
    privateKey,
    topic: "baby.lull.app",
    now: () => clock.now,
    transport: async (request) => {
      sent.push(request);
      return answer(request);
    },
  });
  return { client, sent, clock };
}

const ok = (): ApnsResponse => ({ status: 200, headers: { "apns-id": "id-1" }, body: "" });
const refusal = (status: number, reason: string): ApnsResponse => ({
  status,
  headers: {},
  body: JSON.stringify({ reason }),
});
const notification = {
  deviceToken: TOKEN,
  environment: "production" as const,
  payload: { aps: { alert: { title: "Wake him now", body: "Lights up." } }, decisionId: "d-1" },
};

describe("APNs client", () => {
  it("posts an alert push to the device, signed with the team's key", async () => {
    const { client, sent } = clientWith(ok);

    const result = await client.send({
      ...notification,
      collapseId: "wake.sleep-1",
      expiresAt: new Date("2026-12-08T12:30:00.500Z"),
    });

    expect(result).toEqual({ ok: true, apnsId: "id-1" });
    expect(sent).toHaveLength(1);
    const { authorization, ...headers } = sent[0]!.headers;
    expect(sent[0]).toMatchObject({
      origin: "https://api.push.apple.com",
      path: `/3/device/${TOKEN}`,
      body: JSON.stringify(notification.payload),
    });
    expect(headers).toEqual({
      "apns-topic": "baby.lull.app",
      "apns-push-type": "alert",
      "apns-priority": "10",
      "apns-collapse-id": "wake.sleep-1",
      "apns-expiration": "1796733000",
      "content-type": "application/json",
    });

    // The provider token: ES256, the key id in the header, the team as issuer, issued now.
    const jwt = /^bearer (.+)$/.exec(authorization!)![1]!;
    const { payload, protectedHeader } = await jwtVerify(jwt, publicKey, {
      currentDate: new Date("2026-12-08T12:00:00.000Z"),
    });
    expect(protectedHeader).toEqual({ alg: "ES256", kid: "KEY1234567" });
    expect(payload).toEqual({ iss: "TEAM123456", iat: 1796731200 });
  });

  it("sends a sandbox device to Apple's sandbox, and leaves out the optional headers", async () => {
    const { client, sent } = clientWith(ok);

    await client.send({ ...notification, environment: "sandbox" });

    expect(sent[0]!.origin).toBe("https://api.sandbox.push.apple.com");
    expect(sent[0]!.headers).not.toHaveProperty("apns-collapse-id");
    expect(sent[0]!.headers).not.toHaveProperty("apns-expiration");
  });

  it("sends a background push with apns-push-type background and priority 5 by default", async () => {
    const { client, sent } = clientWith(ok);
    const payload = { aps: { "content-available": 1 }, kind: "sync" };

    const result = await client.send({
      deviceToken: TOKEN,
      environment: "production",
      payload,
      pushType: "background",
      collapseId: "sync",
    });

    expect(result).toEqual({ ok: true, apnsId: "id-1" });
    expect(sent).toHaveLength(1);
    const { authorization: _auth, ...headers } = sent[0]!.headers;
    expect(headers).toEqual({
      "apns-topic": "baby.lull.app",
      "apns-push-type": "background",
      "apns-priority": "5",
      "apns-collapse-id": "sync",
      "content-type": "application/json",
    });
    expect(JSON.parse(sent[0]!.body)).toEqual(payload);
  });

  it("sends a liveactivity push with .push-type.liveactivity topic and priority 10 by default", async () => {
    const { client, sent } = clientWith(ok);
    const payload = {
      aps: {
        timestamp: 1796731200,
        event: "update",
        "content-state": { schemaVersion: 1, phase: "nap" },
      },
    };

    const result = await client.send({
      deviceToken: TOKEN,
      environment: "production",
      payload,
      pushType: "liveactivity",
    });

    expect(result).toEqual({ ok: true, apnsId: "id-1" });
    expect(sent).toHaveLength(1);
    const { authorization: _auth, ...headers } = sent[0]!.headers;
    expect(headers).toEqual({
      "apns-topic": "baby.lull.app.push-type.liveactivity",
      "apns-push-type": "liveactivity",
      "apns-priority": "10",
      "content-type": "application/json",
    });

    await client.send({
      deviceToken: TOKEN,
      environment: "sandbox",
      payload,
      pushType: "liveactivity",
      priority: 5,
    });
    expect(sent[1]!.origin).toBe("https://api.sandbox.push.apple.com");
    expect(sent[1]!.headers["apns-priority"]).toBe("5");
    expect(sent[1]!.headers["apns-topic"]).toBe("baby.lull.app.push-type.liveactivity");
  });

  it("reuses the provider token for 40 minutes, then makes a new one", async () => {
    const { client, sent, clock } = clientWith(ok);

    await client.send(notification);
    clock.now = new Date("2026-12-08T12:39:00.000Z");
    await client.send(notification);
    clock.now = new Date("2026-12-08T12:41:00.000Z");
    await client.send(notification);

    const tokens = sent.map((request) => request.headers.authorization);
    expect(tokens[1]).toBe(tokens[0]);
    expect(tokens[2]).not.toBe(tokens[0]);
  });

  it.each([
    [410, "Unregistered", { unregistered: true, retryable: false }],
    [400, "BadDeviceToken", { unregistered: true, retryable: false }],
    [400, "DeviceTokenNotForTopic", { unregistered: true, retryable: false }],
    [400, "BadCollapseId", { unregistered: false, retryable: false }],
    [403, "InvalidProviderToken", { unregistered: false, retryable: false }],
    [429, "TooManyRequests", { unregistered: false, retryable: true }],
    [500, "InternalServerError", { unregistered: false, retryable: true }],
    [503, "ServiceUnavailable", { unregistered: false, retryable: true }],
  ])("reports %i %s", async (status, reason, flags) => {
    const { client } = clientWith(() => refusal(status, reason));

    expect(await client.send(notification)).toEqual({ ok: false, status, reason, ...flags });
  });

  it("makes a new provider token after Apple calls the old one expired", async () => {
    let calls = 0;
    const { client, sent } = clientWith(() =>
      (calls += 1) === 1 ? refusal(403, "ExpiredProviderToken") : ok(),
    );

    const first = await client.send(notification);
    const second = await client.send(notification);

    expect(first).toMatchObject({ ok: false, reason: "ExpiredProviderToken", retryable: true });
    expect(second).toEqual({ ok: true, apnsId: "id-1" });
    expect(sent[1]!.headers.authorization).not.toBe(sent[0]!.headers.authorization);
  });

  it("reports a failed connection as retryable, without the error's text", async () => {
    const { client } = clientWith(() => {
      throw new Error("connect ECONNREFUSED with a secret in it");
    });

    expect(await client.send(notification)).toEqual({
      ok: false,
      status: 0,
      reason: "Error",
      unregistered: false,
      retryable: true,
    });
  });

  it("reports an answer that is not Apple's JSON as unknown", async () => {
    const { client } = clientWith(() => ({ status: 502, headers: {}, body: "<html>bad gateway" }));

    expect(await client.send(notification)).toMatchObject({
      status: 502,
      reason: "unknown",
      retryable: true,
    });
  });

  it("reports a key that cannot sign, and sends nothing", async () => {
    const sent: ApnsRequest[] = [];
    const client = createApnsClient({
      teamId: "T",
      keyId: "K",
      privateKey: "not a key",
      topic: "baby.lull.app",
      transport: async (request) => {
        sent.push(request);
        return ok();
      },
    });

    expect(await client.send(notification)).toEqual({
      ok: false,
      status: 0,
      reason: "APNS_PRIVATE_KEY cannot sign",
      unregistered: false,
      retryable: false,
    });
    expect(sent).toEqual([]);
  });
});

describe("apnsFromEnv", () => {
  let otherKey: string;
  let otherPublicKey: CryptoKey;

  beforeAll(async () => {
    const pair = await generateKeyPair("ES256", { extractable: true });
    otherKey = await exportPKCS8(pair.privateKey);
    otherPublicKey = pair.publicKey;
  });

  /** Sends one push with the client of `env` and returns the request, if there is a client. */
  const sendWith = async (env: Parameters<typeof apnsFromEnv>[0]) => {
    const sent: ApnsRequest[] = [];
    const client = apnsFromEnv(env, {
      transport: async (request) => {
        sent.push(request);
        return ok();
      },
    });
    await client?.send(notification);
    return sent[0];
  };
  const tokenOf = (request: ApnsRequest) => request.headers.authorization!.replace("bearer ", "");

  it("signs with the Sign in with Apple key by default", async () => {
    const request = await sendWith({
      APPLE_TEAM_ID: "TEAM-A",
      APPLE_KEY_ID: "SIWA-KEY",
      // As some dashboards store a .p8 file: the line breaks as the two characters "\\n".
      APPLE_PRIVATE_KEY: privateKey.replaceAll("\n", "\\n"),
    });

    const { payload, protectedHeader } = await jwtVerify(tokenOf(request!), publicKey);
    expect(protectedHeader.kid).toBe("SIWA-KEY");
    expect(payload.iss).toBe("TEAM-A");
    expect(request!.headers["apns-topic"]).toBe("baby.lull.app");
  });

  it("signs with a separate APNs key when both of its variables are set", async () => {
    const request = await sendWith({
      APPLE_TEAM_ID: "TEAM-A",
      APPLE_KEY_ID: "SIWA-KEY",
      APPLE_PRIVATE_KEY: privateKey,
      APNS_KEY_ID: "PUSH-KEY",
      APNS_PRIVATE_KEY: otherKey,
    });

    const { payload, protectedHeader } = await jwtVerify(tokenOf(request!), otherPublicKey);
    expect(protectedHeader.kid).toBe("PUSH-KEY");
    expect(payload.iss).toBe("TEAM-A");
  });

  it("is not set up with half of the APNs pair: it never mixes the two keys", async () => {
    const shared = { APPLE_TEAM_ID: "T", APPLE_KEY_ID: "SIWA-KEY", APPLE_PRIVATE_KEY: privateKey };

    expect(apnsFromEnv({ ...shared, APNS_KEY_ID: "PUSH-KEY" })).toBeUndefined();
    expect(apnsFromEnv({ ...shared, APNS_PRIVATE_KEY: otherKey })).toBeUndefined();
  });

  it("needs a team, a key id and a key", () => {
    expect(apnsFromEnv({})).toBeUndefined();
    expect(apnsFromEnv({ APPLE_KEY_ID: "K", APPLE_PRIVATE_KEY: privateKey })).toBeUndefined();
    expect(apnsFromEnv({ APPLE_TEAM_ID: "T", APPLE_PRIVATE_KEY: privateKey })).toBeUndefined();
    expect(apnsFromEnv({ APPLE_TEAM_ID: "T", APPLE_KEY_ID: "K" })).toBeUndefined();
    expect(apnsFromEnv({ APNS_KEY_ID: "K", APNS_PRIVATE_KEY: privateKey })).toBeUndefined();
    expect(
      apnsFromEnv({ APPLE_TEAM_ID: " ", APPLE_KEY_ID: "K", APPLE_PRIVATE_KEY: " " }),
    ).toBeUndefined();
  });

  it("takes the topic from the first bundle id", async () => {
    const request = await sendWith({
      APPLE_TEAM_ID: "T",
      APPLE_KEY_ID: "K",
      APPLE_PRIVATE_KEY: privateKey,
      APPLE_BUNDLE_ID: "baby.lull.app.dev, baby.lull.app",
    });

    expect(request!.headers["apns-topic"]).toBe("baby.lull.app.dev");
  });
});

describe("http2Transport", () => {
  let server: Http2Server | undefined;

  afterEach(async () => {
    await new Promise((resolve) => (server ? server.close(resolve) : resolve(undefined)));
    server = undefined;
  });

  /** A local HTTP/2 server in Apple's place (without TLS). */
  async function listen(
    handler: Parameters<Http2Server["on"]>[1] & ((...args: any[]) => void),
  ): Promise<string> {
    server = createServer();
    server.on("stream", handler);
    await new Promise<void>((resolve) => server!.listen(0, "127.0.0.1", resolve));
    return `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  }

  it("sends the request over HTTP/2 and reads Apple's answer", async () => {
    const seen: { headers: Record<string, unknown>; body: string }[] = [];
    const origin = await listen((stream, headers) => {
      const chunks: Buffer[] = [];
      stream.on("data", (chunk: Buffer) => chunks.push(chunk));
      stream.on("end", () => {
        seen.push({ headers, body: Buffer.concat(chunks).toString("utf8") });
        stream.respond({ ":status": 410, "apns-id": "abc" });
        stream.end('{"reason":"Unregistered"}');
      });
    });

    const response = await http2Transport({
      origin,
      path: `/3/device/${TOKEN}`,
      headers: { authorization: "bearer x", "apns-topic": "baby.lull.app" },
      body: '{"aps":{}}',
    });

    expect(response.status).toBe(410);
    expect(response.headers["apns-id"]).toBe("abc");
    expect(response.body).toBe('{"reason":"Unregistered"}');
    expect(seen).toHaveLength(1);
    expect(seen[0]!.headers).toMatchObject({
      ":method": "POST",
      ":path": `/3/device/${TOKEN}`,
      authorization: "bearer x",
      "apns-topic": "baby.lull.app",
    });
    expect(seen[0]!.body).toBe('{"aps":{}}');
  });

  it("rejects when nothing listens, and the client reports that as retryable", async () => {
    const origin = await listen(() => {});
    await new Promise((resolve) => server!.close(resolve));
    server = undefined;

    await expect(
      http2Transport({ origin, path: "/3/device/x", headers: {}, body: "{}" }),
    ).rejects.toThrow();
  });
});
