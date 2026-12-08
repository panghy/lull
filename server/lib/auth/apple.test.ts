import { errors, exportJWK, generateKeyPair, SignJWT, createLocalJWKSet } from "jose";
import { beforeAll, describe, expect, it } from "vitest";

import { createFakeApple, sha256Hex, TEST_AUDIENCE, type FakeApple } from "@/test/harness";

import {
  APPLE_ISSUER,
  AppleTokenError,
  AppleUnavailableError,
  appleAudiencesFromEnv,
  createAppleVerifier,
} from "./apple";

const NOW = new Date("2026-12-08T12:00:00.000Z");

describe("Apple identity token verifier", () => {
  let apple: FakeApple;

  beforeAll(async () => {
    apple = await createFakeApple(() => NOW);
  });

  it("accepts a token signed by Apple for this app and returns the subject", async () => {
    const token = await apple.token({ sub: "001234.abcd.5678" });

    await expect(apple.verifier.verify(token, {})).resolves.toEqual({
      sub: "001234.abcd.5678",
      audience: TEST_AUDIENCE,
    });
  });

  it("rejects a token from another issuer", async () => {
    const token = await apple.token({ iss: "https://evil.example" });

    await expect(apple.verifier.verify(token, {})).rejects.toBeInstanceOf(AppleTokenError);
  });

  it("rejects a token made for another app", async () => {
    const token = await apple.token({ aud: "com.other.app" });

    await expect(apple.verifier.verify(token, {})).rejects.toBeInstanceOf(AppleTokenError);
  });

  it("rejects an expired token", async () => {
    const token = await apple.token({ now: new Date(NOW.getTime() - 3_600_000), expiresIn: 600 });

    await expect(apple.verifier.verify(token, {})).rejects.toBeInstanceOf(AppleTokenError);
  });

  it("rejects a token without a subject", async () => {
    const token = await apple.token({ sub: null });

    await expect(apple.verifier.verify(token, {})).rejects.toBeInstanceOf(AppleTokenError);
  });

  it("rejects a token signed with a key Apple does not publish", async () => {
    const other = await createFakeApple(() => NOW);
    const token = await other.token();

    await expect(apple.verifier.verify(token, {})).rejects.toBeInstanceOf(AppleTokenError);
  });

  it("rejects a token signed with a shared secret instead of Apple's key", async () => {
    const now = Math.floor(NOW.getTime() / 1000);
    const token = await new SignJWT({})
      .setProtectedHeader({ alg: "HS256", kid: "test-key" })
      .setIssuer(APPLE_ISSUER)
      .setAudience(TEST_AUDIENCE)
      .setSubject("apple-sub-1")
      .setIssuedAt(now)
      .setExpirationTime(now + 600)
      .sign(new TextEncoder().encode("a-shared-secret-that-is-long-enough"));

    await expect(apple.verifier.verify(token, {})).rejects.toBeInstanceOf(AppleTokenError);
  });

  it("rejects an unsigned token", async () => {
    const encode = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
    const now = Math.floor(NOW.getTime() / 1000);
    const token = `${encode({ alg: "none" })}.${encode({
      iss: APPLE_ISSUER,
      aud: TEST_AUDIENCE,
      sub: "apple-sub-1",
      iat: now,
      exp: now + 600,
    })}.`;

    await expect(apple.verifier.verify(token, {})).rejects.toBeInstanceOf(AppleTokenError);
  });

  it("rejects text that is not a token", async () => {
    await expect(apple.verifier.verify("not-a-jwt", {})).rejects.toBeInstanceOf(AppleTokenError);
  });

  describe("nonce", () => {
    it("accepts the raw nonce whose SHA-256 the token carries", async () => {
      const token = await apple.token({ nonce: "raw-nonce-1" });

      await expect(apple.verifier.verify(token, { nonce: "raw-nonce-1" })).resolves.toEqual({
        sub: "apple-sub-1",
        audience: TEST_AUDIENCE,
      });
    });

    it("rejects a different nonce", async () => {
      const token = await apple.token({ nonce: "raw-nonce-1" });

      await expect(apple.verifier.verify(token, { nonce: "raw-nonce-2" })).rejects.toBeInstanceOf(
        AppleTokenError,
      );
    });

    it("rejects a token with a nonce when the request sends none", async () => {
      const token = await apple.token({ nonce: "raw-nonce-1" });

      await expect(apple.verifier.verify(token, {})).rejects.toBeInstanceOf(AppleTokenError);
    });

    it("rejects a request nonce when the token carries none", async () => {
      const token = await apple.token();

      await expect(apple.verifier.verify(token, { nonce: "raw-nonce-1" })).rejects.toBeInstanceOf(
        AppleTokenError,
      );
    });
  });

  it("accepts any of several configured audiences", async () => {
    const { publicKey, privateKey } = await generateKeyPair("RS256");
    const jwks = createLocalJWKSet({
      keys: [{ ...(await exportJWK(publicKey)), kid: "k", alg: "RS256" }],
    });
    const verifier = createAppleVerifier({
      jwks,
      audiences: ["baby.lull.app", "baby.lull.app.dev"],
      now: () => NOW,
    });
    const now = Math.floor(NOW.getTime() / 1000);
    const token = await new SignJWT({ nonce: sha256Hex("n") })
      .setProtectedHeader({ alg: "RS256", kid: "k" })
      .setIssuer(APPLE_ISSUER)
      .setAudience("baby.lull.app.dev")
      .setSubject("dev-sub")
      .setIssuedAt(now)
      .setExpirationTime(now + 600)
      .sign(privateKey);

    // The audience is the app the token was made for. It is the client id for Apple's token
    // and revoke endpoints.
    await expect(verifier.verify(token, { nonce: "n" })).resolves.toEqual({
      sub: "dev-sub",
      audience: "baby.lull.app.dev",
    });
  });
});

describe("when Apple's keys cannot be fetched", () => {
  // The token may be fine. The app must be told to try again, not that the sign-in is bad.
  it.each([
    ["the network fails", new TypeError("fetch failed")],
    ["the request times out", new errors.JWKSTimeout()],
    ["Apple answers with something that is not a key set", new errors.JWKSInvalid()],
    ["Apple answers with an error page", new errors.JOSEError("Expected 200 OK")],
  ])("reports Apple as unavailable when %s", async (_name, failure) => {
    const apple = await createFakeApple(() => NOW);
    const token = await apple.token();
    const verifier = createAppleVerifier({
      jwks: () => Promise.reject(failure),
      audiences: [TEST_AUDIENCE],
      now: () => NOW,
    });

    const result = verifier.verify(token, {});

    await expect(result).rejects.toBeInstanceOf(AppleUnavailableError);
    await expect(result).rejects.not.toBeInstanceOf(AppleTokenError);
  });
});

describe("appleAudiencesFromEnv", () => {
  it("defaults to the app's bundle id", () => {
    expect(appleAudiencesFromEnv(undefined)).toEqual(["baby.lull.app"]);
    expect(appleAudiencesFromEnv("  ")).toEqual(["baby.lull.app"]);
  });

  it("reads a comma-separated list", () => {
    expect(appleAudiencesFromEnv("baby.lull.app, baby.lull.app.dev")).toEqual([
      "baby.lull.app",
      "baby.lull.app.dev",
    ]);
  });
});
