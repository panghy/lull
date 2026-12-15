/**
 * Apple Push Notification service, with token authentication (a .p8 key).
 *
 * One request per device: `POST https://api.push.apple.com/3/device/<device token>` over
 * HTTP/2, with a short-lived ES256 JWT as the bearer token. Supports `alert` and silent
 * `background` push types.
 */
import { connect, constants } from "node:http2";

import { importPKCS8, SignJWT } from "jose";

import { appleAudiencesFromEnv } from "../auth/apple";
import type { ApnsEnvironment } from "../db/schema";

export const APNS_ORIGINS: Record<ApnsEnvironment, string> = {
  production: "https://api.push.apple.com",
  sandbox: "https://api.sandbox.push.apple.com",
};
const REQUEST_TIMEOUT_MS = 10_000;
/**
 * Apple refuses a provider token older than an hour, and a new one more often than every
 * 20 minutes on one connection. One token is reused for 40 minutes.
 */
const PROVIDER_TOKEN_MS = 40 * 60_000;

export type ApnsPushType = "alert" | "background" | "liveactivity";

export interface ApnsNotification {
  /** Hex, as the app registered it. */
  deviceToken: string;
  environment: ApnsEnvironment;
  /** The JSON Apple delivers: `aps` and the app's own keys. */
  payload: Record<string, unknown>;
  /** Apple's `apns-push-type` header. Defaults to `"alert"`. */
  pushType?: ApnsPushType;
  /** Apple's `apns-priority` header. Defaults to `5` for `"background"`, `10` for `"alert"`. */
  priority?: 5 | 10;
  /** A later push with the same id replaces this one on the device. At most 64 bytes. */
  collapseId?: string;
  /** Apple stops trying to deliver after this time. */
  expiresAt?: Date;
}

export type ApnsResult =
  | { ok: true; apnsId?: string }
  | {
      ok: false;
      /** 0 when Apple was not reached. */
      status: number;
      /** Apple's reason ("BadDeviceToken"), or a short word of our own. */
      reason: string;
      /** The device token is no longer valid: stop sending to it. */
      unregistered: boolean;
      /** Trying again later may work. */
      retryable: boolean;
    };

export interface ApnsClient {
  /** Sends one push. Never throws: a failure is in the result. */
  send(notification: ApnsNotification): Promise<ApnsResult>;
}

export interface ApnsRequest {
  origin: string;
  path: string;
  headers: Record<string, string>;
  body: string;
}

export interface ApnsResponse {
  status: number;
  headers: Record<string, string | undefined>;
  body: string;
}

/** Carries one request to Apple. Tests pass a sink that records it. */
export type ApnsTransport = (request: ApnsRequest) => Promise<ApnsResponse>;

export interface ApnsConfig {
  /** The Apple developer Team ID. */
  teamId: string;
  /** The Key ID of the APNs key. */
  keyId: string;
  /** The key itself: the text of the .p8 file. */
  privateKey: string;
  /** The app's bundle id. */
  topic: string;
  transport?: ApnsTransport;
  now?: () => Date;
}

/** Reasons that mean the token is wrong for good. Apple says to stop using such a token. */
const UNREGISTERED_REASONS = new Set(["BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"]);

export function createApnsClient(config: ApnsConfig): ApnsClient {
  const transport = config.transport ?? http2Transport;
  const clock = config.now ?? (() => new Date());
  let cached: { token: string; madeAt: number } | undefined;

  /** The provider token: an ES256 JWT with the team as issuer, reused while it is fresh. */
  async function providerToken(): Promise<string> {
    const now = clock().getTime();
    if (cached && now - cached.madeAt < PROVIDER_TOKEN_MS && now >= cached.madeAt) {
      return cached.token;
    }
    const key = await importPKCS8(config.privateKey, "ES256");
    const token = await new SignJWT({})
      .setProtectedHeader({ alg: "ES256", kid: config.keyId })
      .setIssuer(config.teamId)
      .setIssuedAt(Math.floor(now / 1000))
      .sign(key);
    cached = { token, madeAt: now };
    return token;
  }

  return {
    async send(notification) {
      let token: string;
      try {
        token = await providerToken();
      } catch {
        return failure(0, "APNS_PRIVATE_KEY cannot sign", false);
      }

      const pushType = notification.pushType ?? "alert";
      const priority = notification.priority ?? (pushType === "background" ? 5 : 10);
      const topic =
        pushType === "liveactivity" ? `${config.topic}.push-type.liveactivity` : config.topic;
      const headers: Record<string, string> = {
        authorization: `bearer ${token}`,
        "apns-topic": topic,
        "apns-push-type": pushType,
        "apns-priority": String(priority),
        "content-type": "application/json",
      };
      if (notification.collapseId) headers["apns-collapse-id"] = notification.collapseId;
      if (notification.expiresAt) {
        headers["apns-expiration"] = String(Math.floor(notification.expiresAt.getTime() / 1000));
      }

      let response: ApnsResponse;
      try {
        response = await transport({
          origin: APNS_ORIGINS[notification.environment],
          path: `/3/device/${notification.deviceToken}`,
          headers,
          body: JSON.stringify(notification.payload),
        });
      } catch (error) {
        // Only the kind of error: its text could repeat the token.
        return failure(0, error instanceof Error ? error.name : "request failed", true);
      }

      if (response.status === 200) return { ok: true, apnsId: response.headers["apns-id"] };
      const reason = apnsReason(response.body) ?? "unknown";
      // A token Apple calls expired is ours to renew: the next send makes a new one.
      if (reason === "ExpiredProviderToken") cached = undefined;
      const retryable =
        response.status === 429 || response.status >= 500 || reason === "ExpiredProviderToken";
      return failure(response.status, reason, retryable);
    },
  };
}

