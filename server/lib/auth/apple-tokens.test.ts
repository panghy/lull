import { exportPKCS8, generateKeyPair, jwtVerify, type CryptoKey } from "jose";
import { beforeAll, describe, expect, it } from "vitest";

import {
  APPLE_REVOKE_URL,
  APPLE_TOKEN_URL,
  appleTokenClientFromEnv,
  AppleTokenRequestError,
  createAppleTokenClient,
} from "./apple-tokens";

const NOW = new Date("2026-12-08T12:00:00.000Z");
const CLIENT_ID = "baby.lull.app";

interface Call {
  url: string;
  method: string;
  contentType: string | null;
  form: URLSearchParams;
  hasSignal: boolean;
}

/** A stand-in for Apple's two endpoints. It records what it was sent. */
function fakeFetch(answer: (call: Call) => Response | Promise<Response>) {
  const calls: Call[] = [];
  const fetch = async (input: string | URL | Request, init?: RequestInit): Promise<Response> => {
    const headers = new Headers(init?.headers);
    const call: Call = {
      url: String(input),
      method: init?.method ?? "GET",
      contentType: headers.get("content-type"),
      form: new URLSearchParams(String(init?.body ?? "")),
      hasSignal: init?.signal instanceof AbortSignal,
    };
    calls.push(call);
    return answer(call);
  };
  return { fetch, calls };
}

/** The error a call failed with. Fails the test when the call succeeded. */
function failure(call: Promise<unknown>): Promise<AppleTokenRequestError> {
  return call.then(
    () => {
      throw new Error("expected the call to fail");
    },
    (error: unknown) => error as AppleTokenRequestError,
  );
}

const jsonAnswer = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

