// Writes real answers of the planner's routes (panghy/lull feat/planner) to a JSON file, for the iOS decoder tests
// (ios/LullTests/Fixtures/planner-responses.json). Not part of the server's test run: copy it into the planner branch.
//
//   cp contract/dump-planner.test.ts <planner checkout>/server/test/e2e/ios-planner-dump.test.ts
//   cd <planner checkout>/server && LULL_DUMP_FILE=<path>/ios/LullTests/Fixtures/planner-responses.json \
//     pnpm vitest run test/e2e/ios-planner-dump.test.ts
import { writeFileSync } from "node:fs";

import { describe, expect, it } from "vitest";

import { request, setupApi } from "../harness";
import { calls, tool } from "../openrouter-mock";
import { at, event, gradient, LADDER, plan, push, reply, row, utc } from "../planner-helpers";

const out = process.env.LULL_DUMP_FILE;

describe.skipIf(!out)("dump the planner's answers", () => {
  const ctx = setupApi();

  it("writes them", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    ctx.setNow(utc("13:45"));

    // A plan with every optional row field the model can set: confidence (a word), volumeMl (a range), a gradient.
    const morning = [
      event("sleep", at("19:30", -1), { location: "crib" }, at("07:00")),
      event("sleep", at("09:30"), { location: "crib" }, at("11:00")),
    ];
    const nap = event("sleep", at("13:40"), { location: "crib" });
    ctx.openrouter.script(
      calls(
        plan(
          [
            row("nap-2", "nap", at("13:30"), at("13:40"), at("13:50"), "Asleep at 1:40.", { confidence: "high" }),
            row("nap-3", "nap", at("16:30"), at("16:45"), at("17:00"), "A short nap to bedtime.", { confidence: "low" }),
            row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Usual bedtime.", { confidence: "medium" }),
            row("dream-feed", "dream_feed", at("22:15"), at("22:30"), at("22:45"), "Before you go to bed.", {
              volumeMl: { min: 90, max: 130 },
              confidence: "medium",
            }),
          ],
          "Asleep at 1:40. Wake him by 3:00.",
        ),
        gradient("nap-2", {
          canWakeFrom: at("14:40"),
          shouldWakeBy: at("15:00"),
          mustWakeBy: at("15:15"),
          stirPoints: [at("14:10")],
          ladder: LADDER,
        }),
        reply("Asleep at 1:40. Wake him by 3:00."),
      ),
    );
    const pushed = await push(token, [...morning, nap]);
    expect(pushed.status).toBe(200);
    const getPlan = await request("GET", "/api/plan", { token });
    const sync = await request("GET", "/api/sync", { token });

    // A chat turn, one with a fever (the doctor line comes first), and the stored thread.
    ctx.openrouter.script(calls(reply("Got it.")));
    const chat = await request("POST", "/api/chat", { token, body: { text: "he is a bit grumpy" } });
    ctx.openrouter.script(calls(reply("Keep an eye on him.")));
    const chatDoctor = await request("POST", "/api/chat", { token, body: { text: "He has a fever of 38.5 and is not feeding well" } });
    const chatHistory = await request("GET", "/api/chat", { token });

    // A question set, a partial answer with an escalation word, and the rest.
    ctx.openrouter.script(
      calls(
        tool("ask_question", {
          questions: [
            { text: "Is he still hungry?", options: ["Yes", "No"] },
            { text: "Any other signs?", options: ["None", "Fever", "Rash"], allowText: true },
            { text: "Is he sleeping in the crib?", options: ["Yes", "No"] },
          ],
        }),
      ),
    );
    const asked = await request("POST", "/api/onboarding/questions", { token, body: {} });
    const set = asked.body.question;
    const partial = await request("POST", `/api/questions/${set.id}/answers`, {
      token,
      body: { answers: [{ itemId: set.items[1].id, text: "he has a fever", skipped: false }] },
    });

    // A flagged plan with a note: out of bounds twice.
    ctx.setNow(utc("15:10"));
    const tooLate = [row("nap-2", "nap", at("19:45"), at("20:00"), at("20:15"), "A very long stretch.")];
    ctx.openrouter.script(calls(plan(tooLate), reply("Next nap at 8.")), calls(plan(tooLate), reply("He needs it today.")));
    const flagged = await request("POST", "/api/plan", { token, body: { reason: "manual" } });

    const doc = {
      push: pushed.body,
      plan: getPlan.body,
      sync: sync.body,
      chat: chat.body,
      chatDoctor: chatDoctor.body,
      chatHistory: chatHistory.body,
      questions: asked.body,
      partialAnswer: partial.body,
      flagged: flagged.body,
    };
    writeFileSync(out!, JSON.stringify(doc, null, 2));
    expect(JSON.stringify(doc)).toContain('"confidence"');
  });
});
