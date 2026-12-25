/**
 * Stand-ins for the two services the nudges talk to, and a transcript of what happened.
 *
 * - QStash mock: answers the QStash HTTP API (publish, cancel) through `fetch`, keeps the
 *   messages, and delivers the ones that are due to `POST /api/jobs/nudge`, signed the way
 *   QStash signs. The server's own QStash client and signature check are the real code.
 * - APNs sink: takes the place of the HTTP/2 connection to Apple. It checks the provider
 *   token like Apple does and records every push. The server's APNs client is the real code.
 */
import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";

import { asc } from "drizzle-orm";
import { exportPKCS8, exportSPKI, generateKeyPair, importSPKI, jwtVerify, SignJWT } from "jose";
import { afterEach, beforeAll, beforeEach } from "vitest";

import { nudge } from "@/lib/db/schema";

import {
  createApnsClient,
  type ApnsRequest,
  type ApnsResponse,
  type ApnsTransport,
} from "@/lib/push/apns";
import { bodyHash, createQStashClient } from "@/lib/qstash";

import { request, type ApiResponse, type ApiTestContext } from "./harness";

export const QSTASH_URL = "https://qstash.test";
export const QSTASH_TOKEN = "qstash-test-token";
export const QSTASH_SIGNING_KEY = "sig_current_test_key";
export const QSTASH_NEXT_SIGNING_KEY = "sig_next_test_key";
export const PUBLIC_BASE_URL = "https://lull.test";
export const JOB_URL = `${PUBLIC_BASE_URL}/api/jobs/nudge`;
export const APNS_TEAM_ID = "TEAM123456";
export const APNS_KEY_ID = "KEY1234567";
export const APNS_TOPIC = "baby.lull.app";

/** Where the scenario transcripts go (not committed; CI uploads the folder). */
export const ARTIFACT_DIR = path.resolve(import.meta.dirname, "../test-artifacts/nudges");

export interface QStashMessageRecord {
  id: string;
  url: string;
  body: string;
  notBefore: Date;
  deduplicationId: string | null;
  failureCallback: string | null;
  retries: number;
  state: "scheduled" | "delivered" | "cancelled" | "failed";
  /** One entry per call of our route. */
  deliveries: { at: string; status: number; body: unknown }[];
}

export interface QStashMock {
  fetch: typeof globalThis.fetch;
  messages: QStashMessageRecord[];
  /** Every HTTP call the server made to QStash. */
  calls: { method: string; path: string }[];
  /** While true, QStash answers 503 to everything. */
  down: boolean;
  /** Messages waiting for their time, earliest first. */
  scheduled(): QStashMessageRecord[];
  /** The signature QStash would put on a delivery. */
  sign(body: string, options?: { url?: string; key?: string; now?: Date }): Promise<string>;
}

export interface RecordedPush {
  at: string;
  origin: string;
  deviceToken: string;
  headers: Record<string, string>;
  payload: any;
}

export interface ApnsSink {
  transport: ApnsTransport;
  pushes: RecordedPush[];
  /** Answers instead of "200 OK", for the next requests. `undefined` entries mean OK. */
  answers: (ApnsResponse | Error | undefined)[];
}

export interface TranscriptEntry {
  at: string;
  what: string;
  [key: string]: unknown;
}

export interface NudgeTestContext {
  qstash: QStashMock;
  apns: ApnsSink;
  transcript: TranscriptEntry[];
  note(what: string, detail?: Record<string, unknown>): void;
  /**
   * Lets time pass up to `iso`. Every message that becomes due is delivered at its own time,
   * in order, as QStash would. Returns the route's answers.
   */
  advanceTo(iso: string): Promise<ApiResponse[]>;
  /** Delivers what is due now, without moving the clock. */
  deliverDue(): Promise<ApiResponse[]>;
  /** Calls the job route for one message, whatever its time or state. */
  deliver(message: QStashMessageRecord): Promise<ApiResponse>;
}

