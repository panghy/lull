/**
 * Apple's token endpoints for Sign in with Apple. The server needs them for one reason: to
 * revoke the user's authorization when the account is deleted, as Apple requires.
 *
 * At sign-in the app sends the one-time authorization code; `exchangeCode` trades it for a
 * refresh token. At delete account `revoke` hands that token back.
 */
import { importPKCS8, SignJWT } from "jose";

export const APPLE_TOKEN_URL = "https://appleid.apple.com/auth/token";
export const APPLE_REVOKE_URL = "https://appleid.apple.com/auth/revoke";
const APPLE_AUDIENCE = "https://appleid.apple.com";
const REQUEST_TIMEOUT_MS = 5_000;
/** Apple allows up to six months. A fresh secret per call makes a long life pointless. */
const CLIENT_SECRET_SECONDS = 300;

/**
 * A call to Apple failed. It holds only what is safe to log: the HTTP status, Apple's error
 * code ("invalid_grant") and a short reason. Never the code, a token, the client secret or the
 * text of another error.
 */
export class AppleTokenRequestError extends Error {
  readonly status?: number;
  readonly appleError?: string;
  readonly reason?: string;

  constructor(
    readonly operation: "exchange" | "revoke",
    detail: { status?: number; appleError?: string; reason?: string } = {},
  ) {
    const parts = [detail.status, detail.appleError, detail.reason].filter(
      (part) => part !== undefined,
    );
    super(`Apple ${operation} failed${parts.length > 0 ? ` (${parts.join(", ")})` : ""}`);
    this.name = "AppleTokenRequestError";
    this.status = detail.status;
    this.appleError = detail.appleError;
    this.reason = detail.reason;
  }
}

export interface AppleTokenClient {
  /**
   * Trades the authorization code of a sign-in for a refresh token. `clientId` is the bundle
   * id the identity token was issued for. Throws `AppleTokenRequestError`.
   */
  exchangeCode(authorizationCode: string, clientId: string): Promise<string>;
  /** Revokes a refresh token, which ends the user's authorization for the app. */
  revoke(refreshToken: string, clientId: string): Promise<void>;
}

export interface AppleTokenClientConfig {
  /** The Apple developer Team ID. */
  teamId: string;
  /** The Key ID of the Sign in with Apple key. */
  keyId: string;
  /** The key itself: the text of the .p8 file. */
  privateKey: string;
  /** Tests pass a stand-in for Apple. */
  fetch?: typeof globalThis.fetch;
  now?: () => Date;
}

export function createAppleTokenClient(config: AppleTokenClientConfig): AppleTokenClient {
  const send = config.fetch ?? ((...args: Parameters<typeof globalThis.fetch>) => fetch(...args));

  /** The client secret Apple asks for: a short-lived ES256 JWT signed with the team's key. */
  async function clientSecret(clientId: string): Promise<string> {
    const now = Math.floor((config.now?.() ?? new Date()).getTime() / 1000);
    const key = await importPKCS8(config.privateKey, "ES256");
    return new SignJWT({})
      .setProtectedHeader({ alg: "ES256", kid: config.keyId })
      .setIssuer(config.teamId)
      .setSubject(clientId)
      .setAudience(APPLE_AUDIENCE)
      .setIssuedAt(now)
      .setExpirationTime(now + CLIENT_SECRET_SECONDS)
      .sign(key);
  }

  async function post(
    operation: "exchange" | "revoke",
    url: string,
    clientId: string,
    form: Record<string, string>,
  ): Promise<Response> {
    let secret: string;
    try {
      secret = await clientSecret(clientId);
    } catch {
      throw new AppleTokenRequestError(operation, { reason: "APPLE_PRIVATE_KEY cannot sign" });
    }

    let response: Response;
    try {
      response = await send(url, {
        method: "POST",
        headers: { "content-type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({
          client_id: clientId,
          client_secret: secret,
          ...form,
        }).toString(),
        signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      });
    } catch (error) {
      // Only the kind of error: its text could repeat what was sent.
      throw new AppleTokenRequestError(operation, {
        reason: error instanceof Error ? error.name : "request failed",
      });
    }
    if (!response.ok) {
      throw new AppleTokenRequestError(operation, {
        status: response.status,
        appleError: await appleErrorCode(response),
      });
    }
    return response;
  }

  return {
    async exchangeCode(authorizationCode, clientId) {
      const response = await post("exchange", APPLE_TOKEN_URL, clientId, {
        code: authorizationCode,
        grant_type: "authorization_code",
      });
      const body = (await response.json().catch(() => undefined)) as
        { refresh_token?: unknown } | undefined;
      if (typeof body?.refresh_token !== "string" || body.refresh_token === "") {
        throw new AppleTokenRequestError("exchange", {
          status: response.status,
          reason: "no refresh token in the answer",
        });
      }
      return body.refresh_token;
    },

    async revoke(refreshToken, clientId) {
      await post("revoke", APPLE_REVOKE_URL, clientId, {
        token: refreshToken,
        token_type_hint: "refresh_token",
      });
    },
  };
}

/** Apple's error code from a refusal, when it looks like one ("invalid_grant"). */
async function appleErrorCode(response: Response): Promise<string | undefined> {
  const body = (await response.json().catch(() => undefined)) as { error?: unknown } | undefined;
  const code = body?.error;
  return typeof code === "string" && /^[a-z_]{1,60}$/.test(code) ? code : undefined;
}

type AppleTokenEnv = Partial<
  Record<"APPLE_TEAM_ID" | "APPLE_KEY_ID" | "APPLE_PRIVATE_KEY", string>
>;

/**
 * The client for `APPLE_TEAM_ID`, `APPLE_KEY_ID` and `APPLE_PRIVATE_KEY`. Absent unless all
 * three are set; the server then signs users in without storing a refresh token.
 */
export function appleTokenClientFromEnv(
  env: AppleTokenEnv,
  options: Pick<AppleTokenClientConfig, "fetch" | "now"> = {},
): AppleTokenClient | undefined {
  const teamId = env.APPLE_TEAM_ID?.trim();
  const keyId = env.APPLE_KEY_ID?.trim();
  // Some dashboards save the line breaks of a .p8 file as the two characters "\n".
  const privateKey = env.APPLE_PRIVATE_KEY?.replaceAll("\\n", "\n").trim();
  if (!teamId || !keyId || !privateKey) return undefined;
  return createAppleTokenClient({ teamId, keyId, privateKey, ...options });
}

let fromEnv: { client: AppleTokenClient | undefined } | undefined;

/** The client of this server, read once from the environment. */
export function getDefaultAppleTokenClient(): AppleTokenClient | undefined {
  fromEnv ??= {
    client: appleTokenClientFromEnv({
      APPLE_TEAM_ID: process.env.APPLE_TEAM_ID,
      APPLE_KEY_ID: process.env.APPLE_KEY_ID,
      APPLE_PRIVATE_KEY: process.env.APPLE_PRIVATE_KEY,
    }),
  };
  return fromEnv.client;
}
