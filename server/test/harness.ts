import { createHash, randomUUID } from "node:crypto";
import path from "node:path";

import { sql } from "drizzle-orm";
import { exportJWK, generateKeyPair, SignJWT, createLocalJWKSet } from "jose";
import { afterAll, afterEach, beforeAll, beforeEach } from "vitest";

import { APPLE_ISSUER, createAppleVerifier, type AppleVerifier } from "@/lib/auth/apple";
import { AppleTokenRequestError, type AppleTokenClient } from "@/lib/auth/apple-tokens";
import {
  StoreKitVerificationError,
  type StoreKitVerifier,
  type VerifiedNotification,
  type VerifiedRenewalInfo,
  type VerifiedTransaction,
} from "@/lib/billing/apple-verifier";
import { APP_BUNDLE_ID, appAccountTokenForAppleSub } from "@/lib/billing/products";
import type { ManagedConfig } from "@/lib/billing/routing";
import { createSecretBox, type SecretBox } from "@/lib/crypto";
import type { Db } from "@/lib/db/client";
import * as schema from "@/lib/db/schema";
import { setDepsForTests, type Deps } from "@/lib/deps";
import { createOpenRouterClient } from "@/lib/llm/openrouter";
import { resetLiveActivityStateForTests } from "@/lib/live-activities/sync";
import { resetRateLimitsForTests } from "@/lib/rate-limit";
import { FULL_MANIFEST } from "@/lib/tools/schemas";

import { createOpenRouterMock, VALID_KEY, type OpenRouterMock } from "./openrouter-mock";

export const MIGRATIONS_FOLDER = path.resolve(import.meta.dirname, "../drizzle");

/**
 * Tables that are decoupled from family cascade delete (billing/override/logs use ON DELETE SET
 * NULL; `product_event` holds no family link at all).
 */
export const GLOBAL_TABLES = [
  "apple_notification_log",
  "entitlement_override",
  "family_subscription",
  "model_price",
  "product_event",
];
export const TEST_AUDIENCE = "baby.lull.app";

/** The fixed "now" every API test starts from. */
export const BASE_NOW = "2026-12-08T12:00:00.000Z";

export interface TestDb {
  db: Db;
  /** Which driver backs this database. */
  driver: "pglite" | "pg";
  /** Removes every row and keeps the schema. */
  reset(): Promise<void>;
  close(): Promise<void>;
}

/**
 * A fresh database with every migration applied.
 *
 * Default: PGlite, an in-process Postgres, so tests need no services.
 * With TEST_DATABASE_URL set (CI): a new database on that Postgres server through `pg`,
 * the driver production uses.
 */
export async function createTestDb(migrationsFolder = MIGRATIONS_FOLDER): Promise<TestDb> {
  const adminUrl = process.env.TEST_DATABASE_URL;
  if (adminUrl) {
    return createPgTestDb(adminUrl, migrationsFolder);
  }

  const { PGlite } = await import("@electric-sql/pglite");
  const { drizzle } = await import("drizzle-orm/pglite");
  const { migrate } = await import("drizzle-orm/pglite/migrator");

  const client = new PGlite();
  const db = drizzle(client, { schema });
  await migrate(db, { migrationsFolder });

  return {
    db,
    driver: "pglite",
    reset: () => truncateAll(db),
    close: () => client.close(),
  };
}

async function createPgTestDb(adminUrl: string, migrationsFolder: string): Promise<TestDb> {
  const { Pool } = await import("pg");
  const { drizzle } = await import("drizzle-orm/node-postgres");
  const { migrate } = await import("drizzle-orm/node-postgres/migrator");

  const name = `lull_test_${randomUUID().replaceAll("-", "")}`;
  const admin = new Pool({ connectionString: adminUrl, max: 1 });
  await admin.query(`CREATE DATABASE ${name}`);

  const url = new URL(adminUrl);
  url.pathname = `/${name}`;
  const pool = new Pool({ connectionString: url.toString(), max: 5 });
  const db = drizzle(pool, { schema });
  await migrate(db, { migrationsFolder });

  return {
    db,
    driver: "pg",
    reset: () => truncateAll(db),
    close: async () => {
      await pool.end();
      await dropDatabase(admin, name);
      await admin.end();
    },
  };
}

