/**
 * LUL-13 (Phase 1b) Planner Prompt Compaction & Context Efficiency test suite:
 * - Item 1: Drop plan-tool payloads from `FULL_TURNS` replay (keep concise metadata, never drop parent instructions).
 * - Item 2: Reduce `VERBATIM_TURNS` from 40 to 20 with parent-instruction survival 25+ turns back past compaction.
 * - Item 3: Slim wire tool schemas (100% valid JSON Schema + strict Zod validation + PAYLOAD_SCHEMAS enums + anyOf pattern stripping).
 * - Item 4: Drop non-sleep event IDs on plan turns (keep full event IDs on chat turns; keep full gradient ladder for open/stirring sleep; no own undefined ladder key).
 * - Item 5: Deduplicate `*Oz` fields while preserving exact oz numbers for oz families (LUL-34 R1).
 * - Must-Keep Invariants: verbatim `# Safety`, wet/dirty diaper exact counts + timestamps, LUL-137/114/121/46/99,
 *   tenant-free byte-identical static BP0, MANAGED_PROVIDER_PREFERENCES/ZDR/billing/rate-limits.
 * - Offline Fixture Token-Count Benchmark ($0.00): asserts >= 25% drop in Plan Step 1 median input tokens!
 */
import { randomUUID } from "node:crypto";

import { describe, expect, it } from "vitest";

import {
  COMPACT_SLACK_TURNS,
  FULL_TURNS,
  historyMessagesWithBoundary,
  MAX_UNCOMPACTED_TURNS,
  VERBATIM_TURNS,
  type ChatRow,
} from "@/lib/chat/store";
import { event as eventTable, llmCall, plannerState } from "@/lib/db/schema";
import { EPHEMERAL_CACHE_1H, messageText } from "@/lib/llm/cache";
import { MANAGED_PROVIDER_PREFERENCES } from "@/lib/llm/openrouter";
import { rowsForModel } from "@/lib/planner/context";
import { NEWBORN_FEEDS_RULE } from "@/lib/planner/newborn-feeds";
import { COMPACT_PROMPT, SYSTEM_PROMPT, systemPrompt } from "@/lib/planner/prompt";
import { dailySummary } from "@/lib/planner/summaries";
import { computePlanTotals } from "@/lib/planner/totals";
import type { PlanRow } from "@/lib/planner/types";
import { toolDefinitions, toolsForTurn } from "@/lib/tools/registry";
import {
  DECISION_CHOICES,
  FULL_MANIFEST,
  GRADIENT_POINTS,
  jsonSchemaOf,
  TOOL_ARGS,
  TOOL_DESCRIPTIONS,
  TOOL_NAMES,
} from "@/lib/tools/schemas";

import { request, setupApi, TEST_MANAGED_CONFIG } from "../../test/harness";
import { calls, say, tool } from "../../test/openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../../test/planner-helpers";
import {
  EXPECTED_SAFETY_SECTION_VERBATIM,
  median,
  serializeCurrentCodePayload,
  serializePrePhase1bBaselinePayload,
} from "../../test/eval/lul13-harness";
import { LUL13_SCENARIOS } from "../../test/eval/lul13-scenarios";

const chat = (token: string, text: string) =>
  request("POST", "/api/chat", { token, body: { text } });

let seqCounter = 0;
function chatRow(
  kind: ChatRow["kind"],
  content: Record<string, unknown>,
  atIso = "2026-12-08T15:00:00Z",
): ChatRow {
  seqCounter += 1;
  return {
    id: `lul13-m-${seqCounter}`,
    babyId: "00000000-0000-4000-8000-00000000b001",
    memberId: null,
    kind,
    visible: kind === "parent" || kind === "model_text",
    content,
    createdAt: new Date(atIso),
    seq: seqCounter,
  };
}

const toolCallObj = (id: string, name: string, args: unknown) => ({
  id,
  type: "function" as const,
  function: { name, arguments: JSON.stringify(args) },
});

const SAMPLE_LADDER = [
  {
    fromMin: 0,
    toMin: 45,
    effort: "real" as const,
    steps: ["Pause 2 minutes", "Offer pacifier", "Hand on chest", "Gentle shush"],
    limitMin: 12,
    then: "If still awake after 12 min, end nap and move next nap earlier.",
  },
  {
    fromMin: 45,
    toMin: 75,
    effort: "light" as const,
    steps: ["Brief pause", "Quiet shush from doorway"],
    limitMin: 5,
    then: "If still awake, get up and count it as a solid nap.",
  },
];

