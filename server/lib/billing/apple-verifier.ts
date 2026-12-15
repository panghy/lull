import {
  Environment,
  SignedDataVerifier,
  VerificationException,
  VerificationStatus,
  type JWSRenewalInfoDecodedPayload,
  type JWSTransactionDecodedPayload,
  type ResponseBodyV2DecodedPayload,
} from "@apple/app-store-server-library";

import type { BillingEnvironment } from "../db/schema";

import { APPLE_ROOT_CERTS } from "./apple-roots";
import { APP_BUNDLE_ID } from "./products";

export class StoreKitVerificationError extends Error {
  readonly status: number | undefined;
  readonly retryable: boolean;
  constructor(message: string, status?: number) {
    super(message);
    this.name = "StoreKitVerificationError";
    this.status = status;
    this.retryable = status === VerificationStatus.RETRYABLE_VERIFICATION_FAILURE;
  }
}

/**
 * True when a Production verifier failure should fall through to the Sandbox verifier.
 * Sandbox ASSN v2 payloads omit `data.appAppleId`, and `@apple/app-store-server-library` checks
 * `appAppleId` before `environment`, throwing `INVALID_APP_IDENTIFIER` instead of
 * `INVALID_ENVIRONMENT`. Falling through stays fail-closed because `sandboxVerifier` still
 * validates the full Apple cert chain, `bundleId === APP_BUNDLE_ID`, and `environment === SANDBOX`.
 */
export function shouldFallbackToSandbox(status: number | undefined): boolean {
  return (
    status === VerificationStatus.INVALID_ENVIRONMENT ||
    status === VerificationStatus.INVALID_APP_IDENTIFIER
  );
}

export interface VerifiedTransaction {
  originalTransactionId: string;
  transactionId: string;
  productId: string;
  bundleId: string;
  environment: BillingEnvironment;
  inAppOwnershipType: string | undefined;
  appAccountToken: string | undefined;
  expiresDate: Date | undefined;
  revocationDate: Date | undefined;
  offerType: number | undefined;
  signedDate: Date | undefined;
}

export interface VerifiedRenewalInfo {
  originalTransactionId: string;
  autoRenewProductId: string | undefined;
  autoRenewStatus: number | undefined;
  gracePeriodExpiresDate: Date | undefined;
  expirationIntent: number | undefined;
  isInBillingRetryPeriod: boolean | undefined;
  environment: BillingEnvironment;
  signedDate: Date | undefined;
}

export interface VerifiedNotification {
  notificationUUID: string;
  notificationType: string;
  subtype: string | undefined;
  environment: BillingEnvironment;
  signedTransactionInfo: string | undefined;
  signedRenewalInfo: string | undefined;
  signedDate: Date | undefined;
}

export interface StoreKitVerifier {
  verifyTransaction(signedTransactionInfo: string): Promise<VerifiedTransaction>;
  verifyRenewalInfo(signedRenewalInfo: string): Promise<VerifiedRenewalInfo>;
  verifyNotification(signedPayload: string): Promise<VerifiedNotification>;
}

function toBillingEnvironment(env: string | undefined): BillingEnvironment {
  if (env === Environment.PRODUCTION) return "production";
  if (env === Environment.SANDBOX) return "sandbox";
  throw new StoreKitVerificationError(`Unsupported StoreKit environment: ${env ?? "missing"}`);
}

function toDate(ms: number | undefined): Date | undefined {
  return typeof ms === "number" && Number.isFinite(ms) ? new Date(ms) : undefined;
}

function mapTransaction(decoded: JWSTransactionDecodedPayload): VerifiedTransaction {
  if (!decoded.originalTransactionId || !decoded.transactionId || !decoded.productId || !decoded.bundleId) {
    throw new StoreKitVerificationError("StoreKit transaction is missing required fields.");
  }
  return {
    originalTransactionId: decoded.originalTransactionId,
    transactionId: decoded.transactionId,
    productId: decoded.productId,
    bundleId: decoded.bundleId,
    environment: toBillingEnvironment(decoded.environment),
    inAppOwnershipType: decoded.inAppOwnershipType,
    appAccountToken: decoded.appAccountToken,
    expiresDate: toDate(decoded.expiresDate),
    revocationDate: toDate(decoded.revocationDate),
    offerType: decoded.offerType,
    signedDate: toDate(decoded.signedDate),
  };
}

function mapRenewalInfo(decoded: JWSRenewalInfoDecodedPayload): VerifiedRenewalInfo {
  if (!decoded.originalTransactionId) {
    throw new StoreKitVerificationError("StoreKit renewal info is missing originalTransactionId.");
  }
  return {
    originalTransactionId: decoded.originalTransactionId,
    autoRenewProductId: decoded.autoRenewProductId,
    autoRenewStatus: decoded.autoRenewStatus,
    gracePeriodExpiresDate: toDate(decoded.gracePeriodExpiresDate),
    expirationIntent: decoded.expirationIntent,
    isInBillingRetryPeriod: decoded.isInBillingRetryPeriod,
    environment: toBillingEnvironment(decoded.environment),
    signedDate: toDate(decoded.signedDate),
  };
}

