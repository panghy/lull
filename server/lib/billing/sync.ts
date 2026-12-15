import { and, eq, ne } from "drizzle-orm";
import { z } from "zod";

import { requireOwner, type Session } from "../auth/session";
import type { Db } from "../db/client";
import { family, familySubscription, member, type SubscriptionStatus } from "../db/schema";
import { getDeps } from "../deps";
import { HttpError, unauthorized } from "../http";
import { scheduleSyncPush } from "../push/sync";

import {
  StoreKitVerificationError,
  type VerifiedRenewalInfo,
  type VerifiedTransaction,
} from "./apple-verifier";
import { billingStatusJson, type BillingStatusResponse } from "./entitlement";
import {
  appAccountTokenForAppleSub,
  productForId,
  TRANSITION_GRACE_MS,
} from "./products";

export const billingSyncBodySchema = z.strictObject({
  signedTransactionInfo: z.string().trim().min(1),
  signedRenewalInfo: z.string().trim().min(1),
});
export type BillingSyncBody = z.output<typeof billingSyncBodySchema>;

export function deriveSubscriptionStatus(
  tx: VerifiedTransaction,
  renewal: VerifiedRenewalInfo | undefined,
  now: Date,
): SubscriptionStatus {
  const nowMs = now.getTime();
  if (tx.revocationDate) return "revoked";
  const expired = tx.expiresDate !== undefined && tx.expiresDate.getTime() <= nowMs;
  if (
    renewal?.gracePeriodExpiresDate &&
    renewal.gracePeriodExpiresDate.getTime() > nowMs &&
    expired
  ) {
    return "grace_period";
  }
  if (expired) return "expired";
  if (tx.offerType === 1) return "trial";
  return "active";
}

function normalizeAutoRenewProductId(renewal: VerifiedRenewalInfo | undefined): string | null {
  if (!renewal) return null;
  if (renewal.autoRenewStatus === 0) return null;
  return renewal.autoRenewProductId ?? null;
}

function isSubscriptionRowActive(
  row: typeof familySubscription.$inferSelect,
  now: Date,
): boolean {
  const nowMs = now.getTime();
  if (row.status === "active" || row.status === "trial") {
    return row.currentPeriodEnd === null || row.currentPeriodEnd.getTime() > nowMs;
  }
  if (row.status === "grace_period") {
    if (row.graceExpiresAt !== null) return row.graceExpiresAt.getTime() > nowMs;
    return row.currentPeriodEnd !== null && row.currentPeriodEnd.getTime() > nowMs;
  }
  return false;
}

/**
 * Verifies both `signedTransactionInfo` and `signedRenewalInfo` via StoreKit 2 `SignedDataVerifier`,
 * rejects Apple Family Sharing, enforces 1-family attachment + subscriber ownership on Restore
 * Purchases (granting 7-day transition grace to any detached prior family), and returns the
 * updated billing status.
 */
