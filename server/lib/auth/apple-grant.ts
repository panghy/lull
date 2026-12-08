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
 * could never be revoked.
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
  try {
    const refreshToken = await deps.appleTokens!.exchangeCode(authorizationCode, clientId);
    const sealed = deps.secrets!.encrypt(
      JSON.stringify({ refreshToken, clientId }),
      sealContext(memberId),
    );
    await deps.db
      .update(member)
      .set({ appleRefreshTokenEncrypted: sealed })
      .where(eq(member.id, memberId));
  } catch (error) {
    console.warn(
      "apple: no refresh token was stored at sign-in: the code exchange failed",
      safeDetail(error),
    );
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
      const skipped = !deps.secrets
        ? NO_ENCRYPTION_KEY
        : !deps.appleTokens
          ? NO_APPLE_KEY
          : undefined;
      if (skipped) {
        console.warn(`apple: the refresh token was not revoked at delete account: ${skipped}`);
        continue;
      }
      try {
        const { refreshToken, clientId } = JSON.parse(
          deps.secrets!.decrypt(row.sealed!, sealContext(row.id)),
        ) as { refreshToken: string; clientId: string };
        await deps.appleTokens!.revoke(refreshToken, clientId);
      } catch (error) {
        console.warn(
          "apple: the refresh token was not revoked at delete account: the revoke failed",
          safeDetail(error),
        );
      }
    }
  } catch (error) {
    console.warn(
      "apple: the refresh token was not revoked at delete account: it could not be read",
      safeDetail(error),
    );
  }
}