describe("LUL-13 Phase 1b: Item 1 — Drop plan-tool payloads from FULL_TURNS replay", () => {
  it("drops verbose update_plan, edit_plan_rows, and set_sleep_gradient payloads and totals from FULL_TURNS replay while keeping concise metadata, non-plan tools, errors, and parent instructions", () => {
    const bigPlanArgs = {
      rows: [
        {
          id: "nap-2",
          kind: "nap",
          earliest: "2026-12-08T18:30:00Z",
          likely: "2026-12-08T18:45:00Z",
          latest: "2026-12-08T19:00:00Z",
          durationMin: 60,
          why: "Detailed afternoon nap explanation that must not bloat replay.",
        },
        {
          id: "bedtime",
          kind: "bedtime",
          earliest: "2026-12-09T00:00:00Z",
          likely: "2026-12-09T00:15:00Z",
          latest: "2026-12-09T00:30:00Z",
          durationMin: 660,
          why: "Detailed bedtime explanation that must not bloat replay.",
        },
      ],
      statusLine: "Nap 2 at 1:45 PM, bedtime at 7:15 PM.",
    };
    const bigGradientArgs = {
      rowId: "nap-2",
      cueFrom: "2026-12-08T18:20:00Z",
      idealDown: "2026-12-08T18:45:00Z",
      mustDownBy: "2026-12-08T19:00:00Z",
      ladder: SAMPLE_LADDER,
    };
    const bigTotalsResult = {
      saved: true,
      rows: ["nap-2", "bedtime"],
      totals: {
        calendarDay: { date: "2026-12-08", sleep: { totalMin: { logged: 540, planned: 180, projected: 720 } } },
        dayAndNight: { totalSleepMin: { logged: 120, planned: 720, projected: 840 } },
        wakeWindows: { stretches: [{ beforeRowId: "nap-2", minutes: 115 }], exceedsAgeMaxByMin: 0 },
        feedGaps: { gaps: [], underMinByMin: 0 },
      },
      note: "Verbose feedback note repeated in tool_result.",
    };

    const rows: ChatRow[] = [
      // Pinned parent turn with BOTH a parent instruction + log_event + plan tool calls.
      chatRow("parent", { text: "Please keep bedtime at 7:15 PM and log her 120 ml bottle." }, "2026-12-08T17:00:00Z"),
      chatRow("tool_call", {
        message: {
          role: "assistant",
          content: null,
          tool_calls: [
            toolCallObj("c_log", "log_event", {
              type: "feed_bottle",
              startAt: "2026-12-08T16:55:00Z",
              payload: { milk: "formula", takenMl: 120 },
            }),
            toolCallObj("c_plan", "update_plan", bigPlanArgs),
            toolCallObj("c_grad", "set_sleep_gradient", bigGradientArgs),
          ],
        },
      }),
      chatRow("tool_result", { toolCallId: "c_log", name: "log_event", content: '{"logged":true,"eventId":"e1"}' }),
      chatRow("tool_result", { toolCallId: "c_plan", name: "update_plan", content: JSON.stringify(bigTotalsResult) }),
      chatRow("tool_result", { toolCallId: "c_grad", name: "set_sleep_gradient", content: JSON.stringify({ saved: true, totals: bigTotalsResult.totals }) }),
      chatRow("model_text", { text: "Logged her bottle and kept bedtime at 7:15 PM." }),
      // Newest FULL_TURNS=1 trigger turn with edit_plan_rows + failed check error.
      chatRow("trigger", { text: "Cue at 13:20: yawning." }, "2026-12-08T18:20:00Z"),
      chatRow("tool_call", {
        message: {
          role: "assistant",
          content: null,
          tool_calls: [
            toolCallObj("c_edit", "edit_plan_rows", {
              edits: [{ rowId: "nap-2", likely: "2026-12-08T18:35:00Z", why: "Moved up for sleepy cues." }],
              statusLine: "Nap 2 moved up to 1:35 PM.",
            }),
            toolCallObj("c_bad", "edit_plan_rows", { edits: [] }),
          ],
        },
      }),
      chatRow("tool_result", {
        toolCallId: "c_edit",
        name: "edit_plan_rows",
        content: JSON.stringify({ saved: true, rows: ["nap-2", "bedtime"], changed: ["nap-2"], removed: [], totals: bigTotalsResult.totals }),
      }),
      chatRow("tool_result", {
        toolCallId: "c_bad",
        name: "edit_plan_rows",
        content: '{"error":"edits: too small","repair":"Fix"}',
      }),
    ];

    const { messages, stablePrefixCount } = historyMessagesWithBoundary(rows, "America/New_York");
    const serialized = JSON.stringify(messages);

    expect(FULL_TURNS).toBe(1);
    // Parent instruction and non-plan tool call (`log_event`) stay 100% verbatim.
    expect(serialized).toContain("Please keep bedtime at 7:15 PM and log her 120 ml bottle.");
    const firstAssistant = messages.find((m) => m.role === "assistant" && m.tool_calls);
    const logCall = firstAssistant?.tool_calls?.find((tc) => tc.id === "c_log");
    expect(JSON.parse(logCall!.function.arguments)).toEqual({
      type: "feed_bottle",
      startAt: "2026-12-08T16:55:00Z",
      payload: { milk: "formula", takenMl: 120 },
    });
    const logResult = messages.find((m) => m.role === "tool" && m.tool_call_id === "c_log");
    expect(logResult?.content).toBe('{"logged":true,"eventId":"e1"}');

    // Verbose plan-tool payloads (rows[].why, gradient.ladder steps, totals blobs) are DROPPED!
    expect(serialized).not.toContain("Detailed afternoon nap explanation");
    expect(serialized).not.toContain("Detailed bedtime explanation");
    expect(serialized).not.toContain("Pause 2 minutes");
    expect(serialized).not.toContain("calendarDay");
    expect(serialized).not.toContain("dayAndNight");
    expect(serialized).not.toContain("Moved up for sleepy cues.");

    // Concise metadata & tool_call_id pairing preserved cleanly, and error results stay intact!
    expect(serialized).toContain("update_plan (nap-2 13:45, bedtime 19:15)");
    expect(serialized).toContain("set_sleep_gradient nap-2");
    expect(serialized).toContain("edit_plan_rows (nap-2 13:35)");
    const badResult = messages.find((m) => m.role === "tool" && m.tool_call_id === "c_bad");
    expect(badResult?.content).toBe('{"error":"edits: too small","repair":"Fix"}');

    // Every assistant tool_call still has its matching tool result and stablePrefixCount is intact.
    expect(stablePrefixCount).toBe(6);
    const toolResultIds = messages.filter((m) => m.role === "tool").map((m) => m.tool_call_id);
    expect(toolResultIds).toEqual(["c_log", "c_plan", "c_grad", "c_edit", "c_bad"]);
  });
});

