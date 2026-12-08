import { createHash } from "node:crypto";

import { createRemoteJWKSet, jwtVerify, type JWTVerifyGetKey } from "jose";

export const APPLE_ISSUER = "https://appleid.apple.com";
export const APPLE_JWKS_URL = "https://appleid.apple.com/auth/keys";
/** The app's bundle id. Apple puts it in the `aud` claim of a native sign-in. */
export const DEFAULT_APPLE_AUDIENCE = "baby.lull.app";

/** The identity token is not a valid Apple sign-in for this app. The API answers 401. */
export class AppleTokenError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "AppleTokenError";
  }
}

export interface AppleIdentity {
  /** Apple's stable id for this user and this developer team. The only thing we keep. */
  sub: string;
}

export interface AppleVerifier {
  /**
   * Checks an identity token from Sign in with Apple.
   *
   * `nonce` is the raw value the app made for this sign-in. The app gives Apple its SHA-256
   * (hex), and Apple copies that into the token. A token with a nonce needs the matching raw
   * nonce, and a raw nonce needs a token that carries it.
   */
  verify(identityToken: string, options: { nonce?: string }): Promise<AppleIdentity>;
}

export interface AppleVerifierConfig {
  /** Apple's public keys. Tests pass a local key set. */
  jwks: JWTVerifyGetKey;
  audiences: string[];
  now?: () => Date;
}

export function createAppleVerifier(config: AppleVerifierConfig): AppleVerifier {
  return {
    async verify(identityToken, { nonce }) {
      let payload;
      try {
        ({ payload } = await jwtVerify(identityToken, config.jwks, {
          issuer: APPLE_ISSUER,
          audience: config.audiences,
          algorithms: ["RS256"],
          requiredClaims: ["sub", "exp", "iat"],
          currentDate: config.now?.(),
        }));
      } catch (error) {
        throw new AppleTokenError(
          `Apple identity token rejected: ${error instanceof Error ? error.message : "unknown error"}`,
        );
      }

      if (typeof payload.sub !== "string" || payload.sub === "") {
        throw new AppleTokenError("Apple identity token has no subject");
      }

      const tokenNonce = payload.nonce;
      if (tokenNonce !== undefined || nonce !== undefined) {
        const expected = nonce === undefined ? undefined : sha256Hex(nonce);
        if (typeof tokenNonce !== "string" || expected === undefined || tokenNonce !== expected) {
          throw new AppleTokenError("Apple identity token nonce does not match");
        }
      }

      return { sub: payload.sub };
    },
  };
}

function sha256Hex(value: string): string {
  return createHash("sha256").update(value).digest("hex");
}

/**
 * The bundle ids accepted as the token's audience, from `APPLE_BUNDLE_ID`. Several ids can be
 * given, separated by commas (for example a development build's id). Default: the app's.
 */
export function appleAudiencesFromEnv(value: string | undefined): string[] {
  const audiences = (value ?? "")
    .split(",")
    .map((part) => part.trim())
    .filter((part) => part !== "");
  return audiences.length > 0 ? audiences : [DEFAULT_APPLE_AUDIENCE];
}

let defaultVerifier: AppleVerifier | undefined;

/** Verifies against Apple's published keys. The key set is fetched once and cached. */
export function getDefaultAppleVerifier(): AppleVerifier {
  defaultVerifier ??= createAppleVerifier({
    jwks: createRemoteJWKSet(new URL(APPLE_JWKS_URL)),
    audiences: appleAudiencesFromEnv(process.env.APPLE_BUNDLE_ID),
  });
  return defaultVerifier;
}
