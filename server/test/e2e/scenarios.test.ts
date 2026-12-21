/**
 * Scenario replay (spec 9.2, the main gate): whole days played against the API with a
 * scripted OpenRouter. Each scenario writes a JSON transcript and a plan timeline to
 * `server/test-artifacts/`.
 */
import { eq } from "drizzle-orm";
import { afterEach, describe, expect, it } from "vitest";

import { llmCall, plan as planTable } from "@/lib/db/schema";
import { onPlanSaved, replan, type PlanSavedEvent } from "@/lib/planner";
import { SHIFTED_STATUS } from "@/lib/planner/turn";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import {
  at,
  event,
  gradient,
  LADDER,
  plan,
  push,
  recorder,
  reply,
  row,
  utc,
} from "../planner-helpers";

const rowOf = (update: any, id: string) => update.plan.rows.find((r: any) => r.id === id);

describe("scenario replay", () => {
  const ctx = setupApi();
  const saved: PlanSavedEvent[] = [];
  let stop: (() => void) | undefined;

  const listen = () => {
    saved.length = 0;
    stop = onPlanSaved((plan) => {
      saved.push(plan);
    });
  };
  afterEach(() => stop?.());

  /** The morning of the scenario day, as the app back-filled it. */
  const morning = () => [
    event("sleep", at("19:20", -1), { location: "crib" }, at("06:50")),
    event("sleep", at("08:20"), { location: "crib" }, at("09:35")),
    event("sleep", at("11:25"), { location: "crib" }, at("12:50")),
    event(
      "feed_bottle",
      at("13:05"),
      { milk: "formula", offeredMl: 150, takenMl: 120 },
      at("13:05"),
    ),
  ];

  it("plays the PRD day: 15:10 to the next morning", async () => {
    listen();
    const session = await ctx.signInReady();
    const token = session.token;
    const familyId = session.family.id;
    await request("PATCH", "/api/baby", { token, body: { dreamFeed: "open" } });
    const rec = recorder(ctx, "prd-day");

    // 15:10 — he falls asleep for nap 3. The first plan of the day.
    ctx.setNow(utc("15:10"));
    const log = morning();
    const bottle = log[3]!;
    const nap3 = event("sleep", at("15:10"), { location: "crib" });
    ctx.openrouter.script(
      calls(
        plan([
          row(
            "nap-3",
            "nap",
            at("15:00"),
            at("15:10"),
            at("15:20"),
            "Asleep at 3:10 after a long stretch awake.",
          ),
          row(
            "nap-4",
            "nap",
            at("17:00"),
            at("17:15"),
            at("17:30"),
            "A short catnap to reach bedtime.",
          ),
          row(
            "bedtime",
            "bedtime",
            at("19:00"),
            at("19:15"),
            at("19:30"),
            "Usual bedtime after the catnap.",
          ),
          row(
            "dream-feed",
            "dream_feed",
            at("22:15"),
            at("22:30"),
            at("22:45"),
            "Before you go to bed.",
            {
              volumeMl: { min: 90, max: 130 },
            },
          ),
        ]),
        gradient("nap-3", {
          canWakeFrom: at("15:50"),
          shouldWakeBy: at("16:00"),
          mustWakeBy: at("16:20"),
          stirPoints: [at("15:55")],
          ladder: LADDER,
        }),
        reply("Asleep at 3:10. Wake him by 4:00 to protect bedtime."),
      ),
    );
    const first = await rec.send("asleep at 15:10, with the morning's log", "POST", "/api/events", {
      token,
      body: { events: [...log, nap3] },
    });
    expect(first.status).toBe(200);
    expect(first.body.update.plan).toMatchObject({ status: "fresh" });
    expect(first.body.update.plan.rows.map((r: any) => r.id)).toEqual([
      "nap-3",
      "nap-4",
      "bedtime",
      "dream-feed",
    ]);
    expect(first.body.update.statusLine).toBe(
      "Asleep at 3:10. Wake him by 4:00 to protect bedtime.",
    );
    // The server linked the sleep in progress to its row and kept the gradient with the ladder.
    expect(rowOf(first.body.update, "nap-3")).toMatchObject({
      sleepEventId: nap3.id,
      likely: utc("15:10"),
      gradient: { shouldWakeBy: utc("16:00"), mustWakeBy: utc("16:20"), ladder: LADDER },
    });
    expect(
      saved.at(-1)!.plan.prompts.map((p) => [p.decisionId, p.at.toISOString(), p.sleepEventId]),
    ).toEqual([
      ["nap-3:should_wake_by", utc("16:00"), nap3.id],
      ["nap-3:must_wake_by", utc("16:20"), nap3.id],
      ["dream-feed:dream_feed", utc("22:30"), null],
    ]);
    rec.note(
      "prompt points of the first plan",
      saved.at(-1)!.plan.prompts.map((p) => `${p.decisionId} at ${p.at.toISOString()}`),
    );

    // 15:20 — the parent corrects the bottle in chat. The model edits the log; a receipt with Undo.
    ctx.setNow(utc("15:20"));
    ctx.openrouter.script(
      calls(
        tool("edit_event", {
          eventId: bottle.id,
          payload: { milk: "formula", offeredMl: 150, takenMl: 130 },
        }),
      ),
      say("Fixed: 130 ml at 1:05. The plan stays as it is."),
    );
    const chat = await rec.send("chat: the bottle was 130, not 120", "POST", "/api/chat", {
      token,
      body: { text: "he took 130 at 1:05, not 120" },
    });
    expect(chat.status).toBe(200);
    expect(chat.body.messages.map((m: any) => [m.kind, m.text])).toEqual([
      ["receipt", "Changed bottle 130 ml at 1:05 PM (was bottle 120 ml at 1:05 PM)"],
      ["model", "Fixed: 130 ml at 1:05. The plan stays as it is."],
    ]);
    expect(chat.body.messages[0].undo).toMatchObject({
      op: "restore",
      event: { id: bottle.id, payload: { takenMl: 120 } },
    });
    expect(chat.body.events).toMatchObject([{ id: bottle.id, payload: { takenMl: 130 } }]);

    // 15:45 — he stirs 35 min in. The cached ladder answers at once; the model adds a line.
    ctx.setNow(utc("15:45"));
    ctx.openrouter.script(
      calls(reply("35 min in. Worth a real try for 10 to 15 min: pause, pacifier, hand on chest.")),
    );
    const stir = await rec.send("stirring at 15:45", "POST", "/api/events", {
      token,
      body: { events: [event("stir", at("15:45"), { level: "stirring", sleepId: nap3.id })] },
    });
    expect(ctx.openrouter.chats.at(-1)!.last.content).toContain("35 min into the sleep");
    expect(ctx.openrouter.chats.at(-1)!.last.content).toContain("real effort");
    expect(stir.body.update.plan.id).toBe(first.body.update.plan.id);
    expect(stir.body.update.statusLine).toContain("35 min in");

    // 16:00 — the should-wake time passes while the app is closed. The nudges job re-plans first.
    ctx.setNow(utc("16:00"));
    ctx.openrouter.script(
      calls(
        tool("show_decision", {
          text: "Wake him by 4:00 to protect bedtime.",
          recommended: "waking_now",
          rowId: "nap-3",
          point: "should_wake_by",
          deadline: at("16:20"),
          actions: [
            { label: "Waking now", choice: "waking_now" },
            { label: "10 more min", choice: "ten_more" },
            { label: "Let him sleep", choice: "let_sleep" },
          ],
        }),
        reply("Time to wake him."),
      ),
    );
    await rec.server("hard limit: nap-3 should wake by 16:00", () =>
      replan(
        familyId,
        {
          kind: "hard_limit",
          rowId: "nap-3",
          point: "should_wake_by",
          at: utc("16:00"),
        },
        session.baby.id,
      ),
    );
    const card = await rec.send("the app pulls after the push", "GET", "/api/plan", { token });
    expect(card.body.decision).toEqual({
      id: "nap-3:should_wake_by",
      text: "Wake him by 4:00 PM to protect bedtime.",
      deadline: utc("16:20"),
      pointAt: utc("16:00"),
      actions: [
        { id: "WAKING_NOW", label: "Wake now", choice: "waking_now" },
        { id: "TEN_MORE", label: "10 more minutes", choice: "ten_more" },
        { id: "LET_SLEEP", label: "Let him sleep", choice: "let_sleep" },
      ],
    });

    // 16:02 — "Waking now": a decision and the end of the sleep, in one push, one model call.
    ctx.setNow(utc("16:02"));
    const before = ctx.openrouter.chats.length;
    ctx.openrouter.script(
      calls(
        plan([
          row(
            "nap-4",
            "nap",
            at("17:00"),
            at("17:15"),
            at("17:30"),
            "A catnap about 75 min after waking.",
          ),
          row(
            "bedtime",
            "bedtime",
            at("19:00"),
            at("19:15"),
            at("19:30"),
            "Usual bedtime after the catnap.",
          ),
          row(
            "dream-feed",
            "dream_feed",
            at("22:15"),
            at("22:30"),
            at("22:45"),
            "Before you go to bed.",
          ),
        ]),
        gradient("nap-4", {
          cueFrom: at("16:55"),
          idealDown: at("17:10"),
          mustDownBy: at("17:30"),
        }),
        reply("Up at 4:02 after 52 min. Next nap around 5:15, bedtime around 7:15."),
      ),
    );
    const woke = await rec.send("waking now at 16:02", "POST", "/api/events", {
      token,
      body: {
        events: [
          event("decision", at("16:02"), {
            choice: "waking_now",
            promptId: "nap-3:should_wake_by",
            sleepId: nap3.id,
          }),
          { ...nap3, endAt: at("16:02") },
        ],
      },
    });
    expect(ctx.openrouter.chats.length - before).toBe(1);
    expect(woke.body.update.decision).toBeUndefined();
    expect(woke.body.update.plan.rows.map((r: any) => r.id)).toEqual([
      "nap-4",
      "bedtime",
      "dream-feed",
    ]);
    expect(saved.at(-1)!.plan.prompts.map((p) => [p.decisionId, p.at.toISOString()])).toEqual([
      ["nap-4:must_down_by", utc("17:30")],
      ["dream-feed:dream_feed", utc("22:30")],
    ]);

    // 16:50 — a yawn in the put-down zone moves the nap earlier.
    ctx.setNow(utc("16:50"));
    ctx.openrouter.script(
      calls(
        plan(
          [
            row(
              "nap-4",
              "nap",
              at("16:55"),
              at("17:00"),
              at("17:15"),
              "He is yawning: start the wind-down now.",
            ),
            row(
              "bedtime",
              "bedtime",
              at("19:00"),
              at("19:10"),
              at("19:30"),
              "A little earlier after an early catnap.",
            ),
            row(
              "dream-feed",
              "dream_feed",
              at("22:15"),
              at("22:30"),
              at("22:45"),
              "Before you go to bed.",
            ),
          ],
          "Yawning is a sleepy cue. I moved his nap up to around 5:00.",
        ),
        gradient("nap-4", {
          cueFrom: at("16:45"),
          idealDown: at("16:55"),
          mustDownBy: at("17:15"),
        }),
      ),
    );
    const yawn = await rec.send("cue: yawning at 16:50", "POST", "/api/events", {
      token,
      body: { events: [event("cue", at("16:50"), { kind: "yawning" })] },
    });
    expect(rowOf(yawn.body.update, "nap-4").likely).toBe(utc("17:00"));
    expect(yawn.body.update.statusLine).toBe(
      "Yawning is a sleepy cue. I moved his nap up to around 5:00.",
    );

    // 17:02 — asleep for the catnap. Its wake zone and a ladder that never extends it.
    ctx.setNow(utc("17:02"));
    const nap4 = event("sleep", at("17:02"), { location: "contact" });
    ctx.openrouter.script(
      calls(
        gradient("nap-4", {
          sleepEventId: nap4.id,
          canWakeFrom: at("17:25"),
          shouldWakeBy: at("17:35"),
          mustWakeBy: at("17:45"),
          ladder: [
            {
              fromMin: 0,
              effort: "none",
              steps: [],
              then: "Get him up. Never extend the last catnap.",
            },
          ],
        }),
        reply("Catnap started. Wake him by 5:35."),
      ),
    );
    const catnap = await rec.send("asleep at 17:02", "POST", "/api/events", {
      token,
      body: { events: [nap4] },
    });
    // The catnap has started: its row has the wake zone, and no put-down zone any more.
    const catnapRow = rowOf(catnap.body.update, "nap-4");
    expect(catnapRow).toMatchObject({
      sleepEventId: nap4.id,
      gradient: { canWakeFrom: utc("17:25"), shouldWakeBy: utc("17:35") },
    });
    expect(catnapRow.gradient).not.toHaveProperty("idealDown");
    expect(catnapRow.gradient).not.toHaveProperty("mustDownBy");

    // 17:36 — awake. Bedtime gets its put-down zone.
    ctx.setNow(utc("17:36"));
    ctx.openrouter.script(
      calls(
        plan([
          row(
            "bedtime",
            "bedtime",
            at("19:00"),
            at("19:10"),
            at("19:25"),
            "About 95 min after the catnap.",
          ),
          row(
            "dream-feed",
            "dream_feed",
            at("22:15"),
            at("22:30"),
            at("22:45"),
            "Before you go to bed.",
          ),
        ]),
        gradient("bedtime", {
          cueFrom: at("18:45"),
          idealDown: at("19:00"),
          mustDownBy: at("19:25"),
        }),
        reply("Up at 5:36. Bedtime around 7:10."),
      ),
    );
    await rec.send("awake at 17:36", "POST", "/api/events", {
      token,
      body: { events: [{ ...nap4, endAt: at("17:36") }] },
    });

    // 19:15 — asleep for the night.
    ctx.setNow(utc("19:15"));
    const nightSleep = event("sleep", at("19:15"), { location: "crib", settled: "fed" });
    ctx.openrouter.script(
      calls(
        plan([
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:25"), "Asleep at 7:15."),
          row(
            "dream-feed",
            "dream_feed",
            at("22:15"),
            at("22:30"),
            at("22:45"),
            "Before you go to bed.",
          ),
          row(
            "nap-1",
            "nap",
            at("08:00", 1),
            at("08:20", 1),
            at("08:45", 1),
            "About 90 min after the morning wake.",
          ),
        ]),
        gradient("bedtime", {
          stirPoints: [at("19:55")],
          ladder: [
            {
              fromMin: 0,
              toMin: 60,
              effort: "real",
              steps: ["Pause 2 min", "Pacifier", "Hand on chest"],
              limitMin: 15,
              then: "Treat it as a false start: a short reset, then try again.",
            },
            { fromMin: 60, effort: "light", steps: ["Pacifier"], then: "Feed if it has been 3 h." },
          ],
        }),
        reply("Asleep at 7:15. Dream feed around 10:30."),
      ),
    );
    const bed = await rec.send("asleep for the night at 19:15", "POST", "/api/events", {
      token,
      body: { events: [nightSleep] },
    });
    expect(rowOf(bed.body.update, "bedtime").sleepEventId).toBe(nightSleep.id);
    // Night sleep has no wake prompts; the dream feed is its own row.
    expect(saved.at(-1)!.plan.prompts.map((p) => p.decisionId)).toEqual(["dream-feed:dream_feed"]);

    // 22:30 — the dream feed time, app closed.
    ctx.setNow(utc("22:30"));
    ctx.openrouter.script(
      calls(
        tool("show_decision", {
          text: "Dream feed now?",
          rowId: "dream-feed",
          point: "dream_feed",
          actions: [
            { label: "Feeding", choice: "feeding" },
            { label: "Skip", choice: "skip" },
          ],
        }),
      ),
      say("Dream feed window."),
    );
    const dream = await rec.server("hard limit: dream feed at 22:30", () =>
      replan(
        familyId,
        {
          kind: "hard_limit",
          rowId: "dream-feed",
          point: "dream_feed",
          at: utc("22:30"),
        },
        session.baby.id,
      ),
    );
    expect(dream.outcome).toBe("unchanged");

    // 22:35 — "Feeding": a decision and a bottle.
    ctx.setNow(utc("22:35"));
    ctx.openrouter.script(calls(reply("Dream feed done. See you in the morning.")));
    const fed = await rec.send("dream feed given at 22:35", "POST", "/api/events", {
      token,
      body: {
        events: [
          event("decision", at("22:35"), { choice: "feeding", promptId: "dream-feed:dream_feed" }),
          event(
            "feed_bottle",
            at("22:35"),
            { milk: "formula", offeredMl: 120, takenMl: 110 },
            at("22:35"),
          ),
        ],
      },
    });
    expect(fed.body.update.decision).toBeUndefined();
    expect(fed.body.update.statusLine).toBe("Dream feed done. See you in the morning.");

    // 03:40 — a night feed changes nothing: no new plan.
    ctx.setNow(utc("03:40", 1));
    ctx.openrouter.script(say("Night feed logged. Nothing changes."));
    const nightFeed = await rec.send("night feed at 03:40", "POST", "/api/events", {
      token,
      body: { events: [event("feed_breast", at("03:40", 1), { sides: ["left"] }, at("03:55", 1))] },
    });
    expect(nightFeed.body.update.plan.id).toBe(bed.body.update.plan.id);
    expect(nightFeed.body.update.statusLine).toBe("Night feed logged. Nothing changes.");

    // 06:45 — the morning wake: the night in one line, then the whole day.
    ctx.setNow(utc("06:45", 1));
    ctx.openrouter.script(
      calls(
        plan([
          row(
            "nap-1",
            "nap",
            at("08:00", 1),
            at("08:15", 1),
            at("08:30", 1),
            "About 90 min after waking.",
          ),
          row(
            "nap-2",
            "nap",
            at("11:00", 1),
            at("11:20", 1),
            at("11:40", 1),
            "Midday nap, usually his longest.",
          ),
          row("nap-3", "nap", at("14:15", 1), at("14:35", 1), at("15:00", 1), "Afternoon nap."),
          row("nap-4", "nap", at("17:00", 1), at("17:10", 1), at("17:25", 1), "A short catnap."),
          row(
            "bedtime",
            "bedtime",
            at("19:00", 1),
            at("19:15", 1),
            at("19:30", 1),
            "Usual bedtime.",
          ),
          row(
            "feed-1",
            "feed",
            at("07:00", 1),
            at("07:15", 1),
            at("07:30", 1),
            "Morning feed after waking.",
          ),
        ]),
        gradient("nap-1", {
          cueFrom: at("07:55", 1),
          idealDown: at("08:10", 1),
          mustDownBy: at("08:30", 1),
        }),
        reply("He slept 11 h 30 with one feed. First nap around 8:15."),
      ),
    );
    const wake = await rec.send("morning wake at 06:45", "POST", "/api/events", {
      token,
      body: { events: [{ ...nightSleep, endAt: at("06:45", 1) }] },
    });
    expect(ctx.openrouter.chats.at(-1)!.last.content).toContain("This is the morning wake-up");
    expect(wake.body.update.plan).toMatchObject({ status: "fresh", dayStart: utc("06:45", 1) });
    expect(wake.body.update.plan.rows).toHaveLength(6);
    // Tonight's bedtime is a new sleep: it does not inherit last night's ladder and stir points.
    expect(rowOf(wake.body.update, "bedtime").gradient).toBeUndefined();
    expect(rowOf(wake.body.update, "nap-1").gradient).toEqual({
      cueFrom: utc("07:55", 1),
      idealDown: utc("08:10", 1),
      mustDownBy: utc("08:30", 1),
      ladder: [],
    });
    expect(ctx.openrouter.pending()).toBe(0);

    // Every model call of the day is in the log with tokens and cost, and never with the key.
    const logged = await ctx.db.select().from(llmCall).where(eq(llmCall.familyId, familyId));
    expect(logged).toHaveLength(ctx.openrouter.chats.length);
    expect(logged.every((call) => call.outcome === "ok" && Number(call.costUsd) > 0)).toBe(true);
    expect(JSON.stringify(logged)).not.toContain("sk-or-");
    rec.finish();
  });

  it("plays a short nap: the next wake window gets shorter", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    const rec = recorder(ctx, "short-nap");

    ctx.setNow(utc("09:00"));
    const nap = event("sleep", at("09:00"), { location: "crib" });
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-1", "nap", at("08:50"), at("09:00"), at("09:10"), "First nap."),
          row(
            "nap-2",
            "nap",
            at("12:00"),
            at("12:15"),
            at("12:30"),
            "About 95 min after a full nap.",
          ),
          row("nap-3", "nap", at("15:00"), at("15:15"), at("15:30"), "Afternoon nap."),
          row("nap-4", "nap", at("17:15"), at("17:30"), at("17:45"), "A short catnap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Usual bedtime."),
        ]),
        gradient("nap-1", {
          canWakeFrom: at("10:00"),
          shouldWakeBy: at("10:40"),
          mustWakeBy: at("11:00"),
          ladder: LADDER,
        }),
        reply("Asleep at 9:00."),
      ),
    );
    const start = await rec.send("asleep at 09:00", "POST", "/api/events", {
      token,
      body: { events: [event("sleep", at("19:30", -1), {}, at("07:20")), nap] },
    });
    expect(rowOf(start.body.update, "nap-2").likely).toBe(utc("12:15"));

    // He wakes after 32 min: a short nap.
    ctx.setNow(utc("09:32"));
    ctx.openrouter.script(
      calls(
        plan([
          row(
            "nap-2",
            "nap",
            at("10:30"),
            at("10:40"),
            at("10:50"),
            "A short nap, so a shorter wake window: about 70 min.",
          ),
          row(
            "nap-3",
            "nap",
            at("13:20"),
            at("13:40"),
            at("14:00"),
            "Back on track if nap 2 is longer.",
          ),
          row("nap-4", "nap", at("16:30"), at("16:45"), at("17:00"), "A short catnap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Usual bedtime."),
        ]),
        gradient("nap-2", {
          cueFrom: at("10:20"),
          idealDown: at("10:35"),
          mustDownBy: at("10:50"),
        }),
        reply("Only 32 min. Aim for the next nap around 10:40."),
      ),
    );
    const short = await rec.send("awake at 09:32 after 32 min", "POST", "/api/events", {
      token,
      body: { events: [{ ...nap, endAt: at("09:32") }] },
    });
    expect(ctx.openrouter.chats.at(-1)!.last.content).toContain("Sleep ended at 9:32 after 32 min");
    expect(short.body.update.plan.status).toBe("fresh");
    // The wake window after the short nap is shorter than the one planned after a full nap.
    expect(Date.parse(rowOf(short.body.update, "nap-2").likely)).toBeLessThan(
      Date.parse(utc("12:15")),
    );
    expect(short.body.update.statusLine).toBe("Only 32 min. Aim for the next nap around 10:40.");
    rec.finish();
  });

  it("plays a false start: bedtime stays bedtime", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    await request("PATCH", "/api/baby", { token, body: { dreamFeed: "open" } });
    const rec = recorder(ctx, "false-start");
    const bedtimePlan = (likely: string, why: string) =>
      plan([
        row("bedtime", "bedtime", at("19:00"), at(likely), at("20:15"), why),
        row(
          "dream-feed",
          "dream_feed",
          at("22:15"),
          at("22:30"),
          at("22:45"),
          "Before you go to bed.",
        ),
      ]);

    ctx.setNow(utc("19:10"));
    const attempt = event("sleep", at("19:10"), { location: "crib" });
    ctx.openrouter.script(calls(bedtimePlan("19:10", "Asleep at 7:10."), reply("Asleep at 7:10.")));
    const down = await rec.send("asleep at 19:10", "POST", "/api/events", {
      token,
      body: { events: [event("sleep", at("15:30"), {}, at("16:40")), attempt] },
    });
    expect(rowOf(down.body.update, "bedtime").sleepEventId).toBe(attempt.id);

    // Awake again after 25 min.
    ctx.setNow(utc("19:35"));
    ctx.openrouter.script(
      calls(
        bedtimePlan("19:55", "A false start. A short reset, then try again."),
        gradient("bedtime", { idealDown: at("19:50"), mustDownBy: at("20:15") }),
        reply("A false start after 25 min. Keep it calm and dim, and try again around 7:55."),
      ),
    );
    const up = await rec.send("awake at 19:35 after 25 min", "POST", "/api/events", {
      token,
      body: { events: [{ ...attempt, endAt: at("19:35") }] },
    });
    expect(ctx.openrouter.chats.at(-1)!.last.content).toContain("after 25 min");
    const bedtime = rowOf(up.body.update, "bedtime");
    expect(bedtime.kind).toBe("bedtime");
    expect(bedtime.likely).toBe(utc("19:55"));
    // The row is free again for the next attempt, and no nap row appeared.
    expect(bedtime.sleepEventId).toBeUndefined();
    expect(up.body.update.plan.rows.some((r: any) => r.kind === "nap")).toBe(false);

    ctx.setNow(utc("19:58"));
    const second = event("sleep", at("19:58"), { location: "crib" });
    ctx.openrouter.script(say("Asleep at 7:58."));
    const again = await rec.send("asleep again at 19:58", "POST", "/api/events", {
      token,
      body: { events: [second] },
    });
    // The model left the plan alone; the server linked the new attempt to the bedtime row.
    expect(rowOf(again.body.update, "bedtime")).toMatchObject({
      likely: utc("19:55"),
      sleepEventId: second.id,
    });
    rec.finish();
  });

  it("plays an invalid tool call: one repair turn, then the call is dropped", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    const rec = recorder(ctx, "invalid-tool-call");
    const good = [
      row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap."),
      row("nap-3", "nap", at("15:45"), at("16:00"), at("16:15"), "Afternoon nap."),
      row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Usual bedtime."),
    ];

    ctx.setNow(utc("11:00"));
    const nap1 = event("sleep", at("09:30"), {}, at("11:00"));
    ctx.openrouter.script(
      calls(
        plan(good),
        gradient("nap-2", { idealDown: at("12:40"), mustDownBy: at("13:00") }),
        reply("Next nap around 12:45."),
      ),
    );
    const first = await rec.send("awake at 11:00", "POST", "/api/events", {
      token,
      body: { events: [event("sleep", at("19:30", -1), {}, at("07:00")), nap1] },
    });
    expect(first.body.update.plan.status).toBe("fresh");

    // He falls asleep at 12:57. The model sends a plan whose times are out of order, twice.
    ctx.setNow(utc("12:57"));
    const broken = plan([row("nap-2", "nap", at("13:10"), at("12:57"), at("12:40"), "Asleep.")]);
    ctx.openrouter.script(calls(broken), calls(broken), say("I could not update the plan."));
    const nap2 = event("sleep", at("12:57"), {});
    const before = ctx.openrouter.chats.length;
    const second = await rec.send(
      "asleep at 12:57; the model's plan is invalid twice",
      "POST",
      "/api/events",
      {
        token,
        body: { events: [nap2] },
      },
    );

    const asked = ctx.openrouter.chats.slice(before);
    expect(asked).toHaveLength(3);
    // The repair turn names the problem; the second failure drops the call.
    expect(JSON.parse(asked[1]!.last.content!)).toEqual({
      error: "rows.0: the times must be in order: earliest, likely, latest",
      repair: "Fix exactly this and send the call once more.",
    });
    expect(JSON.parse(asked[2]!.last.content!)).toMatchObject({ dropped: true });
    // Nothing of the invalid plan was saved: the last plan is shifted by the 17 min between the
    // planned put-down (12:40) and the real one, the same rule the app applies on the phone.
    expect(second.body.update.plan.status).toBe("shifted");
    expect(rowOf(second.body.update, "nap-2")).toMatchObject({
      likely: utc("13:02"),
      sleepEventId: nap2.id,
    });
    expect(rowOf(second.body.update, "bedtime").likely).toBe(utc("19:32"));
    const log = await ctx.db.select().from(llmCall).orderBy(llmCall.createdAt);
    expect(log.map((call) => call.validation).slice(-3)).toEqual([
      "update_plan: repair",
      "update_plan: dropped",
      "ok",
    ]);
    rec.finish();
  });

  it("accepts a call that is valid after its repair turn", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    const rows = [row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap.")];
    ctx.openrouter.script(
      calls({ name: "update_plan", args: null, rawArgs: '{"rows": [' }),
      calls(plan(rows), reply("Next nap around 12:45.")),
    );
    const res = await push(session.token, [event("sleep", at("09:30"), {}, at("11:00"))]);

    expect(JSON.parse(ctx.openrouter.chats[1]!.last.content!)).toMatchObject({
      error: "The arguments are not valid JSON.",
    });
    expect(res.body.update.plan).toMatchObject({ status: "fresh" });
    expect(res.body.update.plan.rows).toHaveLength(1);
  });

  it("plays an OpenRouter outage: the plan is shifted, then refreshed", async () => {
    const session = await ctx.signInReady();
    const token = session.token;
    const rec = recorder(ctx, "outage");

    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap."),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Usual bedtime."),
        ]),
        gradient("nap-2", {
          idealDown: at("12:40"),
          mustDownBy: at("13:00"),
          canWakeFrom: at("13:45"),
          shouldWakeBy: at("14:15"),
        }),
        reply("Next nap around 12:45."),
      ),
    );
    await rec.send("awake at 11:00", "POST", "/api/events", {
      token,
      body: {
        events: [
          event("sleep", at("19:30", -1), {}, at("07:00")),
          event("sleep", at("09:30"), {}, at("11:00")),
        ],
      },
    });

    // 12:55 — asleep 15 min after the planned put-down. OpenRouter answers 503.
    ctx.setNow(utc("12:55"));
    const nap2 = event("sleep", at("12:55"), {});
    // LUL-119: an outage outlasts the one quick retry of the turn.
    ctx.openrouter.script({ fail: 503 }, { fail: 503 });
    const down = await rec.send("asleep at 12:55 while OpenRouter is down", "POST", "/api/events", {
      token,
      body: { events: [nap2] },
    });
    expect(down.status).toBe(200);
    expect(down.body.update.plan.status).toBe("shifted");
    expect(down.body.update.statusLine).toBe(SHIFTED_STATUS);
    // Every row from this sleep on moved by the 15 min, zones included.
    expect(rowOf(down.body.update, "nap-2")).toMatchObject({
      likely: utc("13:00"),
      sleepEventId: nap2.id,
      gradient: { shouldWakeBy: utc("14:30") },
    });
    expect(rowOf(down.body.update, "nap-3").likely).toBe(utc("16:00"));
    expect(rowOf(down.body.update, "bedtime").likely).toBe(utc("19:30"));

    // 14:50 — awake 20 min past the wake zone. The call times out after 30 s.
    ctx.setNow(utc("14:50"));
    ctx.openrouter.script({ fail: "timeout" });
    const up = await rec.send("awake at 14:50 while OpenRouter times out", "POST", "/api/events", {
      token,
      body: { events: [{ ...nap2, endAt: at("14:50") }] },
    });
    expect(up.body.update.plan.status).toBe("shifted");
    expect(rowOf(up.body.update, "nap-3").likely).toBe(utc("16:20"));
    expect(rowOf(up.body.update, "bedtime").likely).toBe(utc("19:50"));

    // 15:05 — OpenRouter is back: the next event brings a fresh plan.
    ctx.setNow(utc("15:05"));
    ctx.openrouter.script(
      calls(
        plan([
          row(
            "nap-3",
            "nap",
            at("16:05"),
            at("16:20"),
            at("16:35"),
            "A late nap after a long one.",
          ),
          row(
            "bedtime",
            "bedtime",
            at("19:30"),
            at("19:45"),
            at("20:00"),
            "Later tonight after late naps.",
          ),
        ]),
        reply("Back on track. Next nap around 4:20."),
      ),
    );
    const back = await rec.send("cue at 15:05, OpenRouter is back", "POST", "/api/events", {
      token,
      body: { events: [event("cue", at("15:05"), { kind: "happy_and_alert" })] },
    });
    expect(back.body.update.plan.status).toBe("fresh");
    expect(back.body.update.statusLine).toBe("Back on track. Next nap around 4:20.");

    const outcomes = (await ctx.db.select().from(llmCall).orderBy(llmCall.createdAt)).map(
      (call) => call.outcome,
    );
    // The 503 is two calls: the failed one and its one quick retry (LUL-119).
    expect(outcomes).toEqual(["ok", "unavailable:503", "unavailable:503", "timeout", "ok"]);
    const statuses = (await ctx.db.select().from(planTable).orderBy(planTable.seq)).map(
      (p) => p.status,
    );
    expect(statuses).toEqual(["fresh", "shifted", "shifted", "fresh"]);
    rec.finish();
  });

  it("answers without a plan when the model fails before the first plan exists", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("11:00"));
    // LUL-119: an outage outlasts the one quick retry of the turn.
    ctx.openrouter.script({ fail: "network" }, { fail: "network" });

    const res = await push(session.token, [event("sleep", at("09:30"), {}, at("11:00"))]);

    expect(res.status).toBe(200);
    expect(res.body.results[0].status).toBe("created");
    expect(res.body.update.plan).toBeUndefined();
    expect(res.body.update.statusLine).toBe(
      "Couldn't build the plan just now. Try again in a moment.",
    );
    expect(await request("GET", "/api/plan", { token: session.token })).toMatchObject({
      status: 200,
    });
  });
});
