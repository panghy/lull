import { X509Certificate } from "node:crypto";

import { VerificationStatus } from "@apple/app-store-server-library";
import { describe, expect, it } from "vitest";

import {
  APPLE_ROOT_CA_G2_DER,
  APPLE_ROOT_CA_G3_DER,
  APPLE_ROOT_CERTS,
  APPLE_WWDR_G6_DER,
} from "./apple-roots";
import {
  createAppleStoreKitVerifier,
  shouldFallbackToSandbox,
  StoreKitVerificationError,
} from "./apple-verifier";
import { APP_BUNDLE_ID } from "./products";

describe("Apple PKI pinned certificates", () => {
  it("bundles Apple Root CA G3, Root CA G2, and WWDR G6 with verified SHA-256 fingerprints", () => {
    const g3 = new X509Certificate(APPLE_ROOT_CA_G3_DER);
    const g2 = new X509Certificate(APPLE_ROOT_CA_G2_DER);
    const wwdr6 = new X509Certificate(APPLE_WWDR_G6_DER);

    expect(g3.fingerprint256).toBe(
      "63:34:3A:BF:B8:9A:6A:03:EB:B5:7E:9B:3F:5F:A7:BE:7C:4F:5C:75:6F:30:17:B3:A8:C4:88:C3:65:3E:91:79",
    );
    expect(g2.fingerprint256).toBe(
      "C2:B9:B0:42:DD:57:83:0E:7D:11:7D:AC:55:AC:8A:E1:94:07:D3:8E:41:D8:8F:32:15:BC:3A:89:04:44:A0:50",
    );
    expect(wwdr6.fingerprint256).toBe(
      "BD:D4:ED:6E:74:69:1F:0C:2B:FD:01:BE:02:96:19:7A:F1:37:9E:04:18:E2:D3:00:EF:A9:C3:BE:F6:42:CA:30",
    );
    expect(wwdr6.verify(g3.publicKey)).toBe(true);
    expect(APPLE_ROOT_CERTS.length).toBe(2);
  });
});

describe("createAppleStoreKitVerifier (SignedDataVerifier wrapper)", () => {
  const verifier = createAppleStoreKitVerifier({
    bundleId: APP_BUNDLE_ID,
    appAppleId: 1234567890,
    enableOnlineChecks: false,
  });

  function unsignedJwt(payload: Record<string, unknown>): string {
    const header = Buffer.from(JSON.stringify({ alg: "ES256", x5c: [] })).toString("base64url");
    const body = Buffer.from(JSON.stringify(payload)).toString("base64url");
    return `${header}.${body}.sig`;
  }

  it("rejects malformed JWS strings for transactions, renewals, and notifications", async () => {
    await expect(verifier.verifyTransaction("not-a-jwt")).rejects.toThrow(
      StoreKitVerificationError,
    );
    await expect(verifier.verifyRenewalInfo("not-a-jwt")).rejects.toThrow(
      StoreKitVerificationError,
    );
    await expect(verifier.verifyNotification("not-a-jwt")).rejects.toThrow(
      StoreKitVerificationError,
    );
  });

  it("rejects unsigned or Xcode/LocalTesting transactions (never skips crypto checks)", async () => {
    const xcodeTx = unsignedJwt({
      originalTransactionId: "tx-1",
      transactionId: "tx-1",
      productId: "baby.lull.sub.standard.monthly",
      bundleId: APP_BUNDLE_ID,
      environment: "Xcode",
      signedDate: Date.now(),
    });
    await expect(verifier.verifyTransaction(xcodeTx)).rejects.toThrow(StoreKitVerificationError);

    const prodUnsigned = unsignedJwt({
      originalTransactionId: "tx-2",
      transactionId: "tx-2",
      productId: "baby.lull.sub.standard.monthly",
      bundleId: APP_BUNDLE_ID,
      environment: "Production",
      signedDate: Date.now(),
    });
    await expect(verifier.verifyTransaction(prodUnsigned)).rejects.toThrow(
      StoreKitVerificationError,
    );
  });

  it("fails closed on Production JWS when appAppleId is not configured", async () => {
    const sandboxOnly = createAppleStoreKitVerifier({
      bundleId: APP_BUNDLE_ID,
      enableOnlineChecks: false,
    });
    const prodUnsigned = unsignedJwt({
      originalTransactionId: "tx-3",
      transactionId: "tx-3",
      productId: "baby.lull.sub.standard.monthly",
      bundleId: APP_BUNDLE_ID,
      environment: "Production",
      signedDate: Date.now(),
    });
    await expect(sandboxOnly.verifyTransaction(prodUnsigned)).rejects.toThrow(
      StoreKitVerificationError,
    );
  });

  it("falls back from Production to Sandbox on both INVALID_ENVIRONMENT and INVALID_APP_IDENTIFIER (Sandbox ASSN v2 omits appAppleId)", () => {
    expect(shouldFallbackToSandbox(VerificationStatus.INVALID_ENVIRONMENT)).toBe(true);
    expect(shouldFallbackToSandbox(VerificationStatus.INVALID_APP_IDENTIFIER)).toBe(true);
    expect(shouldFallbackToSandbox(VerificationStatus.VERIFICATION_FAILURE)).toBe(false);
    expect(shouldFallbackToSandbox(VerificationStatus.INVALID_CERTIFICATE)).toBe(false);
    expect(shouldFallbackToSandbox(VerificationStatus.RETRYABLE_VERIFICATION_FAILURE)).toBe(false);
  });

  it("marks RETRYABLE_VERIFICATION_FAILURE as retryable so routes return 503", () => {
    const retryable = new StoreKitVerificationError(
      "OCSP unreachable",
      VerificationStatus.RETRYABLE_VERIFICATION_FAILURE,
    );
    const fatal = new StoreKitVerificationError(
      "Invalid signature",
      VerificationStatus.VERIFICATION_FAILURE,
    );
    expect(retryable.retryable).toBe(true);
    expect(fatal.retryable).toBe(false);
  });
});