describe("LUL-13 Phase 1b: Item 2 — VERBATIM_TURNS 40 -> 20 & parent-instruction survival past 25+ turns", () => {
  const ctx = setupApi();

  it("reduces VERBATIM_TURNS to 20 and MAX_UNCOMPACTED_TURNS to 40", () => {
    expect(VERBATIM_TURNS).toBe(20);
    expect(COMPACT_SLACK_TURNS).toBe(10);
    expect(MAX_UNCOMPACTED_TURNS).toBe(40);
  });

  it("guarantees a parent instruction given 25+ turns back (\"she's teething, keep naps short\") survives compaction past VERBATIM_TURNS = 20 and across a second compaction cycle", async () => {
    ctx.useDeps({
      managedConfig: {
        ...TEST_MANAGED_CONFIG,
        thresholds: { ...TEST_MANAGED_CONFIG.thresholds, chatBurstHourlyCap: 200, chatBurstDailyCap: 200 },
      },
    });
    const session = await ctx.signInReady({ sub: "lul13-parent-instruction-25plus", name: "Ellie", pronoun: "she" });
    ctx.setNow(utc("08:00"));

    const instruction = "she's teething, keep naps short";

    ctx.openrouter.respond = (call) => {
      const sys = messageText(call.body.messages[0]!.content);
      if (sys.startsWith("Summarize the older part")) {
        const userText = messageText(call.body.messages[1]!.content);
        expect(userText).toContain(instruction);
        return say(`Parent note: ${instruction}. Routine otherwise normal.`);
      }
      return say("Noted.\nSuggest: When is the next nap?");
    };

    // Turn 1: parent states the standing instruction.
    await ctx.advance(60_000);
    expect((await chat(session.token, instruction)).status).toBe(200);

    // Turns 2..26 (25 turns after turn 1, still below compaction threshold 30):
    for (let i = 2; i <= 26; i += 1) {
      await ctx.advance(60_000);
      expect((await chat(session.token, `status check ${i}`)).status).toBe(200);
    }
    const callAtTurn26 = ctx.openrouter.chats.at(-1)!;
    expect(JSON.stringify(callAtTurn26.body.messages)).toContain(instruction);

    // Turns 27..31 (past VERBATIM_TURNS + COMPACT_SLACK_TURNS = 30): triggers compaction!
    for (let i = 27; i <= VERBATIM_TURNS + COMPACT_SLACK_TURNS + 1; i += 1) {
      await ctx.advance(60_000);
      expect((await chat(session.token, `status check ${i}`)).status).toBe(200);
    }
    await ctx.runDeferred();

    const compactCalls1 = ctx.openrouter.chats.filter((c) =>
      messageText(c.body.messages[0]!.content).startsWith("Summarize the older part"),
    );
    expect(compactCalls1).toHaveLength(1);
    const [stateAfter1] = await ctx.db.select().from(plannerState);
    expect(stateAfter1?.summary).toContain(instruction);

    // Turn 32 (31 turns after turn 1, well past VERBATIM_TURNS=20 cutoff):
    await ctx.advance(60_000);
    expect((await chat(session.token, "how should we plan nap 3?")).status).toBe(200);
    const callAtTurn32 = ctx.openrouter.chats.at(-1)!;
    expect(messageText(callAtTurn32.body.messages[2]!.content)).toContain(
      "Summary of the earlier conversation:",
    );
    expect(messageText(callAtTurn32.body.messages[2]!.content)).toContain(instruction);
    const replayedParents = callAtTurn32.body.messages.filter(
      (m) => m.role === "user" && messageText(m.content).startsWith("Parent ("),
    );
    expect(replayedParents).toHaveLength(VERBATIM_TURNS);

    // Push 11 more turns (turns 33..43) to trigger a SECOND compaction cycle:
    for (let i = 33; i <= 43; i += 1) {
      await ctx.advance(60_000);
      expect((await chat(session.token, `later check ${i}`)).status).toBe(200);
    }
    await ctx.runDeferred();
    const compactCalls2 = ctx.openrouter.chats.filter((c) =>
      messageText(c.body.messages[0]!.content).startsWith("Summarize the older part"),
    );
    expect(compactCalls2).toHaveLength(2);
    expect(messageText(compactCalls2[1]!.body.messages[1]!.content)).toContain(
      `Earlier summary:\nParent note: ${instruction}`,
    );

    expect(COMPACT_PROMPT).toMatch(/anything the parent asked Lull to do or not to do/i);
    expect(COMPACT_PROMPT).toMatch(/teething or illness/i);
  }, 60_000);
});

