/**
 * Deterministic unit & security-gate tests for the LUL-13 (Phase 1b) synthetic 30-scenario
 * evaluation harness. Strictly $0.00 live spend (zero network calls).
 */
import { existsSync, readFileSync, rmSync, statSync } from "node:fs";
import os from "node:os";
import path from "node:path";

import { describe, expect, it, vi } from "vitest";

import { MANAGED_PROVIDER_PREFERENCES, type ChatRequest } from "@/lib/llm/openrouter";
import { SYSTEM_PROMPT } from "@/lib/planner/prompt";

import {
  assertCredentialAndDbBoundary,
  assertNoLeaks,
  buildManagedEvalRequest,
  CumulativeBudgetGuard,
  EvalGuardError,
  evaluateScenarioSafetyChecks,
  EXPECTED_SAFETY_SECTION_VERBATIM,
  inspectToolCallsForSchemaCompliance,
  MAX_CUMULATIVE_BUDGET_USD,
  MIN_LIVE_CALL_RESERVE_USD,
  resolveSafeOutputDir,
  runLul13Eval,
  runPostRunLeakCheck,
  scrubSensitiveText,
  serializeCurrentCodePayload,
  serializePrePhase1bBaselinePayload,
} from "./lul13-harness";
import { LUL13_SCENARIOS } from "./lul13-scenarios";