export async function syncSubscription(
  db: Db,
  session: Session,
  body: BillingSyncBody,
  now: Date,
): Promise<BillingStatusResponse> {
  await requireOwner(db, session);

  const { storeKit } = getDeps();
  let txInfo: VerifiedTransaction;
  let renewalInfo: VerifiedRenewalInfo;
  try {
    [txInfo, renewalInfo] = await Promise.all([
      storeKit.verifyTransaction(body.signedTransactionInfo),
      storeKit.verifyRenewalInfo(body.signedRenewalInfo),
    ]);
  } catch (error) {
    if (error instanceof StoreKitVerificationError) {
      throw new HttpError(401, "invalid_billing_signature", error.message);
    }
    throw error;
  }

  if (txInfo.inAppOwnershipType === "FAMILY_SHARED") {
    throw new HttpError(
      403,
      "family_sharing_not_supported",
      "Apple Family Sharing is not supported because one Lull subscription already covers your whole family.",
    );
  }

  if (
    txInfo.originalTransactionId !== renewalInfo.originalTransactionId ||
    txInfo.environment !== renewalInfo.environment
  ) {
    throw new HttpError(
      400,
      "billing_mismatch",
      "The transaction and renewal payloads do not refer to the same subscription.",
    );
  }

  const product = productForId(txInfo.productId);
  if (!product) {
    throw new HttpError(400, "unknown_product", `Unrecognized subscription product: ${txInfo.productId}`);
  }

  const status = deriveSubscriptionStatus(txInfo, renewalInfo, now);
  const autoRenewProductId = normalizeAutoRenewProductId(renewalInfo);
  const graceExpiresAt = status === "grace_period" ? (renewalInfo.gracePeriodExpiresDate ?? null) : null;

  const detachedFamilyIds: string[] = [];

  await db.transaction(async (tx) => {
    const [fam] = await tx
      .select({ id: family.id })
      .from(family)
      .where(eq(family.id, session.familyId))
      .for("no key update");
    if (!fam) throw unauthorized();
    await requireOwner(tx, session);

    const [caller] = await tx
      .select({ id: member.id, appleSub: member.appleSub })
      .from(member)
      .where(and(eq(member.id, session.memberId), eq(member.familyId, session.familyId)))
      .limit(1);
    if (!caller) throw unauthorized();

    const expectedToken = caller.appleSub ? appAccountTokenForAppleSub(caller.appleSub) : null;
    const txToken = txInfo.appAccountToken?.toLowerCase() ?? null;

    // Prevent attaching a transaction explicitly bound to a different Apple account.
    if (txToken && expectedToken && txToken !== expectedToken.toLowerCase()) {
      throw new HttpError(
        403,
        "subscription_owned_by_another_account",
        "This Apple subscription belongs to a different Lull account.",
      );
    }

    const [existing] = await tx
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, txInfo.originalTransactionId))
      .for("update");

    // Check whether this target family already has a *different* active subscription paid by someone else.
    const otherFamilySubs = await tx
      .select()
      .from(familySubscription)
      .where(
        and(
          eq(familySubscription.familyId, session.familyId),
          ne(familySubscription.originalTransactionId, txInfo.originalTransactionId),
        ),
      )
      .for("update");
    const conflictingSub = otherFamilySubs.find(
      (sub) =>
        isSubscriptionRowActive(sub, now) &&
        sub.subscriberMemberId !== session.memberId &&
        !(
          sub.subscriberAppleSub !== null &&
          caller.appleSub !== null &&
          sub.subscriberAppleSub === caller.appleSub
        ),
    );
    if (conflictingSub) {
      throw new HttpError(
        409,
        "family_already_covered",
        "This family already has an active subscription paid by another member.",
      );
    }

    if (existing) {
      const sameFamily = existing.familyId === session.familyId;
      if (!sameFamily) {
        const matchesSub =
          existing.subscriberAppleSub !== null &&
          caller.appleSub !== null &&
          existing.subscriberAppleSub === caller.appleSub;
        const matchesToken =
          expectedToken !== null &&
          ((existing.appAccountToken !== null &&
            existing.appAccountToken.toLowerCase() === expectedToken.toLowerCase()) ||
            (existing.subscriberAppleSub === null && txToken === expectedToken.toLowerCase()));

        if (!matchesSub && !matchesToken) {
          throw new HttpError(
            403,
            "subscription_owned_by_another_account",
            "This subscription is linked to another Lull account and cannot be moved here.",
          );
        }

        // Detaching from a prior family with remaining members grants that family 7-day grace.
        if (existing.familyId !== null) {
          const priorFamilyId = existing.familyId;
          const [priorFam] = await tx
            .select({ id: family.id, transitionGraceUntil: family.transitionGraceUntil })
            .from(family)
            .where(eq(family.id, priorFamilyId))
            .for("update");
          if (priorFam) {
            const graceTarget = new Date(now.getTime() + TRANSITION_GRACE_MS);
            const nextGrace =
              priorFam.transitionGraceUntil &&
              priorFam.transitionGraceUntil.getTime() > graceTarget.getTime()
                ? priorFam.transitionGraceUntil
                : graceTarget;
            await tx
              .update(family)
              .set({ transitionGraceUntil: nextGrace })
              .where(eq(family.id, priorFamilyId));
            detachedFamilyIds.push(priorFamilyId);
          }
        }
      }

      await tx
        .update(familySubscription)
        .set({
          familyId: session.familyId,
          subscriberMemberId: session.memberId,
          subscriberAppleSub: existing.subscriberAppleSub ?? caller.appleSub,
          appAccountToken: txInfo.appAccountToken ?? existing.appAccountToken ?? expectedToken,
          productId: product.productId,
          tier: product.tier,
          status,
          environment: txInfo.environment,
          currentPeriodEnd: txInfo.expiresDate ?? null,
          autoRenewProductId,
          graceExpiresAt,
          updatedAt: now,
        })
        .where(eq(familySubscription.id, existing.id));
    } else {
      await tx.insert(familySubscription).values({
        originalTransactionId: txInfo.originalTransactionId,
        familyId: session.familyId,
        subscriberMemberId: session.memberId,
        subscriberAppleSub: caller.appleSub,
        appAccountToken: txInfo.appAccountToken ?? expectedToken,
        productId: product.productId,
        tier: product.tier,
        status,
        environment: txInfo.environment,
        currentPeriodEnd: txInfo.expiresDate ?? null,
        autoRenewProductId,
        graceExpiresAt,
        createdAt: now,
        updatedAt: now,
      });
    }

    if (status === "active" || status === "trial" || status === "grace_period") {
      await tx
        .update(family)
        .set({ transitionGraceUntil: null })
        .where(eq(family.id, session.familyId));
    }
  });

  scheduleSyncPush(session.familyId, {});
  for (const priorId of detachedFamilyIds) {
    scheduleSyncPush(priorId, {});
  }

  return billingStatusJson(db, session, now);
}
