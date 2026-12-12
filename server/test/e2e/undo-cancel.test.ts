/**
 * Undo cancels pending and in-flight planner turns:
 * - Logging an event and tapping Undo (deleting it) within the debounce window drops it from
 *   the pending batch and skips the turn if nothing else is pending (0 model calls).
 * - Tapping Undo while an event's model call is in flight aborts the call (or discards its
 *   result at commit time if a response already arrived), logs the call/cost, saves no plan,
 *   and triggers no second re-plan for the deletion itself.
 * - Deleting an older event that was already part of a plan still triggers a normal re-plan.
 */
import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { chatMessage, event as eventTable, llmCall, plan as planTable, plannerState } from "@/lib/db/schema";
import { onPlanSaved } from "@/lib/planner";

import { request, setupApi } from "../harness";
import { calls, say } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

describe("undo cancels pending and in-flight planner turns", () => {
  const ctx = setupApi();

  const DAY = (why = "Midday nap.") => [
    row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), why),
    row("nap-3", "nap", at("15:00"), at("15:15"), at("15:30"), "Afternoon nap."),
    row("nap-4", "nap", at("17:15"), at("17:30"), at("17:45"), "Catnap."),
    row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Target bedtime."),
  ];

  async function withPlan() {
    const { token } = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    const morning = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));
    ctx.openrouter.script(calls(plan(DAY("Initial plan."), "Initial status."), reply("All set.")));
    await push(token, [morning]);
    return { token, morning };
  }

  it("makes 0 model calls when an event is logged and undone within the debounce window", async () => {
    const { token } = await withPlan();
    const callsBefore = ctx.openrouter.chats.length;
    const plansBefore = (await ctx.db.select().from(planTable)).length;

    // 5 seconds into the 20 s debounce window: event is queued as pending.
    ctx.setNow(new Date(Date.parse(utc("11:00")) + 5_000).toISOString());
    const accidental = event("cue", at("11:00"), { kind: "yawning" });
    await push(token, [accidental]);
    expect((await ctx.db.select().from(plannerState))[0]!.pendingEventIds).toContain(accidental.id);

    // 3 seconds later: parent taps Undo (DELETE /api/events/:id).
    ctx.setNow(new Date(Date.parse(utc("11:00")) + 8_000).toISOString());
    const del = await request("DELETE", `/api/events/${accidental.id}`, { token });
    expect(del.status).toBe(200);

    // Pending batch is now empty, and advancing past the debounce window makes 0 model calls.
    const [state] = await ctx.db.select().from(plannerState);
    expect(state!.pendingSince).toBeNull();
    expect(state!.pendingEventIds).toEqual([]);

    await ctx.advance(25_000);
    expect(ctx.openrouter.chats).toHaveLength(callsBefore);
    expect((await ctx.db.select().from(planTable)).length).toBe(plansBefore);
  });

  it("makes 0 model calls when undone within the debounce window via a deletedAt push", async () => {
    const { token } = await withPlan();
    const callsBefore = ctx.openrouter.chats.length;

    ctx.setNow(new Date(Date.parse(utc("11:00")) + 4_000).toISOString());
    const accidental = event("cue", at("11:00"), { kind: "yawning" });
    await push(token, [accidental]);

    const delAt = new Date(Date.parse(utc("11:00")) + 7_000).toISOString();
    ctx.setNow(delAt);
    const delPush = await request("POST", "/api/events", {
      token,
      body: { events: [{ ...accidental, deletedAt: delAt }] },
    });
    expect(delPush.status).toBe(200);

    const [state] = await ctx.db.select().from(plannerState);
    expect(state!.pendingSince).toBeNull();
    expect(state!.pendingEventIds).toEqual([]);

    await ctx.advance(25_000);
    expect(ctx.openrouter.chats).toHaveLength(callsBefore);
  });

  it("drops only the undone event from a multi-event pending batch and still plans the rest", async () => {
    const { token } = await withPlan();
    const callsBefore = ctx.openrouter.chats.length;

    ctx.setNow(new Date(Date.parse(utc("11:00")) + 4_000).toISOString());
    const keep = event("cue", at("11:00"), { kind: "yawning" });
    const undo = event("cue", at("11:00"), { kind: "rubbing_eyes" });
    await push(token, [keep, undo]);

    ctx.setNow(new Date(Date.parse(utc("11:00")) + 7_000).toISOString());
    await request("DELETE", `/api/events/${undo.id}`, { token });

    const [state] = await ctx.db.select().from(plannerState);
    expect(state!.pendingSince).not.toBeNull();
    expect(state!.pendingEventIds).toEqual([keep.id]);

    ctx.openrouter.script(calls(plan(DAY("Planned for yawning."), "Nap soon."), reply("Noted.")));
    await ctx.advance(25_000);
    expect(ctx.openrouter.chats).toHaveLength(callsBefore + 1);
    const trigger = String(ctx.openrouter.chats.at(-1)!.last.content);
    expect(trigger).toContain("yawning");
    expect(trigger).not.toContain("rubbing eyes");
  });

  it("aborts an in-flight model call on undo, logs the cancelled call, saves no plan, and makes no second call", async () => {
    const { token } = await withPlan();
    const callsBefore = ctx.openrouter.chats.length;
    const plansBefore = (await ctx.db.select().from(planTable)).length;
    const chatBefore = (await ctx.db.select().from(chatMessage)).length;

    // Outside the debounce window so the event triggers an immediate in-flight model call.
    ctx.setNow(utc("11:10"));
    const accidental = event("sleep", at("11:10"), {});
    let undoStatus = 0;

    ctx.openrouter.script({
      ...calls(plan(DAY("Should be discarded."), "Discarded status."), reply("Discarded.")),
      during: async () => {
        ctx.setNow(new Date(Date.parse(utc("11:10")) + 2_000).toISOString());
        const del = await request("DELETE", `/api/events/${accidental.id}`, { token });
        undoStatus = del.status;
      },
    });

    const pushed = await push(token, [accidental]);
    expect(pushed.status).toBe(200);
    expect(undoStatus).toBe(200);

    // Only the aborted call was attempted; no second call for the deletion.
    await ctx.advance(25_000);
    expect(ctx.openrouter.chats).toHaveLength(callsBefore + 1);

    // The cancelled call is logged in llm_call.
    const logged = await ctx.db.select().from(llmCall);
    expect(logged.at(-1)!.outcome).toBe("cancelled");

    // No new plan, no status overwrite, no chat rows added for the discarded turn.
    expect((await ctx.db.select().from(planTable)).length).toBe(plansBefore);
    expect((await ctx.db.select().from(chatMessage)).length).toBe(chatBefore);
    expect((await ctx.db.select().from(plannerState))[0]!.statusLine).toBe("Initial status.");
  });

  it("discards the result at commit time and logs cost if the trigger event was deleted on another instance", async () => {
    const { token } = await withPlan();
    const callsBefore = ctx.openrouter.chats.length;
    const plansBefore = (await ctx.db.select().from(planTable)).length;
    const chatBefore = (await ctx.db.select().from(chatMessage)).length;

    ctx.setNow(utc("11:10"));
    const accidental = event("sleep", at("11:10"), {});

    // Simulate a second serverless instance deleting the row in DB while the model finishes
    // (no in-process AbortController fires, so OpenRouter returns a full response with cost).
    ctx.openrouter.script({
      ...calls(plan(DAY("Should be discarded."), "Discarded status."), reply("Discarded.")),
      usage: { cost: 0.0042 },
      during: async () => {
        await ctx.db
          .update(eventTable)
          .set({ deletedAt: new Date(Date.parse(utc("11:10")) + 2_000) })
          .where(eq(eventTable.id, accidental.id));
      },
    });

    const pushed = await push(token, [accidental]);
    expect(pushed.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(callsBefore + 1);

    // The model call's cost was logged even though the turn was discarded.
    const logged = await ctx.db.select().from(llmCall);
    expect(Number(logged.at(-1)!.costUsd)).toBeCloseTo(0.0042, 6);

    // Result discarded: no new plan, no status overwrite, no chat rows saved.
    expect((await ctx.db.select().from(planTable)).length).toBe(plansBefore);
    expect((await ctx.db.select().from(chatMessage)).length).toBe(chatBefore);
    expect((await ctx.db.select().from(plannerState))[0]!.statusLine).toBe("Initial status.");
  });

  it("still runs a normal re-plan when deleting an older event (outside and inside debounce)", async () => {
    const { token, morning } = await withPlan();
    const callsBefore = ctx.openrouter.chats.length;
    const plansBefore = (await ctx.db.select().from(planTable)).length;

    // Delete the older morning sleep outside the debounce window -> normal immediate re-plan.
    ctx.setNow(utc("11:10"));
    ctx.openrouter.script(
      calls(plan(DAY("Re-planned without morning nap."), "Updated after delete."), reply("Updated.")),
    );
    const del = await request("DELETE", `/api/events/${morning.id}`, { token });
    expect(del.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(callsBefore + 1);
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("Removed from the log:");
    expect((await ctx.db.select().from(planTable)).length).toBe(plansBefore + 1);

    // Log another event, let its plan commit, then delete it inside the debounce window ->
    // queued and re-planned when the debounce window ends.
    ctx.setNow(utc("11:20"));
    const cue = event("cue", at("11:20"), { kind: "yawning" });
    ctx.openrouter.script(say("Noted yawning."));
    await push(token, [cue]);

    ctx.setNow(new Date(Date.parse(utc("11:20")) + 5_000).toISOString());
    const delCue = await request("DELETE", `/api/events/${cue.id}`, { token });
    expect(delCue.status).toBe(200);
    expect((await ctx.db.select().from(plannerState))[0]!.pendingEventIds).toContain(cue.id);

    ctx.openrouter.script(say("Re-planned after deleting older cue."));
    await ctx.advance(25_000);
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("Removed from the log:");
  });

  it("re-plans when Undo arrives after commit but before the in-flight turn unwinds (Race A)", async () => {
    const { token } = await withPlan();
    const callsBefore = ctx.openrouter.chats.length;

    ctx.setNow(utc("11:10"));
    const accidental = event("sleep", at("11:10"), {});
    let undoStatus = 0;

    // Fire DELETE right after save(tx) commits (inside emitPlanSaved), while the turn is still
    // registered in activeEventTurns.
    const unsub = onPlanSaved(async () => {
      unsub();
      ctx.setNow(new Date(Date.parse(utc("11:10")) + 1_000).toISOString());
      const del = await request("DELETE", `/api/events/${accidental.id}`, { token });
      undoStatus = del.status;
    });

    try {
      ctx.openrouter.script(
        calls(plan(DAY("Planned WITH accidental sleep."), "Asleep status."), reply("Asleep.")),
      );
      const pushed = await push(token, [accidental]);
      expect(pushed.status).toBe(200);
      expect(undoStatus).toBe(200);
    } finally {
      unsub();
    }

    // Because the first turn already committed before Undo arrived, a follow-up re-plan must
    // be pending to undo the stale plan.
    const [state] = await ctx.db.select().from(plannerState);
    expect(state!.pendingSince).not.toBeNull();
    expect(state!.pendingEventIds).toContain(accidental.id);

    ctx.openrouter.script(
      calls(plan(DAY("Re-planned without accidental sleep."), "Awake status."), reply("Fixed.")),
    );
    await ctx.advance(25_000);
    expect(ctx.openrouter.chats).toHaveLength(callsBefore + 2);
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("Removed from the log:");
    expect((await ctx.db.select().from(plannerState))[0]!.statusLine).toBe("Awake status.");
  });

  it("restores earlier pending events and pending_since when a later event turn is cancelled (Race B)", async () => {
    const { token } = await withPlan();
    const callsBefore = ctx.openrouter.chats.length;

    // +5 s: cue C arrives inside the debounce window and becomes pending.
    const cueAt = new Date(Date.parse(utc("11:00")) + 5_000);
    ctx.setNow(cueAt.toISOString());
    const cueC = event("cue", at("11:00"), { kind: "yawning" });
    await push(token, [cueC]);
    expect((await ctx.db.select().from(plannerState))[0]!.pendingEventIds).toContain(cueC.id);

    // +25 s: outside the debounce window (before the deferred timer fires), accidental sleep A
    // arrives and claims the lease (clearing cue C from pending_event_ids). Then A is undone
    // mid-call.
    ctx.setNow(new Date(Date.parse(utc("11:00")) + 25_000).toISOString());
    const sleepA = event("sleep", at("11:00"), {});
    ctx.openrouter.script({
      ...calls(plan(DAY("Should be discarded."), "Discarded."), reply("Discarded.")),
      during: async () => {
        ctx.setNow(new Date(Date.parse(utc("11:00")) + 27_000).toISOString());
        await request("DELETE", `/api/events/${sleepA.id}`, { token });
      },
    });
    const pushed = await push(token, [sleepA]);
    expect(pushed.status).toBe(200);

    // Cue C and its original pending_since must be restored (and sleep A must NOT be pending).
    const [afterCancel] = await ctx.db.select().from(plannerState);
    expect(afterCancel!.pendingSince?.getTime()).toBe(cueAt.getTime());
    expect(afterCancel!.pendingEventIds).toEqual([cueC.id]);

    // Advancing past the debounce window must plan for cue C.
    ctx.openrouter.script(calls(plan(DAY("Planned for cue C."), "Nap soon."), reply("Noted.")));
    await ctx.advance(25_000);
    expect(ctx.openrouter.chats).toHaveLength(callsBefore + 2);
    const trigger = String(ctx.openrouter.chats.at(-1)!.last.content);
    expect(trigger).toContain("yawning");
    expect((await ctx.db.select().from(plannerState))[0]!.statusLine).toBe("Nap soon.");
  });

  it("logs cost and generationId when a response arrives just as the abort signal fires", async () => {
    const { token } = await withPlan();
    const plansBefore = (await ctx.db.select().from(planTable)).length;
    const chatBefore = (await ctx.db.select().from(chatMessage)).length;

    ctx.setNow(utc("11:10"));
    const accidental = event("sleep", at("11:10"), {});

    // Wrap openrouter.chat so the response resolves with real usage & generationId, and the
    // Undo aborts the signal right as the response arrives (before runTurn applies tool calls).
    const realClient = ctx.openrouter;
    const baseOpenRouter = (await import("@/lib/deps")).getDeps().openrouter;
    ctx.useDeps({
      openrouter: {
        ...baseOpenRouter,
        async chat(key, req, opts) {
          const result = await baseOpenRouter.chat(key, req, opts);
          ctx.setNow(new Date(Date.parse(utc("11:10")) + 2_000).toISOString());
          await request("DELETE", `/api/events/${accidental.id}`, { token });
          return result;
        },
      },
    });

    try {
      realClient.script({
        ...calls(plan(DAY("Should be discarded."), "Discarded."), reply("Discarded.")),
        usage: { cost: 0.0051 },
      });
      const pushed = await push(token, [accidental]);
      expect(pushed.status).toBe(200);
    } finally {
      ctx.useDeps({ openrouter: baseOpenRouter });
    }

    const logged = await ctx.db.select().from(llmCall);
    const lastCall = logged.at(-1)!;
    expect(Number(lastCall.costUsd)).toBeCloseTo(0.0051, 6);
    expect(lastCall.generationId).toMatch(/^gen-/);
    expect(lastCall.validation).toBe("cancelled");

    expect((await ctx.db.select().from(planTable)).length).toBe(plansBefore);
    expect((await ctx.db.select().from(chatMessage)).length).toBe(chatBefore);
  });
});
