/**
 * Upstash QStash: delayed delivery of a small message to one of our own routes at an exact
 * time. The server uses it for nudges (lib/nudges): one message per nudge.
 *
 * Three calls of the QStash HTTP API, without the SDK:
 * - publish: `POST {base}/v2/publish/{destination}` with `Upstash-Not-Before`
 * - cancel: `DELETE {base}/v2/messages/{messageId}`
 * - verify: every delivery carries `Upstash-Signature`, a JWT (HS256) signed with the account's
 *   signing key. Its `sub` is the destination URL and its `body` is the SHA-256 of the body.
 */
import { createHash } from "node:crypto";

import { jwtVerify } from "jose";

export const DEFAULT_QSTASH_URL = "https://qstash.upstash.io";
const REQUEST_TIMEOUT_MS = 5_000;
/**
 * How many times QStash tries again after a delivery that did not answer 2xx: after about
 * 12 seconds, 2.5 minutes and 30 minutes. The second retry is the one that takes over a nudge
 * whose first job died (lib/nudges/fire.ts); by the third a nudge is too late and says so.
 */
const DELIVERY_RETRIES = 3;
/** Seconds of difference between QStash's clock and ours that a signature may have. */
const CLOCK_TOLERANCE_SECONDS = 30;

export interface QStashMessage {
  /** The route QStash calls, for example `https://lull.family/api/jobs/nudge`. */
  url: string;
  /** Sent as the request body, as JSON text. */
  body: string;
  /** QStash delivers at this time, or at once when it has passed. */
  notBefore: Date;
  /** Publishing the same id again within 10 minutes adds no second message. */
  deduplicationId: string;
  /** Optional URL QStash calls when all delivery retries are exhausted. */
  failureCallback?: string;
}

/** A call to QStash failed. Holds only what is safe to log. */
export class QStashError extends Error {
  constructor(
    readonly operation: "publish" | "cancel",
    readonly status?: number,
    reason?: string,
  ) {
    super(
      `QStash ${operation} failed (${[status, reason].filter((part) => part !== undefined).join(", ")})`,
    );
    this.name = "QStashError";
  }
}

export interface QStashClient {
  /** Schedules one delivery and returns the id of the message. Throws `QStashError`. */
  publish(message: QStashMessage): Promise<string>;
  /** Removes a message that was not delivered yet. A message that is gone is not an error. */
  cancel(messageId: string): Promise<void>;
  /**
   * True when `signature` is QStash's signature for this body sent to this URL. `url` must be
   * the URL the message was published to, not the URL the request arrived on.
   */
  verify(delivery: { signature: string | null; body: string; url: string }): Promise<boolean>;
}

export interface QStashConfig {
  token: string;
  currentSigningKey: string;
  /** QStash signs with this one after a key rotation. */
  nextSigningKey?: string;
  /** Upstash gives a regional URL with the token. Default: the global one. */
  baseUrl?: string;
  /** Tests pass a stand-in for QStash. */
  fetch?: typeof globalThis.fetch;
  now?: () => Date;
}

/** The value of a signature's `body` claim for a request body. */
export function bodyHash(body: string): string {
  return createHash("sha256").update(body).digest("base64url");
}

