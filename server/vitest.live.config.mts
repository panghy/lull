import path from "node:path";

import { defineConfig } from "vitest/config";

/**
 * For `pnpm live:prd-day` only: runs against the real OpenRouter API (test/live/runner.ts).
 * Unlike vitest.config.mts it has no set-up file that blocks the network, and a test may take
 * fifteen minutes.
 */
export default defineConfig({
  resolve: {
    alias: { "@": path.resolve(import.meta.dirname) },
  },
  test: {
    environment: "node",
    include: ["test/live/**/*.live.test.ts"],
    hookTimeout: 60_000,
    testTimeout: 15 * 60_000,
  },
});