function failure(status: number, reason: string, retryable: boolean): ApnsResult {
  return {
    ok: false,
    status,
    reason,
    unregistered: status === 410 || UNREGISTERED_REASONS.has(reason),
    retryable,
  };
}

/** Apple's reason from an error body, when it looks like one ("BadDeviceToken"). */
function apnsReason(body: string): string | undefined {
  try {
    const reason = (JSON.parse(body) as { reason?: unknown }).reason;
    return typeof reason === "string" && /^[A-Za-z]{1,60}$/.test(reason) ? reason : undefined;
  } catch {
    return undefined;
  }
}

/**
 * The real transport: one HTTP/2 connection per request. A function on Vercel is frozen
 * between requests, so a connection kept open would be dead at the next push.
 */
export const http2Transport: ApnsTransport = (request) =>
  new Promise((resolve, reject) => {
    const session = connect(request.origin);
    let settled = false;
    const finish = (error: Error | undefined, response?: ApnsResponse) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      session.close();
      if (error) reject(error);
      else resolve(response!);
    };
    const timer = setTimeout(() => {
      session.destroy();
      finish(new TimeoutError());
    }, REQUEST_TIMEOUT_MS);
    session.on("error", (error) => finish(error));

    const stream = session.request({
      ...request.headers,
      [constants.HTTP2_HEADER_METHOD]: "POST",
      [constants.HTTP2_HEADER_PATH]: request.path,
    });
    let status = 0;
    const headers: Record<string, string | undefined> = {};
    const chunks: Buffer[] = [];
    stream.on("response", (received) => {
      status = Number(received[constants.HTTP2_HEADER_STATUS]);
      for (const [name, value] of Object.entries(received)) {
        if (typeof value === "string" && !name.startsWith(":")) headers[name] = value;
      }
    });
    stream.on("data", (chunk: Buffer) => chunks.push(chunk));
    stream.on("error", (error) => finish(error));
    stream.on("end", () => {
      finish(undefined, { status, headers, body: Buffer.concat(chunks).toString("utf8") });
    });
    stream.end(request.body);
  });

class TimeoutError extends Error {
  constructor() {
    super("APNs did not answer in time");
    this.name = "TimeoutError";
  }
}

type ApnsEnv = Partial<
  Record<
    | "APPLE_TEAM_ID"
    | "APPLE_KEY_ID"
    | "APPLE_PRIVATE_KEY"
    | "APNS_KEY_ID"
    | "APNS_PRIVATE_KEY"
    | "APPLE_BUNDLE_ID",
    string
  >
>;

/**
 * The client of this environment. By default it signs with the Sign in with Apple key
 * (`APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_PRIVATE_KEY`): one .p8 key can have both services
 * turned on. A separate APNs key goes in `APNS_KEY_ID` and `APNS_PRIVATE_KEY`, both or
 * neither: half a pair would sign with one key under the other's id, so it counts as not set
 * up. The topic is the first id of `APPLE_BUNDLE_ID` (default `baby.lull.app`).
 *
 * Absent unless team, key id and key are set; the server then sends no pushes.
 */
export function apnsFromEnv(
  env: ApnsEnv,
  options: Pick<ApnsConfig, "transport" | "now"> = {},
): ApnsClient | undefined {
  const own = { keyId: env.APNS_KEY_ID?.trim(), privateKey: env.APNS_PRIVATE_KEY?.trim() };
  const shared = { keyId: env.APPLE_KEY_ID?.trim(), privateKey: env.APPLE_PRIVATE_KEY?.trim() };
  const { keyId, privateKey: rawKey } = own.keyId || own.privateKey ? own : shared;
  const teamId = env.APPLE_TEAM_ID?.trim();
  // Some dashboards save the line breaks of a .p8 file as the two characters "\n".
  const privateKey = rawKey?.replaceAll("\\n", "\n");
  if (!teamId || !keyId || !privateKey) return undefined;
  const topic = appleAudiencesFromEnv(env.APPLE_BUNDLE_ID)[0]!;
  return createApnsClient({ teamId, keyId, privateKey, topic, ...options });
}

let fromEnv: { client: ApnsClient | undefined } | undefined;

/** The client of this server, read once from the environment. */
export function getDefaultApns(): ApnsClient | undefined {
  fromEnv ??= {
    client: apnsFromEnv({
      APPLE_TEAM_ID: process.env.APPLE_TEAM_ID,
      APPLE_KEY_ID: process.env.APPLE_KEY_ID,
      APPLE_PRIVATE_KEY: process.env.APPLE_PRIVATE_KEY,
      APNS_KEY_ID: process.env.APNS_KEY_ID,
      APNS_PRIVATE_KEY: process.env.APNS_PRIVATE_KEY,
      APPLE_BUNDLE_ID: process.env.APPLE_BUNDLE_ID,
    }),
  };
  return fromEnv.client;
}
