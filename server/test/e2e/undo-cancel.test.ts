/**
 * Undo cancels pending and in-flight planner turns:
 * - Logging an event and tapping Undo (deleting it) within the debounce window drops it from
 *   the pending batch and skips the turn if nothing else is pending (0 model calls).
 * - Tapping Undo while an event's model call is in flight aborts the call (or discards its
 *   result at commit time if a response already arrived), logs the call/cost, saves no plan,
 *   and triggers no second re-plan for the deletion itself.
 * - Deleting an older event that was already part of a plan still triggers a normal re-plan.
 */
import { eq, getTableName, type Table } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import type { Db } from "@/lib/db/client";
import { baby, chatMessage, event as eventTable, llmCall, plan as planTable, plannerState } from "@/lib/db/schema";
import { onPlanSaved } from "@/lib/planner";
import { claimCall, markPending } from "@/lib/planner/state";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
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

    // Log an event, then a newer event so the first is genuinely older (not the tip), then delete
    // the older event inside the debounce window -> queued and re-planned when debounce ends.
    ctx.setNow(utc("11:20"));
    const cue = event("cue", at("11:20"), { kind: "yawning" });
    ctx.openrouter.script(say("Noted yawning."));
    await push(token, [cue]);

    ctx.setNow(utc("11:21"));
    const newerDiaper = event("diaper", at("11:21"), { kind: "wet" });
    ctx.openrouter.script(say("Noted diaper."));
    await push(token, [newerDiaper]);

    ctx.setNow(new Date(Date.parse(utc("11:21")) + 5_000).toISOString());
    const delCue = await request("DELETE", `/api/events/${cue.id}`, { token });
    expect(delCue.status).toBe(200);
    expect((await ctx.db.select().from(plannerState))[0]!.pendingEventIds).toContain(cue.id);

    ctx.openrouter.script(say("Re-planned after deleting older cue."));
    await ctx.advance(25_000);
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("Removed from the log:");
  });

  it("re-plans when Undo arrives after commit but before a non-checkpointable in-flight turn unwinds (Race A)", async () => {
    const { token } = await withPlan();
    const callsBefore = ctx.openrouter.chats.length;

    ctx.setNow(utc("11:10"));
    const accidental = event("sleep", at("11:10"), {});
    let undoStatus = 0;

    // Fire DELETE right after save(tx) commits (inside emitPlanSaved), while the turn is still
    // registered in activeEventTurns. Using set_profile_fact disables tip-snap checkpointing so
    // the late-undo fallback (`scheduleLateUndoReplan`) must queue a follow-up re-plan.
    const unsub = onPlanSaved(async () => {
      unsub();
      ctx.setNow(new Date(Date.parse(utc("11:10")) + 1_000).toISOString());
      const del = await request("DELETE", `/api/events/${accidental.id}`, { token });
      undoStatus = del.status;
    });

    try {
      ctx.openrouter.script(
        calls(
          tool("set_profile_fact", { key: "crib_note", value: "sound_machine" }),
          plan(DAY("Planned WITH accidental sleep."), "Asleep status."),
          reply("Asleep."),
        ),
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

  it("claimCall atomically returns the pending ids and pending_since it cleared", async () => {
    await withPlan();
    const [babyRow] = await ctx.db.select().from(baby);
    const babyId = babyRow!.id;
    const t1 = new Date(Date.parse(utc("11:00")) + 5_000);
    const t2 = new Date(Date.parse(utc("11:00")) + 8_000);
    const id1 = event("cue", at("11:00"), { kind: "yawning" }).id;
    const id2 = event("cue", at("11:00"), { kind: "rubbing_eyes" }).id;

    await markPending(ctx.db, babyId, [id1], t1);
    await markPending(ctx.db, babyId, [id2], t2);

    // Inside debounce window: claim fails and returns empty clearedPendingIds without clearing DB.
    const blocked = await claimCall(ctx.db, babyId, t2, false);
    expect(blocked).toEqual({
      claimed: false,
      claimedGeneration: 1,
      clearedPendingIds: [],
      clearedPendingSince: null,
      clearedPendingReason: null,
      previousLastCallAt: null,
    });
    expect((await ctx.db.select().from(plannerState))[0]!.pendingEventIds).toEqual([id1, id2]);

    // Forced call with keepPending: claims, does not clear pending, returns empty cleared lists.
    const kept = await claimCall(ctx.db, babyId, new Date(Date.parse(utc("11:00")) + 9_000), true, {
      keepPending: true,
    });
    expect(kept).toEqual({
      claimed: true,
      claimedGeneration: 1,
      clearedPendingIds: [],
      clearedPendingSince: null,
      clearedPendingReason: null,
      previousLastCallAt: new Date(utc("11:00")),
    });
    expect((await ctx.db.select().from(plannerState))[0]!.pendingEventIds).toEqual([id1, id2]);

    // Release lease and claim outside debounce window: atomically clears and returns [id1, id2] + t1.
    await ctx.db.update(plannerState).set({ leaseUntil: null }).where(eq(plannerState.babyId, babyId));
    const t3 = new Date(Date.parse(utc("11:00")) + 35_000);
    const won = await claimCall(ctx.db, babyId, t3, false);
    expect(won).toEqual({
      claimed: true,
      claimedGeneration: 1,
      clearedPendingIds: [id1, id2],
      clearedPendingSince: t1,
      clearedPendingReason: null,
      previousLastCallAt: new Date(Date.parse(utc("11:00")) + 9_000),
    });
    const [after] = await ctx.db.select().from(plannerState);
    expect(after!.pendingEventIds).toEqual([]);
    expect(after!.pendingSince).toBeNull();
  });

  it("restores an event marked pending right before claimCall when the claiming turn is cancelled", async () => {
    const { token } = await withPlan();
    const [babyRow] = await ctx.db.select().from(baby);
    const babyId = babyRow!.id;

    // Create a live cue in DB (not yet pending). Right as `planAfterEvents` is about to call
    // `claimCall`, inject `markPending` for this cue — reproducing the race between an earlier
    // `readState` and `claimCall`.
    const lateCueAt = new Date(Date.parse(utc("11:00")) + 24_000);
    const lateCue = event("cue", at("11:00"), { kind: "yawning" });
    await ctx.db.insert(eventTable).values({
      id: lateCue.id,
      babyId,
      type: "cue",
      startAt: new Date(lateCue.startAt),
      endAt: null,
      payload: lateCue.payload,
      source: "tap",
      createdAt: lateCueAt,
      updatedAt: lateCueAt,
      deletedAt: null,
      rev: 99,
    });

    let injected = false;
    let txCount = 0;
    const baseDb = ctx.db;
    const raceDb = new Proxy(baseDb, {
      get(target, key) {
        if (key === "transaction") {
          return async (cb: (tx: unknown) => Promise<unknown>, ...rest: unknown[]) => {
            txCount += 1;
            if (txCount >= 2 && !injected) {
              injected = true;
              await markPending(baseDb, babyId, [lateCue.id], lateCueAt);
            }
            return (target.transaction as (...a: unknown[]) => Promise<unknown>)(cb, ...rest);
          };
        }
        if (key === "select") {
          return (...args: unknown[]) => {
            const builder = (target.select as (...a: unknown[]) => object)(...args);
            return new Proxy(builder, {
              get(inner, innerKey) {
                if (innerKey !== "from") {
                  const v = Reflect.get(inner, innerKey) as unknown;
                  return typeof v === "function" ? v.bind(inner) : v;
                }
                return (table: Table) => {
                  const res = (inner as { from: (t: Table) => object }).from(table);
                  if (getTableName(table) === "planner_state" && !injected) {
                    // Wrap `then` on the planner_state read so right AFTER `beforeClaim` finishes
                    // (before `claimCall` runs), `lateCue` is marked pending.
                    const wrap = (obj: object): object =>
                      new Proxy(obj, {
                        get(t, k) {
                          if (k === "then") {
                            const then = Reflect.get(t, k) as (...a: unknown[]) => unknown;
                            return (onF?: (v: unknown) => unknown, onR?: (e: unknown) => unknown) =>
                              then.call(
                                t,
                                async (val: unknown) => {
                                  if (!injected) {
                                    injected = true;
                                    await markPending(baseDb, babyId, [lateCue.id], lateCueAt);
                                  }
                                  return onF ? onF(val) : val;
                                },
                                onR,
                              );
                          }
                          const v = Reflect.get(t, k) as unknown;
                          if (typeof v !== "function") return v;
                          return (...a: unknown[]) => {
                            const next = (v as (...x: unknown[]) => unknown).apply(t, a);
                            return next && typeof next === "object" ? wrap(next) : next;
                          };
                        },
                      });
                    return wrap(res);
                  }
                  return res;
                };
              },
            });
          };
        }
        const v = Reflect.get(target, key) as unknown;
        return typeof v === "function" ? v.bind(target) : v;
      },
    }) as Db;

    ctx.setNow(new Date(Date.parse(utc("11:00")) + 25_000).toISOString());
    // Use a cue (not a sleep) so `planAfterEvents` does only one `readState` before `claimCall`
    // (before the fix), letting `raceDb` inject `lateCue` right between `readState` and `claimCall`.
    const cueA = event("cue", at("11:00"), { kind: "rubbing_eyes" });
    ctx.useDeps({ db: raceDb });
    try {
      ctx.openrouter.script({
        ...calls(plan(DAY("Should be discarded."), "Discarded."), reply("Discarded.")),
        during: async () => {
          ctx.useDeps({ db: baseDb });
          ctx.setNow(new Date(Date.parse(utc("11:00")) + 27_000).toISOString());
          await request("DELETE", `/api/events/${cueA.id}`, { token });
        },
      });
      const pushed = await push(token, [cueA]);
      expect(pushed.status).toBe(200);
    } finally {
      ctx.useDeps({ db: baseDb });
    }

    // Even if `lateCue` arrived right before `claimCall` (after any earlier readState),
    // atomic `claimCall` captured it and `afterCancelledEventTurn` restored it.
    const [afterCancel] = await baseDb.select().from(plannerState);
    expect(afterCancel!.pendingEventIds).toEqual([lateCue.id]);
    expect(afterCancel!.pendingSince?.getTime()).toBe(lateCueAt.getTime());
  });

  it("does not re-queue committed liveTriggerIds when a late delete already queued itself", async () => {
    const { token, morning } = await withPlan();

    // Outside debounce window: push an edit to older `morning` alongside a new `cue`.
    // Right after commit (inside onPlanSaved), delete the older `morning` event. Because
    // `morning` was updated (not created), DELETE queues `[morning.id]` itself and leaves
    // `skippedDeletedIds` empty — scheduleLateUndoReplan must NOT also re-queue `cue.id`.
    const pushAt = utc("11:10");
    ctx.setNow(pushAt);
    const cue = event("cue", at("11:10"), { kind: "yawning" });
    const editedMorning = {
      ...morning,
      payload: { location: "contact" },
      updatedAt: pushAt,
    };

    const unsub = onPlanSaved(async () => {
      unsub();
      ctx.setNow(new Date(Date.parse(pushAt) + 1_000).toISOString());
      await request("DELETE", `/api/events/${morning.id}`, { token });
    });

    try {
      ctx.openrouter.script(calls(plan(DAY("Committed with cue."), "Status."), reply("Done.")));
      const res = await push(token, [editedMorning, cue]);
      expect(res.status).toBe(200);
    } finally {
      unsub();
    }

    const [state] = await ctx.db.select().from(plannerState);
    expect(state!.pendingEventIds).toEqual([morning.id]);
  });
});