describe("LUL-13 Phase 1b: Item 3 — Slim wire tool schemas (including MUST-1 PAYLOAD_SCHEMAS enums & NIT-1 anyOf)", () => {
  it("slims wire tool definitions by >= 40% while keeping valid JSON Schema, identical enums/required fields, LUL-99/LUL-177 notes, PAYLOAD_SCHEMAS enums, stripped anyOf patterns, and full Zod validation", () => {
    const planToolNames = toolsForTurn(FULL_MANIFEST, "plan");
    const wirePlanTools = toolDefinitions(planToolNames);
    const verbosePlanTools = planToolNames.map((name) => ({
      type: "function",
      function: {
        name,
        description: TOOL_DESCRIPTIONS[name],
        parameters: jsonSchemaOf(name),
      },
    }));

    const verboseLen = JSON.stringify(verbosePlanTools).length;
    const wireLen = JSON.stringify(wirePlanTools).length;
    expect(wireLen).toBeLessThan(Math.floor(verboseLen * 0.6));

    // Verify every wire tool schema across ALL tools is valid JSON Schema with strict structural parity.
    for (const name of TOOL_NAMES) {
      const [wire] = toolDefinitions([name]);
      const full = jsonSchemaOf(name) as Record<string, any>;
      const params = wire!.function.parameters as Record<string, any>;

      expect(wire!.type).toBe("function");
      expect(wire!.function.name).toBe(name);
      expect(wire!.function.description.length).toBeGreaterThan(10);
      expect(params.type).toBe("object");
      expect(params.additionalProperties).toBe(false);
      expect(params.$schema).toBeUndefined();
      expect(params.required).toEqual(full.required);
      expect(Object.keys(params.properties ?? {}).sort()).toEqual(
        Object.keys(full.properties ?? {}).sort(),
      );
    }

    // Repetitive ISO regex patterns (including inside nullable anyOf/oneOf like edit_event.endAt!) and dueAt are omitted on the wire.
    const allWireJson = JSON.stringify(toolDefinitions(TOOL_NAMES));
    expect(allWireJson).not.toContain('"pattern"');
    expect(JSON.stringify(wirePlanTools)).not.toContain('"dueAt"');

    // MUST-1: ALL 7 strictly-validated PAYLOAD_SCHEMAS enum lists stay present in log_event & edit_event wire schemas!
    const [logEventWire, editEventWire] = toolDefinitions(["log_event", "edit_event"]);
    const logPayloadDesc = String((logEventWire!.function.parameters as any).properties.payload.description);
    const editPayloadDesc = String((editEventWire!.function.parameters as any).properties.payload.description);
    const requiredPayloadEnumValues = [
      // sleep.location
      "crib", "contact", "stroller", "car",
      // sleep.settled
      "pacifier", "rocked", "fed", "own",
      // feed_breast.sides
      "left", "right",
      // feed_bottle.milk
      "breast_milk", "formula",
      // diaper.kind
      "wet", "dirty", "both",
      // stir.level
      "stirring", "fussing", "crying", "awake",
      // status.kind
      "teething", "sick", "travel", "regression",
    ];
    for (const val of requiredPayloadEnumValues) {
      expect(logPayloadDesc, `log_event missing enum value ${val}`).toContain(val);
      expect(editPayloadDesc, `edit_event missing enum value ${val}`).toContain(val);
    }

    // NIT-1: nullable union edit_event.endAt has anyOf patterns stripped cleanly.
    const editEndAt = (editEventWire!.function.parameters as any).properties.endAt;
    expect(JSON.stringify(editEndAt)).not.toContain('"pattern"');

    // Enums & critical behavioral guidance (LUL-99, LUL-177, plain values, starts-not-ends) stay intact!
    const [showDecision] = toolDefinitions(["show_decision"]);
    const sdParams = showDecision!.function.parameters as any;
    expect(sdParams.properties.recommended.enum).toEqual([...DECISION_CHOICES]);
    expect(sdParams.properties.point.enum).toEqual([...GRADIENT_POINTS]);
    expect(sdParams.properties.actions.items.properties.choice.enum).toEqual([...DECISION_CHOICES]);
    expect(showDecision!.function.description).toMatch(/AM\/PM/);
    expect(showDecision!.function.description).toMatch(/rowId/);
    expect(showDecision!.function.description).toMatch(/point/);

    const [updatePlan] = toolDefinitions(["update_plan"]);
    expect((updatePlan!.function.parameters as any).properties.statusLine.description).toMatch(/AM\/PM/);
    expect(updatePlan!.function.description).toMatch(/starts/i);

    const [editPlanRows] = toolDefinitions(["edit_plan_rows"]);
    expect(editPlanRows!.function.description).toMatch(/small changes|server check/i);
    expect(editPlanRows!.function.description).toMatch(/update_plan/i);

    // Zod validation (TOOL_ARGS) still strictly accepts valid calls (including echoed dueAt) and rejects invalid calls!
    expect(
      TOOL_ARGS.update_plan.safeParse({
        rows: [
          {
            id: "nap-1",
            kind: "nap",
            earliest: "2026-12-08T12:30:00-05:00",
            likely: "2026-12-08T12:45:00-05:00",
            latest: "2026-12-08T13:00:00-05:00",
            why: "Midday nap.",
            dueAt: "2026-12-08T12:45:00-05:00",
          },
        ],
      }).success,
    ).toBe(true);
    expect(
      TOOL_ARGS.update_plan.safeParse({
        rows: [
          {
            id: "nap-1",
            kind: "nap",
            earliest: "2026-12-08T12:30:00", // missing offset -> still rejected by Zod!
            likely: "2026-12-08T12:45:00-05:00",
            latest: "2026-12-08T13:00:00-05:00",
            why: "Midday nap.",
          },
        ],
      }).success,
    ).toBe(false);
  });
});