describe("Apple token client", () => {
  let privateKeyPem: string;
  let publicKey: CryptoKey;

  beforeAll(async () => {
    const pair = await generateKeyPair("ES256", { extractable: true });
    privateKeyPem = await exportPKCS8(pair.privateKey);
    publicKey = pair.publicKey;
  });

  const client = (fetch: typeof globalThis.fetch) =>
    createAppleTokenClient({
      teamId: "TEAM123456",
      keyId: "KEY1234567",
      privateKey: privateKeyPem,
      fetch,
      now: () => NOW,
    });

  describe("exchangeCode", () => {
    it("trades the authorization code for a refresh token", async () => {
      const apple = fakeFetch(() =>
        jsonAnswer({ access_token: "a.1", refresh_token: "r.the-refresh-token", id_token: "x" }),
      );

      const refreshToken = await client(apple.fetch).exchangeCode("c.the-code", CLIENT_ID);

      expect(refreshToken).toBe("r.the-refresh-token");
      expect(apple.calls).toHaveLength(1);
      const [call] = apple.calls;
      expect(call).toMatchObject({
        url: APPLE_TOKEN_URL,
        method: "POST",
        contentType: "application/x-www-form-urlencoded",
        hasSignal: true,
      });
      expect(Object.fromEntries(call!.form)).toEqual({
        client_id: CLIENT_ID,
        client_secret: expect.any(String),
        code: "c.the-code",
        grant_type: "authorization_code",
      });
    });

    it("signs the client secret the way Apple asks", async () => {
      const apple = fakeFetch(() => jsonAnswer({ refresh_token: "r.1" }));

      await client(apple.fetch).exchangeCode("c.the-code", CLIENT_ID);

      const secret = apple.calls[0]!.form.get("client_secret")!;
      const { payload, protectedHeader } = await jwtVerify(secret, publicKey, {
        currentDate: NOW,
      });
      expect(protectedHeader).toMatchObject({ alg: "ES256", kid: "KEY1234567" });
      expect(payload).toMatchObject({
        iss: "TEAM123456",
        sub: CLIENT_ID,
        aud: "https://appleid.apple.com",
        iat: Math.floor(NOW.getTime() / 1000),
      });
      // Apple allows at most six months. A short life limits what a leaked secret can do.
      expect(payload.exp! - payload.iat!).toBeLessThanOrEqual(600);
    });

    it.each([
      ["Apple refuses the code", () => jsonAnswer({ error: "invalid_grant" }, 400)],
      ["Apple has an outage", () => new Response("<html>oops</html>", { status: 503 })],
      ["the answer has no refresh token", () => jsonAnswer({ access_token: "a.1" })],
      ["the answer is not JSON", () => new Response("OK", { status: 200 })],
    ])("fails when %s, without naming the code or the secret", async (_name, answer) => {
      const apple = fakeFetch(answer);

      const error = await failure(client(apple.fetch).exchangeCode("c.the-code", CLIENT_ID));

      expect(error).toBeInstanceOf(AppleTokenRequestError);
      const shown = `${String(error)} ${JSON.stringify(error)} ${String(error.cause ?? "")}`;
      expect(shown).not.toContain("c.the-code");
      expect(shown).not.toContain(apple.calls[0]!.form.get("client_secret")!);
    });

    it("keeps Apple's error code and status, which are safe to log", async () => {
      const apple = fakeFetch(() => jsonAnswer({ error: "invalid_grant" }, 400));

      const error = await failure(client(apple.fetch).exchangeCode("c.the-code", CLIENT_ID));

      expect(error).toMatchObject({ status: 400, appleError: "invalid_grant" });
    });

    it("fails when the network fails, without naming the code", async () => {
      const apple = fakeFetch(() => {
        throw new TypeError("fetch failed for code=c.the-code");
      });

      const error = await failure(client(apple.fetch).exchangeCode("c.the-code", CLIENT_ID));

      expect(error).toBeInstanceOf(AppleTokenRequestError);
      expect(`${String(error)} ${JSON.stringify(error)}`).not.toContain("c.the-code");
    });
  });

  describe("revoke", () => {
    it("revokes a refresh token", async () => {
      const apple = fakeFetch(() => new Response(null, { status: 200 }));

      await client(apple.fetch).revoke("r.the-refresh-token", CLIENT_ID);

      expect(apple.calls).toHaveLength(1);
      expect(apple.calls[0]).toMatchObject({
        url: APPLE_REVOKE_URL,
        method: "POST",
        contentType: "application/x-www-form-urlencoded",
        hasSignal: true,
      });
      expect(Object.fromEntries(apple.calls[0]!.form)).toEqual({
        client_id: CLIENT_ID,
        client_secret: expect.any(String),
        token: "r.the-refresh-token",
        token_type_hint: "refresh_token",
      });
    });

    it("fails when Apple refuses, without naming the token", async () => {
      const apple = fakeFetch(() => jsonAnswer({ error: "invalid_client" }, 400));

      const error = await failure(client(apple.fetch).revoke("r.the-refresh-token", CLIENT_ID));

      expect(error).toBeInstanceOf(AppleTokenRequestError);
      expect(error).toMatchObject({ status: 400, appleError: "invalid_client" });
      expect(`${String(error)} ${JSON.stringify(error)}`).not.toContain("r.the-refresh-token");
    });
  });

  describe("appleTokenClientFromEnv", () => {
    const env = () => ({
      APPLE_TEAM_ID: "TEAM123456",
      APPLE_KEY_ID: "KEY1234567",
      APPLE_PRIVATE_KEY: privateKeyPem,
    });

    it.each(["APPLE_TEAM_ID", "APPLE_KEY_ID", "APPLE_PRIVATE_KEY"] as const)(
      "is absent when %s is not set",
      (name) => {
        expect(appleTokenClientFromEnv({ ...env(), [name]: undefined })).toBeUndefined();
        expect(appleTokenClientFromEnv({ ...env(), [name]: " " })).toBeUndefined();
      },
    );

    it("is absent when nothing is set", () => {
      expect(appleTokenClientFromEnv({})).toBeUndefined();
    });

    it("reads a key whose line breaks were saved as \\n", async () => {
      const apple = fakeFetch(() => jsonAnswer({ refresh_token: "r.1" }));
      const fromEnv = appleTokenClientFromEnv(
        { ...env(), APPLE_PRIVATE_KEY: privateKeyPem.trim().replaceAll("\n", "\\n") },
        { fetch: apple.fetch, now: () => NOW },
      )!;

      await expect(fromEnv.exchangeCode("c.1", CLIENT_ID)).resolves.toBe("r.1");
      await jwtVerify(apple.calls[0]!.form.get("client_secret")!, publicKey, { currentDate: NOW });
    });

    it("fails on use, not at start, when the key is not a key", async () => {
      const apple = fakeFetch(() => jsonAnswer({ refresh_token: "r.1" }));
      const fromEnv = appleTokenClientFromEnv(
        {
          ...env(),
          APPLE_PRIVATE_KEY: "-----BEGIN PRIVATE KEY-----\nnope\n-----END PRIVATE KEY-----",
        },
        { fetch: apple.fetch },
      )!;

      const error = await failure(fromEnv.exchangeCode("c.1", CLIENT_ID));

      expect(error).toBeInstanceOf(AppleTokenRequestError);
      expect(apple.calls).toHaveLength(0);
    });
  });
});