export function createQStashClient(config: QStashConfig): QStashClient {
  const send = config.fetch ?? ((...args: Parameters<typeof globalThis.fetch>) => fetch(...args));
  const base = (config.baseUrl ?? DEFAULT_QSTASH_URL).replace(/\/+$/, "");
  const authorization = `Bearer ${config.token}`;

  async function call(
    operation: "publish" | "cancel",
    url: string,
    init: RequestInit,
  ): Promise<Response> {
    try {
      return await send(url, { ...init, signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS) });
    } catch (error) {
      // Only the kind of error: its text could repeat the token.
      throw new QStashError(operation, undefined, error instanceof Error ? error.name : "failed");
    }
  }

  async function verifyWith(
    key: string,
    delivery: { signature: string; body: string; url: string },
  ) {
    const { payload } = await jwtVerify(delivery.signature, new TextEncoder().encode(key), {
      algorithms: ["HS256"],
      issuer: "Upstash",
      subject: delivery.url,
      clockTolerance: CLOCK_TOLERANCE_SECONDS,
      currentDate: config.now?.(),
    });
    const claimed = typeof payload.body === "string" ? payload.body.replace(/=+$/, "") : undefined;
    return claimed === bodyHash(delivery.body);
  }

  return {
    async publish(message) {
      // QStash takes the destination as the rest of the path, as it is.
      const response = await call("publish", `${base}/v2/publish/${message.url}`, {
        method: "POST",
        headers: {
          authorization,
          "content-type": "application/json",
          "upstash-method": "POST",
          "upstash-not-before": String(Math.floor(message.notBefore.getTime() / 1000)),
          "upstash-deduplication-id": message.deduplicationId,
          "upstash-retries": String(DELIVERY_RETRIES),
          ...(message.failureCallback
            ? { "upstash-failure-callback": message.failureCallback }
            : {}),
        },
        body: message.body,
      });
      if (!response.ok) throw new QStashError("publish", response.status);
      const answer = (await response.json().catch(() => undefined)) as
        { messageId?: unknown } | undefined;
      if (typeof answer?.messageId !== "string" || answer.messageId === "") {
        throw new QStashError("publish", response.status, "no message id in the answer");
      }
      return answer.messageId;
    },

    async cancel(messageId) {
      const response = await call(
        "cancel",
        `${base}/v2/messages/${encodeURIComponent(messageId)}`,
        { method: "DELETE", headers: { authorization } },
      );
      // 404: already delivered or already cancelled. Either way there is nothing left to stop.
      if (!response.ok && response.status !== 404) throw new QStashError("cancel", response.status);
    },

    async verify(delivery) {
      const { signature } = delivery;
      if (!signature) return false;
      for (const key of [config.currentSigningKey, config.nextSigningKey]) {
        if (!key) continue;
        try {
          if (await verifyWith(key, { ...delivery, signature })) return true;
        } catch {
          // Not signed with this key, expired, or for another URL.
        }
      }
      return false;
    },
  };
}

type QStashEnv = Partial<
  Record<
    "QSTASH_TOKEN" | "QSTASH_CURRENT_SIGNING_KEY" | "QSTASH_NEXT_SIGNING_KEY" | "QSTASH_URL",
    string
  >
>;

/**
 * The client for `QSTASH_TOKEN` and `QSTASH_CURRENT_SIGNING_KEY` (with `QSTASH_NEXT_SIGNING_KEY`
 * and `QSTASH_URL` when set). Absent unless the first two are set; the server then schedules
 * no nudges.
 */
export function qstashFromEnv(
  env: QStashEnv,
  options: Pick<QStashConfig, "fetch" | "now"> = {},
): QStashClient | undefined {
  const token = env.QSTASH_TOKEN?.trim();
  const currentSigningKey = env.QSTASH_CURRENT_SIGNING_KEY?.trim();
  if (!token || !currentSigningKey) return undefined;
  return createQStashClient({
    token,
    currentSigningKey,
    nextSigningKey: env.QSTASH_NEXT_SIGNING_KEY?.trim() || undefined,
    baseUrl: env.QSTASH_URL?.trim() || undefined,
    ...options,
  });
}

let fromEnv: { client: QStashClient | undefined } | undefined;

/** The client of this server, read once from the environment. */
export function getDefaultQStash(): QStashClient | undefined {
  fromEnv ??= {
    client: qstashFromEnv({
      QSTASH_TOKEN: process.env.QSTASH_TOKEN,
      QSTASH_CURRENT_SIGNING_KEY: process.env.QSTASH_CURRENT_SIGNING_KEY,
      QSTASH_NEXT_SIGNING_KEY: process.env.QSTASH_NEXT_SIGNING_KEY,
      QSTASH_URL: process.env.QSTASH_URL,
    }),
  };
  return fromEnv.client;
}

type BaseUrlEnv = Partial<
  Record<"PUBLIC_BASE_URL" | "VERCEL_ENV" | "VERCEL_PROJECT_PRODUCTION_URL", string>
>;

/**
 * The public origin QStash calls back, without a trailing slash: `PUBLIC_BASE_URL`, or on a
 * Vercel production deploy the project's production domain. Undefined anywhere else, so a
 * preview deploy or a developer machine schedules nothing by accident.
 */
export function publicBaseUrl(env: BaseUrlEnv = process.env as BaseUrlEnv): string | undefined {
  const explicit = env.PUBLIC_BASE_URL?.trim().replace(/\/+$/, "");
  if (explicit) return /^https?:\/\/[^/]+$/.test(explicit) ? explicit : undefined;
  const domain = env.VERCEL_PROJECT_PRODUCTION_URL?.trim();
  if (env.VERCEL_ENV === "production" && domain) return `https://${domain}`;
  return undefined;
}

/** Builds the QStash failure-callback route URL for a given public origin. */
export function failureCallbackUrl(baseUrl: string): string {
  return `${baseUrl.replace(/\/+$/, "")}/api/jobs/qstash-failure`;
}
