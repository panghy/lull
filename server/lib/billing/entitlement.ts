import { and, desc, eq, gt, inArray, isNull, or } from "drizzle-orm";

import type { Session } from "../auth/session";
import type { Db, Tx } from "../db/client";
import {
  entitlementOverride,
  family,
  familySubscription,
  member,
  type BillingEnvironment,
  type OverrideReason,
} from "../db/schema";

import {
  appAccountTokenForAppleSub,
  isByokProduct,
  isManagedTier,
  productForId,
  TIER_RANK,
  type BillingCadence,
  type EntitlementTier,
} from "./products";
import { usesByokExecution } from "./routing";

export type EntitlementSource = "override" | "subscription" | "transition_grace" | "free";

export type BillingStatusKind =
  | "active"
  | "trial"
  | "grace_period"
  | "expired"
  | "revoked"
  | "transition_grace"
  | "complimentary"
  | "free";

export interface ResolvedEntitlement {
  tier: EntitlementTier;
  source: EntitlementSource;
  isActive: boolean;
  isTrial: boolean;
  isGracePeriod: boolean;
  /** True only when the active entitlement comes from a sandbox subscription with no active override. */
  isSandbox: boolean;
  overrideReason: OverrideReason | null;
  subscription: typeof familySubscription.$inferSelect | null;
  override: typeof entitlementOverride.$inferSelect | null;
  transitionGraceUntil: Date | null;
  isPendingByokDowngrade: boolean;
}

export interface BillingStatusResponse {
  tier: EntitlementTier;
  source: EntitlementSource;
  status: BillingStatusKind;
  cadence: BillingCadence | null;
  productId: string | null;
  autoRenewProductId: string | null;
  currentPeriodEnd: string | null;
  graceExpiresAt: string | null;
  transitionGraceUntil: string | null;
  isPayer: boolean;
  payerName: string | null;
  isComplimentary: boolean;
  overrideReason: OverrideReason | null;
  showBillingGraceBanner: boolean;
  showTransitionGraceBanner: boolean;
  pendingByokKeyNeeded: boolean;
  byokKeyNeeded: boolean;
  appAccountToken: string | null;
  steppedDown: boolean;
  environment: BillingEnvironment | null;
  /**
   * Owner opt-in to the family's own OpenRouter key on Standard / Pro. Separate from `tier`,
   * which stays "standard" or "pro". Always false on Free and the BYOK tier.
   */
  preferByok: boolean;
}

function isSubscriptionActiveAt(
  sub: typeof familySubscription.$inferSelect,
  now: Date,
): boolean {
  const nowMs = now.getTime();
  if (sub.status === "active" || sub.status === "trial") {
    return sub.currentPeriodEnd === null || sub.currentPeriodEnd.getTime() > nowMs;
  }
  if (sub.status === "grace_period") {
    if (sub.graceExpiresAt !== null) return sub.graceExpiresAt.getTime() > nowMs;
    return sub.currentPeriodEnd !== null && sub.currentPeriodEnd.getTime() > nowMs;
  }
  return false;
}

/**
 * Resolves a family's authoritative entitlement at `now` following the spec's strict priority:
 * 1. Active `entitlement_override` (matching `family_id` or any family member's `apple_sub`)
 * 2. Active `family_subscription` (`active` | `trial` | `grace_period` within valid period/grace)
 * 3. Active family transition grace (`family.transition_grace_until > now`)
 * 4. `free` (degraded mode)
 */
export async function resolveEntitlement(
  db: Db | Tx,
  familyId: string,
  now: Date,
): Promise<ResolvedEntitlement> {
  // One query at a time: `db` may be a transaction, which runs on a single client, and
  // node-postgres refuses (pg 9) or only queues (pg 8, with a warning) a query sent while
  // another is running.
  const [fam] = await db
    .select({
      id: family.id,
      transitionGraceUntil: family.transitionGraceUntil,
    })
    .from(family)
    .where(eq(family.id, familyId))
    .limit(1);
  const members = await db
    .select({ appleSub: member.appleSub })
    .from(member)
    .where(eq(member.familyId, familyId));
  const subs = await db
    .select()
    .from(familySubscription)
    .where(eq(familySubscription.familyId, familyId))
    .orderBy(desc(familySubscription.updatedAt));

  const appleSubs = members.flatMap((m) => (m.appleSub ? [m.appleSub] : []));
  const overrideMatcher =
    appleSubs.length > 0
      ? or(
          eq(entitlementOverride.familyId, familyId),
          inArray(entitlementOverride.appleSub, appleSubs),
        )
      : eq(entitlementOverride.familyId, familyId);

  const activeOverrides = await db
    .select()
    .from(entitlementOverride)
    .where(
      and(
        overrideMatcher,
        or(isNull(entitlementOverride.expiresAt), gt(entitlementOverride.expiresAt, now)),
      ),
    )
    .orderBy(desc(entitlementOverride.updatedAt));

  const activeSubs = subs.filter((s) => isSubscriptionActiveAt(s, now));
  const bestSub =
    activeSubs.sort(
      (a, b) =>
        TIER_RANK[b.tier] - TIER_RANK[a.tier] ||
        (b.currentPeriodEnd?.getTime() ?? 0) - (a.currentPeriodEnd?.getTime() ?? 0),
    )[0] ?? null;

  const isPendingByokDowngrade =
    bestSub !== null && isManagedTier(bestSub.tier) && isByokProduct(bestSub.autoRenewProductId);

  // 1. Active entitlement_override
  if (activeOverrides.length > 0) {
    const bestOverride = [...activeOverrides].sort(
      (a, b) =>
        TIER_RANK[b.tier] - TIER_RANK[a.tier] ||
        b.updatedAt.getTime() - a.updatedAt.getTime(),
    )[0]!;
    return {
      tier: bestOverride.tier,
      source: "override",
      isActive: true,
      isTrial: false,
      isGracePeriod: false,
      isSandbox: false,
      overrideReason: bestOverride.reason,
      subscription: bestSub,
      override: bestOverride,
      transitionGraceUntil: fam?.transitionGraceUntil ?? null,
      isPendingByokDowngrade,
    };
  }

  // 2. Active family_subscription
  if (bestSub) {
    return {
      tier: bestSub.tier,
      source: "subscription",
      isActive: true,
      isTrial: bestSub.status === "trial",
      isGracePeriod: bestSub.status === "grace_period",
      isSandbox: bestSub.environment === "sandbox",
      overrideReason: null,
      subscription: bestSub,
      override: null,
      transitionGraceUntil: fam?.transitionGraceUntil ?? null,
      isPendingByokDowngrade,
    };
  }

  // 3. Active family transition grace (7 days after a payer exits)
  const transitionGraceUntil = fam?.transitionGraceUntil ?? null;
  if (transitionGraceUntil && transitionGraceUntil.getTime() > now.getTime()) {
    return {
      tier: "standard",
      source: "transition_grace",
      isActive: true,
      isTrial: false,
      isGracePeriod: false,
      isSandbox: false,
      overrideReason: null,
      subscription: subs[0] ?? null,
      override: null,
      transitionGraceUntil,
      isPendingByokDowngrade: false,
    };
  }

  // 4. Free degraded mode
  return {
    tier: "free",
    source: "free",
    isActive: false,
    isTrial: false,
    isGracePeriod: false,
    isSandbox: false,
    overrideReason: null,
    subscription: subs[0] ?? null,
    override: null,
    transitionGraceUntil,
    isPendingByokDowngrade: false,
  };
}