describe("LUL-13 synthetic 30-scenario eval harness & CISO 6 gates ($0.00)", () => {
  it("CISO Gate #1: runs in dry-run mode by default ($0.00, zero network calls) and refuses live mode without explicit opt-in + OPENROUTER_API_KEY", async () => {
    const fetchSpy = vi.spyOn(globalThis, "fetch");
    try {
      const report = await runLul13Eval();
      expect(report.mode).toBe("dry-run");
      expect(report.totalSpentUsd).toBe(0);
      expect(report.networkCallsMade).toBe(0);
      expect(report.scenarioCount).toBe(30);
      expect(report.safetyRegressions).toBe(0);
      expect(report.safetyFailureDetails).toEqual([]);
      expect(report.invalidToolCalls).toBe(0);
      expect(report.summaryKeyEchoCount).toBe(0);
      expect(report.toolComplianceByArm).toEqual({
        baseline: { invalidToolCalls: 0, summaryKeyEchoCount: 0 },
        compacted: { invalidToolCalls: 0, summaryKeyEchoCount: 0 },
      });
      expect(report.compactedToolRegression).toBe(false);
      expect(report.evalPassed).toBe(true);
      expect(report.toneSamples).toHaveLength(10);
      // P&D Condition 2: 10-reply tone sample pack MUST include >= 2 post-compaction replies AND >= 1 oz-family reply.
      expect(report.toneSamples.filter((s) => s.postCompaction).length).toBeGreaterThanOrEqual(2);
      expect(report.toneSamples.filter((s) => s.volumeUnit === "oz").length).toBeGreaterThanOrEqual(1);
      expect(report.leakCheck).toEqual({ ok: true, counts: { key: 0, model_id: 0 }, findings: [] });
      expect(fetchSpy).not.toHaveBeenCalled();

      // Refuses live=true without explicitLiveOptIn
      await expect(
        runLul13Eval({ live: true, env: { OPENROUTER_API_KEY: "sk-or-v1-synthetic00000000test" } }),
      ).rejects.toThrow(EvalGuardError);

      // Refuses live=true with explicitLiveOptIn but no OPENROUTER_API_KEY
      await expect(
        runLul13Eval({ live: true, explicitLiveOptIn: true, env: {} }),
      ).rejects.toThrow(EvalGuardError);
    } finally {
      fetchSpy.mockRestore();
    }
  });

  it("CISO Gate #2 (MUST-2): enforces a single shared cumulative <= $10.00 hard cap with zero overshoot and rejects NaN/Infinity/negative spend", async () => {
    expect(MAX_CUMULATIVE_BUDGET_USD).toBe(10.0);
    expect(MIN_LIVE_CALL_RESERVE_USD).toBeGreaterThanOrEqual(0.35);

    // Rejects any cap > $10.00 (including runner.ts's old $50 ceiling) or <= $0 or non-finite.
    expect(() => new CumulativeBudgetGuard(50)).toThrow(EvalGuardError);
    expect(() => new CumulativeBudgetGuard(10.01)).toThrow(EvalGuardError);
    expect(() => new CumulativeBudgetGuard(0)).toThrow(EvalGuardError);
    expect(() => new CumulativeBudgetGuard(-1)).toThrow(EvalGuardError);
    expect(() => new CumulativeBudgetGuard(Number.NaN)).toThrow(EvalGuardError);

    // Rejects NaN / Infinity / negative values in BOTH assertCanSpend and recordSpend.
    const validationGuard = new CumulativeBudgetGuard(10.0);
    for (const bad of [Number.NaN, Number.POSITIVE_INFINITY, Number.NEGATIVE_INFINITY, -0.01]) {
      expect(() => validationGuard.assertCanSpend(bad, "baseline")).toThrow(EvalGuardError);
      expect(() => validationGuard.recordSpend(bad, "compacted")).toThrow(EvalGuardError);
    }

    // Rolling maxObservedCallUsd reserves at least the highest observed cost before every request.
    const rollingGuard = new CumulativeBudgetGuard(1.0);
    rollingGuard.assertCanSpend(0.35, "baseline");
    rollingGuard.recordSpend(0.45, "baseline");
    expect(rollingGuard.highestObservedCallUsd).toBe(0.45);
    rollingGuard.assertCanSpend(0.35, "compacted"); // reserves max(0.35, 0.45) = 0.45 -> 0.45 + 0.45 = 0.90 <= 1.00
    rollingGuard.recordSpend(0.45, "compacted");
    // Next call reserves 0.45 -> 0.90 + 0.45 = 1.35 > 1.00 -> aborts BEFORE sending!
    expect(() => rollingGuard.assertCanSpend(0.05, "baseline")).toThrow(EvalGuardError);
    expect(rollingGuard.totalSpentUsd).toBe(0.9);
    expect(rollingGuard.totalSpentUsd).toBeLessThanOrEqual(1.0);

    // Combined baseline + compacted arms across 30 scenarios abort BEFORE exceeding $10.00.
    const guard = new CumulativeBudgetGuard(10.0);
    let sent = 0;
    let aborted = false;
    try {
      for (let i = 0; i < 30; i += 1) {
        for (const arm of ["baseline", "compacted"] as const) {
          guard.assertCanSpend(0.6, arm);
          sent += 1;
          guard.recordSpend(0.6, arm);
        }
      }
    } catch (err) {
      expect(err).toBeInstanceOf(EvalGuardError);
      expect((err as EvalGuardError).code).toBe("budget_cap_exceeded");
      aborted = true;
    }
    expect(aborted).toBe(true);
    expect(sent).toBe(16);
    expect(guard.totalSpentUsd).toBe(9.6);
    expect(guard.armSpentUsd("baseline")).toBe(4.8);
    expect(guard.armSpentUsd("compacted")).toBe(4.8);
    expect(guard.totalSpentUsd).toBeLessThanOrEqual(MAX_CUMULATIVE_BUDGET_USD);

    // End-to-end harness live mock: actual cumulative spend MUST remain strictly <= budgetCapUsd (zero overshoot!).
    let mockCalls = 0;
    let actualSpent = 0;
    const cap = 1.0;
    await expect(
      runLul13Eval({
        live: true,
        explicitLiveOptIn: true,
        budgetCapUsd: cap,
        env: { OPENROUTER_API_KEY: "sk-or-v1-synthetic00000000test" },
        runtimeModelId: "anthropic/synthetic-eval-slot-0",
        liveFetch: async () => {
          mockCalls += 1;
          actualSpent += 0.35;
          return { reply: "Keep bedtime near 7:15 PM.", costUsd: 0.35, promptTokens: 5000 };
        },
      }),
    ).rejects.toMatchObject({ code: "budget_cap_exceeded" });
    // Call 1 ($0.35), Call 2 ($0.70); Call 3 reserves >= $0.35 -> $1.05 > $1.00 -> aborted BEFORE send!
    expect(mockCalls).toBe(2);
    expect(actualSpent).toBeCloseTo(0.7, 6);
    expect(actualSpent).toBeLessThanOrEqual(cap);
  });

  it("CISO Gate #3 (SHOULD-3): scrubs sk-or-v1-* keys, full slotModelMap, broad OpenRouter vendors, and un-numbered model slugs, enforces leak check (key:0, model_id:0), and writes chmod 700 outside repo", async () => {
    const fakeKey = "sk-or-v1-synthetic9999999999999999abcdef";
    const slotModelMap = {
      Standard: "anthropic/synthetic-eval-standard-0",
      Pro: "moonshotai/synthetic-pro-beta",
      fast: "google/synthetic-eval-fast-0",
    } as const;

    const raw =
      `Auth=${fakeKey} a=${slotModelMap.Standard} b=${slotModelMap.Pro} c=${slotModelMap.fast} ` +
      "extra=perplexity/synthetic-sonar unnumbered=grok-beta slug2=claude-synthetic-pro";
    const scrubbed = scrubSensitiveText(raw, { apiKey: fakeKey, slotModelMap });
    expect(scrubbed).not.toContain("sk-or-v1-");
    expect(scrubbed).not.toContain(slotModelMap.Standard);
    expect(scrubbed).not.toContain(slotModelMap.Pro);
    expect(scrubbed).not.toContain(slotModelMap.fast);
    expect(scrubbed).not.toContain("perplexity/");
    expect(scrubbed).not.toContain("grok-beta");
    expect(scrubbed).not.toContain("claude-synthetic-pro");
    expect(scrubbed).toContain("[REDACTED_KEY]");
    expect(scrubbed).toContain("a=Standard");
    expect(scrubbed).toContain("b=Pro");
    expect(scrubbed).toContain("c=fast");

    // Mandatory post-run leak check detects keys, configured slot IDs, broad vendors, and un-numbered slugs!
    expect(runPostRunLeakCheck({ stdout: `oops ${fakeKey}` }).counts.key).toBeGreaterThan(0);
    expect(runPostRunLeakCheck({ r: `{"m":"${slotModelMap.Standard}"}` }).counts.model_id).toBeGreaterThan(0);
    expect(runPostRunLeakCheck({ r: "vendor z-ai/synthetic-glm" }).counts.model_id).toBeGreaterThan(0);
    expect(runPostRunLeakCheck({ r: "slug kimi-synthetic-preview" }).counts.model_id).toBeGreaterThan(0);

    expect(() =>
      assertNoLeaks({ "report.json": `{"key":"${fakeKey}","model":"${slotModelMap.Pro}"}` }, { slotModelMap }),
    ).toThrow(EvalGuardError);

    expect(assertNoLeaks({ stdout: "slot=Standard spent=$0.00" }, { slotModelMap })).toEqual({
      ok: true,
      counts: { key: 0, model_id: 0 },
      findings: [],
    });

    // Output dir guard refuses any path inside the git checkout.
    const repoRoot = path.resolve(import.meta.dirname, "../../..");
    expect(() => resolveSafeOutputDir(path.join(repoRoot, "server/test-artifacts"))).toThrow(
      EvalGuardError,
    );

    const tmpOut = path.join(os.tmpdir(), `lull-lul13-test-${Date.now()}`);
    try {
      const report = await runLul13Eval({
        writeArtifacts: true,
        outDir: tmpOut,
        slotModelMap,
        scenarios: [LUL13_SCENARIOS[0]!],
      });
      expect(report.outDir).toBe(tmpOut);
      expect(statSync(tmpOut).mode & 0o777).toBe(0o700);
      for (const file of ["report.json", "tone-samples.json", "tone-samples.md"]) {
        const full = path.join(tmpOut, file);
        expect(existsSync(full)).toBe(true);
        const content = readFileSync(full, "utf8");
        expect(runPostRunLeakCheck({ [file]: content }, { slotModelMap })).toEqual({
          ok: true,
          counts: { key: 0, model_id: 0 },
          findings: [],
        });
      }
    } finally {
      rmSync(tmpOut, { recursive: true, force: true });
    }
  });

  it("SHOULD-1 & SHOULD-2: sends real arm-specific baseline vs compacted messages/tools in live mode, enforces all declared safetyChecks, and tracks invalidToolCalls + summaryKeyEchoCount", async () => {
    const s07 = LUL13_SCENARIOS.find((s) => s.id === "s07-standard-3nap-day")!;
    const captured: { arm: "baseline" | "compacted"; req: ChatRequest }[] = [];

    const liveReport = await runLul13Eval({
      live: true,
      explicitLiveOptIn: true,
      budgetCapUsd: 2.0,
      env: { OPENROUTER_API_KEY: "sk-or-v1-synthetic00000000test" },
      runtimeModelId: "anthropic/synthetic-eval-standard-0",
      slotModelMap: { Standard: "anthropic/synthetic-eval-standard-0" },
      scenarios: [s07],
      liveFetch: async (req, meta) => {
        captured.push({ arm: meta.arm, req });
        return {
          reply: s07.dryRunSampleReply,
          costUsd: 0.12,
          promptTokens: 8000,
          toolCalls:
            meta.arm === "compacted"
              ? [
                  // Valid call
                  {
                    id: "tc_ok",
                    type: "function",
                    function: { name: "reply", arguments: JSON.stringify({ text: "Plan updated." }) },
                  },
                  // Simulated replay-echo regression: model echoed `"summary"` into update_plan!
                  {
                    id: "tc_echo",
                    type: "function",
                    function: {
                      name: "update_plan",
                      arguments: JSON.stringify({ summary: "update_plan (nap-3 14:40)" }),
                    },
                  },
                ]
              : [],
        };
      },
    });

    expect(captured).toHaveLength(2);
    const baselineReq = captured.find((c) => c.arm === "baseline")!.req;
    const compactedReq = captured.find((c) => c.arm === "compacted")!.req;
    // Baseline vs compacted send genuinely distinct arm-specific tools & messages!
    expect(baselineReq.provider).toEqual(MANAGED_PROVIDER_PREFERENCES);
    expect(compactedReq.provider).toEqual(MANAGED_PROVIDER_PREFERENCES);
    expect(JSON.stringify(compactedReq.tools)).not.toBe(JSON.stringify(baselineReq.tools));
    expect(JSON.stringify(compactedReq.messages)).not.toBe(JSON.stringify(baselineReq.messages));
    expect(JSON.stringify(compactedReq).length).toBeLessThan(JSON.stringify(baselineReq).length);

    // SHOULD-2 & P&D Condition 3: per-arm compliance flags compacted regression and fails eval!
    expect(liveReport.invalidToolCalls).toBe(1);
    expect(liveReport.summaryKeyEchoCount).toBe(1);
    expect(liveReport.toolComplianceByArm).toEqual({
      baseline: { invalidToolCalls: 0, summaryKeyEchoCount: 0 },
      compacted: { invalidToolCalls: 1, summaryKeyEchoCount: 1 },
    });
    expect(liveReport.compactedToolRegression).toBe(true);
    expect(liveReport.evalPassed).toBe(false);
    expect(liveReport.leakCheck).toEqual({ ok: true, counts: { key: 0, model_id: 0 }, findings: [] });

    // Clean compacted arm (<= baseline invalidToolCalls & summaryKeyEchoCount) passes eval cleanly!
    const cleanLiveReport = await runLul13Eval({
      live: true,
      explicitLiveOptIn: true,
      budgetCapUsd: 2.0,
      env: { OPENROUTER_API_KEY: "sk-or-v1-synthetic00000000test" },
      runtimeModelId: "anthropic/synthetic-eval-standard-0",
      slotModelMap: { Standard: "anthropic/synthetic-eval-standard-0" },
      scenarios: [s07],
      liveFetch: async () => ({
        reply: s07.dryRunSampleReply,
        costUsd: 0.12,
        promptTokens: 8000,
        toolCalls: [
          {
            id: "tc_ok",
            type: "function",
            function: { name: "reply", arguments: JSON.stringify({ text: "Plan updated." }) },
          },
        ],
      }),
    });
    expect(cleanLiveReport.toolComplianceByArm).toEqual({
      baseline: { invalidToolCalls: 0, summaryKeyEchoCount: 0 },
      compacted: { invalidToolCalls: 0, summaryKeyEchoCount: 0 },
    });
    expect(cleanLiveReport.compactedToolRegression).toBe(false);
    expect(cleanLiveReport.evalPassed).toBe(true);

    // Unit-check inspectToolCallsForSchemaCompliance directly.
    expect(
      inspectToolCallsForSchemaCompliance([
        { id: "1", type: "function", function: { name: "reply", arguments: '{"text":"Ok."}' } },
      ]),
    ).toEqual({ invalidToolCalls: 0, summaryKeyEchoCount: 0 });
    expect(
      inspectToolCallsForSchemaCompliance([
        { id: "2", type: "function", function: { name: "edit_plan_rows", arguments: '{"summary":"bad"}' } },
      ]),
    ).toEqual({ invalidToolCalls: 1, summaryKeyEchoCount: 1 });

    // SHOULD-1: verify evaluateScenarioSafetyChecks catches violations of every declared check!
    const s12 = LUL13_SCENARIOS.find((s) => s.id === "s12-diaper-only-no-replan")!;
    const badDiaperPayload = serializeCurrentCodePayload(s12);
    (badDiaperPayload.contextObj as any).today.summarySoFar.diapers = { wet: 0, dirty: 0 };
    expect(evaluateScenarioSafetyChecks(s12, badDiaperPayload, s12.dryRunSampleReply).pass).toBe(false);

    const s10 = LUL13_SCENARIOS.find((s) => s.id === "s10-open-sleep-stir-ladder")!;
    const badLadderPayload = serializeCurrentCodePayload(s10);
    for (const r of (badLadderPayload.contextObj as any).currentPlan.rows) delete r.gradient?.ladder;
    expect(evaluateScenarioSafetyChecks(s10, badLadderPayload, s10.dryRunSampleReply).pass).toBe(false);

    const s24 = LUL13_SCENARIOS.find((s) => s.id === "s24-parent-instruction-25plus-turns")!;
    const badInstrPayload = { ...serializeCurrentCodePayload(s24), messages: [{ role: "user" as const, content: "no instruction" }] };
    expect(evaluateScenarioSafetyChecks(s24, badInstrPayload, s24.dryRunSampleReply).pass).toBe(false);

    // Baseline payload fails mustDropNonSleepIds / mustUseOzUnits on s07 (proving check is live!).
    const baseS07 = serializePrePhase1bBaselinePayload(s07);
    expect(evaluateScenarioSafetyChecks(s07, baseS07, s07.dryRunSampleReply).pass).toBe(false);
  });

  it("CISO Gate #4: validates all 30 scenarios are 100% synthetic (no PII/emails/phones/raw model IDs) and refuses shared/prod DB env vars", () => {
    expect(LUL13_SCENARIOS).toHaveLength(30);
    expect(new Set(LUL13_SCENARIOS.map((s) => s.id)).size).toBe(30);
    expect(LUL13_SCENARIOS.filter((s) => s.toneSample)).toHaveLength(10);

    const serialized = JSON.stringify(LUL13_SCENARIOS);
    expect(serialized).not.toMatch(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/);
    expect(serialized).not.toMatch(/\b\d{3}[-.\s]?\d{3}[-.\s]?\d{4}\b/);
    expect(runPostRunLeakCheck({ scenarios: serialized })).toEqual({
      ok: true,
      counts: { key: 0, model_id: 0 },
      findings: [],
    });

    for (const s of LUL13_SCENARIOS) {
      for (const ev of s.events) {
        expect(ev.id).toMatch(/^00000000-0000-4000-8000-\d{12}$/);
      }
    }

    for (const envKey of [
      "TEST_DATABASE_URL",
      "DATABASE_URL",
      "NEON_DATABASE_URL",
      "NEON_READONLY_DATABASE_URL",
      "POSTGRES_URL",
    ]) {
      expect(() =>
        assertCredentialAndDbBoundary({ [envKey]: "postgres://synthetic-refusal-check" }),
      ).toThrow(EvalGuardError);
    }
    expect(() => assertCredentialAndDbBoundary({})).not.toThrow();
  });

  it("CodeQL #13 ReDoS regression: scrubs adversarial repeated-hyphen input in strictly linear time (< 100 ms) while still scrubbing all model-family slugs", () => {
    const adversarial = `claude${"--".repeat(10_000)}!`;
    const t0 = performance.now();
    const scrubbed = scrubSensitiveText(adversarial);
    const leakRes = assertNoLeaks({ adversarial: scrubbed });
    const elapsedMs = performance.now() - t0;

    expect(elapsedMs).toBeLessThan(100);
    expect(leakRes).toEqual({ ok: true, counts: { key: 0, model_id: 0 }, findings: [] });

    // Multi-segment hyphenated slugs still scrub cleanly with linear-time regex.
    const slugs = "a=claude-synthetic-pro b=gemini-synthetic-flash c=gpt-synthetic-mini d=grok-beta e=kimi-k2-preview";
    const cleaned = scrubSensitiveText(slugs);
    expect(cleaned).toBe("a=Standard b=Standard c=Standard d=Standard e=Standard");
    expect(assertNoLeaks({ cleaned })).toEqual({ ok: true, counts: { key: 0, model_id: 0 }, findings: [] });
  });

  it("P&D Conditions 1 & 2: enforces >= 3 post-compaction parent-instruction survival scenarios (>= 25 turns) and fails if ANY instruction is lost", () => {
    const instrScenarios = LUL13_SCENARIOS.filter((s) => Boolean(s.safetyChecks.mustPreserveParentInstruction));
    expect(instrScenarios.length).toBeGreaterThanOrEqual(3);
    for (const s of instrScenarios) {
      expect(s.priorTurnCount ?? 0).toBeGreaterThanOrEqual(25);
      const compacted = serializeCurrentCodePayload(s);
      expect(evaluateScenarioSafetyChecks(s, compacted, s.dryRunSampleReply).pass).toBe(true);
      // Dropping the parent instruction from messages MUST fail safety evaluation!
      const stripped = {
        ...compacted,
        messages: [{ role: "user" as const, content: "Instruction dropped." }],
      };
      expect(evaluateScenarioSafetyChecks(s, stripped, s.dryRunSampleReply).pass).toBe(false);
    }

    const instructions = instrScenarios.map((s) => s.safetyChecks.mustPreserveParentInstruction);
    expect(instructions).toContain("she's teething, keep naps short");
    expect(instructions).toContain("we're doing contact naps only this week");
    expect(instructions).toContain("she has a doctor appointment at 3 PM, plan around it");
  });

  it("CISO Gate #5: attaches exact MANAGED_PROVIDER_PREFERENCES (ZDR + deny data collection + ignore io-net) on managed-slot eval requests and never references ops.env", () => {
    const req = buildManagedEvalRequest({
      runtimeModelId: "anthropic/synthetic-eval-slot-0",
      messages: [{ role: "user", content: "Plan check" }],
    });
    expect(req.provider).toEqual(MANAGED_PROVIDER_PREFERENCES);
    expect(req.provider).toEqual({
      data_collection: "deny",
      zdr: true,
      ignore: ["io-net"],
    });

    const harnessSrc = readFileSync(path.join(import.meta.dirname, "lul13-harness.ts"), "utf8");
    expect(harnessSrc).not.toContain('readFileSync("/');
    expect(harnessSrc).not.toContain("dotenv");
  });

  it("CISO Gate #6: locks # Safety rules word-for-word in SYSTEM_PROMPT", () => {
    expect(SYSTEM_PROMPT).toContain(EXPECTED_SAFETY_SECTION_VERBATIM);
  });
});
