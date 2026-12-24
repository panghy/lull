import { describe, expect, it } from "vitest";

import {
  applyCacheBreakpoints,
  buildTurnCacheBreakpointTargets,
  countCacheBreakpoints,
  EPHEMERAL_CACHE,
  EPHEMERAL_CACHE_1H,
  isAnthropic1hCacheEnabled,
  isAnthropicModel,
  MAX_CACHE_BREAKPOINTS,
  messageText,
  quantizeStablePrefixCount,
  selectCacheControl,
  STABLE_HISTORY_STRIDE,
  usesExplicitCacheBreakpoints,
  withCacheControl,
  type CacheBreakpointRole,
  type CacheBreakpointTarget,
} from "./cache";
import { MANAGED_PROVIDER_PREFERENCES, type CacheControl, type ChatMessage } from "./openrouter";

function extractBreakpoints(
  messages: readonly ChatMessage[],
): { index: number; role: ChatMessage["role"]; control: CacheControl }[] {
  const out: { index: number; role: ChatMessage["role"]; control: CacheControl }[] = [];
  for (let i = 0; i < messages.length; i += 1) {
    const msg = messages[i]!;
    if (!Array.isArray(msg.content)) continue;
    for (const part of msg.content) {
      if (part?.cache_control) {
        out.push({ index: i, role: msg.role, control: part.cache_control });
      }
    }
  }
  return out;
}

function assertMonotonicTtlOrder(messages: readonly ChatMessage[], label: string): void {
  const bps = extractBreakpoints(messages);
  expect(bps.length, `${label} <= MAX_CACHE_BREAKPOINTS`).toBeLessThanOrEqual(
    MAX_CACHE_BREAKPOINTS,
  );
  let seenShort = false;
  for (const bp of bps) {
    if (bp.control.ttl === "1h") {
      expect(seenShort, `${label}: 1h at index ${bp.index} appeared after 5m`).toBe(false);
    } else {
      seenShort = true;
    }
  }
}

