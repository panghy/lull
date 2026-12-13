/**
 * Keeps and gives back the user's Sign in with Apple authorization.
 *
 * Both steps are best effort by design: a problem here must never stop a sign-in or a delete
 * account. Every failure is logged, and the log never holds the authorization code, a token
 * or a stored value.
 */
import { and, eq, isNotNull } from "drizzle-orm";

import type { SecretBox } from "../crypto";
import type { Db } from "../db/client";
import { member } from "../db/schema";

import { AppleTokenRequestError, type AppleTokenClient } from "./apple-tokens";

export interface AppleGrantDeps {
  db: Db;
  /** Absent when the Apple key variables are not all set. */
  appleTokens?: AppleTokenClient;
  /** Absent when `ENCRYPTION_KEY` is not set. */
  secrets?: SecretBox;
}

const NO_ENCRYPTION_KEY = "ENCRYPTION_KEY is not set";
const NO_APPLE_KEY = "APPLE_TEAM_ID, APPLE_KEY_ID and APPLE_PRIVATE_KEY are not all set";

/** What a sealed refresh token is bound to: this member and this column. */
const sealContext = (memberId: string) => `member:${memberId}:apple_refresh_token`;

/** The parts of an error that are safe to log. The text of an unknown error is not. */
function safeDetail(error: unknown): Record<string, unknown> {
  if (error instanceof AppleTokenRequestError) {
    return { status: error.status, appleError: error.appleError, reason: error.reason };
  }
  return { reason: error instanceof Error ? error.name : "unknown error" };
}

/**
 * Trades the authorization code of a sign-in for a refresh token and stores it encrypted on
 * the member. Never throws.
 *
 * Without an encryption key the code is not exchanged at all: a token that cannot be stored
 * could never be revoked. For the same reason a fresh token is revoked at once when the
 * account was deleted during the exchange.
 */
export async function storeAppleRefreshToken(
  deps: AppleGrantDeps,
  memberId: string,
  authorizationCode: string,
  clientId: string,
): Promise<void> {
  const skipped = !deps.secrets ? NO_ENCRYPTION_KEY : !deps.appleTokens ? NO_APPLE_KEY : undefined;
  if (skipped) {
    console.warn(`apple: no refresh token was stored at sign-in: ${skipped}`);
    return;
  }
  let refreshToken: string;
  try {
    refreshToken = await deps.appleTokens!.exchangeCode(authorizationCode, clientId);
  } catch (error) {
    console.warn(
      "apple: no refresh token was stored at sign-in: the code exchange failed",
      safeDetail(error),
    );
    return;
  }

  try {
    const sealed = deps.secrets!.encrypt(
      JSON.stringify({ refreshToken, clientId }),
      sealContext(memberId),
    );
    const stored = await deps.db
      .update(member)
      .set({ appleRefreshTokenEncrypted: sealed })
      .where(eq(member.id, memberId))
      .returning({ id: member.id });
    if (stored.length > 0) return;
  } catch (error) {
    // The account is alive, so the token is not revoked: that would end the authorization of
    // a signed-in user and spoil a token stored earlier. The next sign-in stores a new one.
    console.warn("apple: the refresh token made at sign-in could not be stored", safeDetail(error));
    return;
  }

  // The account was deleted while Apple answered. Nothing will ever revoke this token unless
  // it happens now.
  console.warn(
    "apple: the refresh token made at sign-in was revoked at once: the account no longer exists",
  );
  try {
    await deps.appleTokens!.revoke(refreshToken, clientId);
  } catch (error) {
    console.warn("apple: that revoke failed", safeDetail(error));
  }
}

/**
 * Revokes a single member's already-read sealed Apple refresh token. Never throws.
 * Returns `true` when Apple accepted the revoke, `false` when skipped or failed.
 */
export async function revokeSealedAppleGrant(
  deps: AppleGrantDeps,
  memberId: string,
  sealed: string | null,
): Promise<boolean> {
  if (!sealed) return false;
  const skipped = !deps.secrets
    ? NO_ENCRYPTION_KEY
    : !deps.appleTokens
      ? NO_APPLE_KEY
      : undefined;
  if (skipped) {
    console.warn(`apple: the refresh token was not revoked at delete account: ${skipped}`);
    return false;
  }
  try {
    const { refreshToken, clientId } = JSON.parse(
      deps.secrets!.decrypt(sealed, sealContext(memberId)),
    ) as { refreshToken: string; clientId: string };
    await deps.appleTokens!.revoke(refreshToken, clientId);
    return true;
  } catch (error) {
    console.warn(
      "apple: the refresh token was not revoked at delete account: the revoke failed",
      safeDetail(error),
    );
    return false;
  }
}

/**
 * Revokes the stored refresh token of every member of the family. Call it before the family's
 * rows are deleted. Never throws: the account is deleted whatever happens here.
 */
export async function revokeAppleGrants(deps: AppleGrantDeps, familyId: string): Promise<void> {
  try {
    const rows = await deps.db
      .select({ id: member.id, sealed: member.appleRefreshTokenEncrypted })
      .from(member)
      .where(and(eq(member.familyId, familyId), isNotNull(member.appleRefreshTokenEncrypted)));

    for (const row of rows) {
      await revokeSealedAppleGrant(deps, row.id, row.sealed);
    }
  } catch (error) {
    console.warn(
      "apple: the refresh token was not revoked at delete account: it could not be read",
      safeDetail(error),
    );
  }
}
