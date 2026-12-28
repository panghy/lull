import { getDefaultAppleVerifier, type AppleVerifier } from "./auth/apple";
import { getDefaultAppleTokenClient, type AppleTokenClient } from "./auth/apple-tokens";
import { getDefaultStoreKitVerifier, type StoreKitVerifier } from "./billing/apple-verifier";
import { getDefaultManagedConfig, type ManagedConfig } from "./billing/routing";
import { getDefaultSecretBox, type SecretBox } from "./crypto";
import { getDb, type Db } from "./db/client";
import { deferAfterResponse, type Defer } from "./defer";
import { getDefaultOpenRouterClient, type OpenRouterClient } from "./llm/openrouter";
import { registerLiveActivities } from "./live-activities/register";
import { registerNudges } from "./nudges/register";
import { getDefaultApns, type ApnsClient } from "./push/apns";
import { registerSyncPush } from "./push/register";
import { getDefaultQStash, publicBaseUrl, type QStashClient } from "./qstash";

/**
 * What a route needs from outside: the database, Apple, encryption, push, the model and the
 * clock.
 */
export interface Deps {
  db: Db;
  /** Checks Apple identity tokens. */
  apple: AppleVerifier;
  /** Apple's token and revoke endpoints. Absent when the Apple key variables are not all set. */
  appleTokens?: AppleTokenClient;
  /** Encryption for stored secrets. Absent when `ENCRYPTION_KEY` is not set. */
  secrets?: SecretBox;
  /** Delayed jobs. Absent when the QStash variables are not set. */
  qstash?: QStashClient;
  /** Push. Absent when the APNs key variables are not set. */
  apns?: ApnsClient;
  /** The origin QStash calls back, for example `https://lull.family`. */
  publicBaseUrl?: string;
  /** OpenRouter: chat calls with the family's key, key checks and the model list. */
  openrouter: OpenRouterClient;
  /** StoreKit 2 & ASSN v2 JWS verifier (`@apple/app-store-server-library`). */
  storeKit: StoreKitVerifier;
  /** Managed tier OpenRouter key, model slot IDs, and fair-use thresholds (from env). */
  managedConfig: ManagedConfig;
  /** Runs a task after the answer is sent, not before `delayMs` have passed. */
  defer: Defer;
  /**
   * The wait before the one retry of a model call that failed in passing (LUL-119). Ends early
   * when `signal` aborts. Absent: a real timer. A test records the wait instead of sleeping.
   */
  retryWait?: (ms: number, signal?: AbortSignal) => Promise<void>;
  /**
   * Server kill switch for `feed_prep` reminders (override for tests; in production read from
   * `LULL_FEED_PREP_PUSHES_DISABLED` when omitted).
   */
  feedPrepPushesDisabled?: boolean;
  now: () => Date;
}

const production: Deps = {
  get db() {
    return getDb();
  },
  get apple() {
    return getDefaultAppleVerifier();
  },
  get appleTokens() {
    return getDefaultAppleTokenClient();
  },
  get secrets() {
    return getDefaultSecretBox();
  },
  get qstash() {
    return getDefaultQStash();
  },
  get apns() {
    return getDefaultApns();
  },
  get publicBaseUrl() {
    return publicBaseUrl();
  },
  get openrouter() {
    return getDefaultOpenRouterClient();
  },
  get storeKit() {
    return getDefaultStoreKitVerifier();
  },
  get managedConfig() {
    return getDefaultManagedConfig();
  },
  defer: deferAfterResponse,
  now: () => new Date(),
};

let override: Deps | undefined;

export function getDeps(): Deps {
  // Every route starts here, so this is where the nudges, sync pushes, and Live Activities start listening (once).
  registerNudges();
  registerSyncPush();
  registerLiveActivities();
  return override ?? production;
}

/** What a test must supply. The model, StoreKit verifier, managed config and deferred tasks default to production. */
export type TestDeps = Omit<Deps, "openrouter" | "defer" | "storeKit" | "managedConfig"> &
  Partial<Pick<Deps, "openrouter" | "defer" | "storeKit" | "managedConfig">>;

/** Tests swap in a test database, a stand-in for Apple, a test key and a fixed clock. */
export function setDepsForTests(deps: TestDeps | undefined): void {
  if (!deps) {
    override = undefined;
    return;
  }
  // Built on top of `deps` without copying it: a test may pass getters that must not run yet.
  const filled = Object.create(deps) as Deps;
  if (!("openrouter" in deps)) filled.openrouter = production.openrouter;
  if (!("storeKit" in deps)) filled.storeKit = production.storeKit;
  if (!("managedConfig" in deps)) filled.managedConfig = production.managedConfig;
  if (!("defer" in deps)) filled.defer = production.defer;
  override = filled;
}