describe("LUL-13 Phase 1b: Item 4 — Non-sleep event IDs & gradient ladders (Plan vs Chat)", () => {
  const ctx = setupApi();

  it("drops non-sleep event IDs and non-open sleep ladders on plan turns, keeps full event IDs and ladders on chat turns, keeps full gradient ladder for open/stirring sleep, and never emits own ladder:undefined (NIT-2)", async () => {
    const session = await ctx.signInReady({
      sub: "lul13-item4-ids-ladders",
      name: "Owen",
      pronoun: "he",
      birthDate: "2026-05-01",
    });
    ctx.setNow(utc("14:20"));

    // NIT-2: rowsForModel never adds an own `ladder: undefined` key when a row's gradient lacks ladder.
    const rowWithoutLadder = {
      id: "nap-1",
      kind: "nap",
      earliest: "2026-12-08T14:25:00-05:00",
      likely: "2026-12-08T14:40:00-05:00",
      latest: "2026-12-08T14:55:00-05:00",
      why: "Nap.",
      gradient: { idealDown: "2026-12-08T14:40:00-05:00" },
    } as unknown as PlanRow;
    const [modeledNoLadder] = rowsForModel([rowWithoutLadder], "America/New_York", "ml");
    expect(Object.prototype.hasOwnProperty.call(modeledNoLadder!.gradient, "ladder")).toBe(false);

    // Seed morning events + an active status + a full plan with ladders on BOTH nap-2 and bedtime.
    const nightSleep = event("sleep", at("19:30", -1), { location: "crib" }, at("06:45"));
    const morningNap = event("sleep", at("08:45"), { location: "crib" }, at("10:00"));
    const middayNap = event("sleep", at("11:45"), { location: "crib" }, at("12:50"));
    const morningBottle = event("feed_bottle", at("07:00"), { milk: "formula", takenMl: 120 });
    const wetDiaper = event("diaper", at("07:20"), { kind: "wet" });
    const dirtyDiaper = event("diaper", at("10:15"), { kind: "dirty" });
    const bothDiaper = event("diaper", at("13:10"), { kind: "both" });
    const activeStatus = event("status", at("08:00"), { kind: "teething" });

    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("14:25"), at("14:40"), at("14:55"), "Afternoon nap.", { durationMin: 60 }),
          row("feed-2", "feed", at("15:45"), at("16:00"), at("16:15"), "Afternoon bottle.", { method: "bottle" }),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime.", { durationMin: 660 }),
        ]),
        tool("set_sleep_gradient", {
          rowId: "nap-2",
          cueFrom: at("14:20"),
          idealDown: at("14:40"),
          mustDownBy: at("14:55"),
          ladder: SAMPLE_LADDER,
        }),
        tool("set_sleep_gradient", {
          rowId: "bedtime",
          cueFrom: at("18:55"),
          idealDown: at("19:15"),
          mustDownBy: at("19:30"),
          canWakeFrom: at("06:00", 1),
          shouldWakeBy: at("06:45", 1),
          mustWakeBy: at("07:15", 1),
          ladder: SAMPLE_LADDER,
        }),
        reply("Nap 2 at 2:40 PM, bedtime at 7:15 PM."),
      ),
    );
    expect(
      (
        await push(session.token, [
          nightSleep,
          morningNap,
          middayNap,
          morningBottle,
          wetDiaper,
          dirtyDiaper,
          bothDiaper,
          activeStatus,
        ])
      ).status,
    ).toBe(200);

    // 1) PLAN TURN WHILE AWAKE: push a cue.
    ctx.setNow(utc("14:25"));
    ctx.openrouter.script(calls(reply("Noted yawning; nap 2 stays at 2:40 PM.")));
    expect((await push(session.token, [event("cue", at("14:24"), { kind: "yawning" })])).status).toBe(200);

    const awakePlanCtx = ctx.openrouter.chats.at(-1)!.context as any;
    const planSleeps = awakePlanCtx.eventsLast24h.filter((e: any) => e.type === "sleep");
    expect(planSleeps.map((s: any) => s.id)).toEqual([nightSleep.id, morningNap.id, middayNap.id]);

    const planNonSleeps = awakePlanCtx.eventsLast24h.filter((e: any) => e.type !== "sleep");
    expect(planNonSleeps.length).toBeGreaterThanOrEqual(5);
    for (const e of planNonSleeps) expect(e).not.toHaveProperty("id");
    expect(awakePlanCtx.profile.activeStatuses[0]).not.toHaveProperty("eventId");

    // Wet/dirty diaper exact counts + individual diaper timestamps/kinds remain 100% intact!
    expect(awakePlanCtx.today.summarySoFar.diapers).toEqual({ wet: 2, dirty: 2 });
    const planDiapers = awakePlanCtx.eventsLast24h.filter((e: any) => e.type === "diaper");
    expect(planDiapers).toHaveLength(3);
    expect(planDiapers.map((d: any) => ({ startAt: d.startAt, kind: d.payload.kind }))).toEqual([
      { startAt: "2026-12-08T07:20:00-05:00", kind: "wet" },
      { startAt: "2026-12-08T10:15:00-05:00", kind: "dirty" },
      { startAt: "2026-12-08T13:10:00-05:00", kind: "both" },
    ]);

    const awakeNap2 = awakePlanCtx.currentPlan.rows.find((r: any) => r.id === "nap-2");
    const awakeBedtime = awakePlanCtx.currentPlan.rows.find((r: any) => r.id === "bedtime");
    expect(awakeNap2.gradient.idealDown).toBe("2026-12-08T14:40:00-05:00");
    expect(awakeNap2.gradient).not.toHaveProperty("ladder");
    expect(awakeBedtime.gradient.canWakeFrom).toBe("2026-12-09T06:00:00-05:00");
    expect(awakeBedtime.gradient).not.toHaveProperty("ladder");

    // 2) PLAN TURN DURING OPEN / STIRRING SLEEP: start nap-2, then log a stir.
    const openNap = event("sleep", at("14:40"), { location: "crib" });
    ctx.setNow(utc("14:42"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("14:25"), at("14:40"), at("14:55"), "Afternoon nap.", {
            durationMin: 60,
            sleepEventId: openNap.id,
          }),
          row("feed-2", "feed", at("15:45"), at("16:00"), at("16:15"), "Afternoon bottle.", { method: "bottle" }),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime.", { durationMin: 660 }),
        ]),
        tool("set_sleep_gradient", {
          rowId: "nap-2",
          sleepEventId: openNap.id,
          canWakeFrom: at("15:25"),
          shouldWakeBy: at("15:40"),
          mustWakeBy: at("15:55"),
          ladder: SAMPLE_LADDER,
        }),
        reply("Owen is asleep for nap 2."),
      ),
    );
    expect((await push(session.token, [openNap])).status).toBe(200);

    ctx.setNow(utc("15:15"));
    ctx.openrouter.script(calls(reply("Try a steady resettle for up to 12 minutes.")));
    expect(
      (await push(session.token, [event("stir", at("15:15"), { level: "fussing", sleepId: openNap.id })])).status,
    ).toBe(200);

    const stirPlanCtx = ctx.openrouter.chats.at(-1)!.context as any;
    const openNapRow = stirPlanCtx.currentPlan.rows.find((r: any) => r.id === "nap-2");
    const futureBedRow = stirPlanCtx.currentPlan.rows.find((r: any) => r.id === "bedtime");
    expect(openNapRow.sleepEventId).toBe(openNap.id);
    expect(openNapRow.gradient.ladder).toEqual(SAMPLE_LADDER);
    expect(futureBedRow.gradient).not.toHaveProperty("ladder");

    // 3) CHAT TURN: MUST keep full event IDs on ALL events AND full ladders on ALL rows!
    ctx.setNow(utc("15:20"));
    ctx.openrouter.script(say("I can fix that bottle right away.\nSuggest: How is today going?"));
    expect((await chat(session.token, "Can you edit the morning bottle?")).status).toBe(200);

    const chatCtx = ctx.openrouter.chats.at(-1)!.context as any;
    for (const ev of chatCtx.eventsLast24h) {
      expect(typeof ev.id).toBe("string");
      expect(ev.id.length).toBe(36);
    }
    expect(chatCtx.profile.activeStatuses[0].eventId).toBe(activeStatus.id);
    expect(chatCtx.currentPlan.rows.find((r: any) => r.id === "bedtime").gradient.ladder).toEqual(
      SAMPLE_LADDER,
    );
  });
});

