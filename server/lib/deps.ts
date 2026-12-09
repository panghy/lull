import { getDefaultAppleVerifier, type AppleVerifier } from "./auth/apple";
import { getDefaultAppleTokenClient, type AppleTokenClient } from "./auth/apple-tokens";
import { getDefaultSecretBox, type SecretBox } from "./crypto";
import { getDb, type Db } from "./db/client";
import { registerNudges } from "./nudges/register";
import { getDefaultApns, type ApnsClient } from "./push/apns";
import { getDefaultQStash, publicBaseUrl, type QStashClient } from "./qstash";

/** What a route needs from outside: the database, Apple, encryption, push and the clock. */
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
  now: () => new Date(),
};

let override: Deps | undefined;

export function getDeps(): Deps {
  // Every route starts here, so this is where the nudges start listening (once).
  registerNudges();
  return override ?? production;
}

/** Tests swap in a test database, a stand-in for Apple, a test key and a fixed clock. */
export function setDepsForTests(deps: Deps | undefined): void {
  override = deps;
}
