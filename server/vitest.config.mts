import path from "node:path";

import { defineConfig } from "vitest/config";

export default defineConfig({
  resolve: {
    alias: { "@": path.resolve(import.meta.dirname) },
  },
  test: {
    environment: "node",
    include: ["**/*.test.ts"],
    // `*.live.test.ts` calls the real OpenRouter API and costs money: `pnpm live:prd-day`.
    exclude: ["node_modules/**", ".next/**", "**/*.live.test.ts"],
    setupFiles: ["./test/setup.ts"],
    // Each test file that uses the database starts its own. Allow for a slow first start
    // and a slow CI runner.
    hookTimeout: 60_000,
    testTimeout: 20_000,
  },
});
