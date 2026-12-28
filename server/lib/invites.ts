/**
 * Caregiver QR invites and family member management.
 *
 * An invite is a single-use, 24-hour capability token (`lull_inv_<43 base64url chars>`). Only
 * its SHA-256 hex digest is stored in Postgres (`invite.token_hash`), and lookups verify the
 * digest with `timingSafeEqual`. Accepting an invite requires a signed-in Apple account and
 * moves that member (with all their signed-in devices) into the target family.
 */
import { createHash, randomBytes, timingSafeEqual } from "node:crypto";

import { and, asc, eq, inArray, isNotNull, isNull, or } from "drizzle-orm";
import { z } from "zod";

import { listBabies, listMembers } from "./account";
import { revokeSealedAppleGrant, type AppleGrantDeps } from "./auth/apple-grant";
import type { Session } from "./auth/session";
import { resolveEntitlement } from "./billing/entitlement";
import { TRANSITION_GRACE_MS } from "./billing/products";
import type { Db, Tx } from "./db/client";
import {
  baby,
  chatMessage,
  device,
  event,
  family,
  familySubscription,
  importJob,
  invite,
  liveActivityJob,
  liveActivityToken,
  llmCall,
  member,
  nudge,
  plan,
  profileFact,
  question,
} from "./db/schema";
import { getDeps } from "./deps";
import { parseEventId } from "./events/validation";
import { badRequest, HttpError, notFound, ownerRequired, unauthorized } from "./http";
import {
  endDeletedBabyLiveActivities,
  type DeletedBabyTokenSnapshot,
} from "./live-activities/sync";
import { syncNudges } from "./nudges/sync";
import { scheduleSyncPush } from "./push/sync";
import type { QStashClient } from "./qstash";

/** Maximum number of caregivers allowed in one family. */
export const MAX_MEMBERS_PER_FAMILY = 6;
/** Invite lifetime: 24 hours. */
export const INVITE_TTL_MS = 24 * 3_600_000;
export const INVITE_TOKEN_PREFIX = "lull_inv_";
const INVITE_TOKEN_PATTERN = /^lull_inv_[A-Za-z0-9_-]{43}$/;
const DEFAULT_INVITE_BASE_URL = "https://lull.family";

export const acceptInviteBodySchema = z.strictObject({
  leaveAndDelete: z.boolean().optional(),
});
export type AcceptInviteBody = z.output<typeof acceptInviteBodySchema>;

export function newInviteToken(): { token: string; tokenHash: string } {
  const token = INVITE_TOKEN_PREFIX + randomBytes(32).toString("base64url");
  return { token, tokenHash: hashInviteToken(token) };
}

export function hashInviteToken(token: string): string {
  return createHash("sha256").update(token).digest("hex");
}

function constantTimeHashMatches(storedHex: string, candidateBuf: Buffer): boolean {
  if (!/^[0-9a-f]{64}$/i.test(storedHex)) return false;
  const storedBuf = Buffer.from(storedHex, "hex");
  return storedBuf.length === candidateBuf.length && timingSafeEqual(storedBuf, candidateBuf);
}

export function inviteUrl(token: string): string {
  const configured = process.env.INVITE_BASE_URL?.trim();
  const base = (configured || DEFAULT_INVITE_BASE_URL).replace(/\/+$/, "");
  return `${base}/join/${token}`;
}

function inviteNotFound(): HttpError {
  return new HttpError(404, "invite_not_found", "This invite link is not valid.");
}

function inviteUsed(): HttpError {
  return new HttpError(410, "invite_used", "This invite has already been used.");
}

function inviteExpired(): HttpError {
  return new HttpError(410, "invite_expired", "This invite has expired.");
}

function familyFull(): HttpError {
  return new HttpError(
    409,
    "family_full",
    `This family already has the maximum of ${MAX_MEMBERS_PER_FAMILY} caregivers.`,
  );
}

function ownerMustTransfer(): HttpError {
  return new HttpError(
    409,
    "owner_must_transfer",
    "Make another member an owner before leaving the family.",
  );
}

async function cancelPendingNudges(
  qstash: QStashClient | undefined,
  qstashIds: string[],
  context: Record<string, unknown>,
): Promise<void> {
  if (!qstash || qstashIds.length === 0) return;
  await Promise.all(
    qstashIds.map((messageId) =>
      qstash.cancel(messageId).catch((error) => {
        console.error("could not cancel QStash nudge for deleted family", context, error);
      }),
    ),
  );
}

async function collectPendingMemberNudges(tx: Tx, memberId: string): Promise<string[]> {
  const pending = await tx
    .select({ qstashId: nudge.qstashId })
    .from(nudge)
    .where(
      and(
        eq(nudge.memberId, memberId),
        eq(nudge.status, "pending"),
        isNotNull(nudge.qstashId),
      ),
    );
  return pending.flatMap((row) => (row.qstashId ? [row.qstashId] : []));
}