describe("LUL-13 Phase 1b: Item 5 — Deduplicate *Oz fields while preserving exact oz numbers", () => {
  const ctx = setupApi();

  it("removes redundant *Oz keys from oz summaries, totals, context, and tool results while keeping exact LUL-34 R1 oz formatted values", async () => {
    const ny = (hhmm: string) => new Date(`2026-12-08T${hhmm}:00-05:00`);
    const sixBottles = Array.from({ length: 6 }, (_, i) => ({
      id: `00000000-0000-4000-8000-00000000001${i}`,
      babyId: "b",
      type: "feed_bottle" as const,
      startAt: ny(`${String(7 + i).padStart(2, "0")}:00`),
      endAt: null,
      payload: { milk: "formula", offeredMl: 148, takenMl: 118 },
      source: "tap" as const,
      importJobId: null,
      memberId: null,
      createdAt: ny("07:00"),
      updatedAt: ny("07:00"),
      clientUpdatedAt: null,
      deletedAt: null,
      plannedRow: null,
      rev: i + 1,
    }));

    const sum = dailySummary(sixBottles, "2026-12-08", "America/New_York", "oz");
    expect(sum.bottleMl).toBe(708);
    expect(sum.bottleVolume).toBe("24 oz");
    expect(sum).not.toHaveProperty("bottleOz");

    const totals = computePlanTotals({
      events: sixBottles,
      rows: [
        {
          id: "feed-7",
          kind: "feed",
          earliest: ny("16:45").toISOString(),
          likely: ny("17:00").toISOString(),
          latest: ny("17:15").toISOString(),
          method: "bottle",
          volumeMl: { min: 118, max: 148 },
          why: "Evening bottle.",
        },
      ],
      now: ny("15:00"),
      timeZone: "America/New_York",
      volumeUnit: "oz",
    });
    const bottleTotals = totals.calendarDay.feeds.bottle;
    expect(bottleTotals.loggedMl).toBe(708);
    expect(bottleTotals.loggedVolume).toBe("24 oz");
    expect(bottleTotals.plannedVolume).toBe("4–5 oz");
    expect(bottleTotals.projectedVolume).toBe("28–29 oz");
    expect(bottleTotals).not.toHaveProperty("loggedOz");
    expect(bottleTotals).not.toHaveProperty("plannedOzRange");
    expect(bottleTotals).not.toHaveProperty("projectedOzRange");

    const ozFam = await ctx.signInReady({ sub: "lul13-oz-dedup", name: "Chloe", pronoun: "she" });
    expect((await request("PATCH", "/api/settings", { token: ozFam.token, body: { volumeUnit: "oz" } })).status).toBe(200);
    ctx.setNow(utc("14:00"));
    await ctx.db.insert(eventTable).values(
      [4, 5].map((daysAgo) => {
        const ts = new Date(utc("10:00", -daysAgo));
        return {
          id: randomUUID(),
          babyId: ozFam.baby.id,
          type: "feed_bottle" as const,
          startAt: ts,
          payload: { milk: "formula", offeredMl: 148, takenMl: 118 },
          updatedAt: ts,
          rev: 0,
        };
      }),
    );
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("14:15"), at("14:30"), at("14:45"), "Afternoon nap.", { durationMin: 60 }),
          row("feed-2", "feed", at("15:45"), at("16:00"), at("16:15"), "Afternoon 4–4.5 oz bottle.", {
            method: "bottle",
            volumeMl: { min: 118, max: 133 },
          }),
          row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Bedtime.", { durationMin: 660 }),
        ]),
        reply("Next bottle is 4 to 4.5 oz around 4:00 PM."),
      ),
    );
    expect(
      (
        await push(ozFam.token, [
          event("sleep", at("19:30", -1), {}, at("06:30")),
          event("sleep", at("08:30"), {}, at("09:45")),
          event("sleep", at("11:30"), {}, at("12:45")),
          event("feed_bottle", at("07:00"), { milk: "formula", offeredMl: 148, takenMl: 118 }),
        ])
      ).status,
    ).toBe(200);

    ctx.setNow(utc("14:10"));
    ctx.openrouter.script(calls(reply("Noted yawning.")));
    expect((await push(ozFam.token, [event("cue", at("14:09"), { kind: "yawning" })])).status).toBe(200);

    const ozCtx = ctx.openrouter.chats.at(-1)!.context as any;
    const ozCtxJson = JSON.stringify(ozCtx);
    for (const removedKey of [
      '"takenOz"',
      '"offeredOz"',
      '"volumeOz"',
      '"estimatedVolumeOz"',
      '"bottleOz"',
      '"loggedOz"',
      '"plannedOzRange"',
      '"projectedOzRange"',
    ]) {
      expect(ozCtxJson).not.toContain(removedKey);
    }
    expect(ozCtx.today.summarySoFar.bottleVolume).toBe("4 oz");
    expect(ozCtx.bottleHistoryLast7d.estimatedVolume).toBe("4 oz");
    const bottleEv = ozCtx.eventsLast24h.find((e: any) => e.type === "feed_bottle");
    expect(bottleEv.payload).toMatchObject({ takenMl: 118, taken: "4 oz", offeredMl: 148, offered: "5 oz" });
    const feedRow = ozCtx.currentPlan.rows.find((r: any) => r.id === "feed-2");
    expect(feedRow.volumeMl).toEqual({ min: 118, max: 133 });
    expect(feedRow.volume).toBe("4–4.5 oz");
  });
});

