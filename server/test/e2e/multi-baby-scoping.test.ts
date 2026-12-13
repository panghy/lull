import { randomUUID } from "node:crypto";

import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { event, plan as planTable, plannerState } from "@/lib/db/schema";
import { replan, runPendingReplan } from "@/lib/planner";
import { claimCall, markPending } from "@/lib/planner/state";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event as makeEvent, plan, reply, row, utc } from "../planner-helpers";

describe("multi-baby scoping across events, sync, planner, chat, and questions", () => {
  const ctx = setupApi();

  /** Creates a family ready to plan with two babies: Milo (oldest) and Mia (second). */
  async function twoBabies() {
    const session = await ctx.signInReady();
    await ctx.advance(1_000);
    const created = await request("POST", "/api/babies", {
      token: session.token,
      body: {
        name: "Mia",
        pronoun: "she",
        birthDate: "2026-10-01",
        feedingTypes: ["breast"],
      },
    });
    expect(created.status).toBe(201);
    return {
      token: session.token as string,
      familyId: session.family.id as string,
      miloId: session.baby.id as string,
      miaId: created.body.baby.id as string,
    };
  }

  function samplePlan(why: string) {
    return plan([
      row("nap-2", "nap", at("14:00"), at("14:15"), at("14:30"), why),
      row("feed-1", "feed", at("15:00"), at("15:15"), at("15:30"), why),
      row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), why),
    ]);
  }

  it("isolates events and sync cursors per baby, rejects cross-baby ids, and keeps header-less reads on oldest baby", async () => {
    const { token, miloId, miaId } = await twoBabies();
    ctx.setNow(utc("12:00"));

    const miloFeed = makeEvent("feed_bottle", at("11:00"), { milk: "formula", takenMl: 120 });
    const miaDiaper = makeEvent("diaper", at("11:30"), { kind: "wet" });

    ctx.openrouter.script(
      calls(samplePlan("Milo plan."), reply("Milo logged.")),
      calls(samplePlan("Mia plan."), reply("Mia logged.")),
    );

    const pushMilo = await request("POST", "/api/events", {
      token,
      headers: { "X-Lull-Baby": miloId },
      body: { events: [miloFeed] },
    });
    expect(pushMilo.status).toBe(200);
    expect(pushMilo.body.results[0].status).toBe("created");
    expect(pushMilo.body.results[0].event.babyId).toBe(miloId);

    const pushMia = await request("POST", "/api/events", {
      token,
      headers: { "X-Lull-Baby": miaId },
      body: { events: [miaDiaper] },
    });
    expect(pushMia.status).toBe(200);
    expect(pushMia.body.results[0].status).toBe("created");
    expect(pushMia.body.results[0].event.babyId).toBe(miaId);

    // Pushing Milo's event UUID under Mia's header is rejected (id_in_use) and never moved.
    const steal = await request("POST", "/api/events", {
      token,
      headers: { "X-Lull-Baby": miaId },
      body: { events: [{ ...miloFeed, payload: { milk: "formula", takenMl: 999 } }] },
    });
    expect(steal.status).toBe(200);
    expect(steal.body.results[0]).toMatchObject({
      id: miloFeed.id,
      status: "rejected",
      error: { code: "id_in_use" },
    });
    const [miloStored] = await ctx.db.select().from(event).where(eq(event.id, miloFeed.id));
    expect(miloStored!.babyId).toBe(miloId);
    expect(miloStored!.payload).toEqual({ milk: "formula", takenMl: 120 });

    // Editing or deleting Milo's event under Mia's header returns 404 not_found.
    const crossPatch = await request("PATCH", `/api/events/${miloFeed.id}`, {
      token,
      headers: { "X-Lull-Baby": miaId },
      body: { payload: { milk: "formula", takenMl: 200 } },
    });
    expect(crossPatch.status).toBe(404);
    expect(crossPatch.body.error.code).toBe("not_found");

    const crossDelete = await request("DELETE", `/api/events/${miloFeed.id}`, {
      token,
      headers: { "X-Lull-Baby": miaId },
    });
    expect(crossDelete.status).toBe(404);
    expect(crossDelete.body.error.code).toBe("not_found");

    // GET /api/sync returns only the selected baby's events and profile.
    const syncMia = await request("GET", "/api/sync", {
      token,
      headers: { "X-Lull-Baby": miaId },
    });
    expect(syncMia.status).toBe(200);
    expect(syncMia.body.baby.id).toBe(miaId);
    expect(syncMia.body.events.map((e: { id: string }) => e.id)).toEqual([miaDiaper.id]);

    const syncMilo = await request("GET", "/api/sync", {
      token,
      headers: { "X-Lull-Baby": miloId },
    });
    expect(syncMilo.status).toBe(200);
    expect(syncMilo.body.baby.id).toBe(miloId);
    expect(syncMilo.body.events.map((e: { id: string }) => e.id)).toEqual([miloFeed.id]);

    // Header-less GET /api/sync falls back to the oldest baby (Milo).
    const syncDefault = await request("GET", "/api/sync", { token });
    expect(syncDefault.status).toBe(200);
    expect(syncDefault.body.baby.id).toBe(miloId);
    expect(syncDefault.body.events.map((e: { id: string }) => e.id)).toEqual([miloFeed.id]);
  });

  it("refuses header-less writes at 2+ babies with 409 app_update_required and unknown X-Lull-Baby with 404 baby_not_found", async () => {
    const { token, miloId } = await twoBabies();
    ctx.setNow(utc("12:00"));

    const feed = makeEvent("feed_bottle", at("11:00"), { milk: "formula", takenMl: 100 });
    ctx.openrouter.script(calls(samplePlan("Milo."), reply("Ok.")));
    await request("POST", "/api/events", {
      token,
      headers: { "X-Lull-Baby": miloId },
      body: { events: [feed] },
    });

    // Header-less writes across every baby-scoped write endpoint -> 409 app_update_required.
    const headerlessWrites = [
      request("POST", "/api/events", { token, body: { events: [makeEvent("diaper", at("12:00"), { kind: "wet" })] } }),
      request("PATCH", `/api/events/${feed.id}`, { token, body: { payload: { milk: "formula", takenMl: 110 } } }),
      request("DELETE", `/api/events/${feed.id}`, { token }),
      request("POST", "/api/plan", { token, body: { reason: "manual" } }),
      request("POST", "/api/chat", { token, body: { text: "Hello" } }),
      request("POST", "/api/onboarding/questions", { token, body: {} }),
      request("POST", `/api/questions/${randomUUID()}/answers`, {
        token,
        body: { answers: [{ itemId: "q1", option: "Yes" }] },
      }),
    ];
    for (const res of await Promise.all(headerlessWrites)) {
      expect(res.status).toBe(409);
      expect(res.body.error).toEqual({
        code: "app_update_required",
        message: "Update Lull to use more than one baby.",
      });
    }

    // Unknown X-Lull-Baby across reads and writes -> 404 baby_not_found.
    const gone = randomUUID();
    const missingBabyCalls = [
      request("GET", "/api/sync", { token, headers: { "X-Lull-Baby": gone } }),
      request("GET", "/api/plan", { token, headers: { "X-Lull-Baby": gone } }),
      request("GET", "/api/chat", { token, headers: { "X-Lull-Baby": gone } }),
      request("POST", "/api/events", {
        token,
        headers: { "X-Lull-Baby": gone },
        body: { events: [makeEvent("diaper", at("12:00"), { kind: "wet" })] },
      }),
      request("POST", "/api/plan", { token, headers: { "X-Lull-Baby": gone }, body: { reason: "manual" } }),
      request("POST", "/api/chat", { token, headers: { "X-Lull-Baby": gone }, body: { text: "Hi" } }),
    ];
    for (const res of await Promise.all(missingBabyCalls)) {
      expect(res.status).toBe(404);
      expect(res.body.error.code).toBe("baby_not_found");
    }
  });

  it("isolates plans, debounce timers, chat threads, and questions per baby, and no-ops deferred work if a baby is deleted", async () => {
    const { token, miloId, miaId } = await twoBabies();
    ctx.setNow(utc("12:00"));

    // 1) Plan for Mia uses Mia's name in context and leaves Milo without a plan.
    ctx.openrouter.script(calls(samplePlan("Mia's wake windows."), reply("Mia's plan is ready.")));
    const miaPlan = await request("POST", "/api/plan", {
      token,
      headers: { "X-Lull-Baby": miaId },
      body: { reason: "manual" },
    });
    expect(miaPlan.status).toBe(200);
    expect(miaPlan.body.plan.rows[0].why).toBe("Mia's wake windows.");
    expect(ctx.openrouter.chats.at(-1)!.context.baby.name).toBe("Mia");

    const miloPlan = await request("GET", "/api/plan", {
      token,
      headers: { "X-Lull-Baby": miloId },
    });
    expect(miloPlan.status).toBe(200);
    expect(miloPlan.body.plan).toBeUndefined();

    // 2) Chat and questions for Mia stay separate from Milo; Milo cannot answer Mia's question.
    ctx.openrouter.script(
      calls(
        tool("ask_question", {
          questions: [{ text: "How did Mia sleep?", options: ["Great", "Rough"] }],
          expiresInMin: 15,
        }),
        reply("Checking on Mia."),
      ),
      say("Thanks for answering about Mia."),
    );
    const miaChat = await request("POST", "/api/chat", {
      token,
      headers: { "X-Lull-Baby": miaId },
      body: { text: "How is Mia doing?" },
    });
    expect(miaChat.status).toBe(200);
    const questionId = miaChat.body.update.question.id as string;
    const itemId = miaChat.body.update.question.items[0].id as string;

    const miloChatList = await request("GET", "/api/chat", {
      token,
      headers: { "X-Lull-Baby": miloId },
    });
    expect(miloChatList.body).toEqual([]);

    const miaChatList = await request("GET", "/api/chat", {
      token,
      headers: { "X-Lull-Baby": miaId },
    });
    expect(miaChatList.body.length).toBeGreaterThan(0);

    // Answering Mia's question under Milo's header returns 404 not_found.
    const wrongBabyAnswer = await request("POST", `/api/questions/${questionId}/answers`, {
      token,
      headers: { "X-Lull-Baby": miloId },
      body: { answers: [{ itemId, option: "Great" }] },
    });
    expect(wrongBabyAnswer.status).toBe(404);
    expect(wrongBabyAnswer.body.error.code).toBe("not_found");

    // Answering under Mia's header succeeds.
    const rightBabyAnswer = await request("POST", `/api/questions/${questionId}/answers`, {
      token,
      headers: { "X-Lull-Baby": miaId },
      body: { answers: [{ itemId, option: "Great" }] },
    });
    expect(rightBabyAnswer.status).toBe(200);

    // 3) Queue a debounced event for Mia (inside the 20 s debounce window after Mia's manual plan),
    //    then delete Mia BEFORE the 20 s timer fires -> deferred job cleanly no-ops (no error, no
    //    planner call, Milo untouched).
    await ctx.advance(2_000);
    const pendingPush = await request("POST", "/api/events", {
      token,
      headers: { "X-Lull-Baby": miaId },
      body: { events: [makeEvent("diaper", at("12:00"), { kind: "wet" })] },
    });
    expect(pendingPush.status).toBe(200);
    const [miaStateBeforeDelete] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, miaId));
    expect(miaStateBeforeDelete!.pendingSince).not.toBeNull();

    const chatsBeforeDelete = ctx.openrouter.chats.length;
    const del = await request("DELETE", `/api/babies/${miaId}`, { token });
    expect(del.status).toBe(204);

    // Advance past the 20 s debounce window: deferred runPendingReplan + compactIfNeeded no-op.
    await ctx.advance(30_000);
    expect(ctx.openrouter.chats.length).toBe(chatsBeforeDelete);
    expect(
      await ctx.db.select().from(plannerState).where(eq(plannerState.babyId, miaId)),
    ).toEqual([]);
  });

  it("cleanly no-ops in-flight turns, markPending, claimCall, and runPendingReplan when a baby is deleted", async () => {
    const { token, familyId, miloId, miaId } = await twoBabies();
    ctx.setNow(utc("12:00"));

    // 1) Delete Mia WHILE her OpenRouter planner turn is in flight: the turn discards cleanly
    //    without an FK error and never saves a plan or touches Milo.
    ctx.openrouter.script({
      calls: [samplePlan("Mia's stale plan."), reply("Done.")],
      during: async () => {
        const del = await request("DELETE", `/api/babies/${miaId}`, { token });
        expect(del.status).toBe(204);
      },
    });
    const inFlight = await request("POST", "/api/events", {
      token,
      headers: { "X-Lull-Baby": miaId },
      body: { events: [makeEvent("diaper", at("12:00"), { kind: "wet" })] },
    });
    // Event push already committed before the delete; planner turn discarded cleanly (no 500).
    expect(inFlight.status).toBe(200);
    expect(await ctx.db.select().from(planTable).where(eq(planTable.babyId, miaId))).toEqual([]);
    expect(await ctx.db.select().from(planTable).where(eq(planTable.babyId, miloId))).toEqual([]);

    // 2) markPending, claimCall, and runPendingReplan for the deleted baby all no-op cleanly.
    const pendingDue = await markPending(ctx.db, miaId, [randomUUID()], ctx.now());
    expect(pendingDue).toBeNull();

    const claimed = await claimCall(ctx.db, miaId, ctx.now(), true);
    expect(claimed.claimed).toBe(false);

    const ran = await runPendingReplan(familyId, miaId);
    expect(ran).toBe(false);

    const chatsBeforeReplan = ctx.openrouter.chats.length;
    const replanned = await replan(familyId, { kind: "manual" }, miaId);
    expect(replanned).toEqual({ plan: null, outcome: "unchanged" });
    expect(ctx.openrouter.chats.length).toBe(chatsBeforeReplan);

    expect(
      await ctx.db.select().from(plannerState).where(eq(plannerState.babyId, miaId)),
    ).toEqual([]);
  });
});
