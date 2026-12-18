import { and, eq, inArray, sql } from "drizzle-orm";
import { z } from "zod";

import type { Db, Tx } from "../db/client";
import {
  appleNotificationLog,
  baby,
  familySubscription,
  nudge,
  type SubscriptionStatus,
} from "../db/schema";
import { getDeps } from "../deps";
import { HttpError } from "../http";
import { scheduleSyncPush } from "../push/sync";

import {
  StoreKitVerificationError,
  type VerifiedNotification,
  type VerifiedRenewalInfo,
  type VerifiedTransaction,
} from "./apple-verifier";
import { resolveEntitlement } from "./entitlement";
import { productForId } from "./products";
import { deriveSubscriptionStatus, isStaleSignedUpdate } from "./sync";

export const appleWebhookBodySchema = z.strictObject({
  signedPayload: z.string().trim().min(1),
});
export type AppleWebhookBody = z.output<typeof appleWebhookBodySchema>;

export interface AppleWebhookResult {
  ok: true;
  duplicate?: true;
  ignored?: string;
}

function nextStatusForNotification(
  notification: VerifiedNotification,
  tx: VerifiedTransaction | undefined,
  renewal: VerifiedRenewalInfo | undefined,
  existingStatus: SubscriptionStatus | undefined,
  now: Date,
): { status: SubscriptionStatus; graceExpiresAt: Date | null } {
  const type = notification.notificationType;
  const subtype = notification.subtype;

  switch (type) {
    case "SUBSCRIBED": {
      if (tx) return { status: deriveSubscriptionStatus(tx, renewal, now), graceExpiresAt: null };
      return { status: "active", graceExpiresAt: null };
    }
    case "DID_RENEW":
      return { status: "active", graceExpiresAt: null };
    case "DID_FAIL_TO_RENEW": {
      const hasGrace =
        subtype === "GRACE_PERIOD" ||
        (renewal?.gracePeriodExpiresDate !== undefined &&
          renewal.gracePeriodExpiresDate.getTime() > now.getTime());
      if (hasGrace) {
        return {
          status: "grace_period",
          graceExpiresAt: renewal?.gracePeriodExpiresDate ?? null,
        };
      }
      if (tx?.expiresDate && tx.expiresDate.getTime() > now.getTime()) {
        return { status: "active", graceExpiresAt: null };
      }
      return { status: "expired", graceExpiresAt: null };
    }
    case "GRACE_PERIOD_EXPIRED":
    case "EXPIRED":
      return { status: "expired", graceExpiresAt: null };
    case "REFUND":
    case "REVOKE":
      return { status: "revoked", graceExpiresAt: null };
    case "REFUND_REVERSED": {
      if (tx) return { status: deriveSubscriptionStatus(tx, renewal, now), graceExpiresAt: null };
      return { status: "active", graceExpiresAt: null };
    }
    case "DID_CHANGE_RENEWAL_PREF":
    case "DID_CHANGE_RENEWAL_STATUS":
    case "OFFER_REDEEMED":
    case "RENEWAL_EXTENDED":
    case "RENEWAL_EXTENSION": {
      if (tx) {
        const derived = deriveSubscriptionStatus(tx, renewal, now);
        return {
          status: derived,
          graceExpiresAt: derived === "grace_period" ? (renewal?.gracePeriodExpiresDate ?? null) : null,
        };
      }
      return { status: existingStatus ?? "active", graceExpiresAt: null };
    }
    default:
      if (tx) {
        const derived = deriveSubscriptionStatus(tx, renewal, now);
        return {
          status: derived,
          graceExpiresAt: derived === "grace_period" ? (renewal?.gracePeriodExpiresDate ?? null) : null,
        };
      }
      return { status: existingStatus ?? "active", graceExpiresAt: null };
  }
}

async function cancelPendingNudgesInTx(tx: Tx, familyId: string): Promise<string[]> {
  const babies = await tx
    .select({ id: baby.id })
    .from(baby)
    .where(eq(baby.familyId, familyId));
  if (babies.length === 0) return [];
  const babyIds = babies.map((b) => b.id);

  const pending = await tx
    .select({ id: nudge.id, qstashId: nudge.qstashId })
    .from(nudge)
    .where(and(inArray(nudge.babyId, babyIds), eq(nudge.status, "pending")));
  if (pending.length === 0) return [];

  await tx
    .update(nudge)
    .set({ status: "cancelled", detail: "subscription lapsed" })
    .where(
      and(
        inArray(
          nudge.id,
          pending.map((row) => row.id),
        ),
        eq(nudge.status, "pending"),
      ),
    );
  return pending.flatMap((row) => (row.qstashId ? [row.qstashId] : []));
}