/**
 * Drops a test database. After `pool.end()` the server may need a moment to close the
 * sessions, and DROP fails while one is open, so this retries. It does not use
 * `WITH (FORCE)`: killing a session that is still closing raises an error in the client.
 */
async function dropDatabase(admin: { query(text: string): Promise<unknown> }, name: string) {
  for (let attempt = 0; ; attempt += 1) {
    try {
      await admin.query(`DROP DATABASE IF EXISTS ${name}`);
      return;
    } catch (error) {
      if (attempt >= 50) throw error;
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
  }
}

async function truncateAll(db: Db): Promise<void> {
  const tables = await listTables(db);
  if (tables.length === 0) return;
  await db.execute(
    sql.raw(`TRUNCATE ${tables.map((t) => `"${t}"`).join(", ")} RESTART IDENTITY CASCADE`),
  );
}

/** Every application table in the public schema. */
export async function listTables(db: Db): Promise<string[]> {
  const result = await db.execute<{ tablename: string }>(
    sql`SELECT tablename FROM pg_tables WHERE schemaname = 'public' ORDER BY tablename`,
  );
  return rowsOf<{ tablename: string }>(result).map((r) => r.tablename);
}

/** Row count per application table. */
export async function countRows(db: Db): Promise<Record<string, number>> {
  const counts: Record<string, number> = {};
  for (const table of await listTables(db)) {
    const result = await db.execute<{ n: number }>(
      sql.raw(`SELECT count(*)::int AS n FROM "${table}"`),
    );
    counts[table] = rowsOf<{ n: number }>(result)[0]?.n ?? 0;
  }
  return counts;
}

/** `db.execute` returns `{ rows }` on both drivers; this keeps the cast in one place. */
export function rowsOf<T>(result: unknown): T[] {
  return (result as { rows: T[] }).rows;
}

export interface FakeApple {
  verifier: AppleVerifier;
  /** Signs an identity token the verifier accepts, unless a claim is overridden. */
  token(claims?: FakeAppleClaims): Promise<string>;
}

export interface FakeAppleClaims {
  sub?: string | null;
  iss?: string;
  aud?: string;
  /** The raw nonce the app made. The token carries its SHA-256 hex, as Apple's does. */
  nonce?: string;
  /** Seconds from the test's "now". Negative for an expired token. */
  expiresIn?: number;
  now?: Date;
}

export function sha256Hex(value: string): string {
  return createHash("sha256").update(value).digest("hex");
}

/**
 * Apple, for tests: a local RSA key in place of Apple's published keys. The verifier under
 * test is the real one; only the key set is swapped.
 */
export async function createFakeApple(clock: () => Date): Promise<FakeApple> {
  const { publicKey, privateKey } = await generateKeyPair("RS256");
  const jwk = { ...(await exportJWK(publicKey)), kid: "test-key", alg: "RS256", use: "sig" };
  const jwks = createLocalJWKSet({ keys: [jwk] });

  return {
    verifier: createAppleVerifier({ jwks, audiences: [TEST_AUDIENCE], now: clock }),
    async token(claims = {}) {
      const now = Math.floor((claims.now ?? clock()).getTime() / 1000);
      const jwt = new SignJWT({
        ...(claims.nonce === undefined ? {} : { nonce: sha256Hex(claims.nonce) }),
        email: "relay@privaterelay.appleid.com",
      })
        .setProtectedHeader({ alg: "RS256", kid: "test-key" })
        .setIssuer(claims.iss ?? APPLE_ISSUER)
        .setAudience(claims.aud ?? TEST_AUDIENCE)
        .setIssuedAt(now)
        .setExpirationTime(now + (claims.expiresIn ?? 600));
      if (claims.sub !== null) {
        jwt.setSubject(claims.sub ?? "apple-sub-1");
      }
      return jwt.sign(privateKey);
    },
  };
}

type Handler = (
  request: Request,
  // Each route narrows its own params; the dispatcher below fills them from the path.
  context: { params: Promise<any> },
) => Response | Promise<Response>;

type RouteModule = Partial<Record<"GET" | "POST" | "PUT" | "PATCH" | "DELETE", Handler>>;

/** Mirrors the files under `app/api`. A test fails loudly when a path has no route here. */
const ROUTES: { pattern: RegExp; params: string[]; load: () => Promise<RouteModule> }[] = [
  { pattern: /^\/api\/health$/, params: [], load: () => import("@/app/api/health/route") },
  { pattern: /^\/api\/auth\/apple$/, params: [], load: () => import("@/app/api/auth/apple/route") },
  {
    pattern: /^\/api\/auth\/signout$/,
    params: [],
    load: () => import("@/app/api/auth/signout/route"),
  },
  { pattern: /^\/api\/device$/, params: [], load: () => import("@/app/api/device/route") },
  {
    pattern: /^\/api\/device\/watch$/,
    params: [],
    load: () => import("@/app/api/device/watch/route"),
  },
  { pattern: /^\/api\/baby$/, params: [], load: () => import("@/app/api/baby/route") },
  { pattern: /^\/api\/babies$/, params: [], load: () => import("@/app/api/babies/route") },
  {
    pattern: /^\/api\/babies\/([^/]+)$/,
    params: ["id"],
    load: () => import("@/app/api/babies/[id]/route"),
  },
  { pattern: /^\/api\/events$/, params: [], load: () => import("@/app/api/events/route") },
  {
    pattern: /^\/api\/events\/([^/]+)$/,
    params: ["id"],
    load: () => import("@/app/api/events/[id]/route"),
  },
  { pattern: /^\/api\/sync$/, params: [], load: () => import("@/app/api/sync/route") },
  {
    pattern: /^\/api\/telemetry$/,
    params: [],
    load: () => import("@/app/api/telemetry/route"),
  },
  { pattern: /^\/api\/account$/, params: [], load: () => import("@/app/api/account/route") },
  {
    pattern: /^\/api\/account\/leave$/,
    params: [],
    load: () => import("@/app/api/account/leave/route"),
  },
  { pattern: /^\/api\/invites$/, params: [], load: () => import("@/app/api/invites/route") },
  {
    pattern: /^\/api\/invites\/([^/]+)$/,
    params: ["id"],
    load: () => import("@/app/api/invites/[id]/route"),
  },
  {
    pattern: /^\/api\/invites\/([^/]+)\/preview$/,
    params: ["id"],
    load: () => import("@/app/api/invites/[id]/preview/route"),
  },
  {
    pattern: /^\/api\/invites\/([^/]+)\/accept$/,
    params: ["id"],
    load: () => import("@/app/api/invites/[id]/accept/route"),
  },
  {
    pattern: /^\/api\/members\/([^/]+)\/owner$/,
    params: ["id"],
    load: () => import("@/app/api/members/[id]/owner/route"),
  },
  {
    pattern: /^\/api\/members\/([^/]+)$/,
    params: ["id"],
    load: () => import("@/app/api/members/[id]/route"),
  },
  {
    pattern: /^\/api\/jobs\/nudge$/,
    params: [],
    load: () => import("@/app/api/jobs/nudge/route"),
  },
  {
    pattern: /^\/api\/jobs\/live-activity$/,
    params: [],
    load: () => import("@/app/api/jobs/live-activity/route"),
  },
  {
    pattern: /^\/api\/jobs\/qstash-failure$/,
    params: [],
    load: () => import("@/app/api/jobs/qstash-failure/route"),
  },
  {
    pattern: /^\/api\/live-activities$/,
    params: [],
    load: () => import("@/app/api/live-activities/route"),
  },
  {
    pattern: /^\/api\/live-activities\/([^/]+)$/,
    params: ["activityId"],
    load: () => import("@/app/api/live-activities/[activityId]/route"),
  },
  { pattern: /^\/api\/plan$/, params: [], load: () => import("@/app/api/plan/route") },
  { pattern: /^\/api\/chat$/, params: [], load: () => import("@/app/api/chat/route") },
  {
    pattern: /^\/api\/onboarding\/questions$/,
    params: [],
    load: () => import("@/app/api/onboarding/questions/route"),
  },
  {
    pattern: /^\/api\/questions\/([^/]+)\/answers$/,
    params: ["id"],
    load: () => import("@/app/api/questions/[id]/answers/route"),
  },
  { pattern: /^\/api\/settings$/, params: [], load: () => import("@/app/api/settings/route") },
  { pattern: /^\/api\/models$/, params: [], load: () => import("@/app/api/models/route") },
  {
    pattern: /^\/api\/settings\/key$/,
    params: [],
    load: () => import("@/app/api/settings/key/route"),
  },
  {
    pattern: /^\/api\/debug\/calls$/,
    params: [],
    load: () => import("@/app/api/debug/calls/route"),
  },
  {
    pattern: /^\/api\/billing\/status$/,
    params: [],
    load: () => import("@/app/api/billing/status/route"),
  },
  {
    pattern: /^\/api\/billing\/sync$/,
    params: [],
    load: () => import("@/app/api/billing/sync/route"),
  },
  {
    pattern: /^\/api\/webhooks\/apple$/,
    params: [],
    load: () => import("@/app/api/webhooks/apple/route"),
  },
];

export interface ApiResponse<T = any> {
  status: number;
  body: T;
  headers: Headers;
}

export interface RequestOptions {
  token?: string;
  body?: unknown;
  /** Sent as the body without JSON encoding. */
  rawBody?: string;
  headers?: Record<string, string>;
}

/** Calls the route handlers the way Next.js does and returns the raw `Response` (for SSE/streaming). */
export async function rawRequest(
  method: "GET" | "POST" | "PUT" | "PATCH" | "DELETE",
  pathAndQuery: string,
  options: RequestOptions = {},
): Promise<Response> {
  const url = new URL(pathAndQuery, "http://lull.test");
  const route = ROUTES.find((r) => r.pattern.test(url.pathname));
  if (!route) throw new Error(`no route for ${url.pathname}`);

  const match = route.pattern.exec(url.pathname)!;
  const params: Record<string, string> = {};
  route.params.forEach((name, i) => {
    params[name] = decodeURIComponent(match[i + 1]!);
  });

  const handler = (await route.load())[method];
  if (!handler) {
    return new Response(null, { status: 405 });
  }

  const headers = new Headers(options.headers);
  if (options.token) headers.set("authorization", `Bearer ${options.token}`);
  let body: string | undefined;
  if (options.rawBody !== undefined) {
    body = options.rawBody;
  } else if (options.body !== undefined) {
    body = JSON.stringify(options.body);
    headers.set("content-type", "application/json");
  }

  return handler(new Request(url, { method, headers, body }), {
    params: Promise.resolve(params),
  });
}

/** Calls the route handlers the way Next.js does, without a network socket. */
export async function request(
  method: "GET" | "POST" | "PUT" | "PATCH" | "DELETE",
  pathAndQuery: string,
  options: RequestOptions = {},
): Promise<ApiResponse> {
  const response = await rawRequest(method, pathAndQuery, options);
  const text = await response.text();
  return {
    status: response.status,
    body: text === "" ? null : JSON.parse(text),
    headers: response.headers,
  };
}

/** Apple's token and revoke endpoints, for tests. It records every call. */
export interface FakeAppleTokens {
  client: AppleTokenClient;
  exchanges: { code: string; clientId: string }[];
  revokes: { refreshToken: string; clientId: string }[];
  /** While true, the call fails the way a refusal from Apple does. */
  failExchange: boolean;
  failRevoke: boolean;
  /** Runs inside `exchangeCode`, so a test can change the database during the exchange. */
  onExchange?: () => Promise<void>;
  /** Runs inside `revoke`, so a test can look at the database at that moment. */
  onRevoke?: () => Promise<void>;
}

/** The refresh token the fake Apple gives for an authorization code. */
export const refreshTokenFor = (code: string) => `r.refresh-for-${code}`;

export function createFakeAppleTokens(): FakeAppleTokens {
  const fake: FakeAppleTokens = {
    exchanges: [],
    revokes: [],
    failExchange: false,
    failRevoke: false,
    client: {
      async exchangeCode(code, clientId) {
        fake.exchanges.push({ code, clientId });
        await fake.onExchange?.();
        if (fake.failExchange) {
          throw new AppleTokenRequestError("exchange", {
            status: 400,
            appleError: "invalid_grant",
          });
        }
        return refreshTokenFor(code);
      },
      async revoke(refreshToken, clientId) {
        fake.revokes.push({ refreshToken, clientId });
        await fake.onRevoke?.();
        if (fake.failRevoke) {
          throw new AppleTokenRequestError("revoke", { status: 503 });
        }
      },
    },
  };
  return fake;
}

export interface FakeStoreKit {
  verifier: StoreKitVerifier;
  signTransaction(input: Partial<VerifiedTransaction> & { originalTransactionId: string; productId: string }): string;
  signRenewalInfo(input: Partial<VerifiedRenewalInfo> & { originalTransactionId: string }): string;
  signNotification(input: Partial<VerifiedNotification> & { notificationUUID: string; notificationType: string }): string;
}

export function createFakeStoreKit(): FakeStoreKit {
  const transactions = new Map<string, VerifiedTransaction>();
  const renewals = new Map<string, VerifiedRenewalInfo>();
  const notifications = new Map<string, VerifiedNotification>();
  let seq = 0;

  return {
    signTransaction(input) {
      const token = `fake.tx.${++seq}`;
      transactions.set(token, {
        originalTransactionId: input.originalTransactionId,
        transactionId: input.transactionId ?? `tx-${seq}`,
        productId: input.productId,
        bundleId: input.bundleId ?? APP_BUNDLE_ID,
        environment: input.environment ?? "production",
        inAppOwnershipType: input.inAppOwnershipType ?? "PURCHASED",
        appAccountToken: input.appAccountToken,
        expiresDate: input.expiresDate,
        revocationDate: input.revocationDate,
        offerType: input.offerType,
        signedDate: input.signedDate,
      });
      return token;
    },
    signRenewalInfo(input) {
      const token = `fake.rn.${++seq}`;
      renewals.set(token, {
        originalTransactionId: input.originalTransactionId,
        productId: input.productId,
        autoRenewProductId: input.autoRenewProductId,
        autoRenewStatus: input.autoRenewStatus ?? 1,
        gracePeriodExpiresDate: input.gracePeriodExpiresDate,
        expirationIntent: input.expirationIntent,
        isInBillingRetryPeriod: input.isInBillingRetryPeriod,
        offerType: input.offerType,
        environment: input.environment ?? "production",
        signedDate: input.signedDate,
      });
      return token;
    },
    signNotification(input) {
      const token = `fake.ntf.${++seq}`;
      notifications.set(token, {
        notificationUUID: input.notificationUUID,
        notificationType: input.notificationType,
        subtype: input.subtype,
        environment: input.environment ?? "production",
        signedTransactionInfo: input.signedTransactionInfo,
        signedRenewalInfo: input.signedRenewalInfo,
        signedDate: input.signedDate,
      });
      return token;
    },
    verifier: {
      productionEnabled: true,
      async verifyTransaction(jws) {
        const found = transactions.get(jws);
        if (!found) throw new StoreKitVerificationError("Unknown fake transaction JWS.");
        return found;
      },
      async verifyRenewalInfo(jws) {
        const found = renewals.get(jws);
        if (!found) throw new StoreKitVerificationError("Unknown fake renewal info JWS.");
        return found;
      },
      async verifyNotification(jws) {
        const found = notifications.get(jws);
        if (!found) throw new StoreKitVerificationError("Unknown fake notification JWS.");
        return found;
      },
    },
  };
}

export const TEST_MANAGED_KEY = "sk-or-v1-managed-test-000000000000000000000000";

export const TEST_MANAGED_CONFIG: ManagedConfig = {
  openrouterKey: TEST_MANAGED_KEY,
  models: {
    fast: "managed/fast-model",
    standard: "managed/standard-model",
    pro: "managed/pro-model",
  },
  thresholds: {
    standard30dUsd: 6.5,
    standardTrial7dUsd: 2.0,
    proStage130dUsd: 12.0,
    proStage230dUsd: 16.0,
    steppedDownDailyChatCap: 30,
    chatBurstHourlyCap: 20,
    chatBurstDailyCap: 100,
    sandboxDailyUsdCap: 1.0,
    sandboxDailyCallsCap: 25,
  },
};

/** Seeds an active subscription row for a family in tests that sign in without `signInReady`. */
export async function grantTestSubscription(
  ctx: Pick<ApiTestContext, "db" | "now">,
  session: { family: { id: string }; member: { id: string } },
  tier: "byok" | "standard" | "pro" = "byok",
  sub = `sub-${session.member.id}`,
): Promise<void> {
  await ctx.db.insert(schema.familySubscription).values({
    originalTransactionId: `test-orig-${session.family.id}-${randomUUID()}`,
    familyId: session.family.id,
    subscriberMemberId: session.member.id,
    subscriberAppleSub: sub,
    appAccountToken: appAccountTokenForAppleSub(sub),
    productId: `baby.lull.sub.${tier}.monthly`,
    tier,
    status: "active",
    environment: "production",
    currentPeriodEnd: new Date(ctx.now().getTime() + 30 * 86_400_000),
    autoRenewProductId: `baby.lull.sub.${tier}.monthly`,
  });
}

export interface ReadyOptions {
  sub?: string;
  timeZone?: string;
  birthDate?: string;
  dueDate?: string;
  /** Default: every tool of this server version. */
  toolManifest?: string[];
  /** Default: a key is saved. */
  key?: boolean;
  /** Subscription tier seeded for the family. Default: "byok" (active). Pass "free" for lapsed tests. */
  tier?: "free" | "byok" | "standard" | "pro";
  /** Default: "Milo". Null: the baby has no name yet. */
  name?: string | null;
  /** What the parent chose in onboarding. Default: "he". Null: not chosen yet. */
  pronoun?: "he" | "she" | "they" | null;
}

export interface ApiTestContext {
  db: Db;
  driver: TestDb["driver"];
  apple: FakeApple;
  /** Apple's token endpoints. A fresh one before each test. */
  appleTokens: FakeAppleTokens;
  /** The encryption the server uses in tests. */
  secrets: SecretBox;
  /** The scripted OpenRouter. A fresh one before each test. */
  openrouter: OpenRouterMock;
  /** Fake StoreKit 2 + ASSN v2 JWS signer/verifier. A fresh one before each test. */
  storeKit: FakeStoreKit;
  /** Tasks the server deferred until after its answer, with the time each is due. */
  deferred: { task: () => Promise<unknown>; dueAt: Date }[];
  /** How long the server waited before each retry of a model call (LUL-119), in ms. Never real time. */
  retryWaits: number[];
  /** Runs while the server waits before a retry: lets a test do something in that gap. */
  onRetryWait: (() => Promise<void> | void) | undefined;
  /** Runs the deferred tasks that are due at the current clock. Returns how many ran. */
  runDeferred(): Promise<number>;
  /** Moves the clock forward and runs what became due. */
  advance(ms: number): Promise<void>;
  /**
   * Signs in and sets up a family the planner can work for: a baby with a birth date, a
   * validated OpenRouter key and a device that lists every tool.
   */
  signInReady(options?: ReadyOptions): Promise<any>;
  /**
   * Replaces some of the server's dependencies for the rest of the test, for example
   * `{ appleTokens: undefined }` for a server without the Apple key.
   */
  useDeps(overrides: Partial<Deps>): void;
  /** Moves the server clock. Reset to BASE_NOW before each test. */
  setNow(iso: string): void;
  now(): Date;
  /** Signs in with Apple and returns the response body (token, family, member, device, baby). */
  signIn(sub?: string, body?: Record<string, unknown>): Promise<any>;
}

/**
 * Wires a test file to a fresh database, the fake Apple and a fixed clock.
 * Call once at the top of a `describe`.
 */
export function setupApi(): ApiTestContext {
  let testDb: TestDb | undefined;
  let current = new Date(BASE_NOW);

  const ctx: ApiTestContext = {
    get db() {
      if (!testDb) throw new Error("database is not ready");
      return testDb.db;
    },
    get driver() {
      if (!testDb) throw new Error("database is not ready");
      return testDb.driver;
    },
    apple: undefined as unknown as FakeApple,
    appleTokens: createFakeAppleTokens(),
    secrets: createSecretBox(Buffer.alloc(32, 7)),
    openrouter: createOpenRouterMock(),
    storeKit: createFakeStoreKit(),
    deferred: [],
    retryWaits: [],
    onRetryWait: undefined,
    async runDeferred() {
      let ran = 0;
      // A task may defer another one; those run in the same pass when they are due.
      for (;;) {
        const index = ctx.deferred.findIndex((item) => item.dueAt.getTime() <= current.getTime());
        if (index === -1) return ran;
        const [item] = ctx.deferred.splice(index, 1);
        await item!.task();
        ran += 1;
      }
    },
    async advance(ms) {
      current = new Date(current.getTime() + ms);
      await ctx.runDeferred();
    },
    async signInReady(options = {}) {
      const session = await ctx.signIn(options.sub ?? "apple-sub-1", {
        timeZone: options.timeZone ?? "America/New_York",
        device: {
          platform: "iphone",
          appBuild: "1.0 (1)",
          toolManifest: options.toolManifest ?? FULL_MANIFEST,
        },
      });
      const baby = await request("PATCH", "/api/baby", {
        token: session.token,
        body: {
          ...(options.name === null ? {} : { name: options.name ?? "Milo" }),
          ...(options.pronoun === null ? {} : { pronoun: options.pronoun ?? "he" }),
          birthDate: options.birthDate ?? "2026-09-01",
          ...(options.dueDate ? { dueDate: options.dueDate } : {}),
          feedingTypes: ["breast", "formula"],
        },
      });
      if (baby.status !== 200) throw new Error(`baby: ${JSON.stringify(baby.body)}`);
      if (options.key !== false) {
        const key = await request("PUT", "/api/settings/key", {
          token: session.token,
          body: { key: VALID_KEY },
        });
        if (key.status !== 200) throw new Error(`key: ${JSON.stringify(key.body)}`);
      }
      const tier = options.tier ?? "byok";
      if (tier !== "free") {
        const sub = options.sub ?? "apple-sub-1";
        await ctx.db.insert(schema.familySubscription).values({
          originalTransactionId: `test-orig-${session.family.id}`,
          familyId: session.family.id,
          subscriberMemberId: session.member.id,
          subscriberAppleSub: sub,
          appAccountToken: appAccountTokenForAppleSub(sub),
          productId: `baby.lull.sub.${tier}.monthly`,
          tier,
          status: "active",
          environment: "production",
          currentPeriodEnd: new Date(current.getTime() + 30 * 86_400_000),
          autoRenewProductId: `baby.lull.sub.${tier}.monthly`,
        });
      }
      return session;
    },
    useDeps(overrides) {
      setDepsForTests({ ...defaultDeps(), ...overrides });
    },
    setNow(iso) {
      current = new Date(iso);
    },
    now: () => new Date(current),
    async signIn(sub = "apple-sub-1", body = {}) {
      const identityToken = await ctx.apple.token({ sub });
      const res = await request("POST", "/api/auth/apple", { body: { identityToken, ...body } });
      if (res.status !== 200) {
        throw new Error(`sign-in failed: ${res.status} ${JSON.stringify(res.body)}`);
      }
      return res.body;
    },
  };

  const defaultDeps = (): Deps => ({
    db: ctx.db,
    apple: ctx.apple.verifier,
    appleTokens: ctx.appleTokens.client,
    secrets: ctx.secrets,
    openrouter: createOpenRouterClient({
      fetch: (input, init) => ctx.openrouter.fetch(input, init),
    }),
    storeKit: ctx.storeKit.verifier,
    managedConfig: TEST_MANAGED_CONFIG,
    defer: (task, delayMs) => {
      ctx.deferred.push({ task, dueAt: new Date(current.getTime() + delayMs) });
    },
    retryWait: async (ms) => {
      ctx.retryWaits.push(ms);
      await ctx.onRetryWait?.();
    },
    now: ctx.now,
  });

  beforeAll(async () => {
    testDb = await createTestDb();
    ctx.apple = await createFakeApple(ctx.now);
    setDepsForTests(defaultDeps());
  }, 60_000);

  beforeEach(async () => {
    current = new Date(BASE_NOW);
    ctx.appleTokens = createFakeAppleTokens();
    ctx.openrouter = createOpenRouterMock();
    ctx.openrouter.keys.set(TEST_MANAGED_KEY, { limitRemaining: 500 });
    ctx.storeKit = createFakeStoreKit();
    ctx.deferred = [];
    ctx.retryWaits = [];
    ctx.onRetryWait = undefined;
    resetRateLimitsForTests();
    resetLiveActivityStateForTests();
    // Also undoes what a test changed with `useDeps`.
    setDepsForTests(defaultDeps());
    await testDb!.reset();
  });

  afterEach(() => {
    // The client turns any failed request into "OpenRouter is unavailable", which would hide
    // a request the test did not script.
    const unscripted = ctx.openrouter.chats.find((call) => call.response === "unscripted");
    if (unscripted) {
      throw new Error(
        `the model was asked more often than the test scripted. Unscripted request ended with: ${String(unscripted.last.content).slice(0, 400)}`,
      );
    }
  });

  afterAll(async () => {
    setDepsForTests(undefined);
    await testDb?.close();
  });

  return ctx;
}
