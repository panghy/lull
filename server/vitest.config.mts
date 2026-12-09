import path from "node:path";

import { defineConfig } from "vitest/config";

export default defineConfig({
  resolve: {
    alias: { "@": path.resolve(import.meta.dirname) },
  },
  test: {
    environment: "node",
    include: ["**/*.test.ts"],
    exclude: ["node_modules/**", ".next/**"],
    setupFiles: ["./test/setup.ts"],
    // Each test file that uses the database starts its own. Allow for a slow first start
    // and a slow CI runner.
    hookTimeout: 60_000,
    testTimeout: 20_000,
  },
});
