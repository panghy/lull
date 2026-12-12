import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { plannerState } from "@/lib/db/schema";

import { request, setupApi } from "../harness";
import { calls, tool } from "../openrouter-mock";
import { reply, utc } from "../planner-helpers";

describe("canonical decision banner button labels", () => {
  const ctx = setupApi();

  it("overrides model-written labels (including baby names) with canonical labels across every choice", async () => {
    const session = await ctx.signInReady({ name: "Arden", pronoun: "he" });
    ctx.setNow(utc("15:00"));

    // 1) Wake decision: waking_now, ten_more, let_sleep
    ctx.openrouter.script(
      calls(
        tool("show_decision", {
          text: "Wake Arden by 3:15 to protect bedtime.",
          actions: [
            { label: "Wake Arden now", choice: "waking_now" },
            { label: "10 more min", choice: "ten_more" },
            { label: "Let Arden sleep", choice: "let_sleep" },
          ],
        }),
        reply("Wake Arden soon."),
      ),
    );
    const wake = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "Should I wake Arden?" },
    });
    expect(wake.status).toBe(200);
    expect(wake.body.update.decision.actions).toEqual([
      { id: "WAKING_NOW", label: "Wake now", choice: "waking_now" },
      { id: "TEN_MORE", label: "10 more minutes", choice: "ten_more" },
      { id: "LET_SLEEP", label: "Let him sleep", choice: "let_sleep" },
    ]);

    // Stored planner_state also has the canonical labels (never the baby's name).
    const [stored] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, session.baby.id));
    expect((stored!.decision as { actions?: unknown } | null)?.actions).toEqual([
      { id: "WAKING_NOW", label: "Wake now", choice: "waking_now" },
      { id: "TEN_MORE", label: "10 more minutes", choice: "ten_more" },
      { id: "LET_SLEEP", label: "Let him sleep", choice: "let_sleep" },
    ]);

    // 2) Put-down decision: putting_down, not_tired
    ctx.setNow(utc("17:00"));
    ctx.openrouter.script(
      calls(
        tool("show_decision", {
          text: "Put Arden down now.",
          actions: [
            { label: "Put Arden down now", choice: "putting_down" },
            { label: "Arden is not tired", choice: "not_tired" },
          ],
        }),
        reply("Time for a nap."),
      ),
    );
    const putDown = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "Nap time?" },
    });
    expect(putDown.status).toBe(200);
    expect(putDown.body.update.decision.actions).toEqual([
      { id: "PUTTING_DOWN", label: "Putting down", choice: "putting_down" },
      { id: "NOT_TIRED", label: "Not tired", choice: "not_tired" },
    ]);

    // 3) Dream feed decision: feeding, skip
    ctx.setNow(utc("22:30"));
    ctx.openrouter.script(
      calls(
        tool("show_decision", {
          text: "Dream feed for Arden?",
          actions: [
            { label: "Feeding Arden now", choice: "feeding" },
            { label: "Skip Arden's feed", choice: "skip" },
          ],
        }),
        reply("Dream feed window."),
      ),
    );
    const feed = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "Dream feed?" },
    });
    expect(feed.status).toBe(200);
    expect(feed.body.update.decision.actions).toEqual([
      { id: "FEEDING", label: "Feeding", choice: "feeding" },
      { id: "SKIP", label: "Skip", choice: "skip" },
    ]);
  });

  it.each([
    ["he", "Let him sleep"],
    ["she", "Let her sleep"],
    ["they", "Let them sleep"],
    [null, "Let them sleep"],
  ] as const)("uses the baby's object pronoun (%s -> %s) for let_sleep", async (pronoun, expected) => {
    const session = await ctx.signInReady({ name: "Arden-Bartholomew", pronoun });
    ctx.setNow(utc("15:00"));

    ctx.openrouter.script(
      calls(
        tool("show_decision", {
          text: "Time to wake up soon.",
          actions: [
            { label: "Wake Arden-Bartholomew now", choice: "waking_now" },
            { label: "Let Arden-Bartholomew sleep", choice: "let_sleep" },
          ],
        }),
        reply("Checking in."),
      ),
    );
    const res = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "Should I wake?" },
    });
    expect(res.status).toBe(200);
    expect(res.body.update.decision.actions).toEqual([
      { id: "WAKING_NOW", label: "Wake now", choice: "waking_now" },
      { id: "LET_SLEEP", label: expected, choice: "let_sleep" },
    ]);
    for (const action of res.body.update.decision.actions as { label: string }[]) {
      expect(action.label).not.toContain("Arden");
    }
  });

  it("normalizes already-stored legacy decision button labels on GET /api/plan", async () => {
    const session = await ctx.signInReady({ name: "Arden", pronoun: "she" });
    ctx.setNow(utc("15:00"));

    await ctx.db.insert(plannerState).values({
      babyId: session.baby.id,
      decision: {
        id: "nap-2:should_wake_by",
        text: "Wake Arden by 3:15 to protect bedtime.",
        actions: [
          { id: "WAKING_NOW", label: "Wake Arden now", choice: "waking_now" },
          { id: "TEN_MORE", label: "10 more min", choice: "ten_more" },
          { id: "LET_SLEEP", label: "Let Arden sleep", choice: "let_sleep" },
        ],
        shownAt: utc("15:00"),
      },
    });

    const pulled = await request("GET", "/api/plan", { token: session.token });
    expect(pulled.status).toBe(200);
    expect(pulled.body.decision.actions).toEqual([
      { id: "WAKING_NOW", label: "Wake now", choice: "waking_now" },
      { id: "TEN_MORE", label: "10 more minutes", choice: "ten_more" },
      { id: "LET_SLEEP", label: "Let her sleep", choice: "let_sleep" },
    ]);
  });
});