describe("prompt cache breakpoints", () => {
  it("enables explicit cache breakpoints only for anthropic/ and google/ models", () => {
    expect(usesExplicitCacheBreakpoints("anthropic/test-model")).toBe(true);
    expect(usesExplicitCacheBreakpoints("Anthropic/test-model")).toBe(true);
    expect(usesExplicitCacheBreakpoints("google/test-model")).toBe(true);
    expect(usesExplicitCacheBreakpoints("Google/test-model")).toBe(true);
    expect(usesExplicitCacheBreakpoints("openai/test-model")).toBe(false);
    expect(usesExplicitCacheBreakpoints("deepseek/test-model")).toBe(false);
    expect(usesExplicitCacheBreakpoints("x-ai/test-model")).toBe(false);

    expect(isAnthropicModel("anthropic/test-model")).toBe(true);
    expect(isAnthropicModel("Anthropic/test-model")).toBe(true);
    expect(isAnthropicModel("google/test-model")).toBe(false);
    expect(isAnthropicModel("openai/test-model")).toBe(false);
  });

  it("converts non-empty system/user string messages into multipart text blocks and rejects assistant/tool roles", () => {
    const sys: ChatMessage = { role: "system", content: "Static instructions." };
    const marked = withCacheControl(sys);

    expect(marked).toEqual({
      role: "system",
      content: [{ type: "text", text: "Static instructions.", cache_control: EPHEMERAL_CACHE }],
    });
    // Original message is untouched.
    expect(sys.content).toBe("Static instructions.");
    expect(messageText(marked!.content)).toBe("Static instructions.");

    const marked1h = withCacheControl(sys, EPHEMERAL_CACHE_1H);
    expect(marked1h).toEqual({
      role: "system",
      content: [{ type: "text", text: "Static instructions.", cache_control: EPHEMERAL_CACHE_1H }],
    });

    // Never marks assistant or tool messages (some providers reject array content / cache_control there).
    expect(withCacheControl({ role: "assistant", content: "Hello." })).toBeNull();
    expect(withCacheControl({ role: "tool", tool_call_id: "c1", content: '{"ok":true}' })).toBeNull();
  });

  it("returns null for empty or null content and preserves existing text parts on user/system", () => {
    expect(withCacheControl({ role: "user", content: null })).toBeNull();
    expect(withCacheControl({ role: "user", content: "" })).toBeNull();

    const multi: ChatMessage = {
      role: "user",
      content: [
        { type: "text", text: "Part A" },
        { type: "text", text: "Part B" },
      ],
    };
    const marked = withCacheControl(multi);
    expect(marked).toEqual({
      role: "user",
      content: [
        { type: "text", text: "Part A" },
        { type: "text", text: "Part B", cache_control: EPHEMERAL_CACHE },
      ],
    });
    expect(messageText(marked!.content)).toBe("Part APart B");
  });

  it("walks back past assistant and tool messages to mark only the nearest system/user message", () => {
    const messages: ChatMessage[] = [
      { role: "system", content: "Static system" },
      { role: "system", content: "Baby naming" },
      { role: "user", content: "Parent (10:00): When is nap?" },
      {
        role: "assistant",
        content: null,
        tool_calls: [{ id: "c1", type: "function", function: { name: "reply", arguments: "{}" } }],
      },
      { role: "tool", tool_call_id: "c1", content: '{"sent":true}' },
      { role: "assistant", content: "Nap is at 10:30." },
      { role: "user", content: "Opening context" },
    ];

    // Target index 5 is assistant; walking back skips assistant (5), tool (4), assistant (3) and marks user (2).
    const out = applyCacheBreakpoints(messages, [1, 5], { model: "anthropic/test-model" });
    expect(countCacheBreakpoints(out)).toBe(2);
    expect(typeof out[0]!.content).toBe("string");
    expect(out[1]!.content).toEqual([
      { type: "text", text: "Baby naming", cache_control: EPHEMERAL_CACHE },
    ]);
    expect(out[2]!.content).toEqual([
      { type: "text", text: "Parent (10:00): When is nap?", cache_control: EPHEMERAL_CACHE },
    ]);
    expect(out[3]!.content).toBeNull();
    expect(typeof out[4]!.content).toBe("string");
    expect(typeof out[5]!.content).toBe("string");
    expect(typeof out[6]!.content).toBe("string");
  });

  it("leaves plain strings untouched for providers with automatic prefix caching (openai/, deepseek/)", () => {
    const messages: ChatMessage[] = [
      { role: "system", content: "Static system" },
      { role: "system", content: "Baby naming" },
      { role: "user", content: "History turn" },
      { role: "user", content: "Opening context" },
    ];

    for (const model of ["openai/test-model", "deepseek/test-model"]) {
      const out = applyCacheBreakpoints(messages, [0, 2], { model, billingMode: "byok" });
      expect(countCacheBreakpoints(out)).toBe(0);
      expect(out).toEqual(messages);
      for (const msg of out) expect(typeof msg.content).toBe("string");
    }

    // Google Gemini and Anthropic do receive explicit markers.
    for (const model of ["anthropic/test-model", "google/test-model"]) {
      const out = applyCacheBreakpoints(messages, [0, 2], { model });
      expect(countCacheBreakpoints(out)).toBe(2);
    }
  });

  it("strictly enforces the provider max breakpoint limit (4), keeping the first system target + newest history targets", () => {
    const messages: ChatMessage[] = [
      { role: "system", content: "Static" },
      { role: "system", content: "Naming" },
      { role: "user", content: "M1" },
      { role: "user", content: "M2" },
      { role: "user", content: "M3" },
      { role: "user", content: "M4" },
      { role: "user", content: "M5" },
      { role: "user", content: "Dynamic" },
    ];

    const out = applyCacheBreakpoints(messages, [1, 2, 3, 4, 5, 6], {
      model: "anthropic/test-model",
    });
    expect(MAX_CACHE_BREAKPOINTS).toBe(4);
    expect(countCacheBreakpoints(out)).toBe(4);
    // Target 1 (system naming) is kept, plus the 3 newest history targets (4, 5, 6).
    expect(typeof out[0]!.content).toBe("string");
    expect(Array.isArray(out[1]!.content)).toBe(true);
    expect(typeof out[2]!.content).toBe("string");
    expect(typeof out[3]!.content).toBe("string");
    expect(Array.isArray(out[4]!.content)).toBe(true);
    expect(Array.isArray(out[5]!.content)).toBe(true);
    expect(Array.isArray(out[6]!.content)).toBe(true);
    expect(typeof out[7]!.content).toBe("string");
  });

  it("LUL-167: selects cache_control TTL across every (provider x billingMode x role) combination and independent rollback env flags", () => {
    const roles: readonly CacheBreakpointRole[] = ["bp0", "bp2", "bp3"];
    const defaultEnv = {};

    // BYOK anthropic/*: BP0=1h, BP2=1h, BP3=5m (no ttl field)
    expect(
      selectCacheControl({
        model: "anthropic/test-model",
        billingMode: "byok",
        role: "bp0",
        env: defaultEnv,
      }),
    ).toEqual({ type: "ephemeral", ttl: "1h" });
    expect(
      selectCacheControl({
        model: "Anthropic/test-model",
        billingMode: "byok",
        role: "bp2",
        env: defaultEnv,
      }),
    ).toEqual({ type: "ephemeral", ttl: "1h" });
    const byokBp3 = selectCacheControl({
      model: "anthropic/test-model",
      billingMode: "byok",
      role: "bp3",
      env: defaultEnv,
    });
    expect(byokBp3).toEqual({ type: "ephemeral" });
    expect("ttl" in byokBp3!).toBe(false);

    // Managed anthropic/*: BP0=1h, BP2=5m, BP3=5m
    expect(
      selectCacheControl({
        model: "anthropic/test-model",
        billingMode: "managed",
        role: "bp0",
        env: defaultEnv,
      }),
    ).toEqual({ type: "ephemeral", ttl: "1h" });
    for (const role of ["bp2", "bp3"] as const) {
      const managedCtrl = selectCacheControl({
        model: "anthropic/test-model",
        billingMode: "managed",
        role,
        env: defaultEnv,
      });
      expect(managedCtrl, `managed ${role}`).toEqual({ type: "ephemeral" });
      expect("ttl" in managedCtrl!, `managed ${role} omits ttl`).toBe(false);
    }

    // Missing billingMode fails safe to 5m ephemeral on anthropic/* (never 1h without explicit bucket).
    for (const role of roles) {
      const fallbackCtrl = selectCacheControl({
        model: "anthropic/test-model",
        role,
        env: defaultEnv,
      });
      expect(fallbackCtrl, `no billingMode ${role}`).toEqual({ type: "ephemeral" });
      expect("ttl" in fallbackCtrl!).toBe(false);
    }

    // google/*: ALWAYS { type: "ephemeral" } with NO ttl field across every billingMode & role.
    for (const billingMode of ["byok", "managed", undefined] as const) {
      for (const role of roles) {
        const googleCtrl = selectCacheControl({
          model: "google/test-model",
          billingMode,
          role,
          env: defaultEnv,
        });
        expect(googleCtrl, `google ${billingMode} ${role}`).toEqual({ type: "ephemeral" });
        expect("ttl" in googleCtrl!, `google ${billingMode} ${role} never emits ttl`).toBe(false);
      }
    }

    // Other providers (openai/*, deepseek/*): NEVER emit cache_control.
    for (const model of ["openai/test-model", "deepseek/test-model"]) {
      for (const billingMode of ["byok", "managed", undefined] as const) {
        for (const role of roles) {
          expect(
            selectCacheControl({ model, billingMode, role, env: defaultEnv }),
            `${model} ${billingMode} ${role}`,
          ).toBeNull();
        }
      }
    }

    // Independent rollback: LULL_ANTHROPIC_1H_CACHE_BYOK=0 rolls back BYOK only; Managed stays 1h on BP0.
    const byokDisabledEnv = { LULL_ANTHROPIC_1H_CACHE_BYOK: "0" };
    expect(isAnthropic1hCacheEnabled("byok", byokDisabledEnv)).toBe(false);
    expect(isAnthropic1hCacheEnabled("managed", byokDisabledEnv)).toBe(true);
    for (const role of roles) {
      const ctrl = selectCacheControl({
        model: "anthropic/test-model",
        billingMode: "byok",
        role,
        env: byokDisabledEnv,
      });
      expect(ctrl, `byok disabled ${role}`).toEqual({ type: "ephemeral" });
      expect("ttl" in ctrl!).toBe(false);
    }
    expect(
      selectCacheControl({
        model: "anthropic/test-model",
        billingMode: "managed",
        role: "bp0",
        env: byokDisabledEnv,
      }),
    ).toEqual({ type: "ephemeral", ttl: "1h" });

    // Independent rollback: LULL_ANTHROPIC_1H_CACHE_MANAGED=0 rolls back Managed only; BYOK stays 1h on BP0 & BP2.
    const managedDisabledEnv = { LULL_ANTHROPIC_1H_CACHE_MANAGED: "0" };
    expect(isAnthropic1hCacheEnabled("byok", managedDisabledEnv)).toBe(true);
    expect(isAnthropic1hCacheEnabled("managed", managedDisabledEnv)).toBe(false);
    for (const role of roles) {
      const ctrl = selectCacheControl({
        model: "anthropic/test-model",
        billingMode: "managed",
        role,
        env: managedDisabledEnv,
      });
      expect(ctrl, `managed disabled ${role}`).toEqual({ type: "ephemeral" });
      expect("ttl" in ctrl!).toBe(false);
    }
    expect(
      selectCacheControl({
        model: "anthropic/test-model",
        billingMode: "byok",
        role: "bp0",
        env: managedDisabledEnv,
      }),
    ).toEqual({ type: "ephemeral", ttl: "1h" });
    expect(
      selectCacheControl({
        model: "anthropic/test-model",
        billingMode: "byok",
        role: "bp2",
        env: managedDisabledEnv,
      }),
    ).toEqual({ type: "ephemeral", ttl: "1h" });

    // Both disabled ("false" / "0") rolls back both cleanly.
    const bothDisabledEnv = {
      LULL_ANTHROPIC_1H_CACHE_BYOK: "false",
      LULL_ANTHROPIC_1H_CACHE_MANAGED: " 0 ",
    };
    expect(isAnthropic1hCacheEnabled("byok", bothDisabledEnv)).toBe(false);
    expect(isAnthropic1hCacheEnabled("managed", bothDisabledEnv)).toBe(false);
    expect(
      selectCacheControl({
        model: "anthropic/test-model",
        billingMode: "byok",
        role: "bp0",
        env: bothDisabledEnv,
      }),
    ).toEqual({ type: "ephemeral" });
    expect(
      selectCacheControl({
        model: "anthropic/test-model",
        billingMode: "managed",
        role: "bp0",
        env: bothDisabledEnv,
      }),
    ).toEqual({ type: "ephemeral" });
  });

  it("LUL-167: places 3-breakpoint shape [BP0, BP2, BP3] (dropping redundant BP1 on messages[1]) with monotonic TTLs", () => {
    const messages: ChatMessage[] = [
      { role: "system", content: "Invariant system prompt" },
      { role: "system", content: "Per-baby naming prompt" },
      { role: "user", content: "Parent (13:00): Explain bedtime." },
      { role: "assistant", content: "Bedtime is around 7:30." },
      { role: "user", content: "[13:30] Logged bottle.\nLull then: update_plan ()" },
      { role: "user", content: "[14:00] Logged diaper wet." },
      { role: "assistant", content: "Plan stays the same." },
      { role: "user", content: "Dynamic opening" },
    ];

    // 5 history messages (indices 2..6), stablePrefixCount = 3 (indices 2..4; < 5 falls back to 3).
    const targets = buildTurnCacheBreakpointTargets({
      hasSummary: false,
      historyLength: 5,
      stablePrefixCount: 3,
    });
    expect(targets).toEqual([
      { index: 0, role: "bp0" },
      { index: 4, role: "bp2" },
      { index: 6, role: "bp3" },
    ]);

    // BYOK anthropic/*: [BP0=1h, BP2=1h, BP3=5m], messages[1] plain string!
    const byokAnthropic = applyCacheBreakpoints(messages, targets, {
      model: "anthropic/test-model",
      billingMode: "byok",
      env: {},
    });
    expect(countCacheBreakpoints(byokAnthropic)).toBe(3);
    expect(countCacheBreakpoints(byokAnthropic)).toBeLessThanOrEqual(MAX_CACHE_BREAKPOINTS);
    assertMonotonicTtlOrder(byokAnthropic, "byok anthropic");
    expect(byokAnthropic[0]!.content).toEqual([
      { type: "text", text: "Invariant system prompt", cache_control: EPHEMERAL_CACHE_1H },
    ]);
    expect(typeof byokAnthropic[1]!.content).toBe("string");
    expect(byokAnthropic[4]!.content).toEqual([
      {
        type: "text",
        text: "[13:30] Logged bottle.\nLull then: update_plan ()",
        cache_control: EPHEMERAL_CACHE_1H,
      },
    ]);
    // Target 6 is assistant -> walks back to user at index 5 with 5m TTL.
    expect(byokAnthropic[5]!.content).toEqual([
      { type: "text", text: "[14:00] Logged diaper wet.", cache_control: EPHEMERAL_CACHE },
    ]);
    expect(typeof byokAnthropic[6]!.content).toBe("string");
    expect(typeof byokAnthropic[7]!.content).toBe("string");

    // Managed anthropic/*: [BP0=1h, BP2=5m, BP3=5m], messages[1] plain string!
    const managedAnthropic = applyCacheBreakpoints(messages, targets, {
      model: "anthropic/test-model",
      billingMode: "managed",
      env: {},
    });
    expect(countCacheBreakpoints(managedAnthropic)).toBe(3);
    assertMonotonicTtlOrder(managedAnthropic, "managed anthropic");
    expect(extractBreakpoints(managedAnthropic)).toEqual([
      { index: 0, role: "system", control: EPHEMERAL_CACHE_1H },
      { index: 4, role: "user", control: EPHEMERAL_CACHE },
      { index: 5, role: "user", control: EPHEMERAL_CACHE },
    ]);
    expect(typeof managedAnthropic[1]!.content).toBe("string");

    // google/*: [BP0=5m, BP2=5m, BP3=5m], NEVER emits ttl field!
    for (const billingMode of ["byok", "managed"] as const) {
      const googleOut = applyCacheBreakpoints(messages, targets, {
        model: "google/test-model",
        billingMode,
        env: {},
      });
      expect(countCacheBreakpoints(googleOut)).toBe(3);
      assertMonotonicTtlOrder(googleOut, `google ${billingMode}`);
      for (const bp of extractBreakpoints(googleOut)) {
        expect(bp.control).toEqual({ type: "ephemeral" });
        expect("ttl" in bp.control).toBe(false);
      }
      expect(typeof googleOut[1]!.content).toBe("string");
    }

    // Automatic providers: 0 markers, plain strings untouched.
    for (const model of ["openai/test-model", "deepseek/test-model"]) {
      const out = applyCacheBreakpoints(messages, targets, { model, billingMode: "byok", env: {} });
      expect(countCacheBreakpoints(out), model).toBe(0);
      expect(out).toEqual(messages);
    }
  });

  it("LUL-167: strictly enforces monotonic TTL order (never 5m before 1h) even if targets have inverted roles", () => {
    const messages: ChatMessage[] = [
      { role: "system", content: "Static" },
      { role: "system", content: "Naming" },
      { role: "user", content: "H1" },
      { role: "user", content: "H2" },
      { role: "user", content: "Dynamic" },
    ];
    const invertedTargets: CacheBreakpointTarget[] = [
      { index: 0, role: "bp3" }, // resolves to 5m
      { index: 2, role: "bp2" }, // would resolve to 1h on BYOK -> must clamp to 5m!
      { index: 3, role: "bp3" }, // 5m
    ];

    const out = applyCacheBreakpoints(messages, invertedTargets, {
      model: "anthropic/test-model",
      billingMode: "byok",
      env: {},
    });
    assertMonotonicTtlOrder(out, "inverted roles");
    expect(extractBreakpoints(out)).toEqual([
      { index: 0, role: "system", control: EPHEMERAL_CACHE },
      { index: 2, role: "user", control: EPHEMERAL_CACHE },
      { index: 3, role: "user", control: EPHEMERAL_CACHE },
    ]);
  });

  it("LUL-167: quantizes BP2 on a 5-turn stride (pinned across turns 5..9, steps cleanly at 10, falls back when < 5, safe walkback)", () => {
    expect(STABLE_HISTORY_STRIDE).toBe(5);

    // Non-positive and < 5 fallback
    expect(quantizeStablePrefixCount(-3)).toBe(0);
    expect(quantizeStablePrefixCount(0)).toBe(0);
    expect(quantizeStablePrefixCount(1)).toBe(1);
    expect(quantizeStablePrefixCount(2)).toBe(2);
    expect(quantizeStablePrefixCount(3)).toBe(3);
    expect(quantizeStablePrefixCount(4)).toBe(4);

    // Pinned across 5..9
    for (const n of [5, 6, 7, 8, 9]) {
      expect(quantizeStablePrefixCount(n), `stablePrefixCount=${n}`).toBe(5);
    }
    // Steps cleanly at 10..14 -> 10, 15 -> 15
    for (const n of [10, 11, 12, 13, 14]) {
      expect(quantizeStablePrefixCount(n), `stablePrefixCount=${n}`).toBe(10);
    }
    expect(quantizeStablePrefixCount(15)).toBe(15);

    // Simulate append-only turns where stablePrefixCount grows from 5 through 10:
    // messages[0..bp2] (INCLUDING BP2's cache_control marker!) must remain 100% byte-identical across 5..9
    // and step cleanly to index 11 (= historyStart(2) + 10 - 1) at 10.
    const buildHistory = (stableCount: number): ChatMessage[] => {
      const msgs: ChatMessage[] = [
        { role: "system", content: "Invariant system prompt" },
        { role: "system", content: "Per-baby naming prompt" },
      ];
      for (let i = 1; i <= stableCount; i += 1) {
        msgs.push({ role: "user", content: `[10:${String(i).padStart(2, "0")}] Record ${i}` });
      }
      // Rolling tail turn (user + assistant) + dynamic opening
      msgs.push(
        { role: "user", content: `[11:${String(stableCount).padStart(2, "0")}] Tail user` },
        { role: "assistant", content: "Tail reply" },
        { role: "user", content: "Dynamic opening" },
      );
      return msgs;
    };

    const runTurn = (stableCount: number) => {
      const raw = buildHistory(stableCount);
      const targets = buildTurnCacheBreakpointTargets({
        hasSummary: false,
        historyLength: stableCount + 2,
        stablePrefixCount: stableCount,
      });
      return applyCacheBreakpoints(raw, targets, {
        model: "anthropic/test-model",
        billingMode: "byok",
        env: {},
      });
    };

    const turn5 = runTurn(5);
    const bpTurn5 = extractBreakpoints(turn5);
    expect(bpTurn5.map((b) => b.index)).toEqual([0, 6, 7]);
    const bp2Index5 = bpTurn5[1]!.index;

    for (const n of [6, 7, 8, 9]) {
      const turnN = runTurn(n);
      const bpN = extractBreakpoints(turnN);
      expect(bpN, `turn ${n} has 3 breakpoints`).toHaveLength(3);
      expect(bpN[0]!.index, `turn ${n} BP0`).toBe(0);
      expect(bpN[1]!.index, `turn ${n} BP2 pinned`).toBe(bp2Index5);
      expect(bpN[2]!.index, `turn ${n} BP3`).toBe(2 + n);
      assertMonotonicTtlOrder(turnN, `turn ${n}`);
      // Entire prefix through BP2 (inclusive of BP2's cache_control marker!) is 100% byte-identical!
      expect(JSON.stringify(turnN.slice(0, bp2Index5 + 1)), `turn ${n} prefix bytes`).toBe(
        JSON.stringify(turn5.slice(0, bp2Index5 + 1)),
      );
    }

    // Turn 10 steps BP2 cleanly from index 6 to index 11 (= 2 + 10 - 1).
    const turn10 = runTurn(10);
    const bp10 = extractBreakpoints(turn10);
    expect(bp10.map((b) => b.index)).toEqual([0, 11, 12]);
    assertMonotonicTtlOrder(turn10, "turn 10");

    // Safe walkback over assistant/tool messages at quantized BP2 without colliding with BP0:
    // index 2 = user (record 1), index 3 = user (pinned parent), 4 = assistant tool_call, 5 = tool, 6 = assistant reply.
    // stablePrefixCount = 6 -> quantizes to 5 -> target index 6 (assistant) -> walks back to index 3 (user)!
    const withPinnedParent: ChatMessage[] = [
      { role: "system", content: "Invariant system prompt" },
      { role: "system", content: "Per-baby naming prompt" },
      { role: "user", content: "[09:00] Record 1" },
      { role: "user", content: "Parent (09:30): Question?" },
      {
        role: "assistant",
        content: null,
        tool_calls: [{ id: "c1", type: "function", function: { name: "get_profile", arguments: "{}" } }],
      },
      { role: "tool", tool_call_id: "c1", content: '{"ok":true}' },
      { role: "assistant", content: "Answer." },
      { role: "user", content: "[10:00] Record 2" },
      { role: "user", content: "[10:30] Tail user" },
      { role: "assistant", content: "Tail reply" },
      { role: "user", content: "Dynamic opening" },
    ];
    const walkbackTargets = buildTurnCacheBreakpointTargets({
      hasSummary: false,
      historyLength: 8,
      stablePrefixCount: 6,
    });
    expect(walkbackTargets).toEqual([
      { index: 0, role: "bp0" },
      { index: 6, role: "bp2" },
      { index: 9, role: "bp3" },
    ]);
    const walked = applyCacheBreakpoints(withPinnedParent, walkbackTargets, {
      model: "anthropic/test-model",
      billingMode: "byok",
      env: {},
    });
    expect(extractBreakpoints(walked)).toEqual([
      { index: 0, role: "system", control: EPHEMERAL_CACHE_1H },
      { index: 3, role: "user", control: EPHEMERAL_CACHE_1H },
      { index: 8, role: "user", control: EPHEMERAL_CACHE },
    ]);
    expect(typeof walked[1]!.content).toBe("string");
  });

  it("LUL-167: preserves prompt text bytes, message order, tool metadata, and MANAGED_PROVIDER_PREFERENCES byte-identically", () => {
    const raw: ChatMessage[] = [
      { role: "system", content: "Static prompt with unicode — 100 ml / 3.4 oz." },
      { role: "system", content: 'Baby: {"name":"Milo","pronoun":"he"}' },
      { role: "user", content: "Parent (09:00): When is nap?" },
      {
        role: "assistant",
        content: null,
        tool_calls: [{ id: "tc_1", type: "function", function: { name: "reply", arguments: '{"text":"10:30"}' } }],
      },
      { role: "tool", tool_call_id: "tc_1", content: '{"sent":true}' },
      { role: "user", content: "[09:30] Record 1" },
      { role: "user", content: "[10:00] Tail user" },
      { role: "user", content: "Dynamic opening" },
    ];

    const targets = buildTurnCacheBreakpointTargets({
      hasSummary: false,
      historyLength: 5,
      stablePrefixCount: 4,
    });

    const stripCache = (msgs: readonly ChatMessage[]) =>
      msgs.map((m) => ({
        ...m,
        content: Array.isArray(m.content) ? messageText(m.content) : m.content,
      }));

    for (const [model, billingMode] of [
      ["anthropic/test-model", "byok"],
      ["anthropic/test-model", "managed"],
      ["google/test-model", "byok"],
      ["google/test-model", "managed"],
      ["openai/test-model", "byok"],
    ] as const) {
      const marked = applyCacheBreakpoints(raw, targets, { model, billingMode, env: {} });
      expect(JSON.stringify(stripCache(marked)), `${model} ${billingMode}`).toBe(
        JSON.stringify(raw),
      );
    }

    // Provider routing preferences remain byte-identical and frozen.
    expect(MANAGED_PROVIDER_PREFERENCES).toEqual({
      data_collection: "deny",
      zdr: true,
      ignore: ["io-net"],
    });
    expect(Object.isFrozen(MANAGED_PROVIDER_PREFERENCES)).toBe(true);
    expect(Object.isFrozen(MANAGED_PROVIDER_PREFERENCES.ignore)).toBe(true);
  });
});
