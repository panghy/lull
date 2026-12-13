import { describe, expect, it } from "vitest";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, gradient, plan, push, reply, row, utc } from "../planner-helpers";

function ended(sleep: ReturnType<typeof event>, endAt: string) {
  return { ...sleep, endAt, updatedAt: endAt };
}

describe("settled and day_start events (night waking and Up for the day)", () => {
  const ctx = setupApi();

  async function openNightAt1905(canWakeFrom = at("06:00", 1)) {
    const session = await ctx.signInReady({ name: "Milo", pronoun: "he" });
    const token = session.token as string;

    ctx.setNow(utc("16:30"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-4", "nap", at("16:30"), at("16:45"), at("17:00"), "Catnap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        gradient("bedtime", { canWakeFrom }),
        reply("Planned."),
      ),
    );
    const seed = await push(token, [
      event("sleep", at("13:00"), { location: "crib" }, at("14:30")),
    ]);
    expect(seed.status).toBe(200);

    ctx.setNow(utc("19:05"));
    const nightSleep = event("sleep", at("19:05"), { location: "crib" });
    ctx.openrouter.script(
      calls(
        plan([
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Down for the night.", {
            sleepEventId: nightSleep.id,
          }),
        ]),
        gradient("bedtime", { sleepEventId: nightSleep.id, canWakeFrom }),
        reply("Down for the night."),
      ),
    );
    const started = await push(token, [nightSleep]);
    expect(started.status).toBe(200);
    expect(started.body.update.plan.night).toEqual({
      sleepEventId: nightSleep.id,
      startedAt: utc("19:05"),
    });
    return { token, nightSleep, night: started.body.update.plan.night };
  }

  it("keeps baby asleep on a stir, closes the stir with settled, syncs/serializes it, and advances logRev", async () => {
    const { token, nightSleep } = await openNightAt1905();

    // 01:20: stir arrives (even level "awake") -> baby stays asleep in context, openStir is reported.
    ctx.setNow(utc("01:20", 1));
    ctx.openrouter.script(say("Give him a minute to settle."));
    const stir = event("stir", at("01:20", 1), { level: "awake", sleepId: nightSleep.id });
    const stirRes = await push(token, [stir]);
    expect(stirRes.status).toBe(200);
    expect(stirRes.body.replanPending).toBe(false);
    expect(stirRes.body.update.plan.logRev).toBe(stirRes.body.results[0].event.rev);

    const stirCall = ctx.openrouter.chats.at(-1)!;
    expect(stirCall.context.state).toMatchObject({
      asleep: true,
      sleepEventId: nightSleep.id,
      openStir: { at: at("01:20", 1), minutesAgo: 0 },
    });
    expect(String(stirCall.last.content)).toContain("does not mean");

    // 01:30: settled event closes the stir, syncs cleanly, and advances logRev even without update_plan.
    ctx.setNow(utc("01:30", 1));
    ctx.openrouter.script(say("Back asleep."));
    const settled = event("settled", at("01:30", 1), { sleepId: nightSleep.id });
    const settledRes = await push(token, [settled]);
    expect(settledRes.status).toBe(200);
    expect(settledRes.body.replanPending).toBe(false);
    expect(settledRes.body.results[0].status).toBe("created");
    expect(settledRes.body.results[0].event).toMatchObject({
      id: settled.id,
      type: "settled",
      startAt: utc("01:30", 1),
      endAt: null,
      payload: { sleepId: nightSleep.id },
    });
    expect(settledRes.body.update.plan.logRev).toBe(settledRes.body.results[0].event.rev);

    const settledCall = ctx.openrouter.chats.at(-1)!;
    expect(settledCall.context.state.asleep).toBe(true);
    expect(settledCall.context.state.openStir).toBeUndefined();
    expect(String(settledCall.last.content)).toContain("Back asleep");

    // Invalid settled sleepId is rejected cleanly per-item.
    const bad = await push(token, [event("settled", at("01:31", 1), { sleepId: "not-a-uuid" })]);
    expect(bad.status).toBe(200);
    expect(bad.body.results[0].status).toBe("rejected");

    // GET /api/sync serves the settled event with memberId and rev.
    const sync = await request("GET", "/api/sync", { token });
    expect(sync.status).toBe(200);
    const syncedSettled = sync.body.events.find((e: { id: string }) => e.id === settled.id);
    expect(syncedSettled).toMatchObject({
      id: settled.id,
      type: "settled",
      payload: { sleepId: nightSleep.id },
      rev: settledRes.body.results[0].event.rev,
    });
  });

  it("lets the model ask about an unsettled stir via ask_question and log settled or end the sleep on answer", async () => {
    const { token, nightSleep } = await openNightAt1905();

    // 01:20: stir with no settled event afterwards.
    ctx.setNow(utc("01:20", 1));
    ctx.openrouter.script(say("Listening."));
    const stir = event("stir", at("01:20", 1), { level: "fussing", sleepId: nightSleep.id });
    expect((await push(token, [stir])).status).toBe(200);

    // 01:40: manual plan / check-in sees openStir 20 min ago -> model asks whether Milo settled.
    ctx.setNow(utc("01:40", 1));
    ctx.openrouter.script(
      calls(
        tool("ask_question", {
          questions: [
            {
              text: "Did Milo settle after the 1:20 stir?",
              options: ["Yes, ~10 min later", "Yes, just now", "No, he's up"],
            },
          ],
          expiresInMin: 15,
        }),
        reply("Checking in on the 1:20 stir."),
      ),
    );
    const asked = await request("POST", "/api/plan", { token, body: { reason: "manual" } });
    expect(asked.status).toBe(200);
    expect(ctx.openrouter.chats.at(-1)!.context.state.openStir).toEqual({
      at: at("01:20", 1),
      minutesAgo: 20,
    });
    const q1 = asked.body.question;
    expect(q1.items[0].text).toBe("Did Milo settle after the 1:20 stir?");

    // Answer 1: "Yes, ~10 min later" -> model calls log_event(type: "settled") at stir + 10 min.
    ctx.openrouter.script(
      calls(
        tool("log_event", {
          type: "settled",
          startAt: at("01:30", 1),
          payload: { sleepId: nightSleep.id },
        }),
        reply("Glad he settled at 1:30."),
      ),
    );
    const ans1 = await request("POST", `/api/questions/${q1.id}/answers`, {
      token,
      body: { answers: [{ itemId: q1.items[0].id, option: "Yes, ~10 min later" }] },
    });
    expect(ans1.status).toBe(200);
    expect(ans1.body.events).toHaveLength(1);
    expect(ans1.body.events[0]).toMatchObject({
      type: "settled",
      startAt: utc("01:30", 1),
      payload: { sleepId: nightSleep.id },
    });
    expect(ans1.body.messages.some((m: { kind: string; text: string }) => m.kind === "receipt" && /back asleep/i.test(m.text))).toBe(true);

    // Second stir at 02:10 -> parent answers "Yes, just now" at 02:22 -> model logs settled at now.
    ctx.setNow(utc("02:10", 1));
    ctx.openrouter.script(
      calls(
        tool("ask_question", {
          questions: [
            {
              text: "Did Milo settle after the 2:10 stir?",
              options: ["Yes, ~10 min later", "Yes, just now", "No, he's up"],
            },
          ],
          expiresInMin: 15,
        }),
        reply("Checking in on the 2:10 stir."),
      ),
    );
    const stirMid = await push(token, [
      event("stir", at("02:10", 1), { level: "stirring", sleepId: nightSleep.id }),
    ]);
    const qMid = stirMid.body.update.question;

    ctx.setNow(utc("02:22", 1));
    ctx.openrouter.script(
      calls(
        tool("log_event", {
          type: "settled",
          startAt: at("02:22", 1),
          payload: { sleepId: nightSleep.id },
        }),
        reply("Great — logged him back asleep now."),
      ),
    );
    const ansMid = await request("POST", `/api/questions/${qMid.id}/answers`, {
      token,
      body: { answers: [{ itemId: qMid.items[0].id, option: "Yes, just now" }] },
    });
    expect(ansMid.status).toBe(200);
    expect(ansMid.body.events[0]).toMatchObject({
      type: "settled",
      startAt: utc("02:22", 1),
      payload: { sleepId: nightSleep.id },
    });

    // Third stir at 03:00 -> model asks again; parent answers "No, he's up" -> model ends sleep.
    ctx.setNow(utc("03:00", 1));
    ctx.openrouter.script(
      calls(
        tool("ask_question", {
          questions: [
            {
              text: "Did Milo settle after the 3:00 stir?",
              options: ["Yes, ~10 min later", "Yes, just now", "No, he's up"],
            },
          ],
          expiresInMin: 15,
        }),
        reply("Checking in."),
      ),
    );
    const stir2 = await push(token, [event("stir", at("03:00", 1), { level: "crying", sleepId: nightSleep.id })]);
    const q2 = stir2.body.update.question;

    ctx.setNow(utc("03:10", 1));
    ctx.openrouter.script(
      calls(
        tool("edit_event", { eventId: nightSleep.id, endAt: at("03:00", 1) }),
        reply("Got it — logged him awake at 3:00."),
      ),
    );
    const ans2 = await request("POST", `/api/questions/${q2.id}/answers`, {
      token,
      body: { answers: [{ itemId: q2.items[0].id, option: "No, he's up" }] },
    });
    expect(ans2.status).toBe(200);
    expect(ans2.body.events[0]).toMatchObject({
      id: nightSleep.id,
      type: "sleep",
      endAt: utc("03:00", 1),
    });
    // Still before 6:00 morning window with no day_start -> night stays open!
    expect(ans2.body.update.plan.night).toEqual({
      sleepEventId: nightSleep.id,
      startedAt: utc("19:05"),
    });
  });

  it("closes the night at day_start and re-plans an earlier day from it, including through the logRev barrier", async () => {
    const { token, nightSleep, night } = await openNightAt1905(at("06:00", 1));

    // 04:45 (75 min before canWakeFrom 06:00): parent taps "Up for the day" while asleep ->
    // app sends sleep end + day_start together.
    ctx.setNow(utc("04:45", 1));
    const ds = event("day_start", at("04:45", 1), {});
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-1", "nap", at("06:15", 1), at("06:30", 1), at("06:45", 1), "Early first nap."),
          row("nap-2", "nap", at("09:30", 1), at("09:45", 1), at("10:00", 1), "Second nap."),
          row("nap-3", "nap", at("12:45", 1), at("13:00", 1), at("13:15", 1), "Third nap."),
          row("bedtime", "bedtime", at("18:15", 1), at("18:30", 1), at("18:45", 1), "Earlier bedtime."),
        ]),
        reply("Up early at 4:45 — shifted naps and bedtime earlier."),
      ),
    );
    const res = await push(token, [ended(nightSleep, at("04:45", 1)), ds]);
    expect(res.status).toBe(200);
    expect(res.body.replanPending).toBe(false);
    const dsRev = res.body.results[1].event.rev as number;
    expect(res.body.results[1].event).toMatchObject({
      id: ds.id,
      type: "day_start",
      startAt: utc("04:45", 1),
      endAt: null,
    });
    expect(res.body.update.plan).toMatchObject({
      status: "fresh",
      dayStart: utc("04:45", 1),
      logRev: dsRev,
      night: { ...night, endedAt: utc("04:45", 1) },
    });
    expect(res.body.update.plan.rows[0].id).toBe("nap-1");

    // The model saw morningWake = 04:45 and was NOT told "The night is still open".
    const call = ctx.openrouter.chats.at(-1)!;
    expect(call.context.today.morningWake).toBe(at("04:45", 1));
    expect(String(call.last.content)).toContain("Up for the day at 4:45");
    expect(String(call.last.content)).not.toContain("The night is still open");

    // Deleting (undoing) day_start before 05:00 re-opens the night even after the daytime plan ran.
    ctx.setNow(utc("04:50", 1));
    ctx.openrouter.script(say("Back to night mode."));
    const undone = await request("DELETE", `/api/events/${ds.id}`, { token });
    expect(undone.status).toBe(200);
    expect(undone.body.replanPending).toBe(false);
    expect(undone.body.update.plan.logRev).toBe(undone.body.event.rev);
    expect(undone.body.update.plan.night).toEqual(night);
  });

  it("keeps a night waking open before the morning window, closes on debounced day_start (and re-opens on Undo), and satisfies logRev", async () => {
    const { token, nightSleep, night } = await openNightAt1905(at("06:00", 1));

    // 04:40: night waking (sleep ends before 06:00, no day_start) -> night stays OPEN.
    ctx.setNow(utc("04:40", 1));
    ctx.openrouter.script(say("Still night — try resettling."));
    const wake = await push(token, [ended(nightSleep, at("04:40", 1))]);
    expect(wake.status).toBe(200);
    expect(wake.body.update.plan.night).toEqual(night);
    expect(wake.body.update.plan.dayStart).toBeUndefined();

    // 05:14: still awake before 06:00; parent taps "Up for the day" inside a debounce window ->
    // settleNight immediately closes night at 05:14:05 while logRev stays below day_start's rev
    // until the debounced re-plan finishes!
    ctx.setNow(utc("05:14", 1));
    ctx.openrouter.script(say("Diaper noted."));
    expect((await push(token, [event("diaper", at("05:14", 1), { kind: "wet" })])).status).toBe(200);

    ctx.setNow("2026-12-09T10:14:05.000Z"); // 05:14:05 EST (5 s inside debounce)
    const dsAccidental = event("day_start", "2026-12-09T05:14:05-05:00", {});
    const accPush = await push(token, [dsAccidental]);
    expect(accPush.status).toBe(200);
    expect(accPush.body.replanPending).toBe(true);
    expect(accPush.body.update.plan.night).toEqual({
      ...night,
      endedAt: "2026-12-09T10:14:05.000Z",
    });

    // Undo inside debounce (3 s later, still before 06:00 canWakeFrom): cancels the pending turn
    // and re-opens the night via settleNight!
    ctx.setNow("2026-12-09T10:14:08.000Z");
    const accUndo = await request("DELETE", `/api/events/${dsAccidental.id}`, { token });
    expect(accUndo.status).toBe(200);
    expect(accUndo.body.replanPending).toBe(false);
    expect(accUndo.body.update.plan.night).toEqual(night);

    // Parent taps "Up for the day" for real at 05:14:12 (still inside debounce) -> closes night
    // immediately with logRev < dsRev, then debounced re-plan satisfies the logRev barrier.
    ctx.setNow("2026-12-09T10:14:12.000Z");
    const ds = event("day_start", "2026-12-09T05:14:12-05:00", {});
    const dsPush = await push(token, [ds]);
    expect(dsPush.status).toBe(200);
    expect(dsPush.body.replanPending).toBe(true);
    const dsRev = dsPush.body.results[0].event.rev as number;
    expect(dsPush.body.update.plan.night).toEqual({
      ...night,
      endedAt: "2026-12-09T10:14:12.000Z",
    });
    expect(dsPush.body.update.plan.dayStart).toBe("2026-12-09T10:14:12.000Z");
    expect(dsPush.body.update.plan.logRev).toBeLessThan(dsRev);

    // Follow-up re-plan runs after debounce and satisfies the logRev barrier.
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-1", "nap", at("06:45", 1), at("07:00", 1), at("07:15", 1), "First nap."),
          row("nap-2", "nap", at("10:00", 1), at("10:15", 1), at("10:30", 1), "Second nap."),
          row("nap-3", "nap", at("13:15", 1), at("13:30", 1), at("13:45", 1), "Third nap."),
          row("bedtime", "bedtime", at("18:30", 1), at("18:45", 1), at("19:00", 1), "Bedtime."),
        ]),
        reply("Day planned from 5:14."),
      ),
    );
    await ctx.advance(25_000);
    const afterDebounce = await request("GET", "/api/plan", { token });
    expect(afterDebounce.status).toBe(200);
    expect(afterDebounce.body.plan.logRev).toBeGreaterThanOrEqual(dsRev);
    expect(afterDebounce.body.plan.night).toEqual({
      ...night,
      endedAt: "2026-12-09T10:14:12.000Z",
    });
    expect(afterDebounce.body.plan.dayStart).toBe("2026-12-09T10:14:12.000Z");
  });

  it("closes a night waking at the morning window when no new sleep starts and counts the day from the waking time", async () => {
    const second = await openNightAt1905(at("06:00", 1));
    ctx.setNow(utc("04:40", 1));
    ctx.openrouter.script(say("Still night."));
    const earlyWake = await push(second.token, [ended(second.nightSleep, at("04:40", 1))]);
    expect(earlyWake.status).toBe(200);
    expect(earlyWake.body.update.plan.night).toEqual(second.night);

    // 05:30 pull: still before 06:00 -> night stays open.
    ctx.setNow(utc("05:30", 1));
    const stillNight = await request("GET", "/api/plan", { token: second.token });
    expect(stillNight.status).toBe(200);
    expect(stillNight.body.plan.night).toEqual(second.night);

    // 06:05 pull: past 06:00 morning window with no new sleep -> night closes with endedAt = 04:40
    // and dayStart = 04:40 (the waking time).
    ctx.setNow(utc("06:05", 1));
    const morningPull = await request("GET", "/api/plan", { token: second.token });
    expect(morningPull.status).toBe(200);
    expect(morningPull.body.plan.night).toEqual({
      ...second.night,
      endedAt: utc("04:40", 1),
    });
    expect(morningPull.body.plan.dayStart).toBe(utc("04:40", 1));

    // A manual re-plan at 06:10 sees morningWake = 04:40 (counts the day from the waking time).
    ctx.setNow(utc("06:10", 1));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-1", "nap", at("06:20", 1), at("06:30", 1), at("06:40", 1), "Ready for nap 1."),
          row("nap-2", "nap", at("09:30", 1), at("09:45", 1), at("10:00", 1), "Second nap."),
          row("nap-3", "nap", at("12:45", 1), at("13:00", 1), at("13:15", 1), "Third nap."),
          row("bedtime", "bedtime", at("18:15", 1), at("18:30", 1), at("18:45", 1), "Bedtime."),
        ]),
        reply("Up since 4:40 — first nap soon."),
      ),
    );
    const replanned = await request("POST", "/api/plan", {
      token: second.token,
      body: { reason: "manual" },
    });
    expect(replanned.status).toBe(200);
    expect(ctx.openrouter.chats.at(-1)!.context.today.morningWake).toBe(at("04:40", 1));
    expect(replanned.body.plan.dayStart).toBe(utc("04:40", 1));
  });

  it("does not reopen a clock-closed night when a later turn moves canWakeFrom past now, and keeps closedBy internal", async () => {
    // Open a night with canWakeFrom = 05:00.
    const { token, nightSleep, night } = await openNightAt1905(at("05:00", 1));

    // 04:40: early waking (before 05:00 canWakeFrom) -> night stays open.
    ctx.setNow(utc("04:40", 1));
    ctx.openrouter.script(say("Still night."));
    const wake = await push(token, [ended(nightSleep, at("04:40", 1))]);
    expect(wake.status).toBe(200);
    expect(wake.body.update.plan.night).toEqual(night);

    // 05:05: pull past 05:00 -> settleNight closes the night by the clock at 04:40.
    ctx.setNow(utc("05:05", 1));
    const closedPull = await request("GET", "/api/plan", { token });
    expect(closedPull.status).toBe(200);
    expect(closedPull.body.plan.night).toEqual({ ...night, endedAt: utc("04:40", 1) });
    expect("closedBy" in closedPull.body.plan.night).toBe(false);

    // 05:10: a later turn sets canWakeFrom = 06:00 (past now) -> must NOT reopen the night!
    ctx.setNow(utc("05:10", 1));
    ctx.openrouter.script(
      calls(
        plan([
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime.", {
            sleepEventId: nightSleep.id,
          }),
          row("nap-1", "nap", at("06:30", 1), at("06:45", 1), at("07:00", 1), "First nap."),
          row("nap-2", "nap", at("09:45", 1), at("10:00", 1), at("10:15", 1), "Second nap."),
          row("nap-3", "nap", at("13:00", 1), at("13:15", 1), at("13:30", 1), "Third nap."),
        ]),
        gradient("bedtime", { sleepEventId: nightSleep.id, canWakeFrom: at("06:00", 1) }),
        reply("Noted the diaper."),
      ),
    );
    const afterShift = await push(token, [event("diaper", at("05:10", 1), { kind: "wet" })]);
    expect(afterShift.status).toBe(200);
    expect(afterShift.body.update.plan.night).toEqual({ ...night, endedAt: utc("04:40", 1) });
    expect("closedBy" in afterShift.body.update.plan.night).toBe(false);
  });
});
