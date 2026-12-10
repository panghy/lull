import path from "node:path";

import { defineConfig } from "vitest/config";

/**
 * For `pnpm live:prd-day` only: runs against the real OpenRouter API (test/live/runner.ts).
 * Unlike vitest.config.mts it has no set-up file that blocks the network. A live test sets its
 * own time limit from the cap on model calls (`liveTimeoutMs`); the one here is the fallback.
 */
export default defineConfig({
  resolve: {
    alias: { "@": path.resolve(import.meta.dirname) },
  },
  test: {
    environment: "node",
    include: ["test/live/**/*.live.test.ts"],
    hookTimeout: 60_000,
    testTimeout: 25 * 60_000,
  },
});