/**
 * Builds the `GET /api/billing/status` payload for the authenticated member.
 * Keeps payer-only billing banners scoped strictly to `subscriber_member_id`.
 */
export async function billingStatusJson(
  db: Db | Tx,
  session: Session,
  now: Date,
  options: { steppedDown?: boolean } = {},
): Promise<BillingStatusResponse> {
  // One query at a time, as in resolveEntitlement: `db` may be a transaction.
  const entitlement = await resolveEntitlement(db, session.familyId, now);
  const [fam] = await db
    .select({
      openrouterKeyEncrypted: family.openrouterKeyEncrypted,
      preferByok: family.preferByok,
    })
    .from(family)
    .where(eq(family.id, session.familyId))
    .limit(1);
  const familyMembers = await db
    .select({
      id: member.id,
      displayName: member.displayName,
      appleSub: member.appleSub,
    })
    .from(member)
    .where(eq(member.familyId, session.familyId));

  const caller = familyMembers.find((m) => m.id === session.memberId);
  const sub = entitlement.subscription;
  const payer =
    sub?.subscriberMemberId !== null && sub?.subscriberMemberId !== undefined
      ? familyMembers.find((m) => m.id === sub.subscriberMemberId)
      : undefined;

  const isPayer =
    sub !== null &&
    (sub.subscriberMemberId === session.memberId ||
      (sub.subscriberAppleSub !== null &&
        caller?.appleSub !== null &&
        caller?.appleSub !== undefined &&
        sub.subscriberAppleSub === caller.appleSub));

  const hasOpenRouterKey = fam?.openrouterKeyEncrypted !== null && fam !== undefined;
  const preferByok = isManagedTier(entitlement.tier) && fam?.preferByok === true;
  const byokExecution = usesByokExecution(entitlement, preferByok);

  const status: BillingStatusKind =
    entitlement.source === "override"
      ? "complimentary"
      : entitlement.source === "transition_grace"
        ? "transition_grace"
        : entitlement.source === "subscription" && sub
          ? sub.status
          : sub && (sub.status === "expired" || sub.status === "revoked")
            ? sub.status
            : "free";

  const product = productForId(sub?.productId);

  return {
    tier: entitlement.tier,
    source: entitlement.source,
    status,
    cadence: entitlement.source === "subscription" ? (product?.cadence ?? null) : null,
    productId: entitlement.source === "subscription" ? (sub?.productId ?? null) : null,
    autoRenewProductId:
      entitlement.source === "subscription" ? (sub?.autoRenewProductId ?? null) : null,
    currentPeriodEnd:
      entitlement.source === "subscription" && sub?.currentPeriodEnd
        ? sub.currentPeriodEnd.toISOString()
        : null,
    graceExpiresAt:
      entitlement.isGracePeriod && sub?.graceExpiresAt ? sub.graceExpiresAt.toISOString() : null,
    transitionGraceUntil:
      entitlement.source === "transition_grace" && entitlement.transitionGraceUntil
        ? entitlement.transitionGraceUntil.toISOString()
        : null,
    isPayer,
    payerName: payer?.displayName ?? null,
    isComplimentary: entitlement.source === "override",
    overrideReason: entitlement.overrideReason,
    showBillingGraceBanner: entitlement.isGracePeriod && isPayer,
    showTransitionGraceBanner: entitlement.source === "transition_grace",
    pendingByokKeyNeeded: entitlement.isPendingByokDowngrade && !hasOpenRouterKey,
    byokKeyNeeded: byokExecution && !hasOpenRouterKey,
    appAccountToken: caller?.appleSub ? appAccountTokenForAppleSub(caller.appleSub) : null,
    // Managed step-down never applies while the family's own key runs its AI.
    steppedDown: !byokExecution && options.steppedDown === true,
    environment: entitlement.source === "subscription" ? (sub?.environment ?? null) : null,
    preferByok,
  };
}
