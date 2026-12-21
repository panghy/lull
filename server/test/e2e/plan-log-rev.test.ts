import { describe, expect, it } from "vitest";

import { event as eventTable, plan as planTable } from "@/lib/db/schema";
import { upsertEvents } from "@/lib/events/store";
import { onPlanSaved } from "@/lib/planner";
import { loadContext } from "@/lib/planner/context";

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

    // 2) PATCH /api/events/:id bumps event.rev; outside debounce, the re-plan runs synchronously
    //    (replanPending: false, logRev === rev). Inside debounce, replanPending is true until
    //    the follow-up re-plan runs with logRev >= rev.
    ctx.setNow(utc("11:05"));
    ctx.openrouter.script(calls(plan(DAY("After edited nap.")), reply("Updated.")));
    const patched = await request("PATCH", `/api/events/${morning.id}`, {
      token,
      body: { endAt: at("10:15") },
    });
    expect(patched.status).toBe(200);
    expect(patched.body.event.rev).toBe(2);
    expect(patched.body.update.plan.logRev).toBe(2);
    expect(patched.body.replanPending).toBe(false);

    ctx.setNow(new Date(Date.parse(utc("11:05")) + 5_000).toISOString());
    const debouncedPatch = await request("PATCH", `/api/events/${morning.id}`, {
      token,
      body: { endAt: at("10:20") },
    });
    expect(debouncedPatch.status).toBe(200);
    expect(debouncedPatch.body.event.rev).toBe(3);
    expect(debouncedPatch.body.update.plan.logRev).toBe(2);
    expect(debouncedPatch.body.replanPending).toBe(true);
    expect(debouncedPatch.body.update.replanAt).toBeDefined();

    ctx.openrouter.script(calls(plan(DAY("After debounced edit.")), reply("Updated again.")));
    await ctx.advance(25_000);
    const afterDebouncedPatch = await request("GET", "/api/plan", { token });
    expect(afterDebouncedPatch.status).toBe(200);
    expect(afterDebouncedPatch.body.plan.logRev).toBeGreaterThanOrEqual(3);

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
      ),
      say("Logged and updated."),
    );
    const chatRes = await request("POST", "/api/chat", {
      token,
      body: { text: "Wet diaper at 11:08." },
    });
    expect(chatRes.status).toBe(200);
    expect(chatRes.body.events[0].rev).toBe(4);
    expect(chatRes.body.update.plan.logRev).toBe(4);

    // 4) Question answer turn carries logRev on update.plan too.
    ctx.setNow(utc("11:15"));
    ctx.openrouter.script(
      calls(
        tool("ask_question", {
          questions: [{ text: "Any cues?", options: ["Yawning", "None"] }],
          expiresInMin: 15,
        }),
      ),
      say("Quick question."),
      calls(plan(DAY("After answer."))),
      say("Thanks!"),
    );
    const asked = await request("POST", "/api/chat", { token, body: { text: "Check in." } });
    const qId = asked.body.update.question.id as string;
    const itemId = asked.body.update.question.items[0].id as string;
    const answered = await request("POST", `/api/questions/${qId}/answers`, {
      token,
      body: { answers: [{ itemId, option: "None" }] },
    });
    expect(answered.status).toBe(200);
    expect(answered.body.update.plan.logRev).toBe(4);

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
    expect(miaPush.body.results[0].event.rev).toBe(5);
    expect(miaPush.body.update.plan.logRev).toBe(5);

    const miloManual = await request("POST", "/api/plan", {
      token,
      headers: { "X-Lull-Baby": miloId },
      body: { reason: "manual" },
    });
    expect(miloManual.status).toBe(200);
    expect(miloManual.body.plan.logRev).toBe(4);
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

    // Evening sleep started at 17:40 (not yet the night while bedtime 19:15 is ahead).
    // Plan manually at 19:14:55 (logRev = 1, night = null), push a debounced note at 19:14:58
    // (rev = 2, pending due at 19:15:15), then read at 19:15:02: settleNight opens the night and
    // saves a new plan row on read without falsely bumping logRev to 2.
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
    expect(pushedSleep.body.update.plan.night).toBeNull();

    const bedtimeMs = Date.parse(utc("19:15"));
    ctx.setNow(new Date(bedtimeMs - 5_000).toISOString());
    ctx.openrouter.script(
      calls(
        plan([row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime.")]),
        reply("Almost bedtime."),
      ),
    );
    const manual = await request("POST", "/api/plan", { token, body: { reason: "manual" } });
    expect(manual.status).toBe(200);
    expect(manual.body.plan.logRev).toBe(1);
    expect(manual.body.plan.night).toBeNull();

    ctx.setNow(new Date(bedtimeMs - 2_000).toISOString());
    const notePush = await push(token, [event("note", at("19:14"), { text: "Quiet room" })]);
    expect(notePush.body.results[0].event.rev).toBe(2);

    ctx.setNow(new Date(bedtimeMs + 2_000).toISOString());
    const read = await request("GET", "/api/plan", { token });
    expect(read.status).toBe(200);
    expect(read.body.plan.id).not.toBe(manual.body.plan.id);
    expect(read.body.plan.night?.sleepEventId).toBe(eveningSleep.id);
    expect(read.body.plan.logRev).toBe(1);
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
    // previous plan stands with logRev advanced to delete rev and replanPending is false.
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
    expect(inFlightDelBody.update.plan.logRev).toBe(5);
    expect(inFlightDelBody.replanPending).toBe(false);
    expect(inFlightDelBody.update.replanAt).toBeUndefined();

    // Case B2: Undo one event of an in-flight 2-event batch -> the surviving event will be
    // re-queued on cancel, so replanPending is true and the follow-up plan has logRev >= delete rev.
    ctx.setNow(utc("11:15"));
    const batchUndone = event("diaper", at("11:14"), { kind: "wet" });
    const batchKept = event("cue", at("11:15"), { kind: "yawning" });
    let batchDelBody: any;
    ctx.openrouter.script({
      ...calls(plan(DAY("Batch discarded.")), reply("Discarded.")),
      during: async () => {
        ctx.setNow(new Date(Date.parse(utc("11:15")) + 1_000).toISOString());
        const del = await request("DELETE", `/api/events/${batchUndone.id}`, { token });
        expect(del.status).toBe(200);
        batchDelBody = del.body;
      },
    });
    await push(token, [batchUndone, batchKept]);
    expect(batchDelBody.replanPending).toBe(true);
    expect(batchDelBody.update.plan.logRev).toBe(5);
    ctx.openrouter.script(calls(plan(DAY("Planned surviving cue.")), reply("Planned.")));
    await ctx.advance(25_000);
    const afterBatchCancel = await request("GET", "/api/plan", { token });
    expect(afterBatchCancel.body.plan.logRev).toBeGreaterThanOrEqual(batchDelBody.event.rev);
    expect(afterBatchCancel.body.plan.rows[0].why).toBe("Planned surviving cue.");

    // Case C: Late undo (#50 Race A: non-checkpointable turn — e.g. called set_profile_fact —
    // already committed a plan seeing the undone event right before DELETE arrived) ->
    // replanPending is true, then follow-up re-plan runs with logRev >= delete.rev.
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
      ctx.openrouter.script(
        calls(
          tool("set_profile_fact", { key: "crib_note", value: "blackout" }),
          plan(DAY("Saw lateAccidental.")),
          reply("Asleep."),
        ),
      );
      await push(token, [lateAccidental]);
    } finally {
      unsub();
    }
    const lateDeleteRev = lateDelBody.event.rev as number;
    expect(lateDeleteRev).toBe(10);
    expect(lateDelBody.update.plan.logRev).toBe(9);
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
    ctx.openrouter.script(
      calls(
        plan([
          ...DAY("With feed."),
          row("feed-1", "feed", at("14:45"), at("15:00"), at("15:15"), "Next bottle."),
        ]),
        reply("Logged."),
      ),
    );
    await push(token, [feed]);

    ctx.setNow(utc("12:10"));
    ctx.openrouter.script(calls(plan(DAY("Without feed.")), reply("Removed.")));
    const delSync = await request("DELETE", `/api/events/${feed.id}`, { token });
    expect(delSync.status).toBe(200);
    expect(delSync.body.replanPending).toBe(false);
    expect(delSync.body.update.plan.logRev).toBeGreaterThanOrEqual(delSync.body.event.rev);
  });

  it("advances the in-force plan's logRev when a turn leaves the plan unchanged and reports replanPending on POST /api/events", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    const morning = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));
    ctx.openrouter.script(calls(plan(DAY("Initial plan.")), reply("Initial.")));
    const initial = await push(token, [morning]);
    expect(initial.status).toBe(200);
    expect(initial.body.replanPending).toBe(false);
    const planId = initial.body.update.plan.id as string;
    expect(initial.body.update.plan.logRev).toBe(1);

    // 1) Outside debounce: diaper write where the model only replies (no update_plan).
    //    No new plan row is created, yet the in-force plan's logRev advances to diaper.rev.
    ctx.setNow(utc("11:10"));
    ctx.openrouter.script(calls(reply("Noted the wet diaper.")));
    const diaperRes = await push(token, [event("diaper", at("11:10"), { kind: "wet" })]);
    expect(diaperRes.status).toBe(200);
    expect(diaperRes.body.results[0].event.rev).toBe(2);
    expect(diaperRes.body.replanPending).toBe(false);
    expect(diaperRes.body.update.replanAt).toBeUndefined();
    expect(diaperRes.body.update.plan.id).toBe(planId);
    expect(diaperRes.body.update.plan.logRev).toBe(2);

    const readAfterDiaper = await request("GET", "/api/plan", { token });
    expect(readAfterDiaper.body.plan.id).toBe(planId);
    expect(readAfterDiaper.body.plan.logRev).toBe(2);

    // 2) Inside debounce: POST /api/events returns replanPending: true, and once the pending
    //    replan runs and only replies, logRev reaches the cue's rev without creating a new plan.
    ctx.setNow(new Date(Date.parse(utc("11:10")) + 5_000).toISOString());
    const cueRes = await push(token, [event("cue", at("11:10"), { kind: "yawning" })]);
    expect(cueRes.status).toBe(200);
    expect(cueRes.body.results[0].event.rev).toBe(3);
    expect(cueRes.body.replanPending).toBe(true);
    expect(cueRes.body.update.replanAt).toBeDefined();
    expect(cueRes.body.update.plan.logRev).toBe(2);

    ctx.openrouter.script(calls(reply("Noted the yawning cue.")));
    await ctx.advance(25_000);
    const readAfterCue = await request("GET", "/api/plan", { token });
    expect(readAfterCue.body.plan.id).toBe(planId);
    expect(readAfterCue.body.plan.logRev).toBe(3);
    expect(readAfterCue.body.replanAt).toBeUndefined();

    // 3) Chat reply while an unplanned debounced sleep is pending must NOT advance logRev over
    //    that pending sleep.
    ctx.setNow(new Date(ctx.now().getTime() + 5_000).toISOString());
    const pendingSleep = await push(token, [event("sleep", at("11:11"), { location: "crib" })]);
    expect(pendingSleep.status).toBe(200);
    expect(pendingSleep.body.results[0].event.rev).toBe(4);
    expect(pendingSleep.body.replanPending).toBe(true);

    ctx.openrouter.script(say("You're welcome!"));
    const chatRes = await request("POST", "/api/chat", { token, body: { text: "Thanks!" } });
    expect(chatRes.status).toBe(200);
    expect(chatRes.body.update.plan.logRev).toBe(3);

    // 4) Chat-logged sleep outside debounce (planMayChange: true, no update_plan) must NOT
    //    advance logRev until the scheduled follow-up re-plan actually runs.
    ctx.openrouter.script(calls(plan(DAY("After pending sleep.")), reply("Updated.")));
    await ctx.advance(25_000);
    const settled = await request("GET", "/api/plan", { token });
    expect(settled.body.plan.logRev).toBe(4);
    expect(settled.body.replanAt).toBeUndefined();

    // Advance past the 20 s debounce window so pendingSince is null before the chat turn.
    ctx.setNow(utc("11:35"));
    ctx.openrouter.script(
      calls(
        tool("log_event", {
          type: "sleep",
          startAt: at("11:30"),
          payload: { location: "crib" },
        }),
      ),
      say("Logged that nap."),
    );
    const chatSleep = await request("POST", "/api/chat", {
      token,
      body: { text: "He fell asleep at 11:30." },
    });
    expect(chatSleep.status).toBe(200);
    // LUL-112: the 11:11 sleep was still open, so the server closed it in the same write.
    const loggedSleep = chatSleep.body.events.find((ev: any) => ev.startAt === utc("11:30"));
    expect(loggedSleep.rev).toBe(5);
    expect(
      chatSleep.body.events.find((ev: any) => ev.startAt === utc("11:11")),
    ).toMatchObject({ endedBy: "auto", rev: 6 });
    expect(chatSleep.body.update.plan.logRev).toBe(4);
    expect(chatSleep.body.update.replanAt).toBeDefined();

    // Once the follow-up re-plan runs, logRev catches up to the chat-logged sleep's rev.
    ctx.openrouter.script(calls(plan(DAY("After chat sleep.")), reply("Planned.")));
    await ctx.advance(25_000);
    const afterChatSleep = await request("GET", "/api/plan", { token });
    expect(afterChatSleep.status).toBe(200);
    expect(afterChatSleep.body.plan.logRev).toBeGreaterThanOrEqual(5);
    expect(afterChatSleep.body.replanAt).toBeUndefined();
  });

  it("never overclaims an unseen write committed between loadContext queries", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    const morning = event("sleep", at("09:00"), { location: "crib" }, at("10:00"));
    ctx.openrouter.script(calls(plan(DAY("Initial.")), reply("Initial.")));
    const initial = await push(token, [morning]);
    expect(initial.body.results[0].event.rev).toBe(1);

    // Wrap `ctx.db.select` so that right after the first query against `event` finishes, a
    // concurrent write commits rev 2 before the remaining queries in `loadContext` execute.
    let eventQueries = 0;
    let injectedRev: number | null = null;
    const injectConcurrentWrite = async () => {
      const [inserted] = await upsertEvents(
        ctx.db,
        { familyId: session.family.id, babyId: session.baby.id, memberId: session.member.id },
        [event("diaper", at("11:01"), { kind: "wet" })],
        ctx.now(),
      );
      expect(inserted!.status).toBe("created");
      if (inserted!.status === "created") injectedRev = inserted!.event.rev;
    };

    const wrapQuery = (query: any, onResolve: () => Promise<void>): any =>
      new Proxy(query, {
        get(target, prop, receiver) {
          if (prop === "then") {
            return (onFulfilled: any, onRejected: any) =>
              Promise.resolve(target).then(async (value) => {
                await onResolve();
                return onFulfilled ? onFulfilled(value) : value;
              }, onRejected);
          }
          const value = Reflect.get(target, prop, receiver);
          if (typeof value !== "function") return value;
          return (...args: unknown[]) => {
            const next = value.apply(target, args);
            return next && typeof next === "object" ? wrapQuery(next, onResolve) : next;
          };
        },
      });

    const racingDb = new Proxy(ctx.db, {
      get(target, prop, receiver) {
        if (prop === "select") {
          return (...selectArgs: unknown[]) => {
            const builder = (target.select as (...args: unknown[]) => any)(...selectArgs);
            return new Proxy(builder, {
              get(bTarget, bProp, bReceiver) {
                if (bProp === "from") {
                  return (table: unknown) => {
                    const q = bTarget.from(table);
                    if (table === eventTable) {
                      eventQueries += 1;
                      if (eventQueries === 1) {
                        return wrapQuery(q, injectConcurrentWrite);
                      }
                    }
                    return q;
                  };
                }
                return Reflect.get(bTarget, bProp, bReceiver);
              },
            });
          };
        }
        return Reflect.get(target, prop, receiver);
      },
    });

    const loaded = await loadContext(racingDb, session.family.id, ctx.now(), session.baby.id);
    expect(injectedRev).toBe(2);
    const maxSeenRev = Math.max(0, ...loaded.events.map((row) => row.rev));
    expect(loaded.logRev).toBeLessThanOrEqual(maxSeenRev);
    // Reading max(rev) first means logRev captures 1 (never overclaiming the concurrent rev 2).
    expect(loaded.logRev).toBe(1);
  });
});
