/**
 * Sleep as a gradient (spec 5.6): the stir ladder answers by minutes asleep, and "let him
 * sleep" leaves one must-wake reminder only.
 */
import { afterEach, describe, expect, it } from "vitest";

import { onPlanSaved, replan, type PlanSavedEvent } from "@/lib/planner";

import { request, setupApi } from "../harness";
import { calls, say } from "../openrouter-mock";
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

describe("gradient scenarios", () => {
  const ctx = setupApi();
  const saved: PlanSavedEvent[] = [];
  let stop: (() => void) | undefined;
  afterEach(() => stop?.());

  /** A nap in progress since 14:00 with its wake zone and the ladder of spec 5.6.3. */
  async function napInProgress() {
    saved.length = 0;
    stop = onPlanSaved((plan) => {
      saved.push(plan);
    });
    const session = await ctx.signInReady();
    ctx.setNow(utc("14:00"));
    const nap = event("sleep", at("14:00"), { location: "crib" });
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-3", "nap", at("13:50"), at("14:00"), at("14:10"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Usual bedtime."),
        ]),
        gradient("nap-3", {
          canWakeFrom: at("15:15"),
          shouldWakeBy: at("16:00"),
          mustWakeBy: at("16:20"),
          ladder: LADDER,
        }),
        reply("Asleep at 2:00. Wake him by 4:00."),
      ),
    );
    await push(session.token, [event("sleep", at("19:30", -1), {}, at("07:00")), nap]);
    return { session, nap };
  }

  const wakePrompts = (napId: string) =>
    saved
      .at(-1)!
      .plan.prompts.filter((prompt) => prompt.sleepEventId === napId)
      .map((prompt) => [prompt.point, prompt.at.toISOString()]);

  it("answers a stir at 35 min with the real-effort step", async () => {
    const { session, nap } = await napInProgress();
    const rec = recorder(ctx, "stir-at-35-min");

    ctx.setNow(utc("14:35"));
    ctx.openrouter.script(say("Worth a real try: pause, pacifier, hand on chest."));
    const res = await rec.send("fussing at 14:35, 35 min in", "POST", "/api/events", {
      token: session.token,
      body: { events: [event("stir", at("14:35"), { level: "fussing", sleepId: nap.id })] },
    });

    // The app has the ladder with the plan, so it shows the step without waiting for the model.
    const ladder = res.body.update.plan.rows[0].gradient.ladder;
    expect(ladder.find((step: any) => step.fromMin <= 35 && 35 < step.toMin)).toMatchObject({
      effort: "real",
      steps: ["Pause 1 to 2 min", "Pacifier", "Hand on chest", "Shush"],
      limitMin: 15,
    });
    rec.note(
      "the ladder step for 35 min asleep, as the app picks it from the cached ladder",
      ladder.find((step: any) => step.fromMin <= 35 && 35 < step.toMin),
    );
    // The model is told which step the parent sees.
    const trigger = ctx.openrouter.chats.at(-1)!.last.content!;
    expect(trigger).toContain("Stir at 14:35: fussing. That is 35 min into the sleep.");
    expect(trigger).toContain(
      "the cached ladder step for 35 min: real effort (Pause 1 to 2 min, Pacifier, Hand on chest, Shush)",
    );
    rec.finish();
  });

  it("answers a stir at 95 min with: get him up", async () => {
    const { session } = await napInProgress();
    const rec = recorder(ctx, "stir-at-95-min");

    ctx.setNow(utc("15:35"));
    ctx.openrouter.script(say("A full nap. Get him up."));
    // Without a sleepId the stir belongs to the sleep in progress.
    const res = await rec.send("stirring at 15:35, 95 min in", "POST", "/api/events", {
      token: session.token,
      body: { events: [event("stir", at("15:35"), { level: "stirring" })] },
    });

    const trigger = ctx.openrouter.chats.at(-1)!.last.content!;
    expect(trigger).toContain("That is 95 min into the sleep.");
    expect(trigger).toContain("none effort; then: Get him up. It was a full nap.");
    rec.note("what the model is told about the stir", trigger.split("\n\n").at(-1));
    expect(res.body.update.statusLine).toBe("A full nap. Get him up.");
    rec.finish();
  });

  it("prompts at should-wake and must-wake while the parent has not decided", async () => {
    const { nap } = await napInProgress();

    expect(wakePrompts(nap.id)).toEqual([
      ["should_wake_by", utc("16:00")],
      ["must_wake_by", utc("16:20")],
    ]);
  });

  it("after 'let him sleep' re-plans and leaves one must-wake reminder only", async () => {
    const { session, nap } = await napInProgress();
    const rec = recorder(ctx, "let-him-sleep");
    const familyId = session.family.id;
    const later = (mustWakeBy: string, bedtime: string) =>
      calls(
        plan([
          row("nap-3", "nap", at("13:50"), at("14:00"), at("14:10"), "A long nap today.", {
            sleepEventId: nap.id,
          }),
          row(
            "bedtime",
            "bedtime",
            at("19:20"),
            at(bedtime),
            at("20:00"),
            "Later after a long nap.",
          ),
        ]),
        gradient("nap-3", { shouldWakeBy: at("16:10"), mustWakeBy: at(mustWakeBy) }),
        reply("Letting him sleep. Bedtime moves later."),
      );

    // 16:00 — the should-wake prompt is answered with "Let him sleep".
    ctx.setNow(utc("16:00"));
    const before = ctx.openrouter.chats.length;
    ctx.openrouter.script(later("16:30", "19:40"));
    const decided = await rec.send("let him sleep at 16:00", "POST", "/api/events", {
      token: session.token,
      body: {
        events: [
          event("decision", at("16:00"), {
            choice: "let_sleep",
            promptId: "nap-3:should_wake_by",
            sleepId: nap.id,
          }),
        ],
      },
    });
    // It re-planned around the decision...
    expect(ctx.openrouter.chats.length - before).toBe(1);
    expect(ctx.openrouter.chats.at(-1)!.last.content).toContain(
      "the parent decided to let the baby keep sleeping",
    );
    expect(decided.body.update.plan.rows[1].likely).toBe(utc("19:40"));
    // ...and of the wake prompts only one must-wake reminder is left, though the model set a
    // new should-wake time.
    expect(wakePrompts(nap.id)).toEqual([["must_wake_by", utc("16:30")]]);
    rec.note("wake prompts left for this sleep after 'let him sleep'", wakePrompts(nap.id));

    // 16:31 — the reminder has fired. The hard-limit job re-plans; the model moves must-wake
    // again. No second reminder.
    ctx.setNow(utc("16:31"));
    ctx.openrouter.script(later("16:50", "19:50"));
    const afterReminder = await rec.server(
      "hard limit: nap-3 must wake by 16:30",
      () =>
        replan(
          familyId,
          {
            kind: "hard_limit",
            rowId: "nap-3",
            point: "must_wake_by",
            at: utc("16:30"),
          },
          session.baby.id,
        ),
      (result) => ({ plan: { ...result.plan, createdAt: "", status: result.plan!.status } }),
    );
    expect(afterReminder.outcome).toBe("fresh");
    expect(afterReminder.plan!.prompts.filter((prompt) => prompt.sleepEventId === nap.id)).toEqual(
      [],
    );
    rec.note(
      "wake prompts left after the one must-wake reminder (16:30) has passed",
      wakePrompts(nap.id),
    );

    // A second "let him sleep" also leaves nothing.
    ctx.setNow(utc("16:35"));
    ctx.openrouter.script(later("17:00", "19:55"));
    await rec.send("let him sleep again at 16:35", "POST", "/api/events", {
      token: session.token,
      body: { events: [event("decision", at("16:35"), { choice: "let_sleep", sleepId: nap.id })] },
    });
    expect(wakePrompts(nap.id)).toEqual([]);
    rec.note("wake prompts left after a second 'let him sleep'", wakePrompts(nap.id));
    rec.finish();
  });

  it("brings a snoozed prompt back once, ten minutes after '10 more min'", async () => {
    const { session, nap } = await napInProgress();

    ctx.setNow(utc("16:00"));
    ctx.openrouter.script(say("Ten more minutes."));
    await push(session.token, [
      event("decision", at("16:00"), {
        choice: "ten_more",
        promptId: "nap-3:should_wake_by",
        sleepId: nap.id,
      }),
    ]);
    const first = await replanResult(session.family.id, session.baby.id);
    expect(
      first.filter((p) => p.sleepEventId === nap.id).map((p) => [p.point, p.at.toISOString()]),
    ).toEqual([
      ["should_wake_by", utc("16:10")],
      ["must_wake_by", utc("16:20")],
    ]);

    // A second snooze of the same prompt does not bring it back again.
    ctx.setNow(utc("16:10"));
    ctx.openrouter.script(say("All right."));
    await push(session.token, [
      event("decision", at("16:10"), {
        choice: "ten_more",
        promptId: "nap-3:should_wake_by",
        sleepId: nap.id,
      }),
    ]);
    const second = await replanResult(session.family.id, session.baby.id);
    expect(second.filter((p) => p.sleepEventId === nap.id).map((p) => p.point)).toEqual([
      "must_wake_by",
    ]);
  });

  /** The prompts of the plan in force, as the nudges code reads them when no plan was saved. */
  async function replanResult(familyId: string, babyId: string) {
    ctx.openrouter.script(say("No change."));
    const result = await replan(familyId, { kind: "manual" }, babyId);
    return result.plan!.prompts;
  }

  it("stops wake prompts once the sleep has ended", async () => {
    const { session, nap } = await napInProgress();

    ctx.setNow(utc("15:20"));
    ctx.openrouter.script(say("Up at 3:20."));
    await push(session.token, [{ ...nap, endAt: at("15:20") }]);

    expect(await replanResult(session.family.id, session.baby.id)).toEqual([]);
    const pulled = await request("GET", "/api/plan", { token: session.token });
    expect(pulled.body.plan.rows[0].sleepEventId).toBe(nap.id);
  });
});