function createQStashMock(ctx: ApiTestContext, log: NudgeTestContext["note"]): QStashMock {
  let counter = 0;
  const mock: QStashMock = {
    messages: [],
    calls: [],
    down: false,
    scheduled: () =>
      mock.messages
        .filter((message) => message.state === "scheduled")
        .sort((a, b) => a.notBefore.getTime() - b.notBefore.getTime()),
    async sign(body, options = {}) {
      const now = Math.floor((options.now ?? ctx.now()).getTime() / 1000);
      return new SignJWT({ body: bodyHash(body) })
        .setProtectedHeader({ alg: "HS256", typ: "JWT" })
        .setIssuer("Upstash")
        .setSubject(options.url ?? JOB_URL)
        .setIssuedAt(now)
        .setNotBefore(now)
        .setExpirationTime(now + 300)
        .setJti(`jwt_${now}_${(counter += 1)}`)
        .sign(new TextEncoder().encode(options.key ?? QSTASH_SIGNING_KEY));
    },
    async fetch(input, init) {
      const url = String(input);
      const method = init?.method ?? "GET";
      const headers = new Headers(init?.headers);
      if (!url.startsWith(`${QSTASH_URL}/`)) throw new Error(`not a QStash URL: ${url}`);
      const pathname = url.slice(QSTASH_URL.length);
      mock.calls.push({ method, path: pathname });
      if (mock.down) return Response.json({ error: "unavailable" }, { status: 503 });
      if (headers.get("authorization") !== `Bearer ${QSTASH_TOKEN}`) {
        return Response.json({ error: "unauthorized" }, { status: 401 });
      }

      if (method === "POST" && pathname.startsWith("/v2/publish/")) {
        const destination = pathname.slice("/v2/publish/".length);
        const deduplicationId = headers.get("upstash-deduplication-id");
        const earlier = mock.messages.find(
          (message) => deduplicationId !== null && message.deduplicationId === deduplicationId,
        );
        if (earlier) return Response.json({ messageId: earlier.id, deduplicated: true });
        const notBefore = Number(headers.get("upstash-not-before"));
        if (!Number.isInteger(notBefore)) {
          return Response.json({ error: "invalid not-before" }, { status: 400 });
        }
        const message: QStashMessageRecord = {
          id: `msg_${String((counter += 1)).padStart(4, "0")}`,
          url: destination,
          body: String(init?.body ?? ""),
          notBefore: new Date(notBefore * 1000),
          deduplicationId,
          failureCallback: headers.get("upstash-failure-callback"),
          retries: Number(headers.get("upstash-retries") ?? 3),
          state: "scheduled",
          deliveries: [],
        };
        mock.messages.push(message);
        log("qstash: message scheduled", {
          messageId: message.id,
          notBefore: message.notBefore.toISOString(),
          body: JSON.parse(message.body),
        });
        return Response.json({ messageId: message.id });
      }

      if (method === "DELETE" && pathname.startsWith("/v2/messages/")) {
        const id = decodeURIComponent(pathname.slice("/v2/messages/".length));
        const message = mock.messages.find((candidate) => candidate.id === id);
        if (!message || message.state !== "scheduled") {
          return Response.json({ error: "message not found" }, { status: 404 });
        }
        message.state = "cancelled";
        log("qstash: message cancelled", { messageId: id });
        return new Response(null, { status: 202 });
      }

      return Response.json({ error: "not found" }, { status: 404 });
    },
  };
  return mock;
}

async function createApnsSink(
  ctx: ApiTestContext,
  publicKeyPem: string,
  log: NudgeTestContext["note"],
): Promise<ApnsSink> {
  const publicKey = await importSPKI(publicKeyPem, "ES256");
  const sink: ApnsSink = {
    pushes: [],
    answers: [],
    async transport(sent: ApnsRequest): Promise<ApnsResponse> {
      // What Apple checks first: the provider token.
      const token = /^bearer (.+)$/.exec(sent.headers.authorization ?? "")?.[1];
      try {
        const { payload, protectedHeader } = await jwtVerify(token ?? "", publicKey, {
          algorithms: ["ES256"],
          issuer: APNS_TEAM_ID,
          currentDate: ctx.now(),
        });
        const age = ctx.now().getTime() / 1000 - (payload.iat ?? 0);
        if (protectedHeader.kid !== APNS_KEY_ID) throw new Error("wrong key id");
        if (age > 3600) {
          return { status: 403, headers: {}, body: '{"reason":"ExpiredProviderToken"}' };
        }
      } catch {
        return { status: 403, headers: {}, body: '{"reason":"InvalidProviderToken"}' };
      }

      const answer = sink.answers.shift();
      if (answer instanceof Error) throw answer;
      const deviceToken = sent.path.replace("/3/device/", "");
      if (answer) {
        log("apns: push refused", { deviceToken, status: answer.status, body: answer.body });
        return answer;
      }
      const { authorization: _secret, ...headers } = sent.headers;
      const payload = JSON.parse(sent.body);
      sink.pushes.push({
        at: ctx.now().toISOString(),
        origin: sent.origin,
        deviceToken,
        headers,
        payload,
      });
      log("apns: push delivered", {
        deviceToken,
        collapseId: headers["apns-collapse-id"],
        title: payload.aps?.alert?.title,
        body: payload.aps?.alert?.body,
        category: payload.aps?.category,
        interruptionLevel: payload.aps?.["interruption-level"],
        contentAvailable: payload.aps?.["content-available"],
        decisionId: payload.decisionId,
        sleepId: payload.sleepId ?? null,
      });
      return { status: 200, headers: { "apns-id": `apns-${sink.pushes.length}` }, body: "" };
    },
  };
  return sink;
}