describe("LUL-13 Phase 1b: Must-Keep Invariants (Safety, LUL-137/114/121/46/99, BP0, ZDR, Billing, Rate Limits)", () => {
  const ctx = setupApi();

  it("preserves # Safety word-for-word and all LUL-137 / LUL-114 / LUL-121 / LUL-46 / LUL-99 rules", () => {
    expect(systemPrompt()).toBe(SYSTEM_PROMPT);
    expect(SYSTEM_PROMPT).toContain(EXPECTED_SAFETY_SECTION_VERBATIM);
    expect(SYSTEM_PROMPT).toContain('"breast" = nursing (method "breast", time-only, never volumeMl)');
    expect(SYSTEM_PROMPT).toMatch(/3 or more bottles.*last 7 days/i);
    expect(NEWBORN_FEEDS_RULE).toContain("A baby of up to 8 weeks: always plan milk feeds");
    expect(SYSTEM_PROMPT).toContain("Wake-ups in the night (a feed, a stir, a sleep ending before the morning window");
    expect(SYSTEM_PROMPT).toContain("Give the bedtime row all three morning wake markers with set_sleep_gradient");
    expect(SYSTEM_PROMPT).toContain('In a card and in statusLine, write every clock time with AM/PM ("4:00 PM"');
  });

  it("keeps static BP0 (tools[] + SYSTEM_PROMPT) 100% tenant-free and byte-identical across distinct families, and preserves MANAGED_PROVIDER_PREFERENCES, billing metering, and rate limits", async () => {
    ctx.useDeps({
      managedConfig: {
        ...TEST_MANAGED_CONFIG,
        models: {
          fast: "anthropic/synthetic-fast-0",
          standard: "anthropic/synthetic-standard-0",
          pro: "anthropic/synthetic-pro-0",
        },
        thresholds: { ...TEST_MANAGED_CONFIG.thresholds, chatBurstHourlyCap: 2, chatBurstDailyCap: 10 },
      },
    });
    const famA = await ctx.signInReady({
      sub: "lul13-bp0-a",
      tier: "standard",
      key: false,
      name: "Milo",
      pronoun: "he",
      timeZone: "America/New_York",
    });
    const famB = await ctx.signInReady({
      sub: "lul13-bp0-b",
      tier: "standard",
      key: false,
      name: "Nora",
      pronoun: "she",
      timeZone: "Europe/Paris",
    });
    expect((await request("PATCH", "/api/settings", { token: famB.token, body: { volumeUnit: "oz" } })).status).toBe(200);

    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(calls(reply("Noted for Milo.")));
    expect((await push(famA.token, [event("cue", at("09:58"), { kind: "yawning" })])).status).toBe(200);

    ctx.setNow(utc("10:05"));
    ctx.openrouter.script(calls(reply("Noted for Nora.")));
    expect((await push(famB.token, [event("cue", at("10:02"), { kind: "yawning" })])).status).toBe(200);

    const [callA, callB] = ctx.openrouter.chats;
    expect(JSON.stringify(callA!.body.messages[0])).toBe(JSON.stringify(callB!.body.messages[0]));
    expect(JSON.stringify(callA!.body.tools)).toBe(JSON.stringify(callB!.body.tools));
    expect(callA!.body.messages[0]!.content).toEqual([
      { type: "text", text: SYSTEM_PROMPT, cache_control: EPHEMERAL_CACHE_1H },
    ]);
    const bp0Serialized = JSON.stringify({ sys: callA!.body.messages[0], tools: callA!.body.tools });
    expect(bp0Serialized).not.toContain("Milo");
    expect(bp0Serialized).not.toContain("Nora");
    expect(bp0Serialized).not.toContain(famA.family.id);
    expect(bp0Serialized).not.toContain(famB.family.id);

    expect(callA!.body.provider).toEqual(MANAGED_PROVIDER_PREFERENCES);
    expect(callB!.body.provider).toEqual(MANAGED_PROVIDER_PREFERENCES);

    const loggedCalls = await ctx.db.select().from(llmCall);
    expect(loggedCalls.length).toBeGreaterThanOrEqual(2);
    expect(loggedCalls.every((c) => c.billingMode === "managed")).toBe(true);

    ctx.openrouter.respond = () => say("ok\nSuggest: Next nap?");
    expect((await chat(famA.token, "chat 1")).status).toBe(200);
    expect((await chat(famA.token, "chat 2")).status).toBe(200);
    expect((await chat(famA.token, "chat 3 over cap")).status).toBe(429);
  });
});

