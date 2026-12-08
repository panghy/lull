import { getDefaultAppleVerifier, type AppleVerifier } from "./auth/apple";
import { getDb, type Db } from "./db/client";

/** What a route needs from outside: the database, Apple and the clock. */
export interface Deps {
  db: Db;
  apple: AppleVerifier;
  now: () => Date;
}

const production: Deps = {
  get db() {
    return getDb();
  },
  get apple() {
    return getDefaultAppleVerifier();
  },
  now: () => new Date(),
};

let override: Deps | undefined;

export function getDeps(): Deps {
  return override ?? production;
}

/** Tests swap in a test database, a local Apple key set and a fixed clock. */
export function setDepsForTests(deps: Deps | undefined): void {
  override = deps;
}
