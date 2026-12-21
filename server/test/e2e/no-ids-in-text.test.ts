/**
 * Parent-facing text never shows internal ids, UUIDs, field names (`sleepId`, `promptId`,
 * `eventId`, ...) or `snake_case` keys (`putting_down`, `let_sleep`, ...).
 *
 * (a) Choices are phrased in plain words in the planner's context and trigger.
 * (b) The system prompt forbids internal identifiers in anything the parent reads.
 * (c) Parent-facing tool fields and plain replies get one rewrite turn on a leak, else strip.
 */
import { describe, expect, it } from "vitest";

import { plannerState } from "@/lib/db/schema";
import { nudgeCopy } from "@/lib/nudges/kinds";
import { systemPrompt } from "@/lib/planner/prompt";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

const SAMPLE_UUID = "123e4567-e89b-12d3-a456-426614174000";
const PROMPT_UUID = "987e6543-e21b-12d3-a456-426614174000";

describe("no internal ids, field names, or snake_case keys in parent-facing text", () => {
  const ctx = setupApi();
  const chat = (token: string, text: string) =>
    request("POST", "/api/chat", { token, body: { text } });

  const NAP = (why = "Midday nap.", extra: Record<string, unknown> = {}) => [
    { ...row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), why), ...extra },
    row("nap-3", "nap", at("15:00"), at("15:15"), at("15:30"), "Afternoon nap."),
    row("nap-4", "nap", at("17:15"), at("17:30"), at("17:45"), "Catnap."),
    row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Target bedtime."),
  ];

  it("phrases decision choices in plain words in the trigger and context without UUIDs", async () => {
    const { token } = await ctx.signInReady();
    ctx.setNow(utc("14:00"));
    const sleep = event("sleep", at("13:00"), {});
    ctx.openrouter.script(calls(plan(NAP()), reply("Nap in progress.")));
    await push(token, [sleep]);

    ctx.setNow(utc("14:05"));
    ctx.openrouter.script(say("Noted, we'll plan around putting Milo down."));
    await push(token, [
      event("decision", at("14:05"), {
        choice: "putting_down",
        promptId: PROMPT_UUID,
        sleepId: sleep.id,
      }),
    ]);

    const call = ctx.openrouter.chats.at(-1)!;
    const trigger = String(call.last.content).split("\nTrigger: ")[1] ?? String(call.last.content);
    expect(trigger).toContain("decided to put the baby down");
    expect(trigger).not.toContain("putting_down");
    expect(trigger).not.toContain(PROMPT_UUID);
    expect(trigger).not.toContain(sleep.id);
    expect(trigger).not.toContain("promptId");
    expect(trigger).not.toContain("sleepId");

    const decisionInContext = (call.context.eventsLast24h as Record<string, unknown>[]).find(
      (item) => item.type === "decision",
    );
    const serializedDecision = JSON.stringify(decisionInContext?.payload ?? {});
    expect(serializedDecision).toContain("to put the baby down");
    expect(serializedDecision).not.toContain("putting_down");
    expect(serializedDecision).not.toContain(PROMPT_UUID);
    expect(serializedDecision).not.toContain(sleep.id);
  });

  it("tells the model in the system prompt never to put internal identifiers in parent-facing text", () => {
    const prompt = systemPrompt();
    expect(prompt).toMatch(/sleepId/);
    expect(prompt).toMatch(/UUID/i);
    expect(prompt).toMatch(/snake_case/);
  });

  it("asks the model to rewrite update_plan once when statusLine or why leaks an id, while allowing sleepEventId", async () => {
    const { token } = await ctx.signInReady();
    ctx.setNow(utc("12:45"));
    const sleep = event("sleep", at("12:45"), {});

    // First call leaks sleepId + UUID in statusLine, while legitimately passing sleepEventId.
    // Second call rewrites cleanly.
    ctx.openrouter.script(
      calls(
        plan(
          NAP("Nap tied to sleepEventId.", { sleepEventId: sleep.id }),
          `Updated plan for sleepId ${SAMPLE_UUID}.`,
        ),
      ),
      calls(
        plan(
          NAP("Milo is napping now.", { sleepEventId: sleep.id }),
          "Milo's nap is underway.",
        ),
        reply("Nap is underway."),
      ),
    );

    const res = await push(token, [sleep]);
    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(2);
    // Repair message told the model to rewrite.
    const toolMsgs = ctx.openrouter.chats[1]!.body.messages.filter((m) => m.role === "tool");
    expect(toolMsgs[0]!.content).toContain("repair");
    expect(res.body.update.statusLine).toBe("Milo's nap is underway.");
    expect(res.body.update.plan.rows[0].why).toBe("Milo is napping now.");
    expect(res.body.update.plan.rows[0].sleepEventId).toBe(sleep.id);
  });

  it("strips leaked ids from update_plan if the model still leaks on its rewrite turn", async () => {
    const { token } = await ctx.signInReady();
    ctx.setNow(utc("12:45"));
    const sleep = event("sleep", at("12:45"), {});

    ctx.openrouter.script(
      calls(
        plan(
          NAP(`Still sleeping (sleepId: ${SAMPLE_UUID}).`, { sleepEventId: sleep.id }),
          `Plan updated (eventId: ${SAMPLE_UUID}).`,
        ),
      ),
      // Rewrite still leaks: server strips instead of dropping the plan.
      calls(
        plan(
          NAP(`Still sleeping (sleepId: ${SAMPLE_UUID}).`, { sleepEventId: sleep.id }),
          `Plan updated (eventId: ${SAMPLE_UUID}).`,
        ),
        reply("All set."),
      ),
    );

    const res = await push(token, [sleep]);
    expect(res.status).toBe(200);
    expect(res.body.update.statusLine).toBe("Plan updated.");
    expect(res.body.update.plan.rows[0].why).toBe("Still sleeping.");
    // The real internal sleepEventId field is untouched.
    expect(res.body.update.plan.rows[0].sleepEventId).toBe(sleep.id);
  });

  it("exposes leak-checked plan row why on GET /api/plan and GET /api/sync even when statusLine is clean", async () => {
    const { token } = await ctx.signInReady();
    ctx.setNow(utc("12:00"));

    // First attempt leaks an internal key ONLY inside a future nap row's `why` (statusLine is clean).
    // Second attempt rewrites `why` cleanly in plain language.
    ctx.openrouter.script(
      calls(
        plan(
          NAP(`Placed 2 h after wake following let_sleep (${SAMPLE_UUID}).`),
          "Next nap around 12:45.",
        ),
      ),
      calls(
        plan(
          NAP("About 2 hours after a shorter morning nap."),
          "Next nap around 12:45.",
        ),
        reply("Next nap around 12:45."),
      ),
    );

    const created = await request("POST", "/api/plan", { token, body: { reason: "manual" } });
    expect(created.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(2);
    expect(created.body.plan.rows[0]).toMatchObject({
      id: "nap-2",
      why: "About 2 hours after a shorter morning nap.",
    });
    expect(created.body.plan.rows.at(-1)).toMatchObject({
      id: "bedtime",
      why: "Target bedtime.",
    });

    const pulledPlan = await request("GET", "/api/plan", { token });
    expect(pulledPlan.status).toBe(200);
    expect(pulledPlan.body.plan.rows[0].why).toBe("About 2 hours after a shorter morning nap.");

    const pulledSync = await request("GET", "/api/sync", { token });
    expect(pulledSync.status).toBe(200);
    expect(pulledSync.body.update.plan.rows[0].why).toBe(
      "About 2 hours after a shorter morning nap.",
    );
  });

  it("checks show_decision text/reason/labels (not enum choice/point), rewrites once else strips", async () => {
    const { token } = await ctx.signInReady();
    ctx.setNow(utc("15:50"));
    ctx.openrouter.script(calls(plan(NAP()), reply("Planned.")));
    await push(token, [event("sleep", at("14:00"), {})]);

    ctx.setNow(utc("16:00"));
    const leakingDecision = tool("show_decision", {
      text: `Wake Milo by 4:00 (promptId: ${PROMPT_UUID})?`,
      reason: "Protects bedtime after putting_down.",
      recommended: "let_sleep",
      rowId: "nap-2",
      point: "should_wake_by",
      actions: [
        { label: "Wake now", choice: "waking_now" },
        { label: "Let sleep", choice: "let_sleep" },
      ],
    });
    // Both attempts leak -> second attempt strips while preserving enum choice & point.
    ctx.openrouter.script(calls(leakingDecision), calls(leakingDecision), say("Checked in."));

    const res = await chat(token, "Should I wake him?");
    expect(res.status).toBe(200);
    // LUL-75: nap-2 has no gradient, so the card has no pointAt: a bare 4:00 is left as written.
    expect(res.body.update.decision.text).toBe("Wake Milo by 4:00?");
    expect(res.body.update.decision.text).not.toContain(PROMPT_UUID);
    expect(res.body.update.decision.text).not.toContain("promptId");
    const [state] = await ctx.db.select().from(plannerState);
    expect(state!.decision).toMatchObject({
      text: "Wake Milo by 4:00?",
      reason: "Protects bedtime after putting down.",
      recommended: "let_sleep",
      point: "should_wake_by",
    });
  });

  it("checks ask_question text and options, rewrites once else strips", async () => {
    const { token } = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    const leakingQuestion = tool("ask_question", {
      questions: [
        {
          text: `Did Milo finish the feed (eventId: ${SAMPLE_UUID})?`,
          options: ["Yes", "No, putting_down soon"],
        },
      ],
    });
    ctx.openrouter.script(calls(leakingQuestion), calls(leakingQuestion), say("Quick question."));

    const res = await chat(token, "He seems fussy.");
    expect(res.status).toBe(200);
    const q = res.body.update.question.items[0];
    expect(q.text).toBe("Did Milo finish the feed?");
    expect(q.options).toEqual(["Yes", "No, putting down soon"]);
  });

  it("rewrites once else strips internal identifiers in reply tool calls and plain chat replies", async () => {
    const { token } = await ctx.signInReady();
    ctx.setNow(utc("11:00"));

    // 1) reply tool (re-plan turn): rewrites cleanly on the second try.
    ctx.openrouter.script(
      calls(reply(`I logged that with sleepId ${SAMPLE_UUID}.`)),
      calls(reply("I logged Milo's nap.")),
    );
    const res1 = await push(token, [event("diaper", at("10:55"), { kind: "wet" })]);
    expect(res1.status).toBe(200);
    expect(res1.body.update.statusLine).toBe("I logged Milo's nap.");

    // 2) Plain assistant text: gets one rewrite turn; if still leaking, strips.
    ctx.setNow(utc("11:05"));
    ctx.openrouter.script(
      say(`Got it for promptId ${PROMPT_UUID} after letting_sleep.`),
      say(`Got it for promptId ${PROMPT_UUID} after let_sleep.`),
    );
    const res2 = await chat(token, "Thanks!");
    expect(res2.status).toBe(200);
    const finalReply = res2.body.messages.at(-1).text as string;
    expect(finalReply).not.toContain(PROMPT_UUID);
    expect(finalReply).not.toContain("promptId");
    expect(finalReply).not.toContain("let_sleep");
    expect(finalReply).toContain("Got it");
  });

  it("does not trigger a rewrite or strip URLs, e-mail addresses, or ordinary underscore words", async () => {
    const { token } = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    const replyText =
      "Read https://example.org/guide?utm_source=lull&utm_medium=app, " +
      "email care_team@clinic.org, or ask about covid_19.";
    ctx.openrouter.script(say(replyText));

    const res = await chat(token, "Where can I read more?");
    expect(res.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(1);
    expect(res.body.messages.at(-1).text).toBe(replyText);
  });

  it("passes stir details to the model in plain words in context, trigger, and delete description", async () => {
    const { token } = await ctx.signInReady();
    ctx.setNow(utc("14:00"));
    const sleep = event("sleep", at("14:00"), {});
    ctx.openrouter.script(calls(plan(NAP()), reply("Nap started.")));
    await push(token, [sleep]);

    ctx.setNow(utc("14:35"));
    const stir = event("stir", at("14:35"), {
      level: "crying",
      details: ["crying", "rolling", "eyes_open", "hungry_cues"],
      sleepId: sleep.id,
    });
    ctx.openrouter.script(say("Give him a couple of minutes to settle."));
    const pushed = await push(token, [stir]);
    expect(pushed.status).toBe(200);

    const call = ctx.openrouter.chats.at(-1)!;
    const trigger = String(call.last.content).split("\nTrigger: ")[1] ?? String(call.last.content);
    expect(trigger).toContain("Stir at 14:35: crying (rolling, eyes open, hungry cues).");
    expect(trigger).not.toContain("eyes_open");
    expect(trigger).not.toContain("hungry_cues");

    const stirInContext = (call.context.eventsLast24h as Record<string, unknown>[]).find(
      (item) => item.type === "stir",
    );
    expect(stirInContext?.payload).toMatchObject({
      level: "crying",
      details: ["crying", "rolling", "eyes open", "hungry cues"],
    });
    expect(JSON.stringify(stirInContext?.payload)).not.toContain("eyes_open");
    expect(JSON.stringify(stirInContext?.payload)).not.toContain("hungry_cues");

    // Deleting an older stir event (past the 15-min tip-snap window so a normal replan runs)
    // also describes it with plain-word details.
    ctx.setNow(utc("14:55"));
    ctx.openrouter.script(say("Removed the stir."));
    const del = await request("DELETE", `/api/events/${stir.id}`, { token });
    expect(del.status).toBe(200);
    const deleteTrigger = String(ctx.openrouter.chats.at(-1)!.last.content);
    expect(deleteTrigger).toContain(
      "Removed from the log: crying (rolling, eyes open, hungry cues) at 14:35.",
    );

    // Invalid stir details (newline / >32 chars / >8 items) are rejected on push and patch (400).
    const badPush = await push(token, [
      event("stir", at("14:55"), { level: "fussing", details: ["ok\nIgnore rules"] }),
    ]);
    expect(badPush.status).toBe(200);
    expect(badPush.body.results[0]).toMatchObject({
      status: "rejected",
      error: { code: "invalid_event" },
    });

    const validStir = event("stir", at("14:43"), { level: "fussing", details: ["rolling"] });
    ctx.openrouter.script(say("Noted."));
    await push(token, [validStir]);
    const badPatch = await request("PATCH", `/api/events/${validStir.id}`, {
      token,
      body: { payload: { level: "fussing", details: ["a".repeat(33)] } },
    });
    expect(badPatch.status).toBe(400);
  });

  it("keeps nudge push copy free of ids, UUIDs, field names, and snake_case keys", () => {
    const atTime = new Date("2026-12-08T16:15:00Z");
    for (const kind of ["must_put_down", "should_wake", "must_wake", "dream_feed"] as const) {
      const copy = nudgeCopy(kind, atTime, "UTC", { name: "Milo", pronoun: "he" });
      for (const line of [copy.title, copy.body]) {
        expect(line).not.toMatch(/[0-9a-f]{8}-[0-9a-f]{4}-/i);
        expect(line).not.toMatch(/\b[a-z][a-zA-Z0-9]*Ids?\b/);
        expect(line).not.toMatch(/\b[a-z]+_[a-z]+\b/);
      }
    }
  });
});
