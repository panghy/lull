import { describe, expect, it } from "vitest";

import { plan as planTable } from "@/lib/db/schema";
import { onPlanSaved } from "@/lib/planner";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

describe("plan logRev, event rev on writes, and DELETE replanPending", () => {
  const ctx = setupApi();

  const DAY = (why = "Midday nap.") => [
    row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), why),
    row("nap-3", "nap", at("15:00"), at("15:15"), at("15:30"), "Afternoon nap."),
    row("nap-4", "nap", at("17:15"), at("17:30"), at("17:45"), "Catnap."),
    row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Target bedtime."),
  ];

  it("returns event.rev on POST/PATCH/DELETE and plan.logRev across all endpoints, including chat-logged events and multi-baby isolation", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    const miloId = session.baby.id as string;
    ctx.setNow(utc("11:00"));

    // 1) POST /api/events returns rev on each result's event and logRev on the resulting plan.
    const morning = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));
    ctx.openrouter.script(calls(plan(DAY("After morning nap.")), reply("Planned.")));
    const created = await push(token, [morning]);
    expect(created.status).toBe(200);
    const rev1 = created.body.results[0].event.rev as number;
    expect(rev1).toBe(1);
    expect(created.body.update.plan.logRev).toBe(1);

    // Repeating an unchanged push keeps rev = 1 without bumping.
    const repeat = await push(token, [morning]);
    expect(repeat.status).toBe(200);
    expect(repeat.body.results[0].status).toBe("unchanged");
    expect(repeat.body.results[0].event.rev).toBe(1);

    // GET /api/plan and GET /api/sync expose the same logRev.
    const pulledPlan = await request("GET", "/api/plan", { token });
    expect(pulledPlan.status).toBe(200);
    expect(pulledPlan.body.plan.logRev).toBe(1);

    const pulledSync = await request("GET", "/api/sync", { token });
    expect(pulledSync.status).toBe(200);
    expect(pulledSync.body.events[0].rev).toBe(1);
    expect(pulledSync.body.update.plan.logRev).toBe(1);

    // 2) PATCH /api/events/:id bumps event.rev; outside debounce, the re-plan's logRev matches it.
    ctx.setNow(utc("11:05"));
    ctx.openrouter.script(calls(plan(DAY("After edited nap.")), reply("Updated.")));
    const patched = await request("PATCH", `/api/events/${morning.id}`, {
      token,
      body: { endAt: at("10:15") },
    });
    expect(patched.status).toBe(200);
    expect(patched.body.event.rev).toBe(2);
    expect(patched.body.update.plan.logRev).toBe(2);

    // 3) Chat turn that logs an event via log_event and updates the plan in the same turn sets
    //    plan.logRev to the newly logged event's rev.
    ctx.setNow(utc("11:10"));
    ctx.openrouter.script(
      calls(
        tool("log_event", {
          type: "diaper",
          startAt: at("11:08"),
          payload: { kind: "wet" },
        }),
        plan(DAY("After chat diaper.")),
        reply("Logged and updated."),
      ),
    );
    const chatRes = await request("POST", "/api/chat", {
      token,
      body: { text: "Wet diaper at 11:08." },
    });
    expect(chatRes.status).toBe(200);
    expect(chatRes.body.events[0].rev).toBe(3);
    expect(chatRes.body.update.plan.logRev).toBe(3);

    // 4) Question answer turn carries logRev on update.plan too.
    ctx.setNow(utc("11:15"));
    ctx.openrouter.script(
      calls(
        tool("ask_question", {
          questions: [{ text: "Any cues?", options: ["Yawning", "None"] }],
          expiresInMin: 15,
        }),
        reply("Quick question."),
      ),
      calls(plan(DAY("After answer.")), reply("Thanks!")),
    );
    const asked = await request("POST", "/api/chat", { token, body: { text: "Check in." } });
    const qId = asked.body.update.question.id as string;
    const itemId = asked.body.update.question.items[0].id as string;
    const answered = await request("POST", `/api/questions/${qId}/answers`, {
      token,
      body: { answers: [{ itemId, option: "None" }] },
    });
    expect(answered.status).toBe(200);
    expect(answered.body.update.plan.logRev).toBe(3);

    // 5) Multi-baby isolation: writing an event for a second baby does not inflate Milo's logRev.
    const addMia = await request("POST", "/api/babies", {
      token,
      body: { name: "Mia", pronoun: "she", birthDate: "2026-10-01", feedingTypes: ["breast"] },
    });
    const miaId = addMia.body.baby.id as string;

    ctx.setNow(utc("11:20"));
    ctx.openrouter.script(
      calls(plan(DAY("Mia plan.")), reply("Mia planned.")),
      calls(plan(DAY("Milo manual plan.")), reply("Milo refreshed.")),
    );
    const miaPush = await request("POST", "/api/events", {
      token,
      headers: { "X-Lull-Baby": miaId },
      body: { events: [event("diaper", at("11:20"), { kind: "wet" })] },
    });
    expect(miaPush.status).toBe(200);
    expect(miaPush.body.results[0].event.rev).toBe(4);
    expect(miaPush.body.update.plan.logRev).toBe(4);

    const miloManual = await request("POST", "/api/plan", {
      token,
      headers: { "X-Lull-Baby": miloId },
      body: { reason: "manual" },
    });
    expect(miloManual.status).toBe(200);
    expect(miloManual.body.plan.logRev).toBe(3);
  });

  it("treats old plan rows without logRev as 0 and preserves logRev on clock-only settleNight", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    // Legacy plan row inserted without logRev defaults to 0.
    await ctx.db.insert(planTable).values({
      babyId: session.baby.id,
      rows: DAY("Legacy plan."),
      trigger: "manual",
      status: "fresh",
      createdAt: ctx.now(),
    });
    const legacy = await request("GET", "/api/plan", { token });
    expect(legacy.status).toBe(200);
    expect(legacy.body.plan.logRev).toBe(0);

    // Evening sleep planned at logRev = 1, then a debounced event (rev = 2) arrives before bedtime,
    // and settleNight updates `night` on read without falsely bumping logRev to 2.
    ctx.setNow(utc("17:45"));
    const eveningSleep = event("sleep", at("17:40"), { location: "crib" });
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-4", "nap", at("17:30"), at("17:40"), at("17:50"), "Late nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        reply("Napping."),
      ),
    );
    const pushedSleep = await push(token, [eveningSleep]);
    expect(pushedSleep.body.update.plan.logRev).toBe(1);

    // Queue a debounced event (rev = 2) inside the 20 s window.
    ctx.setNow(new Date(Date.parse(utc("17:45")) + 5_000).toISOString());
    const debounced = await push(token, [event("diaper", at("17:45"), { kind: "wet" })]);
    expect(debounced.body.results[0].event.rev).toBe(2);
    expect(debounced.body.update.plan.logRev).toBe(1);

    // Before the debounce timer runs, jump only on read? Actually keep clock inside 20s window
    // and instead test settleNight when no pending replan is due yet (e.g., manual plan at 22:19:50
    // with no night yet, event at 22:19:55 -> pending due at 22:20:10, read at 22:20:00 settles night).
    ctx.setNow(utc("22:19"));
    ctx.openrouter.script(
      calls(
        plan([row("bedtime", "bedtime", at("22:15"), at("22:19"), at("22:25"), "Bedtime.")]),
        reply("Bedtime."),
      ),
    );
    const manual = await request("POST", "/api/plan", { token, body: { reason: "manual" } });
    expect(manual.body.plan.logRev).toBe(2);

    ctx.setNow(new Date(Date.parse(utc("22:19")) + 5_000).toISOString());
    const notePush = await push(token, [event("note", at("22:19"), { text: "Quiet room" })]);
    expect(notePush.body.results[0].event.rev).toBe(3);

    // Read inside the debounce window (at +10 s): pending replan is not due yet, settleNight may
    // save a night update, and logRev must stay 2 (not 3).
    ctx.setNow(new Date(Date.parse(utc("22:19")) + 10_000).toISOString());
    const read = await request("GET", "/api/plan", { token });
    expect(read.status).toBe(200);
    expect(read.body.plan.logRev).toBe(2);
  });

  it("distinguishes cancelled Undo (replanPending: false) from Undo that needs a re-plan (replanPending: true, then logRev >= delete rev)", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    const morning = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));
    ctx.openrouter.script(calls(plan(DAY("Initial plan.")), reply("Initial.")));
    const initial = await push(token, [morning]);
    expect(initial.body.results[0].event.rev).toBe(1);
    expect(initial.body.update.plan.logRev).toBe(1);

    // Case A: Undo inside debounce window (sole pending event, 0 model calls) ->
    // previous plan (logRev 1) stands and replanPending is false.
    ctx.setNow(new Date(Date.parse(utc("11:00")) + 5_000).toISOString());
    const accidentalPending = event("diaper", at("11:00"), { kind: "wet" });
    const p1 = await push(token, [accidentalPending]);
    expect(p1.body.results[0].event.rev).toBe(2);

    ctx.setNow(new Date(Date.parse(utc("11:00")) + 8_000).toISOString());
    const delPending = await request("DELETE", `/api/events/${accidentalPending.id}`, { token });
    expect(delPending.status).toBe(200);
    expect(delPending.body.event.rev).toBe(3);
    expect(delPending.body.update.plan.logRev).toBe(1);
    expect(delPending.body.replanPending).toBe(false);
    expect(delPending.body.update.replanAt).toBeUndefined();

    // Case B: Undo while in-flight turn is still calling the model (aborted before saving) ->
    // previous plan (logRev 1) stands and replanPending is false.
    ctx.setNow(utc("11:10"));
    const accidentalInFlight = event("sleep", at("11:10"), {});
    let inFlightDelBody: any;
    ctx.openrouter.script({
      ...calls(plan(DAY("Discarded.")), reply("Discarded.")),
      during: async () => {
        ctx.setNow(new Date(Date.parse(utc("11:10")) + 2_000).toISOString());
        const del = await request("DELETE", `/api/events/${accidentalInFlight.id}`, { token });
        expect(del.status).toBe(200);
        inFlightDelBody = del.body;
      },
    });
    await push(token, [accidentalInFlight]);
    expect(inFlightDelBody.event.rev).toBe(5);
    expect(inFlightDelBody.update.plan.logRev).toBe(1);
    expect(inFlightDelBody.replanPending).toBe(false);
    expect(inFlightDelBody.update.replanAt).toBeUndefined();

    // Case C: Late undo (#50 Race A: turn already committed a plan seeing the undone event
    // right before DELETE arrived) -> replanPending is true, then follow-up re-plan runs with
    // logRev >= delete.rev.
    ctx.setNow(utc("11:20"));
    const lateAccidental = event("sleep", at("11:20"), {});
    let lateDelBody: any;
    const unsub = onPlanSaved(async () => {
      unsub();
      ctx.setNow(new Date(Date.parse(utc("11:20")) + 1_000).toISOString());
      const del = await request("DELETE", `/api/events/${lateAccidental.id}`, { token });
      expect(del.status).toBe(200);
      lateDelBody = del.body;
    });
    try {
      ctx.openrouter.script(calls(plan(DAY("Saw lateAccidental.")), reply("Asleep.")));
      await push(token, [lateAccidental]);
    } finally {
      unsub();
    }
    const lateDeleteRev = lateDelBody.event.rev as number;
    expect(lateDeleteRev).toBe(7);
    expect(lateDelBody.update.plan.logRev).toBe(6);
    expect(lateDelBody.replanPending).toBe(true);

    // Follow-up re-plan runs after debounce and saves a plan with logRev >= lateDeleteRev.
    ctx.openrouter.script(calls(plan(DAY("Fixed after late undo.")), reply("Fixed.")));
    await ctx.advance(25_000);
    const afterLateUndo = await request("GET", "/api/plan", { token });
    expect(afterLateUndo.status).toBe(200);
    expect(afterLateUndo.body.plan.logRev).toBeGreaterThanOrEqual(lateDeleteRev);
    expect(afterLateUndo.body.plan.rows[0].why).toBe("Fixed after late undo.");

    // Case D: Deleting an older event inside the debounce window -> replanPending: true,
    // and after debounce the new plan has logRev >= delete.rev.
    ctx.setNow(new Date(ctx.now().getTime() + 2_000).toISOString());
    const delOlderDebounced = await request("DELETE", `/api/events/${morning.id}`, { token });
    expect(delOlderDebounced.status).toBe(200);
    const delOlderRev = delOlderDebounced.body.event.rev as number;
    expect(delOlderDebounced.body.replanPending).toBe(true);
    expect(delOlderDebounced.body.update.replanAt).toBeDefined();
    expect(delOlderDebounced.body.update.plan.logRev).toBeLessThan(delOlderRev);

    ctx.openrouter.script(calls(plan(DAY("Re-planned without morning nap.")), reply("Updated.")));
    await ctx.advance(25_000);
    const afterOlderDel = await request("GET", "/api/plan", { token });
    expect(afterOlderDel.body.plan.logRev).toBeGreaterThanOrEqual(delOlderRev);

    // Case E: Deleting an older event outside the debounce window -> synchronous re-plan runs
    // inside DELETE, returning logRev >= delete.rev and replanPending: false.
    ctx.setNow(utc("12:00"));
    const feed = event("feed_bottle", at("11:55"), { milk: "formula", takenMl: 120 });
    ctx.openrouter.script(calls(plan(DAY("With feed.")), reply("Logged.")));
    await push(token, [feed]);

    ctx.setNow(utc("12:10"));
    ctx.openrouter.script(calls(plan(DAY("Without feed.")), reply("Removed.")));
    const delSync = await request("DELETE", `/api/events/${feed.id}`, { token });
    expect(delSync.status).toBe(200);
    expect(delSync.body.replanPending).toBe(false);
    expect(delSync.body.update.plan.logRev).toBeGreaterThanOrEqual(delSync.body.event.rev);
  });
});
