#!/usr/bin/env node
/**
 * Standalone CISO-gated CLI runner for LUL-13 (Phase 1b) 30-scenario evaluation.
 *
 * Defaults to DRY-RUN ($0.00, zero network calls). Live OpenRouter calls are refused unless:
 *   1. `--live-confirm` CLI flag is explicitly passed,
 *   2. `OPENROUTER_API_KEY` and `LULL_MANAGED_MODEL_STANDARD` are present in env,
 *   3. `--max-usd` is > 0 and <= 10.00 (single shared cumulative cap across all arms + compaction),
 *   4. No shared/prod DB env vars (`DATABASE_URL`, `TEST_DATABASE_URL`, `NEON_*`, `POSTGRES_URL`) are set.
 *
 * Never reads `~/.config/lull/ops.env`. Never imported or executed by `pnpm test` / CI.
 *
 * Usage (from `server/`):
 *   Dry-run ($0.00):
 *     node test/eval/run-lul13-live.mts --dry-run
 *   Live (ONLY after Clement + CISO explicit approval):
 *     OPENROUTER_API_KEY=... LULL_MANAGED_MODEL_STANDARD=... \
 *       node test/eval/run-lul13-live.mts --live-confirm --max-usd 10
 */
import { createRequire } from "node:module";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SERVER_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");

async function main(): Promise<void> {
  const req = createRequire(path.join(SERVER_DIR, "package.json"));
  const vitePath = req.resolve("vite", { paths: [SERVER_DIR, req.resolve("vitest")] });
  const { createServer } = (await import(vitePath)) as {
    createServer: (opts: Record<string, unknown>) => Promise<{
      ssrLoadModule: (id: string) => Promise<Record<string, any>>;
      close: () => Promise<void>;
    }>;
  };

  const server = await createServer({
    root: SERVER_DIR,
    resolve: { alias: { "@": SERVER_DIR } },
    server: { middlewareMode: true },
    appType: "custom",
    logLevel: "silent",
  });

  try {
    const transport = await server.ssrLoadModule("/test/eval/lul13-live-transport.ts");
    const harness = await server.ssrLoadModule("/test/eval/lul13-harness.ts");
    try {
      const { exitCode } = await transport.runLiveCli({
        argv: process.argv.slice(2),
        env: process.env,
      });
      process.exitCode = exitCode;
    } catch (error) {
      const slotModelMap = transport.resolveManagedSlotsFromEnv(process.env);
      const safeMsg = harness.scrubSensitiveText(
        error instanceof Error ? error.message : String(error),
        { apiKey: process.env.OPENROUTER_API_KEY?.trim(), slotModelMap },
      );
      process.stderr.write(`[lul-13-cli] ERROR: ${safeMsg}\n`);
      process.exitCode = 1;
    }
  } finally {
    await server.close();
  }
}

await main();