describe("LUL-13 Phase 1b: Offline Fixture Token-Count Benchmark ($0.00)", () => {
  it("proves >= 25% drop in Plan Step 1 median input tokens across realistic multi-turn Standard fixtures", () => {
    const planScenarios = LUL13_SCENARIOS.filter((s) => s.purpose === "plan");
    expect(planScenarios.length).toBeGreaterThanOrEqual(15);

    const beforeTokens: number[] = [];
    const afterTokens: number[] = [];
    const beforeBytes: number[] = [];
    const afterBytes: number[] = [];

    for (const scenario of planScenarios) {
      const before = serializePrePhase1bBaselinePayload(scenario, 45);
      const after = serializeCurrentCodePayload(scenario);
      beforeTokens.push(before.tokens);
      afterTokens.push(after.tokens);
      beforeBytes.push(before.bytes);
      afterBytes.push(after.bytes);
    }

    const medBeforeTok = median(beforeTokens);
    const medAfterTok = median(afterTokens);
    const tokDropPct = ((medBeforeTok - medAfterTok) / medBeforeTok) * 100;

    const medBeforeBytes = median(beforeBytes);
    const medAfterBytes = median(afterBytes);
    const byteDropPct = ((medBeforeBytes - medAfterBytes) / medBeforeBytes) * 100;

    expect(medBeforeTok).toBeGreaterThanOrEqual(18_000);
    expect(medBeforeTok).toBeLessThanOrEqual(28_000);
    expect(tokDropPct).toBeGreaterThanOrEqual(25);
    expect(byteDropPct).toBeGreaterThanOrEqual(25);
    expect(medAfterTok).toBeLessThanOrEqual(17_000);
  });
});
