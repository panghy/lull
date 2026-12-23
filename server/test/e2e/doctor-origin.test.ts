/**
 * LUL-86: a "call your doctor" line (`safety: "doctor"`) says where the words that triggered it were given, as
 * `safetyOrigin`: `"chat"` for a chat message, `"home"` for an answer on Home (the default for an answer from an
 * app that does not say), `"onboarding"` for an onboarding answer. The app shows a banner on Home only for
 * `"home"`, and in onboarding only for `"onboarding"`; the chat shows every line. The field is additive: rows
 * stored before it have none, and an older app ignores it.
 */
import { asc, eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { chatMessage } from "@/lib/db/schema";

import { request, setupApi, TEST_MANAGED_CONFIG } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, push, reply, utc } from "../planner-helpers";

const chat = (token: string, text: string) => request("POST", "/api/chat", { token, body: { text } });
const answer = (token: string, id: string, answers: unknown[], surface?: string) =>
  request("POST", `/api/questions/${id}/answers`, {
    token,
    body: { answers },
    ...(surface ? { headers: { "X-Lull-Surface": surface } } : {}),
  });
const eqId = (id: string) => eq(chatMessage.id, id);
const doctorLines = (messages: any[]) => messages.filter((m) => m.safety === "doctor");

describe("LUL-86: where a doctor line came from", () => {
  const ctx = setupApi();
  const unwell = [
    {
      text: "What is his temperature?",
      options: ["None", "Under 38 °C", "38 °C or higher", "Not checked"],
    },
    { text: "How is he feeding?", options: ["As usual", "A bit less", "Much less or refusing"] },
  ];

  /** A seven-week-old; the parent says he is unwell and the model asks two questions. */
  async function asked() {
    const session = await ctx.signInReady({ birthDate: "2026-10-20" });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(
      calls(tool("ask_question", { questions: unwell, expiresInMin: 5 })),
      say("Two quick questions."),
    );
    const started = await chat(session.token, "I think he is unwell");
    expect(doctorLines(started.body.messages)).toEqual([]);
    return { token: session.token as string, set: started.body.update.question };
  }

  const fever = (set: any) => [{ itemId: set.items[0].id, option: "38 °C or higher", skipped: false }];
  const all = (set: any) =>
    set.items.map((item: any, index: number) => ({
      itemId: item.id,
      option: index === 0 ? "38 °C or higher" : "As usual",
      skipped: false,
    }));

  it("marks a line from a chat message as chat", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Poor thing. I loosened today's plan."));

    const res = await chat(session.token, "He has a fever of 38.5 and is not feeding well");

    expect(res.body.messages).toMatchObject([
      { kind: "model", safety: "doctor", safetyOrigin: "chat" },
      { kind: "model", text: "Poor thing. I loosened today's plan." },
    ]);
    expect(res.body.messages[1].safetyOrigin).toBeUndefined();
    const thread = await request("GET", "/api/chat", { token: session.token });
    expect(doctorLines(thread.body).map((m: any) => m.safetyOrigin)).toEqual(["chat"]);
  });

  it("marks the parent-support line from a chat message as chat too", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("I am here."));

    const res = await chat(session.token, "I want to hurt myself");

    const lines = doctorLines(res.body.messages);
    expect(lines.length).toBeGreaterThan(0);
    expect(lines.map((m: any) => m.safetyOrigin)).toEqual(lines.map(() => "chat"));
  });

  it("marks a line from a Home card answer as home (a partial answer, no model call)", async () => {
    const { token, set } = await asked();
    ctx.setNow(utc("10:01"));

    const res = await answer(token, set.id, fever(set), "home");

    expect(res.status).toBe(200);
    expect(res.body.messages).toMatchObject([{ kind: "model", safety: "doctor", safetyOrigin: "home" }]);
    const thread = await request("GET", "/api/chat", { token });
    expect(thread.body.at(-1)).toMatchObject({ safety: "doctor", safetyOrigin: "home" });
  });

  it("marks a line from a Home card answer as home when the answer finishes the set (a model turn)", async () => {
    const { token, set } = await asked();
    ctx.setNow(utc("10:01"));
    ctx.openrouter.script(say("Please call now."));

    const res = await answer(token, set.id, all(set), "home");

    expect(res.status).toBe(200);
    expect(doctorLines(res.body.messages).map((m: any) => m.safetyOrigin)).toEqual(["home"]);
    expect(res.body.messages.find((m: any) => m.text === "Please call now.").safetyOrigin).toBeUndefined();
  });

  it("marks a line from a Home card answer as home when the model cannot be called", async () => {
    const { token, set } = await asked();
    ctx.useDeps({ secrets: undefined });
    ctx.setNow(utc("10:01"));

    const res = await answer(token, set.id, all(set), "home");

    expect(res.status).toBe(200);
    expect(res.body.messages.map((m: any) => [m.safety, m.safetyOrigin])).toEqual([["doctor", "home"]]);
  });

  it.each([
    [
      429,
      () => ({
        managedConfig: {
          ...TEST_MANAGED_CONFIG,
          thresholds: { ...TEST_MANAGED_CONFIG.thresholds, chatBurstHourlyCap: 1 },
        },
      }),
    ],
    [
      503,
      () => ({ managedConfig: { ...TEST_MANAGED_CONFIG, openrouterKey: undefined } }),
      "standard" as const,
    ],
  ])(
    "marks a line from a complete Home answer as home when the model turn is refused (%i)",
    async (_status, deps, tier?: "standard") => {
      const session = await ctx.signInReady({ birthDate: "2026-10-20", ...(tier ? { tier } : {}) });
      ctx.setNow(utc("10:00"));
      ctx.openrouter.script(
        calls(tool("ask_question", { questions: unwell, expiresInMin: 5 })),
        say("Two quick questions."),
      );
      const set = (await chat(session.token, "I think he is unwell")).body.update.question;
      ctx.useDeps(deps() as any);
      const before = ctx.openrouter.chats.length;
      ctx.setNow(utc("10:01"));

      const res = await answer(session.token, set.id, all(set), "home");

      expect(res.status).toBe(200);
      expect(ctx.openrouter.chats).toHaveLength(before);
      expect(res.body.messages.map((m: any) => [m.safety, m.safetyOrigin])).toEqual([["doctor", "home"]]);
    },
  );

  it("marks the parent-support line from a Home answer as home", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-10-20" });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(
      calls(tool("ask_question", { questions: [{ text: "How are you doing?", options: ["Fine", "Not great"], allowText: true }] })),
      say("One question."),
    );
    const set = (await chat(session.token, "rough night")).body.update.question;
    ctx.setNow(utc("10:01"));
    ctx.openrouter.script(say("I am here with you."));

    const res = await answer(
      session.token,
      set.id,
      [{ itemId: set.items[0].id, text: "I want to hurt myself", skipped: false }],
      "home",
    );

    expect(res.status).toBe(200);
    const lines = doctorLines(res.body.messages);
    expect(lines.length).toBeGreaterThan(0);
    expect(lines.map((m: any) => m.safetyOrigin)).toEqual(lines.map(() => "home"));
  });

  it("marks a line from a question answered in the chat as chat", async () => {
    const { token, set } = await asked();
    ctx.setNow(utc("10:01"));

    const partial = await answer(token, set.id, fever(set), "chat");
    expect(doctorLines(partial.body.messages).map((m: any) => m.safetyOrigin)).toEqual(["chat"]);
  });

  it("marks a line from an answer of an app that does not say where as home", async () => {
    const { token, set } = await asked();
    ctx.setNow(utc("10:01"));

    const res = await answer(token, set.id, fever(set));

    expect(doctorLines(res.body.messages).map((m: any) => m.safetyOrigin)).toEqual(["home"]);
  });

  it("treats an unknown surface as one that was not given", async () => {
    const { token, set } = await asked();
    ctx.setNow(utc("10:01"));

    const res = await answer(token, set.id, fever(set), "watch");

    expect(res.status).toBe(200);
    expect(doctorLines(res.body.messages).map((m: any) => m.safetyOrigin)).toEqual(["home"]);
  });

  it("marks a line from an onboarding answer as onboarding, whatever surface the app names", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-10-20" });
    ctx.setNow(utc("10:00"));
    const three = ["How is he today?", "Bedtime?", "Naps?"].map((text) => ({ text, options: ["A", "B"] }));
    ctx.openrouter.script(calls(tool("ask_question", { questions: three })));
    const { question: set } = (
      await request("POST", "/api/onboarding/questions", { token: session.token, body: {} })
    ).body;

    ctx.openrouter.script(say("Thanks."));
    const res = await answer(
      session.token,
      set.id,
      set.items.map((item: any, index: number) => ({
        itemId: item.id,
        ...(index === 0 ? { text: "he has a fever of 38.4" } : { option: "A" }),
        skipped: false,
      })),
      "home",
    );

    expect(res.status).toBe(200);
    expect(doctorLines(res.body.messages).map((m: any) => m.safetyOrigin)).toEqual(["onboarding"]);
  });

  // LUL-87: the new tiers' lines are tagged like the others.
  it("marks an emergency-tier line from a Home answer as home", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(
      calls(tool("ask_question", { questions: [{ text: "How is he now?", options: ["Fine", "Not great"], allowText: true }] })),
      say("One question."),
    );
    const set = (await chat(session.token, "he seems off today")).body.update.question;
    ctx.setNow(utc("10:01"));
    ctx.openrouter.script(say("Please get help now."));

    const res = await answer(
      session.token,
      set.id,
      [{ itemId: set.items[0].id, text: "he went floppy and had a fit", skipped: false }],
      "home",
    );

    expect(res.status).toBe(200);
    expect(doctorLines(res.body.messages)).toMatchObject([
      {
        safetyOrigin: "home",
        text: "This needs urgent help. Call emergency services now, or go straight to the ER.",
      },
    ]);
  });

  it("marks a meningitis-tier line from a chat message as chat", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("I hear you."));

    const res = await chat(session.token, "red rash on his tummy, is this meningitis?");

    const lines = doctorLines(res.body.messages);
    expect(lines).toHaveLength(1);
    expect(lines[0].safetyOrigin).toBe("chat");
    expect(lines[0].text).toMatch(/^If you think it could be meningitis or sepsis, trust your instinct/);
    const thread = await request("GET", "/api/chat", { token: session.token });
    expect(doctorLines(thread.body).map((m: any) => m.safetyOrigin)).toEqual(["chat"]);
  });

  // LUL-88, LUL-89, LUL-90: negation, a bruise from a bump, and vague wording, end to end.
  it.each([
    ["he doesn't have a stiff neck", null],
    ["it looks like a bruise from where he bumped his head", null],
    ["she's not herself, just lying there", "This can need a doctor's eye."],
    ["he's hard to wake and has a fever", "This needs urgent help."],
  ] as [string, string | null][])("judges a chat message: %s", async (text, start) => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Noted."));

    const res = await chat(session.token, text);

    const lines = doctorLines(res.body.messages);
    if (start === null) {
      expect(lines).toEqual([]);
    } else {
      expect(lines).toHaveLength(1);
      expect(lines[0].safetyOrigin).toBe("chat");
      expect(lines[0].text.startsWith(start)).toBe(true);
    }
  });

  // LUL-87 (P&D): "won't wake for the dream feed" is normal deep sleep from 3 months, a warning sign under.
  it.each([
    ["2026-06-01", 0],
    ["2026-10-20", 1],
  ])("judges a chat 'won't wake for the dream feed' by age (born %s)", async (birthDate, count) => {
    const session = await ctx.signInReady({ birthDate });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Noted."));

    const res = await chat(session.token, "he won't wake for the dream feed");

    expect(doctorLines(res.body.messages)).toHaveLength(count);
  });

  it.each([
    ["2026-06-01", 0],
    ["2026-10-20", 1],
  ])("judges a Home answer 'won't wake for the dream feed' by age (born %s)", async (birthDate, count) => {
    const session = await ctx.signInReady({ birthDate });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(
      calls(tool("ask_question", { questions: [{ text: "How was the night?", options: ["Fine", "Not great"], allowText: true }] })),
      say("One question."),
    );
    const set = (await chat(session.token, "long night")).body.update.question;
    ctx.setNow(utc("10:01"));
    ctx.openrouter.script(say("Thanks."));

    const res = await answer(
      session.token,
      set.id,
      [{ itemId: set.items[0].id, text: "he won't wake for the dream feed", skipped: false }],
      "home",
    );

    expect(res.status).toBe(200);
    expect(doctorLines(res.body.messages)).toHaveLength(count);
    if (count) expect(doctorLines(res.body.messages)[0].safetyOrigin).toBe("home");
  });

  // LUL-87 (P&D): a preterm baby is judged by the younger of corrected and actual age.
  // Born 2026-08-30 (100 days on 2026-12-08), due 2026-10-25 (44 days corrected).
  it.each([
    ["he has a fever of 38.5", "A fever under 3 months always needs a doctor."],
    ["he won't wake for the dream feed", "This can need a doctor's eye."],
  ])("judges a preterm baby by corrected age in chat: %s", async (text, start) => {
    const session = await ctx.signInReady({ birthDate: "2026-08-30", dueDate: "2026-10-25" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Noted."));

    const res = await chat(session.token, text);

    const lines = doctorLines(res.body.messages);
    expect(lines).toHaveLength(1);
    expect(lines[0].text.startsWith(start)).toBe(true);
  });

  it("judges a preterm baby by corrected age in a Home answer", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-08-30", dueDate: "2026-10-25" });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(
      calls(tool("ask_question", { questions: [{ text: "How is he?", options: ["Fine", "Not great"], allowText: true }] })),
      say("One question."),
    );
    const set = (await chat(session.token, "he seems off")).body.update.question;
    ctx.setNow(utc("10:01"));
    ctx.openrouter.script(say("Thanks."));

    const res = await answer(
      session.token,
      set.id,
      [{ itemId: set.items[0].id, text: "he has a fever of 38.5", skipped: false }],
      "home",
    );

    expect(res.status).toBe(200);
    expect(doctorLines(res.body.messages)).toMatchObject([
      { text: "A fever under 3 months always needs a doctor. Please call your doctor or the out-of-hours line now." },
    ]);
  });

  it("adds no doctor line for a decision answered on Home", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-10-20" });
    ctx.setNow(utc("15:02"));
    ctx.openrouter.script(calls(reply("Letting him sleep.")));

    const res = await push(session.token, [
      event("decision", at("15:02"), { choice: "let_sleep", promptId: "nap-3:should_wake_by" }),
    ]);

    expect(res.status).toBe(200);
    const rows = await ctx.db.select().from(chatMessage).orderBy(asc(chatMessage.seq));
    expect(rows.filter((row) => (row.content as any)?.safety === "doctor")).toEqual([]);
  });

  it("leaves a line stored before LUL-86 untagged", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Poor thing."));
    await chat(session.token, "He has a fever of 38.5");
    // What an older server wrote: the same row with no origin.
    const rows = await ctx.db.select().from(chatMessage);
    for (const row of rows) {
      const content = row.content as Record<string, unknown>;
      if (content.safety !== "doctor") continue;
      const { origin: _origin, ...old } = content;
      await ctx.db.update(chatMessage).set({ content: old }).where(eqId(row.id));
    }

    const thread = await request("GET", "/api/chat", { token: session.token });
    const [line] = doctorLines(thread.body);
    expect(line).toMatchObject({ safety: "doctor" });
    expect(line).not.toHaveProperty("safetyOrigin");
  });

  // LUL-94: multi-message head-injury tier end-to-end (chat turn + persistAnswersWithoutModel).
  it("LUL-94: combines a head bump with a follow-up sign within 2 hours in chat", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(say("Keep an eye on him."));
    const first = await chat(session.token, "he bumped his head on the cot");
    expect(doctorLines(first.body.messages)).toEqual([]);

    ctx.setNow(utc("11:30"));
    ctx.openrouter.script(say("Check on him."));
    const second = await chat(session.token, "now he's drowsy");
    const lines = doctorLines(second.body.messages);
    expect(lines).toHaveLength(1);
    expect(lines[0].safetyOrigin).toBe("chat");
    expect(lines[0].text).toMatch(/^This needs urgent help\./);
  });

  it("LUL-94: resolves pronoun 'banged it again yesterday and is drowsy' after 'he hit his head' within 2 hours", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(say("Keep an eye on him."));
    await chat(session.token, "he hit his head");

    ctx.setNow(utc("10:20"));
    ctx.openrouter.script(say("Let's check."));
    const second = await chat(session.token, "banged it again yesterday and is drowsy");
    const lines = doctorLines(second.body.messages);
    expect(lines).toHaveLength(1);
    expect(lines[0].text).toMatch(/^This needs urgent help\./);
  });

  it("LUL-94: does not combine head bump and sign more than 2 hours apart", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(say("Keep an eye on him."));
    await chat(session.token, "he bumped his head on the cot");

    ctx.setNow(utc("12:01"));
    ctx.openrouter.script(say("Might be nap time."));
    const second = await chat(session.token, "now he's drowsy");
    expect(doctorLines(second.body.messages)).toEqual([]);
  });

  it("LUL-94: keeps non-head-injury tiers per-message and ignores assistant messages", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(say("Monitor the fever."));
    const fever = await chat(session.token, "he has a fever of 39");
    expect(doctorLines(fever.body.messages)).toHaveLength(1);

    ctx.setNow(utc("10:15"));
    ctx.openrouter.script(say("Did he hit his head?"));
    const naps = await chat(session.token, "what about naps?");
    expect(doctorLines(naps.body.messages)).toEqual([]);

    // Assistant asked "Did he hit his head?" — never counts as previous parent message.
    ctx.setNow(utc("10:20"));
    ctx.openrouter.script(say("Sounds like nap time."));
    const drowsy = await chat(session.token, "now he's drowsy");
    expect(doctorLines(drowsy.body.messages)).toEqual([]);
  });

  it("LUL-94: wires previous parent message into persistAnswersWithoutModel fallback path", async () => {
    const session = await ctx.signInReady({ birthDate: "2026-06-01" });
    ctx.setNow(utc("10:00"));
    ctx.openrouter.script(
      calls(
        tool("ask_question", {
          questions: [
            { text: "How is he seeming?", options: ["Fine", "Drowsy"], allowText: true },
            { text: "Any feeding changes?", options: ["Normal", "Less"], allowText: true },
          ],
        }),
      ),
      say("A couple of quick questions."),
    );
    const first = await chat(session.token, "he bumped his head on the cot");
    const set = first.body.update.question;
    expect(set).toBeTruthy();

    // Answer only the first of two questions so !outcome.done triggers persistAnswersWithoutModel().
    ctx.setNow(utc("10:05"));
    const partial = await answer(
      session.token,
      set.id,
      [{ itemId: set.items[0].id, text: "now he's drowsy", skipped: false }],
      "home",
    );
    expect(partial.status).toBe(200);
    const lines = doctorLines(partial.body.messages);
    expect(lines).toHaveLength(1);
    expect(lines[0].safetyOrigin).toBe("home");
    expect(lines[0].text).toMatch(/^This needs urgent help\./);
  });
});
