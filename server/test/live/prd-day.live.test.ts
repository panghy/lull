/**
 * The PRD day against the real OpenRouter API, with a real key and a real model.
 *
 *   OPENROUTER_API_KEY=… LIVE_OUT=/path/to/a/folder pnpm live:prd-day
 *
 * This costs money on that key. It is not part of `pnpm test`. Settings (all but the key are
 * optional): LIVE_MODEL, LIVE_REASONING, LIVE_OUT, LIVE_MAX_CALLS, LIVE_MAX_USD,
 * LIVE_PROFILE. See "Live run" in server/README.md.
 *
 * The test fails only when the run could not be made (no key, a refused key, an unknown
 * model). What the model did, good or bad, is the result: read it in the run's folder.
 */
import { describe, expect, it } from "vitest";

import { setupApi } from "../harness";

import { prdDay } from "./prd-day";
import { liveTimeoutMs, readLiveEnv, refuseSharedDatabase, runLive } from "./runner";

// Before `setupApi` opens a database: a live run never uses a shared one.
refuseSharedDatabase(process.env);

describe("live run", () => {
  const ctx = setupApi();

  // Long enough for every call the cap allows (LIVE_MAX_CALLS) to take its full 30 s.
  it("plays the PRD day with a real model", { timeout: liveTimeoutMs(process.env) }, async () => {
    const options = readLiveEnv(process.env);

    const summary = await runLive(ctx, prdDay, options);

    process.stdout.write(
      `[live] ${summary.result}: ${summary.modelCalls.total} model calls, ` +
        `$${summary.costUsd.total.toFixed(4)}, ${summary.wallSeconds} s. ` +
        `Read ${options.outDir}/timeline.md\n`,
    );
    expect(summary.modelCalls.total).toBeGreaterThan(0);
  });
});