/**
 * Handles App Store Server Notifications v2 (`POST /api/webhooks/apple`):
 * - Verifies `signedPayload`, `data.signedTransactionInfo`, and `data.signedRenewalInfo` via `SignedDataVerifier`.
 * - Deduplicates idempotently by `notificationUUID` in `apple_notification_log`.
 * - Ignores `FAMILY_SHARED` transactions.
 * - Cancels pending QStash nudges when a family actually transitions to `free` (no active override/grace).
 */
export async function handleAppleWebhook(
  db: Db,
  body: AppleWebhookBody,
  now: Date,
): Promise<AppleWebhookResult> {
  const deps = getDeps();
  const { storeKit } = deps;

  let notification: VerifiedNotification;
  let txInfo: VerifiedTransaction | undefined;
  let renewalInfo: VerifiedRenewalInfo | undefined;
  try {
    notification = await storeKit.verifyNotification(body.signedPayload);
    if (notification.signedTransactionInfo) {
      txInfo = await storeKit.verifyTransaction(notification.signedTransactionInfo);
    }
    if (notification.signedRenewalInfo) {
      renewalInfo = await storeKit.verifyRenewalInfo(notification.signedRenewalInfo);
    }
  } catch (error) {
    if (error instanceof StoreKitVerificationError) {
      if (error.retryable) {
        throw new HttpError(503, "billing_verification_unavailable", error.message);
      }
      throw new HttpError(401, "invalid_apple_notification", error.message);
    }
    throw error;
  }

  if (txInfo && txInfo.environment !== notification.environment) {
    throw new HttpError(400, "billing_mismatch", "Notification and transaction environments differ.");
  }
  if (renewalInfo && renewalInfo.environment !== notification.environment) {
    throw new HttpError(400, "billing_mismatch", "Notification and renewal environments differ.");
  }

  const originalTransactionId =
    txInfo?.originalTransactionId ?? renewalInfo?.originalTransactionId ?? null;
  const rawProductId =
    txInfo?.productId ?? renewalInfo?.productId ?? renewalInfo?.autoRenewProductId ?? null;
  const productId = rawProductId && rawProductId.trim().length > 0 ? rawProductId.trim() : null;
  const rawOfferType = txInfo?.offerType ?? renewalInfo?.offerType;
  const offerType =
    typeof rawOfferType === "number" &&
    Number.isInteger(rawOfferType) &&
    rawOfferType > 0 &&
    rawOfferType <= 2_147_483_647
      ? rawOfferType
      : null;

  const outcome = await db.transaction(async (tx) => {
    const inserted = await tx
      .insert(appleNotificationLog)
      .values({
        notificationUuid: notification.notificationUUID,
        notificationType: notification.notificationType,
        subtype: notification.subtype ?? null,
        originalTransactionId,
        environment: notification.environment,
        productId,
        offerType,
        receivedAt: now,
      })
      .onConflictDoNothing({ target: appleNotificationLog.notificationUuid })
      .returning({ notificationUuid: appleNotificationLog.notificationUuid });

    if (inserted.length === 0) {
      return { duplicate: true as const };
    }

    if (notification.notificationType === "TEST") {
      return { ok: true as const };
    }

    if (txInfo?.inAppOwnershipType === "FAMILY_SHARED") {
      return { ignored: "family_shared" as const };
    }

    if (!originalTransactionId) {
      return { ignored: "no_transaction_id" as const };
    }

    // Serialize concurrent sync + ASSN v2 webhook inserts/updates for the same subscription.
    await tx.execute(
      sql`SELECT pg_advisory_xact_lock(hashtextextended(${`family_subscription:${originalTransactionId}`}, 0))`,
    );

    const [existing] = await tx
      .select()
      .from(familySubscription)
      .where(eq(familySubscription.originalTransactionId, originalTransactionId))
      .for("update");

    const incomingTxSignedAt = txInfo
      ? (txInfo.signedDate ?? null)
      : (notification.signedDate ?? null);
    const incomingRenewalSignedAt = renewalInfo?.signedDate ?? null;

    const txStale =
      existing !== undefined && isStaleSignedUpdate(existing.lastTxSignedAt, incomingTxSignedAt);
    const renewalStale =
      existing !== undefined &&
      renewalInfo !== undefined &&
      isStaleSignedUpdate(existing.lastRenewalSignedAt, incomingRenewalSignedAt);

    // If every carried sub-payload is stale relative to stored timestamps, ignore cleanly.
    if (existing && txStale && (renewalInfo === undefined || renewalStale)) {
      return { ignored: "stale" as const };
    }

    const product = productForId(txInfo?.productId ?? existing?.productId);
    if (!product) {
      return { ignored: "unknown_product" as const };
    }

    const computed = nextStatusForNotification(
      notification,
      txInfo,
      renewalInfo,
      existing?.status,
      now,
    );
    const status = existing && txStale ? existing.status : computed.status;
    const graceExpiresAt =
      existing && renewalStale
        ? existing.graceExpiresAt
        : status === "grace_period"
          ? computed.graceExpiresAt
          : null;

    const nextAutoRenew =
      renewalInfo !== undefined && !renewalStale
        ? renewalInfo.autoRenewStatus === 0
          ? null
          : (renewalInfo.autoRenewProductId ?? existing?.autoRenewProductId ?? null)
        : (existing?.autoRenewProductId ?? null);

    let affectedFamilyId: string | null = existing?.familyId ?? null;

    if (existing) {
      await tx
        .update(familySubscription)
        .set({
          productId: txStale ? existing.productId : product.productId,
          tier: txStale ? existing.tier : product.tier,
          status,
          environment: notification.environment,
          currentPeriodEnd: txStale
            ? existing.currentPeriodEnd
            : (txInfo?.expiresDate ?? existing.currentPeriodEnd),
          autoRenewProductId: nextAutoRenew,
          graceExpiresAt,
          appAccountToken: txStale
            ? existing.appAccountToken
            : (txInfo?.appAccountToken ?? existing.appAccountToken),
          lastTxSignedAt: txStale
            ? existing.lastTxSignedAt
            : (incomingTxSignedAt ?? existing.lastTxSignedAt),
          lastRenewalSignedAt:
            renewalInfo !== undefined && !renewalStale
              ? (incomingRenewalSignedAt ?? existing.lastRenewalSignedAt)
              : existing.lastRenewalSignedAt,
          updatedAt: now,
        })
        .where(eq(familySubscription.id, existing.id));
    } else {
      // Webhook arrived before client sync; persist unattached row so client sync/restore picks it up.
      await tx.insert(familySubscription).values({
        originalTransactionId,
        familyId: null,
        subscriberMemberId: null,
        subscriberAppleSub: null,
        appAccountToken: txInfo?.appAccountToken ?? null,
        productId: product.productId,
        tier: product.tier,
        status,
        environment: notification.environment,
        currentPeriodEnd: txInfo?.expiresDate ?? null,
        autoRenewProductId: nextAutoRenew,
        graceExpiresAt,
        lastTxSignedAt: incomingTxSignedAt,
        lastRenewalSignedAt: incomingRenewalSignedAt,
        createdAt: now,
        updatedAt: now,
      });
    }

    let cancelledNudgeIds: string[] = [];
    if (affectedFamilyId && (status === "expired" || status === "revoked")) {
      // Only cancel nudges if the family is actually free now (e.g. no active override or transition grace).
      const resolved = await resolveEntitlement(tx, affectedFamilyId, now);
      if (!resolved.isActive) {
        cancelledNudgeIds = await cancelPendingNudgesInTx(tx, affectedFamilyId);
      }
    }

    return {
      ok: true as const,
      affectedFamilyId,
      cancelledNudgeIds,
    };
  });

  if ("duplicate" in outcome) {
    return { ok: true, duplicate: true };
  }
  if ("ignored" in outcome) {
    return { ok: true, ignored: outcome.ignored };
  }

  if (outcome.cancelledNudgeIds && outcome.cancelledNudgeIds.length > 0 && deps.qstash) {
    await Promise.all(
      outcome.cancelledNudgeIds.map((messageId) =>
        deps.qstash!.cancel(messageId).catch((error) => {
          console.error("could not cancel QStash nudge after subscription lapse", { messageId }, error);
        }),
      ),
    );
  }

  if (outcome.affectedFamilyId) {
    scheduleSyncPush(outcome.affectedFamilyId, {});
  }

  return { ok: true };
}
