/**
 * The baby's pronoun: "he", "she" or "they", chosen by the parent. Null means not chosen yet,
 * and a text then says "they".
 *
 * Texts lead with the baby's name ("Wake Milo by 4:00"). A pronoun is for the place where
 * the name was just said, and for a baby that has no name yet.
 */
import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { baby } from "@/lib/db/schema";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

const MALE = /\b(?:he|him|his|he's|himself)\b/i;
const FEMALE = /\b(?:she|her|hers|she's|herself)\b/i;

const patch = (token: string, body: Record<string, unknown>) =>
  request("PATCH", "/api/baby", { token, body });
const chat = (token: string, text: string) =>
  request("POST", "/api/chat", { token, body: { text } });

describe("baby.pronoun", () => {
  const ctx = setupApi();

  it("is null until the parent chooses, wherever the baby is returned", async () => {
    const session = await ctx.signIn();

    expect(session.baby.pronoun).toBeNull();
    const sync = await request("GET", "/api/sync", { token: session.token });
    expect(sync.body.baby.pronoun).toBeNull();
  });

  it.each(["he", "she", "they"])("is set to %s with PATCH /api/baby", async (pronoun) => {
    const session = await ctx.signIn();
    await patch(session.token, { name: "Mila", birthDate: "2026-09-01" });

    const res = await patch(session.token, { pronoun });

    expect(res.status).toBe(200);
    // Nothing else changes: the pronoun can be sent alone.
    expect(res.body.baby).toEqual({
      id: session.baby.id,
      name: "Mila",
      pronoun,
      birthDate: "2026-09-01",
      dueDate: null,
      feedingTypes: [],
    });
    const sync = await request("GET", "/api/sync", { token: session.token });
    expect(sync.body.baby).toEqual(res.body.baby);
    // Another phone of the same parent gets it at sign-in.
    const again = await ctx.signIn();
    expect(again.baby.pronoun).toBe(pronoun);
  });

  it("is set together with the other fields, as onboarding does", async () => {
    const session = await ctx.signIn();

    const res = await patch(session.token, {
      name: "Mila",
      pronoun: "she",
      birthDate: "2026-09-01",
      feedingTypes: ["breast"],
    });

    expect(res.body.baby).toMatchObject({ name: "Mila", pronoun: "she" });
  });

  it("stays when a later change does not send it, and null clears it", async () => {
    const session = await ctx.signIn();
    await patch(session.token, { pronoun: "she" });

    const renamed = await patch(session.token, { name: "Mila" });
    expect(renamed.body.baby.pronoun).toBe("she");

    const cleared = await patch(session.token, { pronoun: null });
    expect(cleared.status).toBe(200);
    expect(cleared.body.baby.pronoun).toBeNull();
  });

  it.each([
    ["another word", "it"],
    ["a capital", "She"],
    ["an empty text", ""],
    ["a number", 1],
    ["a list", ["she"]],
  ])("answers 400 for %s", async (_what, pronoun) => {
    const session = await ctx.signIn();
    await patch(session.token, { pronoun: "she" });

    const res = await patch(session.token, { pronoun });

    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe("invalid_request");
    const sync = await request("GET", "/api/sync", { token: session.token });
    expect(sync.body.baby.pronoun).toBe("she");
  });

  it("cannot hold another value in the database either", async () => {
    const session = await ctx.signIn();

    await expect(
      ctx.db
        .update(baby)
        .set({ pronoun: "it" as never })
        .where(eq(baby.id, session.baby.id)),
    ).rejects.toThrow();
  });
});

describe("the planner writes about the baby by name, and with the pronoun", () => {
  const ctx = setupApi();
  const morning = () => [event("sleep", at("19:30", -1), {}, at("07:00"))];
  const systemOf = (index: number) =>
    String(ctx.openrouter.chats.at(index)!.body.messages[0]!.content);

  it("tells the model the name and the pronoun in the system prompt and in the context", async () => {
    const session = await ctx.signInReady({ name: "Mila", pronoun: "she" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Good morning."));

    await push(session.token, morning());

    const call = ctx.openrouter.chats.at(-1)!;
    expect(systemOf(-1)).toContain("The baby's name is Mila.");
    expect(systemOf(-1)).toContain('lead with the name: "Wake Mila by 4:00"');
    expect(systemOf(-1)).toContain('and then only "she" (she, her)');
    expect(call.context.baby).toMatchObject({ name: "Mila", pronoun: "she" });
    // Nothing the model reads calls her "he": not the prompt, the tools, the context or the
    // trigger.
    expect(JSON.stringify(call.body)).not.toMatch(MALE);
  });

  it("offers tools that name no pronoun, so they fit every baby", async () => {
    const session = await ctx.signInReady({ pronoun: "they" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Good morning."));

    await push(session.token, morning());

    const tools = JSON.stringify(ctx.openrouter.chats.at(-1)!.body.tools);
    expect(tools).not.toMatch(MALE);
    expect(tools).not.toMatch(FEMALE);
  });

  it("says they while no pronoun is chosen", async () => {
    const session = await ctx.signInReady({ pronoun: null });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Good morning."));

    await push(session.token, morning());

    const call = ctx.openrouter.chats.at(-1)!;
    expect(systemOf(-1)).toContain("because the parent has not chosen a pronoun yet");
    expect(call.context.baby.pronoun).toBe("they");
    expect(JSON.stringify(call.body)).not.toMatch(MALE);
    expect(JSON.stringify(call.body)).not.toMatch(FEMALE);
  });

  it("follows a change of the pronoun from the next call on", async () => {
    const session = await ctx.signInReady({ pronoun: null });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Good morning."));
    await push(session.token, morning());
    expect(systemOf(-1)).not.toContain('then only "he"');

    await patch(session.token, { pronoun: "he" });
    ctx.setNow(utc("11:30"));
    ctx.openrouter.script(say("Noted."));
    await push(session.token, [event("diaper", at("11:30"), { kind: "wet" })]);

    expect(systemOf(-1)).toContain('and then only "he" (he, him, his)');
    expect(ctx.openrouter.chats.at(-1)!.context.baby.pronoun).toBe("he");
  });

  it("writes with the pronoun while the baby has no name, and with the name once it has one", async () => {
    const session = await ctx.signInReady({ name: null, pronoun: "she" });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Good morning."));
    await push(session.token, morning());
    expect(systemOf(-1)).toContain("The parent has not given the baby's name yet");
    expect(systemOf(-1)).toContain('("Wake her by 4:00 to protect bedtime.")');

    await patch(session.token, { name: "Mila" });
    ctx.setNow(utc("11:30"));
    ctx.openrouter.script(say("Noted."));
    await push(session.token, [event("diaper", at("11:30"), { kind: "wet" })]);

    expect(systemOf(-1)).toContain("The baby's name is Mila.");
    expect(systemOf(-1)).toContain('("Wake Mila by 4:00 to protect bedtime.")');
  });

  it("asks the onboarding questions by name and with the pronoun", async () => {
    const session = await ctx.signInReady({ name: "Mila", pronoun: "she" });
    const three = ["Wake-up?", "Bedtime?", "Naps?"].map((text) => ({ text, options: ["A", "B"] }));
    ctx.openrouter.script(calls(tool("ask_question", { questions: three })));

    await request("POST", "/api/onboarding/questions", { token: session.token, body: {} });

    const opening = String(ctx.openrouter.chats.at(-1)!.last.content);
    expect(opening).toContain("how many naps Mila takes now");
    expect(opening).toContain("what helps her settle");
    expect(JSON.stringify(ctx.openrouter.chats.at(-1)!.body)).not.toMatch(MALE);
  });

  it.each([
    ["Milo", "he", "Milo is"],
    ["Mila", "she", "Mila is"],
    ["Sam", "they", "Sam is"],
    ["Sam", null, "Sam is"],
    [null, "he", "he is"],
    [null, "she", "she is"],
    [null, "they", "they are"],
    [null, null, "they are"],
  ] as const)("replaces a refused text with a line for %s, %s", async (name, pronoun, who) => {
    const session = await ctx.signInReady({ name, pronoun });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("Add a pillow for longer naps."));

    const res = await chat(session.token, "no settling today");

    expect(res.body.messages.map((m: any) => m.text)).toEqual([
      `I can't advise on medicines or on how ${who} positioned or bedded for sleep. ` +
        "Please ask your doctor or health visitor about that.",
    ]);
  });

  it.each([
    ["Milo", "he", "if Milo is hard to wake or struggles to breathe."],
    ["Mila", "she", "if Mila is hard to wake or struggles to breathe."],
    ["Sam", "they", "if Sam is hard to wake or struggles to breathe."],
    [null, "he", "if he is hard to wake or struggles to breathe."],
    [null, "she", "if she is hard to wake or struggles to breathe."],
    [null, "they", "if they are hard to wake or struggle to breathe."],
    [null, null, "if they are hard to wake or struggle to breathe."],
  ] as const)("writes the doctor line for %s, %s", async (name, pronoun, words) => {
    const session = await ctx.signInReady({ name, pronoun });
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(say("I hope it passes soon."));

    const res = await chat(session.token, "not feeding at all today");

    const doctor = res.body.messages.find((m: any) => m.safety === "doctor");
    expect(doctor.text).toBe(
      "This can need a doctor's eye. Please call your doctor or local health line, and get " +
        `urgent help ${words}`,
    );
  });

  it("writes the doctor line of a half-answered question set the same way", async () => {
    // No model call writes this line: the server shows it at once for a danger answer.
    const session = await ctx.signInReady({ name: null, pronoun: "she" });
    ctx.setNow(utc("10:00"));
    const unwell = [
      { text: "Temperature?", options: ["None", "38 °C or higher"] },
      { text: "Feeding?", options: ["As usual", "Much less or refusing"] },
    ];
    ctx.openrouter.script(
      calls(tool("ask_question", { questions: unwell, expiresInMin: 5 }), reply("Two questions.")),
    );
    const set = (await chat(session.token, "a rough morning")).body.update.question;

    const res = await request("POST", `/api/questions/${set.id}/answers`, {
      token: session.token,
      body: {
        answers: [{ itemId: set.items[1].id, option: "Much less or refusing", skipped: false }],
      },
    });

    expect(res.body.messages).toMatchObject([
      {
        safety: "doctor",
        text:
          "This can need a doctor's eye. Please call your doctor or local health line, and get " +
          "urgent help if she is hard to wake or struggles to breathe.",
      },
    ]);
  });

  it("tells the model what it kept of a started sleep without naming a pronoun", async () => {
    const session = await ctx.signInReady({ pronoun: "she" });
    ctx.setNow(utc("15:10"));
    const nap = event("sleep", at("15:10"), {});
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-3", "nap", at("15:10"), at("16:15"), at("16:45"), "Wake by 4:45.", {
            sleepEventId: nap.id,
          }),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime."),
        ]),
      ),
      say("Asleep at 3:10."),
    );

    await push(session.token, [event("sleep", at("11:25"), {}, at("12:50")), nap]);

    const result = JSON.parse(ctx.openrouter.chats.at(-1)!.last.content!);
    expect(result.note).toBe(
      "nap-3 is the sleep in progress: its start times are the time the sleep started (15:10).",
    );
    expect(JSON.stringify(ctx.openrouter.chats.at(-1)!.body)).not.toMatch(MALE);
  });
});