/**
 * Wires a test file to the QStash mock and the APNs sink. Call after `setupApi()`, at the
 * top of the same `describe`. With `artifacts: true`, each test's transcript is written to
 * `test-artifacts/nudges/<test name>.json`.
 */
export function setupNudges(
  ctx: ApiTestContext,
  options: { artifacts?: boolean } = {},
): NudgeTestContext {
  let keys: { privatePem: string; publicPem: string };

  const nudges = {
    transcript: [] as TranscriptEntry[],
    note(what: string, detail: Record<string, unknown> = {}) {
      nudges.transcript.push({ at: ctx.now().toISOString(), what, ...detail });
    },
    async deliver(message: QStashMessageRecord) {
      const pathname = new URL(message.url).pathname;
      const response = await request("POST", pathname, {
        rawBody: message.body,
        headers: {
          "content-type": "application/json",
          "upstash-signature": await nudges.qstash.sign(message.body, { url: message.url }),
          "upstash-message-id": message.id,
        },
      });
      message.deliveries.push({
        at: ctx.now().toISOString(),
        status: response.status,
        body: response.body,
      });
      nudges.note(`qstash: message delivered to POST ${pathname}`, {
        messageId: message.id,
        status: response.status,
        answer: response.body,
      });
      if (response.status >= 200 && response.status < 300) message.state = "delivered";
      else if (message.deliveries.length > message.retries) message.state = "failed";
      return response;
    },
    async deliverDue() {
      return nudges.advanceTo(ctx.now().toISOString());
    },
    async advanceTo(iso: string) {
      const target = new Date(iso).getTime();
      if (target < ctx.now().getTime()) throw new Error(`the clock cannot go back to ${iso}`);
      const responses: ApiResponse[] = [];
      const tried = new Set<QStashMessageRecord>();
      for (;;) {
        const next = nudges.qstash
          .scheduled()
          .find((message) => message.notBefore.getTime() <= target && !tried.has(message));
        if (!next) break;
        // A message that failed is tried again by QStash later; here, on the next advance.
        tried.add(next);
        if (next.notBefore.getTime() > ctx.now().getTime()) {
          ctx.setNow(next.notBefore.toISOString());
        }
        responses.push(await nudges.deliver(next));
      }
      // A scripted slow call may have moved the clock past the target already.
      ctx.setNow(new Date(Math.max(target, ctx.now().getTime())).toISOString());
      return responses;
    },
  } as NudgeTestContext;

  beforeAll(async () => {
    const pair = await generateKeyPair("ES256", { extractable: true });
    keys = {
      privatePem: await exportPKCS8(pair.privateKey),
      publicPem: await exportSPKI(pair.publicKey),
    };
  });

  beforeEach(async () => {
    nudges.transcript = [];
    nudges.qstash = createQStashMock(ctx, nudges.note);
    nudges.apns = await createApnsSink(ctx, keys.publicPem, nudges.note);
    ctx.useDeps({
      qstash: createQStashClient({
        token: QSTASH_TOKEN,
        currentSigningKey: QSTASH_SIGNING_KEY,
        nextSigningKey: QSTASH_NEXT_SIGNING_KEY,
        baseUrl: QSTASH_URL,
        fetch: nudges.qstash.fetch,
        now: ctx.now,
      }),
      apns: createApnsClient({
        teamId: APNS_TEAM_ID,
        keyId: APNS_KEY_ID,
        privateKey: keys.privatePem,
        topic: APNS_TOPIC,
        transport: nudges.apns.transport,
        now: ctx.now,
      }),
      publicBaseUrl: PUBLIC_BASE_URL,
    });
  });

  if (options.artifacts) {
    afterEach(async ({ task }) => {
      // The final state of every nudge, so an id in the transcript can be read as a kind.
      const stored = await ctx.db
        .select()
        .from(nudge)
        .orderBy(asc(nudge.fireAt), asc(nudge.createdAt));
      const file = task.name
        .toLowerCase()
        .replace(/[^a-z0-9]+/g, "-")
        .replace(/^-|-$/g, "")
        .slice(0, 150);
      mkdirSync(ARTIFACT_DIR, { recursive: true });
      writeFileSync(
        path.join(ARTIFACT_DIR, `${file}.json`),
        `${JSON.stringify(
          {
            scenario: task.name,
            result: task.result?.state ?? "unknown",
            transcript: nudges.transcript,
            nudges: stored.map((row) => ({
              id: row.id,
              kind: row.kind,
              origin: row.origin,
              fireAt: row.fireAt.toISOString(),
              status: row.status,
              detail: row.detail,
              sentAt: row.sentAt?.toISOString() ?? null,
              collapseId: row.collapseId,
            })),
          },
          null,
          2,
        )}\n`,
      );
    });
  }

  return nudges;
}