async function collectPendingFamilyNudges(tx: Tx, familyId: string): Promise<string[]> {
  const babies = await tx
    .select({ id: baby.id })
    .from(baby)
    .where(eq(baby.familyId, familyId));
  if (babies.length === 0) return [];
  const babyIds = babies.map((row) => row.id);
  const pendingNudges = await tx
    .select({ qstashId: nudge.qstashId })
    .from(nudge)
    .where(
      and(inArray(nudge.babyId, babyIds), eq(nudge.status, "pending"), isNotNull(nudge.qstashId)),
    );
  const pendingLaJobs = await tx
    .select({ qstashId: liveActivityJob.qstashId })
    .from(liveActivityJob)
    .where(
      and(
        inArray(liveActivityJob.babyId, babyIds),
        eq(liveActivityJob.status, "pending"),
        isNotNull(liveActivityJob.qstashId),
      ),
    );
  return [
    ...pendingNudges.flatMap((row) => (row.qstashId ? [row.qstashId] : [])),
    ...pendingLaJobs.flatMap((row) => (row.qstashId ? [row.qstashId] : [])),
  ];
}

async function collectLiveActivityTokenSnapshots(
  tx: Tx,
  familyId: string,
  memberId?: string,
): Promise<DeletedBabyTokenSnapshot[]> {
  const babies = await tx
    .select({ id: baby.id, name: baby.name, colorIndex: baby.colorIndex })
    .from(baby)
    .where(eq(baby.familyId, familyId));
  if (babies.length === 0) return [];
  const babyIds = babies.map((row) => row.id);
  const babyById = new Map(babies.map((row) => [row.id, row]));

  const rows = memberId
    ? await tx
        .select({
          babyId: liveActivityToken.babyId,
          deviceId: liveActivityToken.deviceId,
          pushToken: liveActivityToken.pushToken,
          apnsEnvironment: liveActivityToken.apnsEnvironment,
          lastPushTimestamp: liveActivityToken.lastPushTimestamp,
        })
        .from(liveActivityToken)
        .innerJoin(device, eq(device.id, liveActivityToken.deviceId))
        .where(and(eq(device.memberId, memberId), inArray(liveActivityToken.babyId, babyIds)))
    : await tx
        .select({
          babyId: liveActivityToken.babyId,
          deviceId: liveActivityToken.deviceId,
          pushToken: liveActivityToken.pushToken,
          apnsEnvironment: liveActivityToken.apnsEnvironment,
          lastPushTimestamp: liveActivityToken.lastPushTimestamp,
        })
        .from(liveActivityToken)
        .where(inArray(liveActivityToken.babyId, babyIds));

  return rows.map((row) => {
    const b = babyById.get(row.babyId);
    return {
      deviceId: row.deviceId,
      pushToken: row.pushToken,
      apnsEnvironment: row.apnsEnvironment,
      lastPushTimestamp: row.lastPushTimestamp,
      babyName: b?.name?.trim() || "Baby",
      babyColorIndex: Math.max(0, Math.min(7, b?.colorIndex ?? 0)),
      showBabyName: true,
    };
  });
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
 * Detaches any subscriptions paid by `memberId` / `memberAppleSub` from `oldFamilyId`, preserving
 * `subscriber_apple_sub` and `app_account_token` so the payer can Restore Purchases later.
 * When an active subscription is detached and other members remain in `oldFamilyId`, grants the
 * remaining family a 7-day `transition_grace_until` window.
 */
async function detachMemberSubscriptions(
  tx: Tx,
  oldFamilyId: string,
  memberId: string,
  memberAppleSub: string | null,
  now: Date,
  remainingMembersExist: boolean,
): Promise<{ detachedActive: boolean }> {
  const ownerMatch = memberAppleSub
    ? or(
        eq(familySubscription.subscriberMemberId, memberId),
        eq(familySubscription.subscriberAppleSub, memberAppleSub),
      )
    : eq(familySubscription.subscriberMemberId, memberId);

  const subs = await tx
    .select()
    .from(familySubscription)
    .where(and(eq(familySubscription.familyId, oldFamilyId), ownerMatch))
    .for("update");
  if (subs.length === 0) return { detachedActive: false };

  let detachedActive = false;
  for (const sub of subs) {
    if (isSubscriptionActiveAt(sub, now)) detachedActive = true;
    await tx
      .update(familySubscription)
      .set({
        familyId: null,
        subscriberMemberId: null,
        subscriberAppleSub: sub.subscriberAppleSub ?? memberAppleSub,
        updatedAt: now,
      })
      .where(eq(familySubscription.id, sub.id));
  }

  if (detachedActive && remainingMembersExist) {
    const [oldFam] = await tx
      .select({ transitionGraceUntil: family.transitionGraceUntil })
      .from(family)
      .where(eq(family.id, oldFamilyId))
      .for("no key update");
    if (oldFam) {
      const graceTarget = new Date(now.getTime() + TRANSITION_GRACE_MS);
      const nextGrace =
        oldFam.transitionGraceUntil &&
        oldFam.transitionGraceUntil.getTime() > graceTarget.getTime()
          ? oldFam.transitionGraceUntil
          : graceTarget;
      await tx
        .update(family)
        .set({ transitionGraceUntil: nextGrace })
        .where(eq(family.id, oldFamilyId));
    }
  }

  return { detachedActive };
}

/**
 * Returns true if the family holds any user-entered or logged data, or an active subscription
 * (beyond the default empty family + single unnamed baby shell created on first Sign in with Apple).
 */
async function familyHasData(tx: Tx, familyId: string, now: Date): Promise<boolean> {
  const [fam] = await tx
    .select({ openrouterKeyEncrypted: family.openrouterKeyEncrypted })
    .from(family)
    .where(eq(family.id, familyId))
    .limit(1);
  if (!fam) return false;
  if (fam.openrouterKeyEncrypted !== null) return true;

  const subs = await tx
    .select()
    .from(familySubscription)
    .where(eq(familySubscription.familyId, familyId));
  if (subs.some((sub) => isSubscriptionActiveAt(sub, now))) return true;

  const babies = await tx
    .select({
      id: baby.id,
      name: baby.name,
      pronoun: baby.pronoun,
      birthDate: baby.birthDate,
      dueDate: baby.dueDate,
      feedingTypes: baby.feedingTypes,
    })
    .from(baby)
    .where(eq(baby.familyId, familyId));
  if (babies.length > 1) return true;
  if (
    babies.some(
      (b) =>
        (b.name !== null && b.name.trim() !== "") ||
        b.pronoun !== null ||
        b.birthDate !== null ||
        b.dueDate !== null ||
        b.feedingTypes.length > 0,
    )
  ) {
    return true;
  }

  const [hasImport] = await tx
    .select({ id: importJob.id })
    .from(importJob)
    .where(eq(importJob.familyId, familyId))
    .limit(1);
  if (hasImport) return true;

  if (babies.length === 0) return false;
  const babyIds = babies.map((b) => b.id);

  const hasEvent = await tx
    .select({ id: event.id })
    .from(event)
    .where(inArray(event.babyId, babyIds))
    .limit(1);
  if (hasEvent.length > 0) return true;
  const hasPlan = await tx
    .select({ id: plan.id })
    .from(plan)
    .where(inArray(plan.babyId, babyIds))
    .limit(1);
  if (hasPlan.length > 0) return true;
  const hasChat = await tx
    .select({ id: chatMessage.id })
    .from(chatMessage)
    .where(inArray(chatMessage.babyId, babyIds))
    .limit(1);
  if (hasChat.length > 0) return true;
  const hasFact = await tx
    .select({ babyId: profileFact.babyId })
    .from(profileFact)
    .where(inArray(profileFact.babyId, babyIds))
    .limit(1);
  if (hasFact.length > 0) return true;
  const hasQuestion = await tx
    .select({ id: question.id })
    .from(question)
    .where(inArray(question.babyId, babyIds))
    .limit(1);
  return hasQuestion.length > 0;
}

/**
 * Clears references to `memberId` inside `oldFamilyId` when that member moves to another family
 * while `oldFamilyId` stays alive (other caregivers remain), avoiding cross-family FK links.
 */
async function detachMemberFromFamily(tx: Tx, oldFamilyId: string, memberId: string): Promise<void> {
  const babies = await tx
    .select({ id: baby.id })
    .from(baby)
    .where(eq(baby.familyId, oldFamilyId));
  if (babies.length > 0) {
    const babyIds = babies.map((b) => b.id);
    await tx
      .update(event)
      .set({ memberId: null })
      .where(and(inArray(event.babyId, babyIds), eq(event.memberId, memberId)));
    await tx
      .update(question)
      .set({ answeredBy: null })
      .where(and(inArray(question.babyId, babyIds), eq(question.answeredBy, memberId)));
    await tx
      .update(chatMessage)
      .set({ memberId: null })
      .where(and(inArray(chatMessage.babyId, babyIds), eq(chatMessage.memberId, memberId)));
  }
  await tx
    .update(llmCall)
    .set({ memberId: null })
    .where(and(eq(llmCall.familyId, oldFamilyId), eq(llmCall.memberId, memberId)));
  await tx
    .update(invite)
    .set({ createdBy: null })
    .where(and(eq(invite.familyId, oldFamilyId), eq(invite.createdBy, memberId)));
  await tx
    .update(invite)
    .set({ usedBy: null })
    .where(and(eq(invite.familyId, oldFamilyId), eq(invite.usedBy, memberId)));
}

/** Creates a 24-hour single-use invite for the caller's family (owner only). */
export async function createInvite(
  db: Db,
  session: Session,
  now: Date,
): Promise<{ id: string; token: string; url: string; expiresAt: Date }> {
  return db.transaction(async (tx) => {
    const [fam] = await tx
      .select({ id: family.id })
      .from(family)
      .where(eq(family.id, session.familyId))
      .for("no key update");
    if (!fam) throw unauthorized();

    const members = await tx
      .select({ id: member.id, role: member.role })
      .from(member)
      .where(eq(member.familyId, session.familyId));
    const caller = members.find((row) => row.id === session.memberId);
    if (!caller) throw unauthorized();
    if (caller.role !== "owner") throw ownerRequired();
    if (members.length >= MAX_MEMBERS_PER_FAMILY) throw familyFull();

    const { token, tokenHash } = newInviteToken();
    const expiresAt = new Date(now.getTime() + INVITE_TTL_MS);
    const [row] = await tx
      .insert(invite)
      .values({
        familyId: session.familyId,
        tokenHash,
        createdBy: session.memberId,
        createdAt: now,
        expiresAt,
      })
      .returning();
    return {
      id: row!.id,
      token,
      url: inviteUrl(token),
      expiresAt: row!.expiresAt,
    };
  });
}

/** Cancels an unused invite belonging to the caller's family (owner only). */
export async function cancelInvite(db: Db, session: Session, inviteId: string): Promise<void> {
  const id = parseEventId(inviteId);
  if (!id) throw badRequest("The invite id must be a UUID.");

  await db.transaction(async (tx) => {
    const [caller] = await tx
      .select({ id: member.id, role: member.role })
      .from(member)
      .where(and(eq(member.id, session.memberId), eq(member.familyId, session.familyId)))
      .limit(1);
    if (!caller) throw unauthorized();
    if (caller.role !== "owner") throw ownerRequired();

    const [row] = await tx
      .select({ id: invite.id, usedAt: invite.usedAt })
      .from(invite)
      .where(and(eq(invite.id, id), eq(invite.familyId, session.familyId)))
      .for("update");
    if (!row) throw notFound("There is no such invite.");
    if (row.usedAt !== null) {
      throw new HttpError(409, "invite_used", "This invite has already been used.");
    }
    await tx.delete(invite).where(and(eq(invite.id, id), eq(invite.familyId, session.familyId)));
  });
}

/**
 * Unauthenticated preview of an invite: returns ONLY the inviter's display name and the family's
 * non-empty baby names, and nothing else.
 */
export async function previewInvite(
  db: Db,
  rawToken: string,
  now: Date,
): Promise<{ inviterName: string | null; babyNames: string[] }> {
  if (!INVITE_TOKEN_PATTERN.test(rawToken)) throw inviteNotFound();
  const hashBuf = createHash("sha256").update(rawToken).digest();
  const hashHex = hashBuf.toString("hex");

  const [row] = await db
    .select()
    .from(invite)
    .where(eq(invite.tokenHash, hashHex))
    .limit(1);
  if (!row || !constantTimeHashMatches(row.tokenHash, hashBuf)) throw inviteNotFound();
  if (row.usedAt !== null) throw inviteUsed();
  if (row.expiresAt.getTime() <= now.getTime()) throw inviteExpired();

  const [inviterRow, babies] = await Promise.all([
    row.createdBy
      ? db
          .select({ displayName: member.displayName })
          .from(member)
          .where(and(eq(member.id, row.createdBy), eq(member.familyId, row.familyId)))
          .limit(1)
      : Promise.resolve([]),
    db
      .select({ name: baby.name })
      .from(baby)
      .where(eq(baby.familyId, row.familyId))
      .orderBy(asc(baby.createdAt), asc(baby.id)),
  ]);

  const inviterName = inviterRow[0]?.displayName?.trim() || null;
  const babyNames = babies
    .map((b) => b.name?.trim() ?? "")
    .filter((name) => name.length > 0);
  return { inviterName, babyNames };
}

export interface AcceptInviteResult {
  family: typeof family.$inferSelect;
  member: typeof member.$inferSelect;
  members: (typeof member.$inferSelect)[];
  babies: (typeof baby.$inferSelect)[];
  /** True when the joining member held an active subscription and the target family is already covered. */
  duplicateSubscriptionWarning: boolean;
}

/**
 * Accepts a single-use invite as a signed-in caregiver, moving the member (and their devices) into
 * the target family.
 *
 * If the caller's current family has any data, `leaveAndDelete: true` is required (otherwise
 * throws `409 leave_confirmation_required`). When leaving, the old family and its data are deleted
 * only if the caller was its last remaining member; otherwise only the caller moves.
 */
export async function acceptInvite(
  db: Db,
  session: Session,
  rawToken: string,
  options: AcceptInviteBody,
  now: Date,
  qstash?: QStashClient,
): Promise<AcceptInviteResult> {
  if (!INVITE_TOKEN_PATTERN.test(rawToken)) throw inviteNotFound();
  const hashBuf = createHash("sha256").update(rawToken).digest();
  const hashHex = hashBuf.toString("hex");

  const outcome = await db.transaction(async (tx) => {
    const [initial] = await tx
      .select({ id: invite.id, familyId: invite.familyId, tokenHash: invite.tokenHash })
      .from(invite)
      .where(eq(invite.tokenHash, hashHex))
      .limit(1);
    if (!initial || !constantTimeHashMatches(initial.tokenHash, hashBuf)) throw inviteNotFound();

    const targetFamilyId = initial.familyId;
    const oldFamilyId = session.familyId;

    // Lock both families in deterministic UUID order to prevent deadlocks on concurrent cross-joins.
    const lockIds = [...new Set([oldFamilyId, targetFamilyId])].sort();
    for (const famId of lockIds) {
      await tx
        .select({ id: family.id })
        .from(family)
        .where(eq(family.id, famId))
        .for("no key update");
    }

    // Re-read invite under lock so single-use is enforced atomically.
    const [lockedInvite] = await tx
      .select()
      .from(invite)
      .where(eq(invite.id, initial.id))
      .for("update");
    if (!lockedInvite) throw inviteNotFound();
    if (lockedInvite.usedAt !== null) throw inviteUsed();
    if (lockedInvite.expiresAt.getTime() <= now.getTime()) throw inviteExpired();

    const [caller] = await tx
      .select()
      .from(member)
      .where(eq(member.id, session.memberId))
      .for("update");
    if (!caller || caller.familyId !== oldFamilyId) throw unauthorized();

    if (oldFamilyId === targetFamilyId) {
      throw new HttpError(409, "already_in_family", "You are already a member of this family.");
    }

    const targetMembers = await tx
      .select({ id: member.id })
      .from(member)
      .where(eq(member.familyId, targetFamilyId));
    if (targetMembers.length >= MAX_MEMBERS_PER_FAMILY) throw familyFull();

    const oldMembers = await tx
      .select({ id: member.id, role: member.role })
      .from(member)
      .where(eq(member.familyId, oldFamilyId));
    const isLastMemberOfOldFamily = oldMembers.length <= 1;

    if (
      !isLastMemberOfOldFamily &&
      caller.role === "owner" &&
      !oldMembers.some((row) => row.id !== session.memberId && row.role === "owner")
    ) {
      throw ownerMustTransfer();
    }

    const hasData = await familyHasData(tx, oldFamilyId, now);
    if (hasData && !options.leaveAndDelete) {
      throw new HttpError(
        409,
        "leave_confirmation_required",
        isLastMemberOfOldFamily
          ? "Your current family has saved data. Confirm leaving and deleting it to join this family."
          : "You are already in another family with saved data. Confirm leaving it to join this family.",
        {
          requiresLeaveConfirmation: true,
          willDeleteOldFamily: isLastMemberOfOldFamily,
        },
      );
    }

    // Check whether the target family is already covered BEFORE mutating membership/subscriptions.
    const targetEntitlement = await resolveEntitlement(tx, targetFamilyId, now);

    // Claim the invite atomically before mutating membership.
    const claimed = await tx
      .update(invite)
      .set({ usedAt: now, usedBy: session.memberId })
      .where(and(eq(invite.id, lockedInvite.id), isNull(invite.usedAt)))
      .returning({ id: invite.id });
    if (claimed.length === 0) throw inviteUsed();

    // Detach any subscriptions paid by the joining member from their old family (granting 7-day
    // transition grace if other members remain) without overwriting the target family's plan.
    const { detachedActive: detachedOldSub } = await detachMemberSubscriptions(
      tx,
      oldFamilyId,
      session.memberId,
      caller.appleSub,
      now,
      !isLastMemberOfOldFamily,
    );
    let callerHasDetachedActiveSub = detachedOldSub;
    if (!callerHasDetachedActiveSub && caller.appleSub) {
      const detachedSubs = await tx
        .select()
        .from(familySubscription)
        .where(
          and(
            isNull(familySubscription.familyId),
            eq(familySubscription.subscriberAppleSub, caller.appleSub),
          ),
        );
      callerHasDetachedActiveSub = detachedSubs.some((sub) => isSubscriptionActiveAt(sub, now));
    }

    const tokenSnapshots = await collectLiveActivityTokenSnapshots(
      tx,
      oldFamilyId,
      isLastMemberOfOldFamily ? undefined : session.memberId,
    );

    let cancelledNudgeIds: string[] = [];
    if (!isLastMemberOfOldFamily) {
      await detachMemberFromFamily(tx, oldFamilyId, session.memberId);
      cancelledNudgeIds = await collectPendingMemberNudges(tx, session.memberId);
      await tx.delete(nudge).where(eq(nudge.memberId, session.memberId));
      const memberDevices = await tx
        .select({ id: device.id })
        .from(device)
        .where(eq(device.memberId, session.memberId));
      if (memberDevices.length > 0) {
        await tx
          .delete(liveActivityToken)
          .where(inArray(liveActivityToken.deviceId, memberDevices.map((d) => d.id)));
      }
    }

    const [moved] = await tx
      .update(member)
      .set({ familyId: targetFamilyId, role: "caregiver" })
      .where(eq(member.id, session.memberId))
      .returning();
    if (!moved) throw unauthorized();

    if (isLastMemberOfOldFamily) {
      cancelledNudgeIds = await collectPendingFamilyNudges(tx, oldFamilyId);
      await tx.delete(family).where(eq(family.id, oldFamilyId));
    }

    const [newFamily] = await tx
      .select()
      .from(family)
      .where(eq(family.id, targetFamilyId))
      .limit(1);
    if (!newFamily) throw unauthorized();

    const members = await listMembers(tx, targetFamilyId);
    const babies = await listBabies(tx, targetFamilyId);

    return {
      result: {
        family: newFamily,
        member: moved,
        members,
        babies,
        duplicateSubscriptionWarning: callerHasDetachedActiveSub && targetEntitlement.isActive,
      },
      targetFamilyId,
      oldFamilyId,
      isLastMemberOfOldFamily,
      cancelledNudgeIds,
      tokenSnapshots,
    };
  });

  await cancelPendingNudges(qstash, outcome.cancelledNudgeIds, {
    oldFamilyId: outcome.oldFamilyId,
  });
  if (outcome.result.member.feedPrepEnabled === true) {
    for (const b of outcome.result.babies) {
      await syncNudges(b.id);
    }
  }
  if (outcome.tokenSnapshots.length > 0) {
    await endDeletedBabyLiveActivities(outcome.tokenSnapshots).catch((error) => {
      console.error(
        "could not end Live Activities after invite acceptance",
        { oldFamilyId: outcome.oldFamilyId },
        error,
      );
    });
  }

  scheduleSyncPush(outcome.targetFamilyId, {
    excludeDevice: session.deviceHeader,
    excludeDeviceId: session.deviceId,
    membersChanged: true,
  });
  if (!outcome.isLastMemberOfOldFamily) {
    scheduleSyncPush(outcome.oldFamilyId, { membersChanged: true });
  }

  return outcome.result;
}

/**
 * Removes another member from the caller's family (owner only), revoking all of their sessions and
 * push tokens immediately and notifying the remaining family devices. A family always keeps at
 * least one owner.
 */
export async function removeMember(
  db: Db,
  session: Session,
  targetMemberId: string,
): Promise<void> {
  const id = parseEventId(targetMemberId);
  if (!id) throw badRequest("The member id must be a UUID.");

  const outcome = await db.transaction(async (tx) => {
    const [fam] = await tx
      .select({ id: family.id })
      .from(family)
      .where(eq(family.id, session.familyId))
      .for("no key update");
    if (!fam) throw unauthorized();

    const members = await tx
      .select({ id: member.id, role: member.role, appleSub: member.appleSub })
      .from(member)
      .where(eq(member.familyId, session.familyId))
      .orderBy(asc(member.id))
      .for("update");
    const caller = members.find((row) => row.id === session.memberId);
    if (!caller) throw unauthorized();
    if (caller.role !== "owner") throw ownerRequired();

    if (id === session.memberId) {
      throw new HttpError(409, "cannot_remove_self", "Use Leave family to remove yourself.");
    }

    const target = members.find((row) => row.id === id);
    if (!target) throw notFound("There is no such family member.");
    if (
      target.role === "owner" &&
      !members.some((row) => row.id !== id && row.role === "owner")
    ) {
      throw ownerMustTransfer();
    }

    // If a co-owner removes the paying member, detach their subscription immediately and grant
    // the remaining family 7-day transition grace so the removed payer is never billed silently.
    await detachMemberSubscriptions(
      tx,
      session.familyId,
      id,
      target.appleSub,
      getDeps().now(),
      members.length > 1,
    );
    await detachMemberFromFamily(tx, session.familyId, id);
    const cancelledNudgeIds = await collectPendingMemberNudges(tx, id);
    const snapshots = await collectLiveActivityTokenSnapshots(tx, session.familyId, id);
    // Revoke all sessions and clear push tokens before deleting the member row.
    await tx
      .update(device)
      .set({ apnsToken: null, liveActivityStartToken: null })
      .where(eq(device.memberId, id));
    await tx.delete(device).where(eq(device.memberId, id));
    await tx.delete(member).where(and(eq(member.id, id), eq(member.familyId, session.familyId)));
    return { tokenSnapshots: snapshots, cancelledNudgeIds };
  });

  await cancelPendingNudges(getDeps().qstash, outcome.cancelledNudgeIds, {
    familyId: session.familyId,
    memberId: id,
  });
  if (outcome.tokenSnapshots.length > 0) {
    await endDeletedBabyLiveActivities(outcome.tokenSnapshots).catch((error) => {
      console.error("could not end Live Activities for removed member", { memberId: id }, error);
    });
  }

  scheduleSyncPush(session.familyId, {
    excludeDevice: session.deviceHeader,
    excludeDeviceId: session.deviceId,
    membersChanged: true,
  });
}

/**
 * Promotes another member of the caller's family to `owner` (owner only). Idempotent when the
 * target is already an owner.
 */
export async function promoteMemberToOwner(
  db: Db,
  session: Session,
  targetMemberId: string,
): Promise<{ member: typeof member.$inferSelect; members: (typeof member.$inferSelect)[] }> {
  const id = parseEventId(targetMemberId);
  if (!id) throw badRequest("The member id must be a UUID.");

  const outcome = await db.transaction(async (tx) => {
    const [fam] = await tx
      .select({ id: family.id })
      .from(family)
      .where(eq(family.id, session.familyId))
      .for("no key update");
    if (!fam) throw unauthorized();

    const [caller] = await tx
      .select({ id: member.id, role: member.role })
      .from(member)
      .where(and(eq(member.id, session.memberId), eq(member.familyId, session.familyId)))
      .limit(1);
    if (!caller) throw unauthorized();
    if (caller.role !== "owner") throw ownerRequired();

    const [target] = await tx
      .select()
      .from(member)
      .where(and(eq(member.id, id), eq(member.familyId, session.familyId)))
      .for("update");
    if (!target) throw notFound("There is no such family member.");

    let updated = target;
    let changed = false;
    if (target.role !== "owner") {
      const [row] = await tx
        .update(member)
        .set({ role: "owner" })
        .where(and(eq(member.id, id), eq(member.familyId, session.familyId)))
        .returning();
      updated = row!;
      changed = true;
    }

    const members = await listMembers(tx, session.familyId);
    return { member: updated, members, changed };
  });

  if (outcome.changed) {
    scheduleSyncPush(session.familyId, {
      excludeDevice: session.deviceHeader,
      excludeDeviceId: session.deviceId,
      membersChanged: true,
    });
  }

  return { member: outcome.member, members: outcome.members };
}

/**
 * Leaves the caller's current family (shared by `POST /api/account/leave` and `DELETE /api/account`):
 * - When `options.autoPromoteLastOwner` is false (default, `POST /api/account/leave`), refuses
 *   with `409 owner_must_transfer` if the caller is the only owner while other members remain.
 * - When `options.autoPromoteLastOwner` is true (`DELETE /api/account`, App Store 5.1.1(v)),
 *   automatically promotes the oldest remaining member (`createdAt`, then `id`) to `owner` before
 *   removing the caller so account deletion is never blocked.
 * - Revokes the caller's Sign in with Apple grant before mutating Postgres (as Apple requires;
 *   a failed revoke does not stop the removal).
 * - If other members remain, nulls the caller's references, deletes only the caller's devices and
 *   member row, and sends a `membersChanged` sync push to the remaining family devices.
 * - If the caller is the last remaining member, cancels pending QStash nudges and deletes the
 *   family and all its data.
 */
export async function leaveFamily(
  db: Db,
  session: Session,
  deps: AppleGrantDeps & { qstash?: QStashClient },
  options: { autoPromoteLastOwner?: boolean } = {},
): Promise<void> {
  const autoPromote = options.autoPromoteLastOwner === true;

  // Pre-check before contacting Apple so a refused 409 never revokes the caller's Apple grant.
  const preMembers = await db
    .select({
      id: member.id,
      role: member.role,
      appleRefreshTokenEncrypted: member.appleRefreshTokenEncrypted,
    })
    .from(member)
    .where(eq(member.familyId, session.familyId));
  const preSelf = preMembers.find((row) => row.id === session.memberId);
  if (!preSelf) throw unauthorized();
  if (
    !autoPromote &&
    preMembers.length > 1 &&
    preSelf.role === "owner" &&
    !preMembers.some((row) => row.id !== session.memberId && row.role === "owner")
  ) {
    throw ownerMustTransfer();
  }

  // The Apple revoke runs before the locked transaction so we never hold Postgres row locks across
  // an external network call and so a crash mid-revoke leaves the account retryable. If a race
  // then refuses the leave (`owner_must_transfer`) or the transaction fails, clearing the column
  // after a successful revoke ensures no dead refresh token stays stored.
  const revoked = await revokeSealedAppleGrant(
    deps,
    session.memberId,
    preSelf.appleRefreshTokenEncrypted,
  );
  if (revoked && preSelf.appleRefreshTokenEncrypted) {
    await db
      .update(member)
      .set({ appleRefreshTokenEncrypted: null })
      .where(
        and(
          eq(member.id, session.memberId),
          eq(member.appleRefreshTokenEncrypted, preSelf.appleRefreshTokenEncrypted),
        ),
      );
  }

  const outcome = await db.transaction(async (tx) => {
    const [fam] = await tx
      .select({ id: family.id })
      .from(family)
      .where(eq(family.id, session.familyId))
      .for("no key update");
    if (!fam) throw unauthorized();

    const members = await tx
      .select({
        id: member.id,
        role: member.role,
        appleSub: member.appleSub,
        createdAt: member.createdAt,
      })
      .from(member)
      .where(eq(member.familyId, session.familyId))
      .orderBy(asc(member.id))
      .for("update");
    const self = members.find((row) => row.id === session.memberId);
    if (!self) throw unauthorized();

    const now = getDeps().now();

    if (members.length > 1) {
      const others = members.filter((row) => row.id !== session.memberId);
      const hasOtherOwner = others.some((row) => row.role === "owner");
      if (self.role === "owner" && !hasOtherOwner) {
        if (!autoPromote) {
          throw ownerMustTransfer();
        }
        const oldestRemaining = [...others].sort(
          (a, b) => a.createdAt.getTime() - b.createdAt.getTime() || a.id.localeCompare(b.id),
        )[0]!;
        await tx
          .update(member)
          .set({ role: "owner" })
          .where(and(eq(member.id, oldestRemaining.id), eq(member.familyId, session.familyId)));
      }
      await detachMemberSubscriptions(
        tx,
        session.familyId,
        session.memberId,
        self.appleSub,
        now,
        true,
      );
      await detachMemberFromFamily(tx, session.familyId, session.memberId);
      const cancelledNudgeIds = await collectPendingMemberNudges(tx, session.memberId);
      const tokenSnapshots = await collectLiveActivityTokenSnapshots(
        tx,
        session.familyId,
        session.memberId,
      );
      await tx
        .update(device)
        .set({ apnsToken: null, liveActivityStartToken: null })
        .where(eq(device.memberId, session.memberId));
      await tx.delete(device).where(eq(device.memberId, session.memberId));
      await tx
        .delete(member)
        .where(and(eq(member.id, session.memberId), eq(member.familyId, session.familyId)));
      return {
        deletedFamily: false as const,
        cancelledNudgeIds,
        tokenSnapshots,
      };
    }

    await detachMemberSubscriptions(
      tx,
      session.familyId,
      session.memberId,
      self.appleSub,
      now,
      false,
    );
    const cancelledNudgeIds = await collectPendingFamilyNudges(tx, session.familyId);
    const tokenSnapshots = await collectLiveActivityTokenSnapshots(tx, session.familyId);
    await tx.delete(family).where(eq(family.id, session.familyId));
    return {
      deletedFamily: true as const,
      cancelledNudgeIds,
      tokenSnapshots,
    };
  });

  if (outcome.tokenSnapshots.length > 0) {
    await endDeletedBabyLiveActivities(outcome.tokenSnapshots).catch((error) => {
      console.error("could not end Live Activities on family leave", { familyId: session.familyId }, error);
    });
  }
  if (outcome.deletedFamily) {
    await cancelPendingNudges(deps.qstash, outcome.cancelledNudgeIds, {
      familyId: session.familyId,
    });
  } else {
    await cancelPendingNudges(deps.qstash, outcome.cancelledNudgeIds, {
      familyId: session.familyId,
      memberId: session.memberId,
    });
    scheduleSyncPush(session.familyId, { membersChanged: true });
  }
}
