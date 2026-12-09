import { getDefaultAppleVerifier, type AppleVerifier } from "./auth/apple";
import { getDefaultAppleTokenClient, type AppleTokenClient } from "./auth/apple-tokens";
import { getDefaultSecretBox, type SecretBox } from "./crypto";
import { getDb, type Db } from "./db/client";

/** What a route needs from outside: the database, Apple, encryption and the clock. */
export interface Deps {
  db: Db;
  /** Checks Apple identity tokens. */
  apple: AppleVerifier;
  /** Apple's token and revoke endpoints. Absent when the Apple key variables are not all set. */
  appleTokens?: AppleTokenClient;
  /** Encryption for stored secrets. Absent when `ENCRYPTION_KEY` is not set. */
  secrets?: SecretBox;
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
  now: () => new Date(),
};

let override: Deps | undefined;

export function getDeps(): Deps {
  return override ?? production;
}

/** Tests swap in a test database, a stand-in for Apple, a test key and a fixed clock. */
export function setDepsForTests(deps: Deps | undefined): void {
  override = deps;
}
