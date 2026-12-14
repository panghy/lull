/**
 * The PRD day for a live run: the same baby, events and times as the scripted scenario
 * "plays the PRD day" in `test/e2e/scenarios.test.ts` (15:10 to the next morning, a
 * three-month-old). There the model's answers are scripted; here a real model answers.
 *
 * Two things follow from that:
 *
 * 1. A hard-limit re-plan fires at the time the model's own plan gives, as the server's job
 *    would, and only if that time comes before the parent's next action. A prompt that never
 *    went out is not answered: the parent then just logs what happened.
 * 2. The baby has the facts onboarding would have saved (bedtime, dream feed), which the
 *    scripted model simply "knew".
 */
import { at, event, TIME_ZONE } from "../planner-helpers";

import type { LiveRun, LiveScenario } from "./runner";

export const prdDay: LiveScenario = {
  name: "prd-day",
  plannedSteps: 14,
  timeZone: TIME_ZONE,
  baby: {
    name: "Milo",
    pronoun: "he",
    birthDate: "2026-09-01",
    feedingTypes: ["breast", "formula"],
    dreamFeed: "open",
  },
  facts: {
    usual_wake_time: "6:30 to 7:00",
    target_bedtime: "19:15",
    naps_per_day: "4, the last one a short catnap",
    nap_location: "crib",
    settling: "pacifier, hand on chest, shushing",
    dream_feed: "yes, a bottle around 22:30, before the parents go to bed",
    night_feeds: "usually one, between 3 and 4 am",
    parent_bedtime: "23:00",
  },

  async play(run: LiveRun) {
    // 15:10 — he falls asleep for nap 3. The first plan of the day.
    await run.goTo(at("15:10"));
    const nap3 = event("sleep", at("15:10"), { location: "crib" });
    await run.send("asleep at 15:10, with the morning's log", "POST", "/api/events", {
      events: [
        event("sleep", at("19:20", -1), { location: "crib" }, at("06:50")),
        event("sleep", at("08:20"), { location: "crib" }, at("09:35")),
        event("sleep", at("11:25"), { location: "crib" }, at("12:50")),
        event(
          "feed_bottle",
          at("13:05"),
          { milk: "formula", offeredMl: 150, takenMl: 120 },
          at("13:05"),
        ),
        nap3,
      ],
    });

    // 15:20 — the parent corrects the bottle in chat.
    await run.goTo(at("15:20"));
    await run.send("chat: the bottle was 130, not 120", "POST", "/api/chat", {
      text: "he took 130 at 1:05, not 120",
    });

    // 15:45 — he stirs, 35 min in.
    await run.goTo(at("15:45"));
    await run.send("stirring at 15:45", "POST", "/api/events", {
      events: [event("stir", at("15:45"), { level: "stirring", sleepId: nap3.id })],
    });

    // The should-wake time of this nap passes while the app is closed.
    const napRow = run.rowOfSleep(nap3.id);
    const wakePrompt = await run.hardLimit({
      label: "should wake",
      row: napRow,
      noRow: "The plan has no row for the sleep in progress.",
      point: "should_wake_by",
      at: napRow?.gradient?.shouldWakeBy,
      noTime: "The plan's row for the sleep in progress has no should-wake time.",
      notAfter: at("16:02"),
    });
    if (wakePrompt) await run.send("the app pulls after the push", "GET", "/api/plan");
    else
      run.skip("the app pulls after the push", "No hard-limit re-plan ran, so no push went out.");

    // 16:02 — he is up: "Waking now" on the prompt, or simply logged.
    await run.goTo(at("16:02"));
    await run.send("waking now at 16:02", "POST", "/api/events", {
      events: [
        ...(wakePrompt && napRow
          ? [
              event("decision", at("16:02"), {
                choice: "waking_now",
                promptId: `${napRow.id}:should_wake_by`,
                sleepId: nap3.id,
              }),
            ]
          : []),
        { ...nap3, endAt: at("16:02") },
      ],
    });

    // 16:50 — a yawn.
    await run.goTo(at("16:50"));
    await run.send("cue: yawning at 16:50", "POST", "/api/events", {
      events: [event("cue", at("16:50"), { kind: "yawning" })],
    });

    // 17:02 to 17:36 — the catnap, on a parent.
    await run.goTo(at("17:02"));
    const nap4 = event("sleep", at("17:02"), { location: "contact" });
    await run.send("asleep at 17:02", "POST", "/api/events", { events: [nap4] });
    await run.goTo(at("17:36"));
    await run.send("awake at 17:36", "POST", "/api/events", {
      events: [{ ...nap4, endAt: at("17:36") }],
    });

    // 19:15 — asleep for the night.
    await run.goTo(at("19:15"));
    const night = event("sleep", at("19:15"), { location: "crib", settled: "fed" });
    await run.send("asleep for the night at 19:15", "POST", "/api/events", { events: [night] });

    // The dream feed time passes while the app is closed.
    const feedRow = run.rowOfKind("dream_feed");
    const feedPrompt = await run.hardLimit({
      label: "dream feed",
      row: feedRow,
      noRow: "The plan has no dream feed row.",
      point: "dream_feed",
      at: feedRow?.likely,
      noTime: "The plan's dream feed row has no time.",
      notAfter: at("22:35"),
    });

    // 22:35 — the dream feed is given.
    await run.goTo(at("22:35"));
    await run.send("dream feed given at 22:35", "POST", "/api/events", {
      events: [
        ...(feedPrompt && feedRow
          ? [
              event("decision", at("22:35"), {
                choice: "feeding",
                promptId: `${feedRow.id}:dream_feed`,
              }),
            ]
          : []),
        event(
          "feed_bottle",
          at("22:35"),
          { milk: "formula", offeredMl: 120, takenMl: 110 },
          at("22:35"),
        ),
      ],
    });

    // 03:40 — a night feed.
    await run.goTo(at("03:40", 1));
    await run.send("night feed at 03:40", "POST", "/api/events", {
      events: [event("feed_breast", at("03:40", 1), { sides: ["left"] }, at("03:55", 1))],
    });

    // 06:45 — the morning wake: the night in one line, then the whole day.
    await run.goTo(at("06:45", 1));
    await run.send("morning wake at 06:45", "POST", "/api/events", {
      events: [{ ...night, endAt: at("06:45", 1) }],
    });
  },
};
