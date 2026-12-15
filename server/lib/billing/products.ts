import { createHash } from "node:crypto";

import type { PaidTier } from "../db/schema";

export const APP_BUNDLE_ID = "baby.lull.app";
/** 7-day transition grace granted to remaining family members when a paying member exits. */
export const TRANSITION_GRACE_MS = 7 * 24 * 60 * 60 * 1000;

export type EntitlementTier = "free" | PaidTier;
export type BillingCadence = "monthly" | "annual";

export interface ProductSpec {
  productId: string;
  tier: PaidTier;
  cadence: BillingCadence;
  /** App Store Subscription Group rank: Pro (3) > Standard (2) > BYOK (1). */
  rank: 1 | 2 | 3;
  hasTrial: boolean;
}

export const PRODUCT_CATALOG: Record<string, ProductSpec> = {
  "baby.lull.sub.byok.monthly": {
    productId: "baby.lull.sub.byok.monthly",
    tier: "byok",
    cadence: "monthly",
    rank: 1,
    hasTrial: true,
  },
  "baby.lull.sub.byok.annual": {
    productId: "baby.lull.sub.byok.annual",
    tier: "byok",
    cadence: "annual",
    rank: 1,
    hasTrial: true,
  },
  "baby.lull.sub.standard.monthly": {
    productId: "baby.lull.sub.standard.monthly",
    tier: "standard",
    cadence: "monthly",
    rank: 2,
    hasTrial: true,
  },
  "baby.lull.sub.standard.annual": {
    productId: "baby.lull.sub.standard.annual",
    tier: "standard",
    cadence: "annual",
    rank: 2,
    hasTrial: true,
  },
  "baby.lull.sub.pro.monthly": {
    productId: "baby.lull.sub.pro.monthly",
    tier: "pro",
    cadence: "monthly",
    rank: 3,
    hasTrial: false,
  },
  "baby.lull.sub.pro.annual": {
    productId: "baby.lull.sub.pro.annual",
    tier: "pro",
    cadence: "annual",
    rank: 3,
    hasTrial: false,
  },
};

export const TIER_RANK: Record<EntitlementTier, number> = {
  free: 0,
  byok: 1,
  standard: 2,
  pro: 3,
};

export function productForId(productId: string | undefined | null): ProductSpec | undefined {
  if (!productId) return undefined;
  return PRODUCT_CATALOG[productId];
}

export function tierOfProduct(productId: string | undefined | null): PaidTier | undefined {
  return productForId(productId)?.tier;
}

export function isByokProduct(productId: string | undefined | null): boolean {
  return tierOfProduct(productId) === "byok";
}

export function isManagedTier(tier: EntitlementTier): tier is "standard" | "pro" {
  return tier === "standard" || tier === "pro";
}

/** Fixed UUIDv5 namespace for deriving deterministic StoreKit `appAccountToken` values from Apple `sub`. */
const LULL_APP_ACCOUNT_NAMESPACE_BYTES = Buffer.from("7f2a8b104c9e4d3a9e2b8a6d1c5f0e3b", "hex");

/**
 * Deterministic RFC 4122 UUIDv5 for a member's Sign in with Apple `sub`.
 * Passed to `Product.PurchaseOption.appAccountToken(uuid)` on iOS so Apple binds StoreKit
 * transactions to the Lull Apple account independently of mutable family/member UUIDs.
 */
export function appAccountTokenForAppleSub(appleSub: string): string {
  const hash = createHash("sha1")
    .update(LULL_APP_ACCOUNT_NAMESPACE_BYTES)
    .update(appleSub, "utf8")
    .digest();
  hash[6] = (hash[6]! & 0x0f) | 0x50; // version 5
  hash[8] = (hash[8]! & 0x3f) | 0x80; // RFC 4122 variant
  const hex = hash.subarray(0, 16).toString("hex");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20, 32)}`;
}