function mapNotification(decoded: ResponseBodyV2DecodedPayload): VerifiedNotification {
  if (!decoded.notificationUUID || !decoded.notificationType) {
    throw new StoreKitVerificationError("App Store notification is missing required fields.");
  }
  const env = decoded.data?.environment ?? decoded.summary?.environment;
  return {
    notificationUUID: decoded.notificationUUID,
    notificationType: decoded.notificationType,
    subtype: decoded.subtype,
    environment: toBillingEnvironment(env),
    signedTransactionInfo: decoded.data?.signedTransactionInfo,
    signedRenewalInfo: decoded.data?.signedRenewalInfo,
    signedDate: toDate(decoded.signedDate),
  };
}

export interface AppleVerifierOptions {
  bundleId?: string;
  appAppleId?: number;
  enableOnlineChecks?: boolean;
  rootCerts?: Buffer[];
}

/**
 * Verifies StoreKit 2 `JWSTransaction`, `JWSRenewalInfo`, and ASSN v2 signed payloads using
 * Apple's official `@apple/app-store-server-library` (`SignedDataVerifier`) with pinned Apple
 * Root CA G3 + G2 certificates. Tries Production first (when `appAppleId` is configured) and
 * falls back to Sandbox only on `VerificationStatus.INVALID_ENVIRONMENT`. Never accepts
 * unsigned `Xcode` or `LocalTesting` payloads.
 */
export function createAppleStoreKitVerifier(options: AppleVerifierOptions = {}): StoreKitVerifier {
  const bundleId = options.bundleId ?? APP_BUNDLE_ID;
  const enableOnlineChecks = options.enableOnlineChecks ?? true;
  const rootCerts = options.rootCerts ?? APPLE_ROOT_CERTS;

  const prodVerifier =
    typeof options.appAppleId === "number" && Number.isSafeInteger(options.appAppleId) && options.appAppleId > 0
      ? new SignedDataVerifier(
          rootCerts,
          enableOnlineChecks,
          Environment.PRODUCTION,
          bundleId,
          options.appAppleId,
        )
      : undefined;
  const sandboxVerifier = new SignedDataVerifier(
    rootCerts,
    enableOnlineChecks,
    Environment.SANDBOX,
    bundleId,
  );

  async function tryEnvironments<T>(fn: (v: SignedDataVerifier) => Promise<T>): Promise<T> {
    if (prodVerifier) {
      try {
        return await fn(prodVerifier);
      } catch (error) {
        if (error instanceof VerificationException && shouldFallbackToSandbox(error.status)) {
          // Fall through to Sandbox verifier (e.g. App Review or TestFlight sandbox receipt/ASSN v2).
        } else {
          throw toVerificationError(error);
        }
      }
    }
    try {
      return await fn(sandboxVerifier);
    } catch (error) {
      throw toVerificationError(error);
    }
  }

  return {
    async verifyTransaction(signedTransactionInfo: string): Promise<VerifiedTransaction> {
      const decoded = await tryEnvironments((v) =>
        v.verifyAndDecodeTransaction(signedTransactionInfo),
      );
      return mapTransaction(decoded);
    },
    async verifyRenewalInfo(signedRenewalInfo: string): Promise<VerifiedRenewalInfo> {
      const decoded = await tryEnvironments((v) =>
        v.verifyAndDecodeRenewalInfo(signedRenewalInfo),
      );
      return mapRenewalInfo(decoded);
    },
    async verifyNotification(signedPayload: string): Promise<VerifiedNotification> {
      const decoded = await tryEnvironments((v) => v.verifyAndDecodeNotification(signedPayload));
      return mapNotification(decoded);
    },
  };
}

function toVerificationError(error: unknown): StoreKitVerificationError {
  if (error instanceof StoreKitVerificationError) return error;
  if (error instanceof VerificationException) {
    return new StoreKitVerificationError(
      `Apple JWS verification failed (status ${error.status}).`,
      error.status,
    );
  }
  return new StoreKitVerificationError(
    error instanceof Error ? error.message : "Apple JWS verification failed.",
  );
}

let cachedDefaultVerifier: StoreKitVerifier | undefined;

export function getDefaultStoreKitVerifier(): StoreKitVerifier {
  if (!cachedDefaultVerifier) {
    const rawAppId = process.env.APPLE_APP_ID?.trim();
    const parsedAppId = rawAppId ? Number(rawAppId) : undefined;
    const appAppleId =
      typeof parsedAppId === "number" && Number.isSafeInteger(parsedAppId) && parsedAppId > 0
        ? parsedAppId
        : undefined;
    cachedDefaultVerifier = createAppleStoreKitVerifier({
      bundleId: APP_BUNDLE_ID,
      appAppleId,
      enableOnlineChecks: true,
    });
  }
  return cachedDefaultVerifier;
}
