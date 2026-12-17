/**
 * Zero-Token Tip-Snap Undo (Server-Only):
 * When a caregiver undoes the most recent single-event turn after it has committed (or while it
 * is still in flight across serverless instances), snaps the conversation tip, active plan,
 * status line, decision card, nudges, Live Activities, and partner sync back to the exact
 * pre-event state in Postgres with 0 LLM tokens, falling back to normal replan whenever any
 * newer event, chat message, plan, profile change, compaction, age bound, or non-rewindable
 * tool side effect makes tip-snap unsafe.
 */
import { asc, desc, eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import {
  chatMessage,
  liveActivityJob,
  llmCall,
  nudge,
  plan as planTable,
  plannerState,
} from "@/lib/db/schema";
import { clearActiveEventTurnsForTests, onPlanSaved, replan } from "@/lib/planner";
import { markPending } from "@/lib/planner/state";

import { request, setupApi } from "../harness";
import { setupNudges } from "../nudges-harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, gradient, LADDER, plan, push, reply, row, utc } from "../planner-helpers";

const TOKEN_A = "aa".repeat(32);
const TOKEN_B = "bb".repeat(32);
const LA_PUSH_TOKEN_A = "c3".repeat(32);
const LA_PUSH_TOKEN_B = "d4".repeat(32);

describe("zero-token tip-snap undo", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);

  const P1_ROWS = (why = "Midday nap (P1).") => [
    row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), why),
    row("nap-3", "nap", at("15:00"), at("15:15"), at("15:30"), "Afternoon nap (P1)."),
    row("nap-4", "nap", at("17:15"), at("17:30"), at("17:45"), "Catnap (P1)."),
    row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Target bedtime (P1)."),
  ];

  const P2_ROWS = (why = "Shifted nap (P2).") => [
    row("nap-2", "nap", at("13:15"), at("13:30"), at("13:45"), why),
    row("nap-3", "nap", at("15:45"), at("16:00"), at("16:15"), "Afternoon nap (P2)."),
    row("bedtime", "bedtime", at("19:45"), at("20:00"), at("20:15"), "Target bedtime (P2)."),
  ];

  async function seedInitialPlan(sub = "apple-sub-1") {
    const session = await ctx.signInReady({ sub });
    const token = session.token as string;
    const babyId = session.baby.id as string;
    const familyId = session.family.id as string;
    ctx.setNow(utc("11:00"));
    const morning = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));
    ctx.openrouter.script(
      calls(
        plan(P1_ROWS(), "P1 status: awake since 10:00."),
        gradient("nap-2", {
          cueFrom: at("12:20"),
          idealDown: at("12:45"),
          mustDownBy: at("13:00"),
          ladder: LADDER,
        }),
        reply("P1 ready."),
      ),
    );
    const res = await push(token, [morning]);
    expect(res.status).toBe(200);
    await ctx.runDeferred();
    return {
      session,
      token,
      babyId,
      familyId,
      morning,
      p1: res.body.update.plan as {
        id: string;
        rows: unknown[];
        night: unknown;
        dayStart?: string;
        logRev: number;
      },
    };
  }

  it("1. committed create -> DELETE /api/events/:id tip-snaps with 0 LLM calls", async () => {
    const { token, babyId, p1 } = await seedInitialPlan();
    const chatBefore = await ctx.db
      .select()
      .from(chatMessage)
      .where(eq(chatMessage.babyId, babyId))
      .orderBy(asc(chatMessage.seq));
    const preChatSeq = chatBefore.at(-1)!.seq;

    // Log accidental bottle outside 20 s debounce -> commits P2.
    ctx.setNow(utc("11:10"));
    const accidental = event("feed_bottle", at("11:10"), { milk: "formula", takenMl: 120 });
    ctx.openrouter.script(
      calls(
        plan(
          [
            ...P2_ROWS(),
            row("feed-1", "feed", at("14:00"), at("14:15"), at("14:30"), "Next bottle (P2)."),
          ],
          "P2 status: fed 120 ml.",
        ),
        reply("Logged P2 bottle."),
      ),
    );
    const pushed = await push(token, [accidental]);
    expect(pushed.status).toBe(200);
    const p2Id = pushed.body.update.plan.id as string;
    expect(p2Id).not.toBe(p1.id);

    const llmCallsBeforeUndo = (await ctx.db.select().from(llmCall)).length;
    const openrouterBeforeUndo = ctx.openrouter.chats.length;

    // 5 seconds later: parent taps Undo via DELETE /api/events/:id.
    ctx.setNow(new Date(Date.parse(utc("11:10")) + 5_000).toISOString());
    const del = await request("DELETE", `/api/events/${accidental.id}`, { token });
    expect(del.status).toBe(200);
    const deleteRev = del.body.event.rev as number;

    // 0 additional OpenRouter calls; no pending replan.
    expect(ctx.openrouter.chats).toHaveLength(openrouterBeforeUndo);
    expect(del.body.replanPending).toBe(false);
    expect(del.body.update.replanAt).toBeUndefined();

    // Restored plan matches P1 rows/night/dayStart with logRev === deleteRev and trigger === "undo_snap".
    expect(del.body.update.plan.rows).toEqual(p1.rows);
    expect(del.body.update.plan.night).toEqual(p1.night);
    expect(del.body.update.plan.dayStart).toEqual(p1.dayStart);
    expect(del.body.update.plan.logRev).toBe(deleteRev);
    expect(del.body.update.statusLine).toBe("P1 status: awake since 10:00.");

    // Undone P2 row is deleted; latest plan row has trigger === "undo_snap".
    const plans = await ctx.db
      .select()
      .from(planTable)
      .where(eq(planTable.babyId, babyId))
      .orderBy(desc(planTable.seq));
    expect(plans.find((p) => p.id === p2Id)).toBeUndefined();
    expect(plans[0]!.trigger).toBe("undo_snap");
    expect(plans[0]!.logRev).toBe(deleteRev);

    // chat_message tip rewound cleanly to preChatSeq; llm_call rows preserved.
    const chatAfter = await ctx.db
      .select()
      .from(chatMessage)
      .where(eq(chatMessage.babyId, babyId))
      .orderBy(asc(chatMessage.seq));
    expect(chatAfter.map((r) => r.seq)).toEqual(chatBefore.map((r) => r.seq));
    expect(chatAfter.at(-1)!.seq).toBe(preChatSeq);
    expect((await ctx.db.select().from(llmCall)).length).toBe(llmCallsBeforeUndo);

    // Status line restored in DB; advancing past debounce triggers 0 LLM calls.
    const [state] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, babyId));
    expect(state!.statusLine).toBe("P1 status: awake since 10:00.");
    expect(state!.undoCheckpoint).toBeNull();

    await ctx.advance(30_000);
    expect(ctx.openrouter.chats).toHaveLength(openrouterBeforeUndo);
  });

  it("2. committed create -> POST /api/events with deletedAt tip-snaps with 0 LLM calls", async () => {
    const { token, babyId, p1 } = await seedInitialPlan();
    const chatBefore = await ctx.db
      .select()
      .from(chatMessage)
      .where(eq(chatMessage.babyId, babyId))
      .orderBy(asc(chatMessage.seq));
    const preChatSeq = chatBefore.at(-1)!.seq;

    ctx.setNow(utc("11:10"));
    const accidental = event("sleep", at("11:10"), { location: "crib" });
    ctx.openrouter.script(calls(plan(P2_ROWS("Asleep P2."), "P2 status: asleep."), reply("Asleep.")));
    const pushed = await push(token, [accidental]);
    expect(pushed.status).toBe(200);
    const p2Id = pushed.body.update.plan.id as string;

    const openrouterBeforeUndo = ctx.openrouter.chats.length;
    const llmCallsBeforeUndo = (await ctx.db.select().from(llmCall)).length;

    const delAt = new Date(Date.parse(utc("11:10")) + 6_000).toISOString();
    ctx.setNow(delAt);
    const delPush = await request("POST", "/api/events", {
      token,
      body: { events: [{ ...accidental, deletedAt: delAt }] },
    });
    expect(delPush.status).toBe(200);
    const deleteRev = delPush.body.results[0].event.rev as number;

    expect(ctx.openrouter.chats).toHaveLength(openrouterBeforeUndo);
    expect(delPush.body.replanPending).toBe(false);
    expect(delPush.body.update.replanAt).toBeUndefined();
    expect(delPush.body.update.plan.rows).toEqual(p1.rows);
    expect(delPush.body.update.plan.logRev).toBe(deleteRev);
    expect(delPush.body.update.statusLine).toBe("P1 status: awake since 10:00.");

    const plans = await ctx.db
      .select()
      .from(planTable)
      .where(eq(planTable.babyId, babyId))
      .orderBy(desc(planTable.seq));
    expect(plans.find((p) => p.id === p2Id)).toBeUndefined();
    expect(plans[0]!.trigger).toBe("undo_snap");

    const chatAfter = await ctx.db
      .select()
      .from(chatMessage)
      .where(eq(chatMessage.babyId, babyId))
      .orderBy(asc(chatMessage.seq));
    expect(chatAfter.at(-1)!.seq).toBe(preChatSeq);
    expect((await ctx.db.select().from(llmCall)).length).toBe(llmCallsBeforeUndo);
  });

  it("3. committed PATCH (accidental Woke up) -> PATCH revert tip-snaps (0 LLM calls); different PATCH falls back", async () => {
    const { token, babyId } = await seedInitialPlan();

    // Start an open sleep at 11:10 -> commits open-sleep plan P1_open.
    ctx.setNow(utc("11:10"));
    const openSleep = event("sleep", at("11:10"), { location: "crib" });
    ctx.openrouter.script(
      calls(
        plan(
          [
            row("nap-2", "nap", at("11:00"), at("11:10"), at("11:20"), "Nap in progress.", {
              sleepEventId: openSleep.id,
            }),
            row("nap-3", "nap", at("15:00"), at("15:15"), at("15:30"), "Afternoon nap."),
            row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Bedtime."),
          ],
          "Asleep since 11:10.",
        ),
        gradient("nap-2", {
          canWakeFrom: at("11:45"),
          shouldWakeBy: at("12:15"),
          mustWakeBy: at("12:30"),
          ladder: LADDER,
        }),
        reply("Nap started."),
      ),
    );
    const started = await push(token, [openSleep]);
    expect(started.status).toBe(200);
    const p1Open = started.body.update.plan;

    const chatBeforeEnd = await ctx.db
      .select()
      .from(chatMessage)
      .where(eq(chatMessage.babyId, babyId))
      .orderBy(asc(chatMessage.seq));
    const preChatSeq = chatBeforeEnd.at(-1)!.seq;

    // Caregiver accidentally taps "Woke up" at 11:30 -> PATCH endAt commits P2.
    ctx.setNow(utc("11:30"));
    ctx.openrouter.script(
      calls(plan(P2_ROWS("After accidental wake."), "Awake after short nap."), reply("Awake.")),
    );
    const ended = await request("PATCH", `/api/events/${openSleep.id}`, {
      token,
      body: { endAt: at("11:30") },
    });
    expect(ended.status).toBe(200);
    const p2Id = ended.body.update.plan.id as string;
    expect(p2Id).not.toBe(p1Open.id);

    const callsBeforeRevert = ctx.openrouter.chats.length;

    // 4 seconds later: Undo sends PATCH reverting endAt: null -> 0 LLM calls, full restore.
    ctx.setNow(new Date(Date.parse(utc("11:30")) + 4_000).toISOString());
    const reverted = await request("PATCH", `/api/events/${openSleep.id}`, {
      token,
      body: { endAt: null },
    });
    expect(reverted.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(callsBeforeRevert);
    expect(reverted.body.replanPending).toBe(false);
    expect(reverted.body.update.replanAt).toBeUndefined();
    expect(reverted.body.update.plan.rows).toEqual(p1Open.rows);
    expect(reverted.body.update.plan.logRev).toBe(reverted.body.event.rev);
    expect(reverted.body.update.statusLine).toBe("Asleep since 11:10.");

    const plansAfterRevert = await ctx.db
      .select()
      .from(planTable)
      .where(eq(planTable.babyId, babyId))
      .orderBy(desc(planTable.seq));
    expect(plansAfterRevert.find((p) => p.id === p2Id)).toBeUndefined();
    expect(plansAfterRevert[0]!.trigger).toBe("undo_snap");

    const chatAfterRevert = await ctx.db
      .select()
      .from(chatMessage)
      .where(eq(chatMessage.babyId, babyId))
      .orderBy(asc(chatMessage.seq));
    expect(chatAfterRevert.at(-1)!.seq).toBe(preChatSeq);

    // Part B: End sleep via PATCH again, then send a DIFFERENT PATCH edit (endAt: 11:32, not null)
    // -> must NOT tip-snap; normal LLM replan runs.
    ctx.setNow(utc("11:35"));
    ctx.openrouter.script(
      calls(plan(P2_ROWS("Ended at 11:35."), "Ended at 11:35."), reply("Ended.")),
    );
    const endedAgain = await request("PATCH", `/api/events/${openSleep.id}`, {
      token,
      body: { endAt: at("11:35") },
    });
    expect(endedAgain.status).toBe(200);

    const callsBeforeDiffEdit = ctx.openrouter.chats.length;
    ctx.setNow(utc("11:36"));
    ctx.openrouter.script(
      calls(plan(P2_ROWS("Adjusted to 11:32."), "Adjusted to 11:32."), reply("Adjusted.")),
    );
    const diffEdit = await request("PATCH", `/api/events/${openSleep.id}`, {
      token,
      body: { endAt: at("11:32") },
    });
    expect(diffEdit.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(callsBeforeDiffEdit + 1);
    expect(diffEdit.body.update.statusLine).toBe("Adjusted to 11:32.");
  });

  it("4. restores pre-clear open decision card before deadline and keeps null after deadline", async () => {
    const { token, babyId } = await seedInitialPlan();

    const openDecision = {
      id: "nap-2:must_down_by",
      text: "Time to put Milo down for nap 2.",
      actions: [
        { id: "down", label: "Put him down", choice: "putting_down" },
        { id: "ten_more", label: "10 more min", choice: "ten_more" },
      ],
      deadline: utc("11:20"),
      rowId: "nap-2",
      point: "must_down_by",
      shownAt: utc("11:05"),
    };

    // Case A: Undo BEFORE deadline -> restores open decision card.
    await ctx.db
      .update(plannerState)
      .set({ decision: openDecision })
      .where(eq(plannerState.babyId, babyId));

    ctx.setNow(utc("11:10"));
    const sleepA = event("sleep", at("11:10"), { location: "crib" });
    ctx.openrouter.script(calls(plan(P2_ROWS("Asleep."), "Asleep."), reply("Asleep.")));
    const pushA = await push(token, [sleepA]);
    expect(pushA.status).toBe(200);
    expect(pushA.body.update.decision).toBeUndefined();

    const callsBeforeUndoA = ctx.openrouter.chats.length;
    ctx.setNow(utc("11:12")); // before 11:20 deadline
    const undoA = await request("DELETE", `/api/events/${sleepA.id}`, { token });
    expect(undoA.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(callsBeforeUndoA);
    expect(undoA.body.update.decision?.id).toBe("nap-2:must_down_by");
    const [stateAfterA] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, babyId));
    expect((stateAfterA!.decision as { id?: string } | null)?.id).toBe("nap-2:must_down_by");

    // Case B: Undo AFTER deadline (still within 15 min TIP_SNAP_MAX_AGE_MS) -> keeps decision === null.
    ctx.setNow(utc("11:15"));
    const sleepB = event("sleep", at("11:15"), { location: "crib" });
    ctx.openrouter.script(calls(plan(P2_ROWS("Asleep B."), "Asleep B."), reply("Asleep B.")));
    const pushB = await push(token, [sleepB]);
    expect(pushB.status).toBe(200);
    expect(pushB.body.update.decision).toBeUndefined();

    const callsBeforeUndoB = ctx.openrouter.chats.length;
    ctx.setNow(utc("11:22")); // 7 min after commit (<= 15 min), but PAST 11:20 deadline
    const undoB = await request("DELETE", `/api/events/${sleepB.id}`, { token });
    expect(undoB.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(callsBeforeUndoB);
    expect(undoB.body.update.decision).toBeUndefined();
    const [stateAfterB] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, babyId));
    expect(stateAfterB!.decision).toBeNull();
  });

  it("5. unchanged-plan turn tip-snaps: rewinds chat rows, advances P1.logRev to deleteRev, 0 LLM calls", async () => {
    const { token, babyId, p1 } = await seedInitialPlan();
    const chatBefore = await ctx.db
      .select()
      .from(chatMessage)
      .where(eq(chatMessage.babyId, babyId))
      .orderBy(asc(chatMessage.seq));
    const preChatSeq = chatBefore.at(-1)!.seq;

    ctx.setNow(utc("11:10"));
    const diaper = event("diaper", at("11:10"), { kind: "wet" });
    ctx.openrouter.script(calls(reply("Noted the wet diaper.")));
    const pushed = await push(token, [diaper]);
    expect(pushed.status).toBe(200);
    expect(pushed.body.update.plan.id).toBe(p1.id);
    expect(pushed.body.update.plan.logRev).toBe(pushed.body.results[0].event.rev);
    expect(pushed.body.update.statusLine).toBe("Noted the wet diaper.");

    const callsBeforeUndo = ctx.openrouter.chats.length;
    ctx.setNow(new Date(Date.parse(utc("11:10")) + 5_000).toISOString());
    const del = await request("DELETE", `/api/events/${diaper.id}`, { token });
    expect(del.status).toBe(200);
    const deleteRev = del.body.event.rev as number;

    expect(ctx.openrouter.chats).toHaveLength(callsBeforeUndo);
    expect(del.body.replanPending).toBe(false);
    expect(del.body.update.replanAt).toBeUndefined();
    expect(del.body.update.plan.id).toBe(p1.id);
    expect(del.body.update.plan.logRev).toBe(deleteRev);
    expect(del.body.update.statusLine).toBe("P1 status: awake since 10:00.");

    const chatAfter = await ctx.db
      .select()
      .from(chatMessage)
      .where(eq(chatMessage.babyId, babyId))
      .orderBy(asc(chatMessage.seq));
    expect(chatAfter.at(-1)!.seq).toBe(preChatSeq);
  });

  it("6. falls back to normal LLM replan when a newer non-undone event arrived", async () => {
    const { token } = await seedInitialPlan();

    ctx.setNow(utc("11:10"));
    const e1 = event("cue", at("11:10"), { kind: "yawning" });
    ctx.openrouter.script(calls(plan(P2_ROWS("After E1."), "After E1."), reply("Noted E1.")));
    await push(token, [e1]);

    // Newer event E2 arrives (even inside debounce!).
    ctx.setNow(utc("11:11"));
    const e2 = event("diaper", at("11:11"), { kind: "wet" });
    ctx.openrouter.script(calls(reply("Noted E2.")));
    await push(token, [e2]);

    const callsBeforeDelete = ctx.openrouter.chats.length;
    ctx.setNow(utc("11:12"));
    ctx.openrouter.script(
      calls(plan(P1_ROWS("Re-planned without E1."), "Re-planned without E1."), reply("Updated.")),
    );
    const del = await request("DELETE", `/api/events/${e1.id}`, { token });
    expect(del.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(callsBeforeDelete + 1);
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("Removed from the log:");
  });

  it("7. falls back to normal LLM replan when a caregiver chat message arrived", async () => {
    const { token } = await seedInitialPlan();

    ctx.setNow(utc("11:10"));
    const e1 = event("cue", at("11:10"), { kind: "yawning" });
    ctx.openrouter.script(calls(plan(P2_ROWS("After E1."), "After E1."), reply("Noted E1.")));
    await push(token, [e1]);

    ctx.setNow(utc("11:11"));
    ctx.openrouter.script(say("Sounds good, he looks happy!"));
    const chatRes = await request("POST", "/api/chat", {
      token,
      body: { text: "He seems cheerful today." },
    });
    expect(chatRes.status).toBe(200);

    const callsBeforeDelete = ctx.openrouter.chats.length;
    ctx.setNow(utc("11:12"));
    ctx.openrouter.script(
      calls(plan(P1_ROWS("Re-planned after chat."), "Re-planned after chat."), reply("Updated.")),
    );
    const del = await request("DELETE", `/api/events/${e1.id}`, { token });
    expect(del.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(callsBeforeDelete + 1);
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("Removed from the log:");
  });

  it("8. falls back to normal LLM replan when newer plan or profile change committed (Dream Feed toggle, settleNight, hard_limit)", async () => {
    // 8a: Dream Feed toggle (profile change)
    {
      const { token } = await seedInitialPlan("sub-8a");
      ctx.setNow(utc("11:10"));
      const e1 = event("cue", at("11:10"), { kind: "yawning" });
      ctx.openrouter.script(calls(plan(P2_ROWS("After E1."), "After E1."), reply("Noted.")));
      await push(token, [e1]);

      ctx.setNow(utc("11:11"));
      const patchBaby = await request("PATCH", "/api/baby", {
        token,
        body: { dreamFeed: "open" },
      });
      expect(patchBaby.status).toBe(200);
      ctx.openrouter.script(
        calls(plan(P2_ROWS("With dream feed."), "Dream feed on."), reply("Dream feed on.")),
      );
      await ctx.advance(25_000);

      const callsBeforeDelete = ctx.openrouter.chats.length;
      ctx.setNow(utc("11:13"));
      ctx.openrouter.script(
        calls(plan(P1_ROWS("Re-planned after DF."), "Re-planned."), reply("Done.")),
      );
      const del = await request("DELETE", `/api/events/${e1.id}`, { token });
      expect(del.status).toBe(200);
      expect(ctx.openrouter.chats).toHaveLength(callsBeforeDelete + 1);
    }

    // 8b: hard_limit replan
    {
      const { token, familyId, babyId } = await seedInitialPlan("sub-8b");
      ctx.setNow(utc("11:10"));
      const e1 = event("cue", at("11:10"), { kind: "yawning" });
      ctx.openrouter.script(calls(plan(P2_ROWS("After E1."), "After E1."), reply("Noted.")));
      await push(token, [e1]);

      ctx.setNow(utc("11:11"));
      ctx.openrouter.script(calls(reply("Still on track.")));
      await replan(
        familyId,
        { kind: "hard_limit", rowId: "nap-2", point: "must_down_by", at: utc("13:00") },
        babyId,
      );

      const callsBeforeDelete = ctx.openrouter.chats.length;
      ctx.setNow(utc("11:13"));
      ctx.openrouter.script(
        calls(plan(P1_ROWS("Re-planned after hard limit."), "Re-planned."), reply("Done.")),
      );
      const del = await request("DELETE", `/api/events/${e1.id}`, { token });
      expect(del.status).toBe(200);
      expect(ctx.openrouter.chats).toHaveLength(callsBeforeDelete + 1);
    }

    // 8c: settleNight save
    {
      const { token } = await seedInitialPlan("sub-8c");
      ctx.setNow(utc("17:45"));
      const eveningSleep = event("sleep", at("17:40"), { location: "crib" });
      ctx.openrouter.script(
        calls(
          plan(
            [
              row("nap-4", "nap", at("17:30"), at("17:40"), at("17:50"), "Late nap."),
              row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
            ],
            "Evening sleep.",
          ),
          reply("Asleep."),
        ),
      );
      await push(token, [eveningSleep]);

      // Advance past bedtime (19:15) so GET /api/plan triggers settleNight (saves a new plan row).
      ctx.setNow(utc("19:16"));
      const readPlan = await request("GET", "/api/plan", { token });
      expect(readPlan.status).toBe(200);
      expect(readPlan.body.plan.night?.sleepEventId).toBe(eveningSleep.id);

      const callsBeforeDelete = ctx.openrouter.chats.length;
      ctx.setNow(utc("19:17"));
      ctx.openrouter.script(calls(reply("Re-planned after settle night.")));
      const del = await request("DELETE", `/api/events/${eveningSleep.id}`, { token });
      expect(del.status).toBe(200);
      expect(ctx.openrouter.chats).toHaveLength(callsBeforeDelete + 1);
    }
  });

  it("9. falls back to normal LLM replan when turn called set_profile_fact or ask_question", async () => {
    // 9a: set_profile_fact
    {
      const { token, babyId } = await seedInitialPlan("sub-9a");
      ctx.setNow(utc("11:10"));
      const e1 = event("cue", at("11:10"), { kind: "yawning" });
      ctx.openrouter.script(
        calls(
          tool("set_profile_fact", { key: "nap_preference", value: "crib" }),
          plan(P2_ROWS("With fact."), "Saved fact."),
          reply("Saved."),
        ),
      );
      await push(token, [e1]);

      const [state] = await ctx.db
        .select()
        .from(plannerState)
        .where(eq(plannerState.babyId, babyId));
      expect(state!.undoCheckpoint).toBeNull();

      const callsBeforeDelete = ctx.openrouter.chats.length;
      ctx.setNow(utc("11:12"));
      ctx.openrouter.script(calls(plan(P1_ROWS("Re-planned."), "Re-planned."), reply("Done.")));
      const del = await request("DELETE", `/api/events/${e1.id}`, { token });
      expect(del.status).toBe(200);
      expect(ctx.openrouter.chats).toHaveLength(callsBeforeDelete + 1);
    }

    // 9b: ask_question
    {
      const { token, babyId } = await seedInitialPlan("sub-9b");
      ctx.setNow(utc("11:10"));
      const e1 = event("cue", at("11:10"), { kind: "yawning" });
      ctx.openrouter.script(
        calls(
          tool("ask_question", {
            questions: [{ text: "Is he rubbing his eyes?", options: ["Yes", "No"] }],
            expiresInMin: 15,
          }),
          plan(P2_ROWS("With question."), "Asked question."),
          reply("Asked."),
        ),
      );
      await push(token, [e1]);

      const [state] = await ctx.db
        .select()
        .from(plannerState)
        .where(eq(plannerState.babyId, babyId));
      expect(state!.undoCheckpoint).toBeNull();

      const callsBeforeDelete = ctx.openrouter.chats.length;
      ctx.setNow(utc("11:12"));
      ctx.openrouter.script(calls(plan(P1_ROWS("Re-planned."), "Re-planned."), reply("Done.")));
      const del = await request("DELETE", `/api/events/${e1.id}`, { token });
      expect(del.status).toBe(200);
      expect(ctx.openrouter.chats).toHaveLength(callsBeforeDelete + 1);
    }
  });

  it("10. falls back when compaction folded turn (summaryThroughSeq > preChatSeq) OR past 15 min max age", async () => {
    // 10a: Compaction folded turn
    {
      const { token, babyId } = await seedInitialPlan("sub-10a");
      ctx.setNow(utc("11:10"));
      const e1 = event("cue", at("11:10"), { kind: "yawning" });
      ctx.openrouter.script(calls(plan(P2_ROWS("After E1."), "After E1."), reply("Noted.")));
      await push(token, [e1]);

      const [latestChat] = await ctx.db
        .select()
        .from(chatMessage)
        .where(eq(chatMessage.babyId, babyId))
        .orderBy(desc(chatMessage.seq))
        .limit(1);
      await ctx.db
        .update(plannerState)
        .set({ summary: "Folded summary.", summaryThroughSeq: latestChat!.seq })
        .where(eq(plannerState.babyId, babyId));

      const callsBeforeDelete = ctx.openrouter.chats.length;
      ctx.setNow(utc("11:12"));
      ctx.openrouter.script(calls(plan(P1_ROWS("Re-planned."), "Re-planned."), reply("Done.")));
      const del = await request("DELETE", `/api/events/${e1.id}`, { token });
      expect(del.status).toBe(200);
      expect(ctx.openrouter.chats).toHaveLength(callsBeforeDelete + 1);
    }

    // 10b: Past TIP_SNAP_MAX_AGE_MS (15 min)
    {
      const { token } = await seedInitialPlan("sub-10b");
      ctx.setNow(utc("11:10"));
      const e1 = event("cue", at("11:10"), { kind: "yawning" });
      ctx.openrouter.script(calls(plan(P2_ROWS("After E1."), "After E1."), reply("Noted.")));
      await push(token, [e1]);

      const callsBeforeDelete = ctx.openrouter.chats.length;
      ctx.setNow(utc("11:26")); // 16 min later (> 15 min)
      ctx.openrouter.script(calls(plan(P1_ROWS("Re-planned old."), "Re-planned."), reply("Done.")));
      const del = await request("DELETE", `/api/events/${e1.id}`, { token });
      expect(del.status).toBe(200);
      expect(ctx.openrouter.chats).toHaveLength(callsBeforeDelete + 1);
    }
  });

  it("11. multi-baby isolation: Baby B event bumping family.rev does not block Baby A tip-snap", async () => {
    const { token, babyId: babyAId, p1 } = await seedInitialPlan();

    const addMia = await request("POST", "/api/babies", {
      token,
      body: { name: "Mia", pronoun: "she", birthDate: "2026-10-01", feedingTypes: ["breast"] },
    });
    expect(addMia.status).toBe(201);
    const babyBId = addMia.body.baby.id as string;

    // Baby A logs E1 -> commits P2.
    ctx.setNow(utc("11:10"));
    const e1 = event("cue", at("11:10"), { kind: "yawning" });
    ctx.openrouter.script(calls(plan(P2_ROWS("Baby A P2."), "Baby A P2."), reply("Noted.")));
    const pushA = await request("POST", "/api/events", {
      token,
      headers: { "X-Lull-Baby": babyAId },
      body: { events: [e1] },
    });
    expect(pushA.status).toBe(200);

    // Baby B logs an event (bumping family.rev).
    ctx.setNow(utc("11:11"));
    ctx.openrouter.script(calls(plan(P1_ROWS("Baby B plan."), "Baby B ok."), reply("Baby B.")));
    const pushB = await request("POST", "/api/events", {
      token,
      headers: { "X-Lull-Baby": babyBId },
      body: { events: [event("diaper", at("11:11"), { kind: "wet" })] },
    });
    expect(pushB.status).toBe(200);

    // Baby A undoes E1 -> MUST still tip-snap with 0 LLM calls!
    const callsBeforeUndo = ctx.openrouter.chats.length;
    ctx.setNow(utc("11:12"));
    const undoA = await request("DELETE", `/api/events/${e1.id}`, {
      token,
      headers: { "X-Lull-Baby": babyAId },
    });
    expect(undoA.status).toBe(200);
    expect(ctx.openrouter.chats).toHaveLength(callsBeforeUndo);
    expect(undoA.body.replanPending).toBe(false);
    expect(undoA.body.update.replanAt).toBeUndefined();
    expect(undoA.body.update.plan.rows).toEqual(p1.rows);
    expect(undoA.body.update.plan.logRev).toBe(undoA.body.event.rev);
  });

  it("12. cross-instance in-flight race (generation guard): Undo bumps generation, returns P1 with logRev === deleteRev, T2 rejected as stale", async () => {
    const { token, babyId, p1 } = await seedInitialPlan();
    const plansBefore = (
      await ctx.db.select().from(planTable).where(eq(planTable.babyId, babyId))
    ).length;
    const chatBefore = (
      await ctx.db.select().from(chatMessage).where(eq(chatMessage.babyId, babyId))
    ).length;
    const [stateBefore] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, babyId));
    const genBefore = stateBefore!.turnGeneration;

    ctx.setNow(utc("11:10"));
    const accidental = event("sleep", at("11:10"), { location: "crib" });
    let undoBody: any;
    let genAfterUndo = -1;

    // During OpenRouter call of T2: clear in-process activeEventTurns to simulate Undo landing on
    // a second Vercel serverless instance. T2 still completes OpenRouter with real usage/cost and
    // hits save(tx), where the generation guard must reject it cleanly.
    ctx.openrouter.script({
      ...calls(plan(P2_ROWS("Should be stale-rejected."), "Stale status."), reply("Stale.")),
      usage: { cost: 0.0063 },
      during: async () => {
        clearActiveEventTurnsForTests();
        ctx.setNow(new Date(Date.parse(utc("11:10")) + 2_000).toISOString());
        const del = await request("DELETE", `/api/events/${accidental.id}`, { token });
        expect(del.status).toBe(200);
        undoBody = del.body;
        const [st] = await ctx.db
          .select()
          .from(plannerState)
          .where(eq(plannerState.babyId, babyId));
        genAfterUndo = st!.turnGeneration;
      },
    });

    const pushed = await push(token, [accidental]);
    expect(pushed.status).toBe(200);

    // Undo bumped turnGeneration, returned P1 with logRev === deleteRev, replanPending: false, no replanAt.
    expect(genAfterUndo).toBeGreaterThan(genBefore);
    expect(undoBody.replanPending).toBe(false);
    expect(undoBody.update.replanAt).toBeUndefined();
    expect(undoBody.update.plan.id).toBe(p1.id);
    expect(undoBody.update.plan.logRev).toBe(undoBody.event.rev);

    // T2 was rejected cleanly at commit time: 0 plan/chat/status overwrites, 0 queued pending events,
    // llm_call still logged with cost.
    const plansAfter = await ctx.db
      .select()
      .from(planTable)
      .where(eq(planTable.babyId, babyId));
    expect(plansAfter).toHaveLength(plansBefore);
    expect(plansAfter[0]!.logRev).toBe(undoBody.event.rev);

    const chatAfter = await ctx.db
      .select()
      .from(chatMessage)
      .where(eq(chatMessage.babyId, babyId));
    expect(chatAfter).toHaveLength(chatBefore);

    const [finalState] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, babyId));
    expect(finalState!.statusLine).toBe("P1 status: awake since 10:00.");
    expect(finalState!.pendingEventIds).toEqual([]);
    expect(finalState!.pendingSince).toBeNull();
    expect(finalState!.leaseUntil).toBeNull();

    const logged = await ctx.db.select().from(llmCall);
    expect(Number(logged.at(-1)!.costUsd)).toBeCloseTo(0.0063, 6);
  });

  it("13. partner-device logRev + nudges + Live Activity + APNs sync on tip-snap", async () => {
    // Device A signs in, sets up baby & P1 with future put-down nudge + Live Activity token.
    const { session: phoneA, babyId, p1 } = await seedInitialPlan();
    await request("PATCH", "/api/device", {
      token: phoneA.token,
      body: { apnsToken: TOKEN_A },
    });
    // Partner Device B joins the same family with its own APNs token.
    const phoneB = await ctx.signIn("apple-sub-1", { device: { apnsToken: TOKEN_B } });

    // Move to 12:00 (inside the 60 min put-down Live Activity lead window for P1's 12:45 nap)
    // and register active Live Activity tokens on both devices.
    ctx.setNow(utc("12:00"));
    await request("PUT", "/api/live-activities", {
      token: phoneA.token,
      body: { activityId: "la-a", babyId, pushToken: LA_PUSH_TOKEN_A },
    });
    await request("PUT", "/api/live-activities", {
      token: phoneB.token,
      body: { activityId: "la-b", babyId, pushToken: LA_PUSH_TOKEN_B },
    });
    await ctx.runDeferred();

    // Device A logs E1 at 12:00 -> P2 commits with a different mustDownBy time (13:10 instead of
    // 13:00) while keeping nap-2 within the 60 min Live Activity window (12:55).
    const e1 = event("feed_bottle", at("12:00"), { milk: "formula", takenMl: 120 });
    ctx.openrouter.script(
      calls(
        plan(
          [
            row("nap-2", "nap", at("12:40"), at("12:55"), at("13:10"), "P2 midday nap."),
            row("nap-3", "nap", at("15:15"), at("15:30"), at("15:45"), "Afternoon nap (P2)."),
            row("bedtime", "bedtime", at("19:30"), at("19:45"), at("20:00"), "Target bedtime (P2)."),
            row("feed-1", "feed", at("14:45"), at("15:00"), at("15:15"), "Next bottle."),
          ],
          "P2 status.",
        ),
        gradient("nap-2", {
          cueFrom: at("12:35"),
          idealDown: at("12:55"),
          mustDownBy: at("13:10"),
          ladder: LADDER,
        }),
        reply("P2 logged."),
      ),
    );
    const createRes = await push(phoneA.token, [e1]);
    expect(createRes.status).toBe(200);
    const createRev = createRes.body.results[0].event.rev as number;
    await ctx.runDeferred();

    const p2PendingNudges = await ctx.db
      .select()
      .from(nudge)
      .where(eq(nudge.babyId, babyId));
    const p2Active = p2PendingNudges.filter((n) => n.status === "pending");
    expect(p2Active.some((n) => n.fireAt.toISOString() === utc("13:10"))).toBe(true);

    // Flush the trailing 5 s coalesce sync push from P2, then move past its 5 s window before Undo.
    await ctx.advance(6_000);
    await ctx.advance(6_000);

    // Clear recorded pushes so we only inspect what Device B's Undo emits.
    nudges.apns.pushes.length = 0;
    const callsBeforeUndo = ctx.openrouter.chats.length;

    // Device B undoes E1 -> tip-snap with 0 LLM calls.
    const undoRes = await request("DELETE", `/api/events/${e1.id}`, { token: phoneB.token });
    expect(undoRes.status).toBe(200);
    const undoRev = undoRes.body.event.rev as number;
    expect(undoRev).toBeGreaterThan(createRev);
    expect(ctx.openrouter.chats).toHaveLength(callsBeforeUndo);
    expect(undoRes.body.replanPending).toBe(false);

    await ctx.runDeferred();

    // 1) Nudges: P2's 13:10 nudge cancelled in DB + QStash; P1's 13:00 nudge re-scheduled.
    const allNudges = await ctx.db.select().from(nudge).where(eq(nudge.babyId, babyId));
    const activeNudges = allNudges.filter((n) => n.status === "pending");
    expect(activeNudges.some((n) => n.fireAt.toISOString() === utc("13:00"))).toBe(true);
    expect(activeNudges.some((n) => n.fireAt.toISOString() === utc("13:10"))).toBe(false);
    const cancelledQStash = nudges.qstash.messages.filter((m) => m.state === "cancelled");
    expect(cancelledQStash.length).toBeGreaterThan(0);

    // 2) Live Activities: push sent for both tokens + QStash live_activity_job rows synced to P1.
    const laPushes = nudges.apns.pushes.filter(
      (p) => p.headers["apns-push-type"] === "liveactivity",
    );
    expect(laPushes.some((p) => p.deviceToken === LA_PUSH_TOKEN_A)).toBe(true);
    expect(laPushes.some((p) => p.deviceToken === LA_PUSH_TOKEN_B)).toBe(true);
    const activeLaJobs = (
      await ctx.db.select().from(liveActivityJob).where(eq(liveActivityJob.babyId, babyId))
    ).filter((j) => j.status === "pending");
    expect(activeLaJobs.length).toBeGreaterThan(0);

    // 3) Silent sync push notifies Device A (excluding Device B).
    const syncPushes = nudges.apns.pushes.filter(
      (p) => p.headers["apns-push-type"] === "background" && p.payload.kind === "sync",
    );
    expect(syncPushes.some((p) => p.deviceToken === TOKEN_A)).toBe(true);
    expect(syncPushes.some((p) => p.deviceToken === TOKEN_B)).toBe(false);

    // 4) Device A's GET /api/sync receives restored plan with logRev === undoRev >= createRev.
    const syncA = await request("GET", `/api/sync?since=${createRev - 1}`, {
      token: phoneA.token,
    });
    expect(syncA.status).toBe(200);
    expect(syncA.body.update.plan.rows).toEqual(p1.rows);
    expect(syncA.body.update.plan.logRev).toBe(undoRev);
    expect(syncA.body.update.plan.logRev).toBeGreaterThanOrEqual(createRev);
  });

  it("14. immediate re-log after Undo (restored lastCallAt) replans immediately without 20 s debounce", async () => {
    const { token } = await seedInitialPlan();

    // At 11:10 (10 min after P1): log accidental event -> commits P2.
    ctx.setNow(utc("11:10"));
    const wrong = event("feed_bottle", at("11:10"), { milk: "formula", takenMl: 120 });
    ctx.openrouter.script(
      calls(
        plan(
          [
            ...P2_ROWS(),
            row("feed-1", "feed", at("14:00"), at("14:15"), at("14:30"), "Next bottle."),
          ],
          "Wrong bottle.",
        ),
        reply("Wrong."),
      ),
    );
    await push(token, [wrong]);

    // 3 s later: Undo -> tip-snaps and restores preLastCallAt (11:00).
    ctx.setNow(new Date(Date.parse(utc("11:10")) + 3_000).toISOString());
    const del = await request("DELETE", `/api/events/${wrong.id}`, { token });
    expect(del.status).toBe(200);
    expect(del.body.replanPending).toBe(false);

    // 2 s later (only 5 s after 11:10 — would normally be debounced!): log the correct event.
    // Because lastCallAt was restored to 11:00, it replans IMMEDIATELY!
    const callsBeforeCorrect = ctx.openrouter.chats.length;
    ctx.setNow(new Date(Date.parse(utc("11:10")) + 5_000).toISOString());
    const right = event("sleep", at("11:10"), { location: "crib" });
    ctx.openrouter.script(
      calls(plan(P2_ROWS("Immediate correct plan."), "Correct sleep."), reply("Correct.")),
    );
    const rightRes = await push(token, [right]);
    expect(rightRes.status).toBe(200);
    expect(rightRes.body.replanPending).toBe(false);
    expect(rightRes.body.update.replanAt).toBeUndefined();
    expect(ctx.openrouter.chats).toHaveLength(callsBeforeCorrect + 1);
    expect(rightRes.body.update.statusLine).toBe("Correct sleep.");
  });

  it("15. kill-switch (LULL_DISABLE_UNDO_TIP_SNAP=1) disables tip-snap and falls back to normal LLM replan", async () => {
    const prev = process.env.LULL_DISABLE_UNDO_TIP_SNAP;
    process.env.LULL_DISABLE_UNDO_TIP_SNAP = "1";
    try {
      const { token } = await seedInitialPlan();

      ctx.setNow(utc("11:10"));
      const accidental = event("cue", at("11:10"), { kind: "yawning" });
      ctx.openrouter.script(calls(plan(P2_ROWS("After cue."), "After cue."), reply("Noted.")));
      await push(token, [accidental]);

      const callsBeforeUndo = ctx.openrouter.chats.length;
      ctx.setNow(utc("11:11")); // outside 20 s debounce so normal replan runs synchronously
      ctx.openrouter.script(
        calls(plan(P1_ROWS("Normal replan via kill-switch."), "Kill-switch status."), reply("Done.")),
      );
      const del = await request("DELETE", `/api/events/${accidental.id}`, { token });
      expect(del.status).toBe(200);
      expect(ctx.openrouter.chats).toHaveLength(callsBeforeUndo + 1);
      expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("Removed from the log:");
      expect(del.body.update.statusLine).toBe("Kill-switch status.");
    } finally {
      if (prev === undefined) delete process.env.LULL_DISABLE_UNDO_TIP_SNAP;
      else process.env.LULL_DISABLE_UNDO_TIP_SNAP = prev;
    }
  });

  it("16. zero gap window (Race A): Undo arriving inside emitPlanSaved immediately tip-snaps with 0 extra LLM calls", async () => {
    const { token, babyId, p1 } = await seedInitialPlan();

    ctx.setNow(utc("11:10"));
    const accidental = event("sleep", at("11:10"), { location: "crib" });
    let undoBody: any;
    const callsBeforePush = ctx.openrouter.chats.length;

    const unsub = onPlanSaved(async () => {
      unsub();
      ctx.setNow(new Date(Date.parse(utc("11:10")) + 1_000).toISOString());
      const del = await request("DELETE", `/api/events/${accidental.id}`, { token });
      expect(del.status).toBe(200);
      undoBody = del.body;
    });

    try {
      ctx.openrouter.script(calls(plan(P2_ROWS("Race A P2."), "Race A P2."), reply("Asleep.")));
      const pushed = await push(token, [accidental]);
      expect(pushed.status).toBe(200);
    } finally {
      unsub();
    }

    // Immediate tip-snap succeeded with 0 extra LLM calls and did not re-queue a late undo replan.
    expect(ctx.openrouter.chats).toHaveLength(callsBeforePush + 1);
    expect(undoBody.replanPending).toBe(false);
    expect(undoBody.update.replanAt).toBeUndefined();
    expect(undoBody.update.plan.rows).toEqual(p1.rows);
    expect(undoBody.update.plan.logRev).toBe(undoBody.event.rev);
    expect(undoBody.update.statusLine).toBe("P1 status: awake since 10:00.");

    const [state] = await ctx.db
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, babyId));
    expect(state!.pendingSince).toBeNull();
    expect(state!.pendingEventIds).toEqual([]);
    expect(state!.leaseUntil).toBeNull();

    await ctx.advance(30_000);
    expect(ctx.openrouter.chats).toHaveLength(callsBeforePush + 1);
  });

  it("17. concurrent non-Undo mutations (PATCH /api/baby) do not drop leased chat, forcedReplan, or non-undone event turns (clears checkpoint only)", async () => {
    // 17a: Concurrent PATCH /api/baby during a leased POST /api/chat (with log_event receipt).
    {
      const { token, babyId } = await seedInitialPlan("sub-17a");
      ctx.setNow(utc("11:10"));
      ctx.openrouter.script(
        {
          ...calls(
            tool("log_event", {
              type: "diaper",
              startAt: at("11:09"),
              payload: { kind: "wet" },
            }),
          ),
          during: async () => {
            const patchRes = await request("PATCH", "/api/baby", {
              token,
              body: { name: "Miles" },
            });
            expect(patchRes.status).toBe(200);
          },
        },
        say("Logged the wet diaper for Miles!"),
      );
      const chatRes = await request("POST", "/api/chat", {
        token,
        body: { text: "He just had a wet diaper." },
      });
      expect(chatRes.status).toBe(200);
      // Chat reply, receipt, and chat rows MUST be persisted (not dropped as cancelled).
      expect(chatRes.body.messages.some((m: { kind: string }) => m.kind === "receipt")).toBe(true);
      expect(
        chatRes.body.messages.some(
          (m: { kind: string; text: string }) =>
            m.kind === "model" && m.text.includes("Logged the wet diaper"),
        ),
      ).toBe(true);
      const storedChat = await ctx.db
        .select()
        .from(chatMessage)
        .where(eq(chatMessage.babyId, babyId));
      expect(storedChat.some((r) => r.kind === "parent")).toBe(true);
      expect(storedChat.some((r) => r.kind === "receipt")).toBe(true);
    }

    // 17b: Concurrent PATCH /api/baby during a leased manual forcedReplan (POST /api/plan).
    {
      const { token, babyId } = await seedInitialPlan("sub-17b");
      ctx.setNow(utc("11:10"));
      ctx.openrouter.script({
        ...calls(plan(P2_ROWS("Manual plan kept."), "Manual status kept."), reply("Fresh plan.")),
        during: async () => {
          const patchRes = await request("PATCH", "/api/baby", {
            token,
            body: { name: "Miles" },
          });
          expect(patchRes.status).toBe(200);
        },
      });
      const manualRes = await request("POST", "/api/plan", {
        token,
        body: { reason: "manual" },
      });
      expect(manualRes.status).toBe(200);
      expect(manualRes.body.statusLine).toBe("Manual status kept.");
      const [latest] = await ctx.db
        .select()
        .from(planTable)
        .where(eq(planTable.babyId, babyId))
        .orderBy(desc(planTable.seq))
        .limit(1);
      expect(latest!.trigger).toBe("manual");
    }

    // 17c: Concurrent PATCH /api/baby during an in-flight single-event turn: event turn commits
    // normally (not cancelled) AND clears undo_checkpoint so a later Undo falls back to replan.
    {
      const { token, babyId } = await seedInitialPlan("sub-17c");
      ctx.setNow(utc("11:10"));
      const cue = event("cue", at("11:10"), { kind: "yawning" });
      ctx.openrouter.script({
        ...calls(plan(P2_ROWS("Event plan committed."), "Event status committed."), reply("Done.")),
        during: async () => {
          const patchRes = await request("PATCH", "/api/baby", {
            token,
            body: { name: "Miles" },
          });
          expect(patchRes.status).toBe(200);
        },
      });
      const pushRes = await push(token, [cue]);
      expect(pushRes.status).toBe(200);
      expect(pushRes.body.update.statusLine).toBe("Event status committed.");
      const [state] = await ctx.db
        .select()
        .from(plannerState)
        .where(eq(plannerState.babyId, babyId));
      expect(state!.undoCheckpoint).toBeNull();
      expect(state!.pendingSince).toBeNull();

      // Deleting the event afterwards must run a normal LLM replan (no tip-snap across baby edit).
      const callsBeforeDelete = ctx.openrouter.chats.length;
      ctx.setNow(utc("11:12"));
      ctx.openrouter.script(calls(plan(P1_ROWS("Replanned after baby edit."), "Replanned."), reply("Ok.")));
      const delRes = await request("DELETE", `/api/events/${cue.id}`, { token });
      expect(delRes.status).toBe(200);
      expect(ctx.openrouter.chats).toHaveLength(callsBeforeDelete + 1);
    }
  });

  it("18. preserves empty-IDs pendingSince on in-flight Undo cancel and rejects tip-snap when empty-IDs pendingSince exists", async () => {
    // 18a: In-flight Undo cancel with an empty-IDs pendingSince mark (e.g., concurrent chat saved
    // a profile fact without updating the plan -> markPending(db, babyId, [], at)).
    {
      const { token, babyId } = await seedInitialPlan("sub-18a");
      ctx.setNow(utc("11:10"));
      const accidental = event("sleep", at("11:10"), { location: "crib" });
      const pendingAt = new Date(Date.parse(utc("11:10")) + 1_000);
      let undoBody: any;

      ctx.openrouter.script({
        ...calls(plan(P2_ROWS("Should cancel."), "Should cancel."), reply("Cancelled.")),
        during: async () => {
          await markPending(ctx.db, babyId, [], pendingAt);
          ctx.setNow(new Date(Date.parse(utc("11:10")) + 2_000).toISOString());
          const del = await request("DELETE", `/api/events/${accidental.id}`, { token });
          expect(del.status).toBe(200);
          undoBody = del.body;
        },
      });
      await push(token, [accidental]);

      expect(undoBody.replanPending).toBe(true);
      const [state] = await ctx.db
        .select()
        .from(plannerState)
        .where(eq(plannerState.babyId, babyId));
      expect(state!.pendingSince?.getTime()).toBe(pendingAt.getTime());
      expect(state!.pendingEventIds).toEqual([]);

      // Advancing past debounce runs the preserved empty-IDs pending replan.
      const callsBeforeAdvance = ctx.openrouter.chats.length;
      ctx.openrouter.script(calls(plan(P1_ROWS("Preserved pending ran."), "Preserved."), reply("Ok.")));
      await ctx.advance(25_000);
      expect(ctx.openrouter.chats).toHaveLength(callsBeforeAdvance + 1);
      expect((await ctx.db.select().from(plannerState).where(eq(plannerState.babyId, babyId)))[0]!.statusLine).toBe(
        "Preserved.",
      );
    }

    // 18b: Committed tip-snap Predicate 3 rejects tip-snap when empty-IDs pendingSince is set.
    {
      const { token, babyId } = await seedInitialPlan("sub-18b");
      ctx.setNow(utc("11:10"));
      const accidental = event("cue", at("11:10"), { kind: "yawning" });
      ctx.openrouter.script(calls(plan(P2_ROWS("After cue."), "After cue."), reply("Noted.")));
      await push(token, [accidental]);

      // Mark an empty-IDs pending replan (with no pendingReason and empty pendingEventIds).
      await markPending(ctx.db, babyId, [], new Date(Date.parse(utc("11:10")) + 3_000));

      const callsBeforeDelete = ctx.openrouter.chats.length;
      ctx.setNow(utc("11:12")); // outside debounce so normal replan runs synchronously
      ctx.openrouter.script(
        calls(plan(P1_ROWS("Replanned with empty pending."), "Replanned."), reply("Done.")),
      );
      const del = await request("DELETE", `/api/events/${accidental.id}`, { token });
      expect(del.status).toBe(200);
      expect(ctx.openrouter.chats).toHaveLength(callsBeforeDelete + 1);
      expect(del.body.update.statusLine).toBe("Replanned.");
    }
  });
});
