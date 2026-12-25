import { randomUUID } from "node:crypto";

import { asc, eq } from "drizzle-orm";
import { beforeEach, describe, expect, it, vi } from "vitest";

import { device, event, nudge } from "@/lib/db/schema";
import { latestPlanRow } from "@/lib/planner/plans";

import { fakePlanner, savePlan } from "../fake-planner";
import { grantTestSubscription, request, setupApi } from "../harness";
import { APNS_TOPIC, PUBLIC_BASE_URL, setupNudges } from "../nudges-harness";

// The planner is scripted: these tests are about what the server does with a plan.
// The scripted planner takes the place of `replan` and `onPlanSaved`. The rest of the real
// module stays: the event routes call it, and without a key it calls no model.
vi.mock("@/lib/planner", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/planner")>()),
  ...(await import("../fake-planner")),
}));

const APNS_TOKEN = "ab".repeat(32);
/** A time on the test day, in UTC (the family's zone here). */
const t = (clock: string) => `2026-12-08T${clock}:00.000Z`;

interface Gradient {
  cueFrom?: string;
  mustDownBy?: string;
  shouldWakeBy?: string;
  mustWakeBy?: string;
}

/** A sleep row as the planner stores it (ios/API.md, `Plan`). */
function nap(id: string, likely: string, gradient: Gradient) {
  const at = new Date(t(likely)).getTime();
  return {
    id,
    kind: id === "bedtime" ? "bedtime" : "nap",
    earliest: new Date(at - 15 * 60_000).toISOString(),
    likely: t(likely),
    latest: new Date(at + 15 * 60_000).toISOString(),
    why: "From today's wake windows.",
    gradient: {
      idealDown: t(likely),
      ...Object.fromEntries(Object.entries(gradient).map(([name, clock]) => [name, t(clock)])),
      ladder: [],
    },
  };
}

function dreamFeed(likely: string, earliest = likely, latest = likely) {
  return {
    id: "dream-feed",
    kind: "dream_feed",
    earliest: t(earliest),
    likely: t(likely),
    latest: t(latest),
  };
}

describe("nudges: QStash jobs and APNs alerts from the plan", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx, { artifacts: true });

  beforeEach(() => {
    fakePlanner.reset();
    fakePlanner.onSave = (saved) =>
      nudges.note("planner: plan saved", { reason: saved.reason, rows: saved.plan.rows });
    fakePlanner.onReplan = () => nudges.note("planner: replan called");
  });

  /** A signed-in parent whose phone is registered for pushes, and who calls the baby "he". */
  async function parent(body: Record<string, unknown> = {}) {
    const session = await ctx.signIn("apple-sub-1", body);
    await grantTestSubscription(ctx, session, "byok", "apple-sub-1");
    await request("PATCH", "/api/device", {
      token: session.token,
      body: { apnsToken: APNS_TOKEN },
    });
    await request("PATCH", "/api/baby", { token: session.token, body: { pronoun: "he" } });
    return {
      token: session.token as string,
      familyId: session.family.id as string,
      babyId: session.baby.id as string,
    };
  }

  /** The app logs an event. Returns its id. */
  async function log(
    token: string,
    type: string,
    startAt: string,
    fields: { endAt?: string; payload?: Record<string, unknown> } = {},
  ): Promise<string> {
    const id = randomUUID();
    nudges.note(`app: logged ${type}`, { id, startAt, ...fields });
    const res = await request("POST", "/api/events", {
      token,
      body: { events: [{ id, type, startAt, payload: {}, ...fields }] },
    });
    expect(res.body.results[0].status).toBe("created");
    return id;
  }

  /** The parent taps a button of a push: the app writes a `decision` event. */
  async function answer(token: string, push: { payload: any }, choice: string) {
    return log(token, "decision", ctx.now().toISOString(), {
      payload: {
        choice,
        promptId: push.payload.decisionId,
        category: push.payload.aps.category,
        ...(push.payload.sleepId ? { sleepId: push.payload.sleepId } : {}),
      },
    });
  }

  const pending = () => nudges.qstash.scheduled().map((message) => message.notBefore.toISOString());
  const titles = () => nudges.apns.pushes.map((push) => push.payload.aps.alert.title);
  const rows = () => ctx.db.select().from(nudge).orderBy(asc(nudge.fireAt), asc(nudge.createdAt));

  it("a re-plan cancels the old nudges and schedules the new ones", async () => {
    const { token, familyId } = await parent();
    await request("PATCH", "/api/baby", { token, body: { dreamFeed: "open" } });

    // The first plan of the afternoon: one nudge per gradient point, and the dream feed.
    const first = await savePlan(familyId, [
      nap("nap-2", "13:15", { mustDownBy: "13:30", shouldWakeBy: "15:00", mustWakeBy: "15:15" }),
      dreamFeed("22:30"),
    ]);
    expect(pending()).toEqual([t("13:30"), t("15:00"), t("15:15"), t("22:30")]);
    expect((await rows()).map((row) => [row.kind, row.status])).toEqual([
      ["must_put_down", "pending"],
      ["should_wake", "pending"],
      ["must_wake", "pending"],
      ["dream_feed", "pending"],
    ]);
    const dreamMessage = nudges.qstash.scheduled().at(-1)!;
    for (const scheduledMsg of nudges.qstash.scheduled()) {
      expect(scheduledMsg.failureCallback).toBe(`${PUBLIC_BASE_URL}/api/jobs/qstash-failure`);
    }

    // 20 minutes later the planner moves the nap. The dream feed stays where it was.
    ctx.setNow(t("12:20"));
    const second = await savePlan(familyId, [
      nap("nap-2", "13:35", { mustDownBy: "13:50", shouldWakeBy: "15:20", mustWakeBy: "15:35" }),
      dreamFeed("22:30"),
    ]);

    // The three old messages are cancelled in QStash, three new ones take their place, and
    // the dream feed keeps its message.
    expect(pending()).toEqual([t("13:50"), t("15:20"), t("15:35"), t("22:30")]);
    expect(
      nudges.qstash.messages
        .filter((m) => m.state === "cancelled")
        .map((m) => m.notBefore.toISOString()),
    ).toEqual([t("13:30"), t("15:00"), t("15:15")]);
    expect(nudges.qstash.calls.filter((call) => call.method === "DELETE")).toHaveLength(3);
    expect(nudges.qstash.calls.filter((call) => call.method === "POST")).toHaveLength(7);
    expect(nudges.qstash.scheduled().at(-1)).toBe(dreamMessage);
    const stored = await rows();
    expect(stored.filter((row) => row.status === "cancelled").map((row) => row.planId)).toEqual([
      first.id,
      first.id,
      first.id,
    ]);
    expect(stored.filter((row) => row.status === "pending").map((row) => row.planId)).toEqual([
      second.id,
      second.id,
      second.id,
      second.id,
    ]);

    // The old time passes: nothing is pushed.
    await nudges.advanceTo(t("13:45"));
    expect(nudges.apns.pushes).toEqual([]);

    // The new time comes: one alert.
    await nudges.advanceTo(t("13:50"));
    expect(titles()).toEqual(["Put him down now"]);
  });

  it("every push carries decisionId, the category, the level and content-available", async () => {
    const { token, familyId, babyId } = await parent();
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);

    await nudges.advanceTo(t("13:30"));

    const [sent] = await rows();
    expect(nudges.apns.pushes).toEqual([
      {
        at: t("13:30"),
        origin: "https://api.push.apple.com",
        deviceToken: APNS_TOKEN,
        headers: {
          "apns-topic": APNS_TOPIC,
          "apns-push-type": "alert",
          "apns-priority": "10",
          "apns-collapse-id": `down.${babyId}`,
          "apns-expiration": String(new Date(t("14:00")).getTime() / 1000),
          "content-type": "application/json",
        },
        payload: {
          aps: {
            alert: { title: "Put him down now", body: "He is past the ideal window." },
            category: "PUT_DOWN",
            sound: "default",
            "interruption-level": "time-sensitive",
            "thread-id": "lull",
            "content-available": 1,
          },
          babyId,
          decisionId: "nap-2:must_down_by",
          kind: "must_put_down",
        },
      },
    ]);
    expect(sent).toMatchObject({
      status: "sent",
      sentAt: new Date(t("13:30")),
      collapseId: `down.${babyId}`,
      sleepId: null,
    });

    // A push about a sleep also carries sleepId, and the sandbox device gets Apple's sandbox.
    await request("PATCH", "/api/device", { token, body: { apnsEnvironment: "sandbox" } });
    ctx.setNow(t("13:40"));
    const sleepId = await log(token, "sleep", t("13:40"));
    await savePlan(familyId, [nap("nap-2", "13:40", { shouldWakeBy: "15:00" })]);
    await nudges.advanceTo(t("15:00"));

    const push = nudges.apns.pushes[1]!;
    expect(push.origin).toBe("https://api.sandbox.push.apple.com");
    expect(push.headers["apns-collapse-id"]).toBe(`wake.${sleepId}`);
    expect(push.payload).toMatchObject({
      aps: {
        alert: { title: "Wake him by 3:00 PM", body: "This protects the next nap and bedtime." },
        category: "WAKE",
        "interruption-level": "active",
        "content-available": 1,
      },
      sleepId,
      kind: "should_wake",
    });
    expect(push.payload.decisionId).toBe("nap-2:should_wake_by");
  });

  it("hard-limit job re-plans while the app is closed, then sends the alert with the new time", async () => {
    const { token, familyId } = await parent();
    ctx.setNow(t("14:00"));
    const sleepId = await log(token, "sleep", t("14:00"));
    await savePlan(familyId, [
      nap("nap-2", "14:00", { mustDownBy: "14:15", shouldWakeBy: "15:00", mustWakeBy: "15:15" }),
    ]);
    // He is asleep: no "put him down" for this nap.
    expect(pending()).toEqual([t("15:00"), t("15:15")]);

    // The app stays closed. At the should-wake time the job asks the planner first, and the
    // model lets him sleep 10 minutes longer.
    fakePlanner.script.push([
      nap("nap-2", "14:00", { mustDownBy: "14:15", shouldWakeBy: "15:10", mustWakeBy: "15:25" }),
    ]);
    const [atOldTime] = await nudges.advanceTo(t("15:00"));

    expect(fakePlanner.replans).toEqual([
      {
        familyId,
        reason: { kind: "hard_limit", rowId: "nap-2", point: "should_wake_by", at: t("15:00") },
        at: t("15:00"),
      },
    ]);
    expect(atOldTime!.body).toEqual({ outcome: "moved", to: t("15:10") });
    expect(nudges.apns.pushes).toEqual([]);
    expect(pending()).toEqual([t("15:10"), t("15:25")]);

    // The alert goes at the new time, with the new time in it, and without another re-plan.
    await nudges.advanceTo(t("15:10"));
    expect(nudges.apns.pushes.map((push) => [push.at, push.payload.aps.alert.title])).toEqual([
      [t("15:10"), "Wake him by 3:10 PM"],
    ]);
    expect(nudges.apns.pushes[0]!.payload.sleepId).toBe(sleepId);
    expect(fakePlanner.replans).toHaveLength(1);

    // Must wake is a hard limit too. This time the planner keeps the time: the alert goes now.
    const [atMustWake] = await nudges.advanceTo(t("15:25"));
    expect(fakePlanner.replans.map((call) => call.at)).toEqual([t("15:00"), t("15:25")]);
    expect(atMustWake!.body).toEqual({
      outcome: "sent",
      devices: 1,
      collapseId: `wake.${sleepId}`,
    });
    expect(nudges.apns.pushes[1]!.payload.aps).toMatchObject({
      alert: { title: "Wake him now", body: "Lights up, sleep sack off, diaper, talk." },
      "interruption-level": "time-sensitive",
    });
    expect(nudges.apns.pushes[1]!.headers["apns-collapse-id"]).toBe(`wake.${sleepId}`);

    expect((await rows()).map((row) => [row.kind, row.fireAt.toISOString(), row.status])).toEqual([
      ["should_wake", t("15:00"), "moved"],
      ["should_wake", t("15:10"), "sent"],
      ["must_wake", t("15:15"), "cancelled"],
      ["must_wake", t("15:25"), "sent"],
    ]);
  });

  it("a slow re-plan does not lose or double the alert", async () => {
    const { token, familyId } = await parent();
    ctx.setNow(t("14:00"));
    await log(token, "sleep", t("14:00"));
    await savePlan(familyId, [nap("nap-2", "14:00", { mustWakeBy: "15:15" })]);

    // The model takes 40 seconds and puts the point 30 seconds after the old one: by the time
    // the plan is back, that is in the past. The job sends, and no second nudge is made.
    fakePlanner.onReplan = () => ctx.setNow("2026-12-08T15:15:40.000Z");
    fakePlanner.script.push([
      { ...nap("nap-2", "14:00", {}), gradient: { mustWakeBy: "2026-12-08T15:15:30.000Z" } },
    ]);
    await nudges.advanceTo(t("15:15"));

    expect(titles()).toEqual(["Wake him now"]);
    expect(pending()).toEqual([]);
    await nudges.advanceTo(t("16:00"));
    expect(titles()).toEqual(["Wake him now"]);
  });

  it("sends once when the re-plan takes longer than a claim lasts", async () => {
    const { token, familyId } = await parent();
    ctx.setNow(t("14:00"));
    await log(token, "sleep", t("14:00"));
    await savePlan(familyId, [nap("nap-2", "14:00", { mustWakeBy: "15:15" })]);

    // The model answers after two and a half minutes. By then the claim of the job looks
    // dead to the sync of the new plan, which gives the nudge a new message.
    fakePlanner.onReplan = () => ctx.setNow("2026-12-08T15:17:30.000Z");
    const [slow, second] = await nudges.advanceTo(t("15:15"));

    // The slow job has stepped back, and the new message sends.
    expect(slow!.body).toEqual({ outcome: "ignored" });
    expect(second!.body).toMatchObject({ outcome: "sent" });
    expect(titles()).toEqual(["Wake him now"]);
    await nudges.advanceTo(t("16:00"));
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(fakePlanner.replans).toHaveLength(1);
  });

  it("sends the alert with the stored time when the re-plan fails or changes nothing", async () => {
    const { token, familyId } = await parent();
    ctx.setNow(t("14:00"));
    await log(token, "sleep", t("14:00"));
    await savePlan(familyId, [
      nap("nap-2", "14:00", { shouldWakeBy: "15:00", mustWakeBy: "15:15" }),
      nap("nap-3", "17:30", { mustDownBy: "17:45" }),
    ]);
    const failures = vi.spyOn(console, "error").mockImplementation(() => {});

    // The planner throws, then leaves the plan as it is (no new plan is saved).
    fakePlanner.script.push(new Error("the planner broke"), "unchanged");
    await nudges.advanceTo(t("15:15"));

    expect(titles()).toEqual(["Wake him by 3:00 PM", "Wake him now"]);
    expect(fakePlanner.replans).toHaveLength(2);
    expect(pending()).toEqual([t("17:45")]);
    expect(failures).toHaveBeenCalledTimes(1);
    failures.mockRestore();
  });

  it("sends nothing when the new plan no longer has the point", async () => {
    const { token, familyId } = await parent();
    ctx.setNow(t("14:00"));
    await log(token, "sleep", t("14:00"));
    await savePlan(familyId, [nap("nap-2", "14:00", { shouldWakeBy: "15:00" })]);

    fakePlanner.script.push([nap("nap-2", "14:00", {})]);
    const [res] = await nudges.advanceTo(t("15:00"));

    expect(res!.body).toEqual({ outcome: "skipped", reason: "the plan no longer has this point" });
    expect(nudges.apns.pushes).toEqual([]);
  });

  it('"Let him sleep" cancels later prompts for that sleep except one must-wake reminder', async () => {
    const { token, familyId } = await parent();
    ctx.setNow(t("14:00"));
    await log(token, "sleep", t("14:00"));
    await savePlan(familyId, [
      nap("nap-2", "14:00", { shouldWakeBy: "15:00", mustWakeBy: "15:15" }),
    ]);

    await nudges.advanceTo(t("15:00"));
    expect(titles()).toEqual(["Wake him by 3:00 PM"]);

    // The parent taps "10 more min", then changes their mind: "Let him sleep".
    ctx.setNow(t("15:01"));
    await answer(token, nudges.apns.pushes[0]!, "ten_more");
    expect(pending()).toEqual([t("15:11"), t("15:15")]);
    ctx.setNow(t("15:02"));
    await answer(token, nudges.apns.pushes[0]!, "let_sleep");

    // The snoozed should-wake prompt is cancelled at once. Must wake stays.
    expect(pending()).toEqual([t("15:15")]);
    expect((await rows()).find((row) => row.origin === "snooze")).toMatchObject({
      status: "cancelled",
      detail: "the parent chose to let him sleep",
    });

    // The planner re-plans on the answer, as it does on every event: later times for both.
    await savePlan(familyId, [
      nap("nap-2", "14:00", { shouldWakeBy: "15:20", mustWakeBy: "15:30" }),
    ]);
    // No should-wake prompt comes back for this sleep; must wake moves.
    expect(pending()).toEqual([t("15:30")]);

    await nudges.advanceTo(t("15:30"));
    expect(titles()).toEqual(["Wake him by 3:00 PM", "Wake him now"]);

    // That was the one reminder. A later must-wake point of a newer plan gets no nudge.
    ctx.setNow(t("15:31"));
    await savePlan(familyId, [
      nap("nap-2", "14:00", { shouldWakeBy: "15:45", mustWakeBy: "15:50" }),
    ]);
    expect(pending()).toEqual([]);
    await nudges.advanceTo(t("16:30"));
    expect(titles()).toEqual(["Wake him by 3:00 PM", "Wake him now"]);

    // The rule is per sleep: the next nap gets its prompts again.
    const res = await request("POST", "/api/events", {
      token,
      body: {
        events: [
          {
            id: nudges.apns.pushes[0]!.payload.sleepId,
            type: "sleep",
            startAt: t("14:00"),
            endAt: t("16:30"),
            payload: {},
          },
        ],
      },
    });
    expect(res.body.results[0].status).toBe("updated");
    ctx.setNow(t("18:00"));
    await log(token, "sleep", t("18:00"));
    await savePlan(familyId, [nap("nap-3", "18:00", { shouldWakeBy: "18:40" })]);
    await nudges.advanceTo(t("18:40"));
    expect(titles()).toEqual(["Wake him by 3:00 PM", "Wake him now", "Wake him by 6:40 PM"]);
  });

  it("checks the answers again when a prompt's time comes, whatever the plan says", async () => {
    const { token, familyId } = await parent();
    ctx.setNow(t("14:00"));
    const sleepId = await log(token, "sleep", t("14:00"));
    // This plan's row is far from the sleep, so the server cannot tell at planning time that
    // the prompts are about the sleep in progress. It can when their time comes.
    await savePlan(familyId, [
      nap("nap-2", "17:30", { shouldWakeBy: "18:00", mustWakeBy: "18:15" }),
    ]);

    await log(token, "decision", t("14:00"), { payload: { choice: "let_sleep", sleepId } });
    expect(pending()).toEqual([t("18:00"), t("18:15")]);

    const [shouldWake, mustWake] = await nudges.advanceTo(t("18:15"));
    expect(shouldWake!.body).toEqual({
      outcome: "skipped",
      reason: "the parent chose to let him sleep",
    });
    expect(mustWake!.body).toMatchObject({ outcome: "sent" });
    // The skipped prompt did not cost a model call.
    expect(fakePlanner.replans).toHaveLength(1);
    expect(titles()).toEqual(["Wake him now"]);
  });

  it('"10 more min" re-fires the prompt once, 10 minutes later', async () => {
    const { token, familyId } = await parent();
    const lastNap = await log(token, "sleep", t("10:00"), { endAt: t("11:30") });
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);

    await nudges.advanceTo(t("13:30"));
    ctx.setNow("2026-12-08T13:30:40.000Z");
    await answer(token, nudges.apns.pushes[0]!, "ten_more");
    expect(pending()).toEqual(["2026-12-08T13:40:40.000Z"]);
    // A second tap before the re-fire changes nothing.
    ctx.setNow("2026-12-08T13:31:10.000Z");
    await answer(token, nudges.apns.pushes[0]!, "ten_more");
    expect(pending()).toEqual(["2026-12-08T13:40:40.000Z"]);

    await nudges.advanceTo(t("13:45"));
    expect(
      nudges.apns.pushes.map((push) => [
        push.at,
        push.payload.aps.alert.title,
        push.headers["apns-collapse-id"],
      ]),
    ).toEqual([
      [t("13:30"), "Put him down now", `down.${lastNap}`],
      ["2026-12-08T13:40:40.000Z", "Put him down now", `down.${lastNap}`],
    ]);
    // The re-fire is the same prompt, and it did not re-make the plan again.
    expect(nudges.apns.pushes.map((push) => push.payload.decisionId)).toEqual([
      "nap-2:must_down_by",
      "nap-2:must_down_by",
    ]);
    expect(fakePlanner.replans).toHaveLength(1);

    // "10 more min" on the re-fire does not snooze again.
    await answer(token, nudges.apns.pushes[1]!, "ten_more");
    expect(pending()).toEqual([]);
    await nudges.advanceTo(t("14:30"));
    expect(nudges.apns.pushes).toHaveLength(2);
  });

  it('after "Skip" on a put-down card, must_put_down is silenced for that nap while bedtime still fires', async () => {
    const { token, familyId } = await parent();
    await log(token, "sleep", t("10:00"), { endAt: t("11:30") });
    await savePlan(familyId, [
      nap("nap-2", "13:15", { mustDownBy: "13:30" }),
      { ...nap("bedtime", "19:00", { mustDownBy: "19:20" }), kind: "bedtime" },
    ]);

    // Parent taps Skip on the in-app put-down card at idealDown (before mustDownBy).
    ctx.setNow(t("13:15"));
    const skipId = await log(token, "decision", t("13:15"), {
      payload: { choice: "skip", promptId: "nap-2:must_down_by" },
    });

    // Even if the plan wasn't updated to drop nap-2, must_put_down is skipped without a replan or push.
    const [nap2Skipped] = await nudges.advanceTo(t("13:30"));
    expect(nap2Skipped!.body).toEqual({
      outcome: "skipped",
      reason: "the parent skipped this nap",
    });
    expect(fakePlanner.replans).toHaveLength(0);
    expect(nudges.apns.pushes).toHaveLength(0);

    // Bedtime later in the same wake window is NOT silenced by skipping nap-2.
    const [bedtimeFired] = await nudges.advanceTo(t("19:20"));
    expect(bedtimeFired!.body).toMatchObject({ outcome: "sent", devices: 1 });
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.payload.decisionId).toBe("bedtime:must_down_by");

    // Undo (deleting a skip decision before mustDownBy) restores put-down alerts for that row.
    ctx.setNow(t("19:25"));
    await log(token, "sleep", t("19:25"), { endAt: t("20:00") });
    ctx.setNow(t("20:05"));
    await savePlan(familyId, [nap("nap-3", "21:15", { mustDownBy: "21:30" })]);
    const skip3Id = await log(token, "decision", t("21:15"), {
      payload: { choice: "skip", promptId: "nap-3:must_down_by" },
    });
    ctx.setNow(t("21:16"));
    await request("DELETE", `/api/events/${skip3Id}`, { token });
    const [nap3Restored] = await nudges.advanceTo(t("21:30"));
    expect(nap3Restored!.body).toMatchObject({ outcome: "sent", devices: 1 });
    expect(nudges.apns.pushes).toHaveLength(2);
    expect(nudges.apns.pushes[1]!.payload.decisionId).toBe("nap-3:must_down_by");
    expect(skipId).toBeTruthy();
  });

  it('after "He\'s not tired" only one more "put him down" goes for that sleep', async () => {
    const { token, familyId } = await parent();
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    await nudges.advanceTo(t("13:30"));

    ctx.setNow(t("13:31"));
    await answer(token, nudges.apns.pushes[0]!, "not_tired");
    await savePlan(familyId, [nap("nap-2", "13:45", { mustDownBy: "14:00" })]);
    await nudges.advanceTo(t("14:00"));
    expect(titles()).toEqual(["Put him down now", "Put him down now"]);

    // The planner moves the nap once more. The nudge is scheduled, but its job says no,
    // before it asks the planner.
    ctx.setNow(t("14:01"));
    await savePlan(familyId, [nap("nap-2", "14:15", { mustDownBy: "14:30" })]);
    const replansBefore = fakePlanner.replans.length;
    const [res] = await nudges.advanceTo(t("14:30"));

    expect(res!.body).toEqual({ outcome: "skipped", reason: "already sent twice" });
    expect(fakePlanner.replans).toHaveLength(replansBefore);
    expect(nudges.apns.pushes).toHaveLength(2);
  });

  it("does not wake a baby who is awake, or put down a baby who is asleep", async () => {
    const { token, familyId } = await parent();
    await savePlan(familyId, [
      nap("nap-2", "13:15", { mustDownBy: "13:30", shouldWakeBy: "15:00", mustWakeBy: "15:15" }),
    ]);

    // He falls asleep before the must-put-down time, and no new plan arrives.
    ctx.setNow(t("13:20"));
    const sleepId = await log(token, "sleep", t("13:20"));
    const [putDown] = await nudges.advanceTo(t("13:30"));
    expect(putDown!.body).toEqual({ outcome: "skipped", reason: "he is asleep" });

    // He wakes on his own before the wake prompts.
    ctx.setNow(t("14:50"));
    await request("PATCH", `/api/events/${sleepId}`, { token, body: { endAt: t("14:50") } });
    const wake = await nudges.advanceTo(t("15:15"));
    expect(wake.map((res) => res.body)).toEqual([
      { outcome: "skipped", reason: "he is awake" },
      { outcome: "skipped", reason: "he is awake" },
    ]);

    expect(nudges.apns.pushes).toEqual([]);
    // None of the three asked the planner.
    expect(fakePlanner.replans).toEqual([]);
  });

  it("sends the dream feed once, at attention level, and not again after an answer", async () => {
    const { token, familyId } = await parent();
    await request("PATCH", "/api/baby", { token, body: { dreamFeed: "open" } });
    ctx.setNow(t("19:00"));
    const night = await log(token, "sleep", t("19:00"));
    await savePlan(familyId, [nap("bedtime", "19:00", {}), dreamFeed("22:30")]);

    await nudges.advanceTo(t("22:30"));
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.headers["apns-collapse-id"]).toBe(`dream.${night}`);
    expect(nudges.apns.pushes[0]!.payload).toMatchObject({
      aps: {
        alert: { title: "Dream feed window", body: "Time for the dream feed?" },
        category: "DREAM_FEED",
        "interruption-level": "active",
      },
      kind: "dream_feed",
    });
    // The dream feed is not about a sleep, and it is not a hard limit: no re-plan.
    expect(nudges.apns.pushes[0]!.payload.sleepId).toBeUndefined();
    expect(fakePlanner.replans).toEqual([]);

    ctx.setNow(t("22:31"));
    await answer(token, nudges.apns.pushes[0]!, "skip");
    await savePlan(familyId, [nap("bedtime", "19:00", {}), dreamFeed("23:00")]);
    const [res] = await nudges.advanceTo(t("23:00"));

    expect(res!.body).toEqual({ outcome: "skipped", reason: "the parent answered the dream feed" });
    expect(nudges.apns.pushes).toHaveLength(1);
  });

  it("skips dream_feed nudges unless baby.dreamFeed is open, and drops dream_feed rows when PATCH /babies/:id turns it off", async () => {
    const { token, familyId, babyId } = await parent();
    ctx.setNow(t("19:00"));
    await log(token, "sleep", t("19:00"));

    // 1) dreamFeed is null (default) -> dream_feed nudge is not scheduled.
    await savePlan(familyId, [
      nap("bedtime", "19:00", {}),
      dreamFeed("22:30", "22:00", "23:00"),
    ]);
    expect(pending()).toEqual([]);

    // 2) Turn dreamFeed "open" -> saving plan schedules the dream_feed nudge.
    await request("PATCH", `/api/babies/${babyId}`, { token, body: { dreamFeed: "open" } });
    const planWithDream = await savePlan(familyId, [
      nap("bedtime", "19:00", {}),
      {
        id: "feed-night",
        kind: "feed",
        earliest: t("02:30"),
        likely: t("03:00"),
        latest: t("03:30"),
      },
      dreamFeed("22:30", "22:00", "23:00"),
    ]);
    expect(pending()).toEqual([t("22:30")]);

    // 3) PATCH /api/babies/:id sets dreamFeed "off" -> drops dream_feed row from current plan
    //    (keeping sleep + regular feed rows and preserving createdAt) and cancels the pending nudge!
    ctx.setNow(t("20:00"));
    const patched = await request("PATCH", `/api/babies/${babyId}`, {
      token,
      body: { dreamFeed: "off" },
    });
    expect(patched.status).toBe(200);
    expect(patched.body.baby.dreamFeed).toBe("off");
    expect(pending()).toEqual([]);

    // The dropped-dream-feed plan row preserves the prior plan's createdAt so iOS's
    // FeedKnowledge fallback does not treat another phone's recent feeds as seen.
    const storedAfterPatch = await latestPlanRow(ctx.db, babyId);
    expect((storedAfterPatch?.rows as any[]).map((r) => r.kind)).toEqual(["bedtime", "feed"]);
    expect(storedAfterPatch?.createdAt.toISOString()).toBe(planWithDream.createdAt.toISOString());

    const synced = await request("GET", "/api/sync", { token });
    expect(synced.status).toBe(200);
    expect(synced.body.update.plan.rows.map((r: any) => r.kind)).toEqual(["bedtime", "feed"]);

    // Advancing to 22:30 sends nothing.
    await nudges.advanceTo(t("22:30"));
    expect(nudges.apns.pushes).toHaveLength(0);
  });

  it("skips dream_feed push when a feed was logged from an hour before its window onward (nearest eligible row)", async () => {
    const { token, familyId } = await parent();
    await request("PATCH", "/api/baby", { token, body: { dreamFeed: "open" } });
    ctx.setNow(t("19:00"));
    await log(token, "sleep", t("19:00"));
    await savePlan(familyId, [
      nap("bedtime", "19:00", {}),
      {
        id: "feed-evening",
        kind: "feed",
        earliest: t("20:00"),
        likely: t("20:30"),
        latest: t("21:00"),
      },
      dreamFeed("22:30", "22:00", "23:00"),
    ]);
    expect(pending()).toEqual([t("22:30")]);

    // Feed at 21:05 is closer to feed-evening (20:30) than dream_feed (22:30) -> nudge stays scheduled!
    ctx.setNow(t("21:05"));
    await log(token, "feed_bottle", t("21:05"), {
      payload: { offeredMl: 120, takenMl: 120 },
    });
    expect(pending()).toEqual([t("22:30")]);

    // Feed at 21:40 is within 1 h of 22:00 and closer to dream_feed (22:30) -> nudge is cancelled!
    ctx.setNow(t("21:40"));
    const feedId = await log(token, "feed_bottle", t("21:40"), {
      payload: { offeredMl: 120, takenMl: 120 },
    });
    expect(pending()).toEqual([]);

    // Undoing the 21:40 feed restores the scheduled nudge, and removing the 21:05 feed too lets 22:30 fire.
    ctx.setNow(t("21:41"));
    await request("DELETE", `/api/events/${feedId}`, { token });
    expect(pending()).toEqual([t("22:30")]);

    // With the unseen 21:05 feed still present (>= earliest 22:00 - 1 h), firing at 22:30 skips
    // by the iOS overdue rule (even though 21:05 was closer to the 20:30 feed row at schedule time).
    const [skippedRes] = await nudges.advanceTo(t("22:30"));
    expect(skippedRes!.body).toEqual({ outcome: "skipped", reason: "a feed was already logged" });
    expect(nudges.apns.pushes).toHaveLength(0);
  });

  it("ignores feeds the plan already saw (event.rev <= plan.logRev) when scheduling and firing dream_feed", async () => {
    const { token, familyId } = await parent();
    await request("PATCH", "/api/baby", { token, body: { dreamFeed: "open" } });
    ctx.setNow(t("19:00"));
    await log(token, "sleep", t("19:00"));

    // Feed logged at 21:30 BEFORE the plan is saved -> event.rev <= plan.logRev (seen by the plan).
    ctx.setNow(t("21:30"));
    await log(token, "feed_bottle", t("21:30"), { payload: { offeredMl: 90, takenMl: 90 } });
    await savePlan(familyId, [nap("bedtime", "19:00", {}), dreamFeed("22:30", "22:00", "23:00")]);
    expect(pending()).toEqual([t("22:30")]);

    await nudges.advanceTo(t("22:30"));
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.payload.kind).toBe("dream_feed");
  });

  it("skips a firing dream_feed job if a feed was logged or dreamFeed was turned off before delivery", async () => {
    const { token, familyId, babyId } = await parent();
    await request("PATCH", `/api/babies/${babyId}`, { token, body: { dreamFeed: "open" } });
    ctx.setNow(t("19:00"));
    await log(token, "sleep", t("19:00"));
    await savePlan(familyId, [nap("bedtime", "19:00", {}), dreamFeed("22:30", "22:00", "23:00")]);
    expect(pending()).toEqual([t("22:30")]);

    // Simulate a feed written right before QStash delivers (bypassing cancel): fireNudge skips it.
    await ctx.db.insert(event).values({
      id: randomUUID(),
      babyId,
      type: "feed_breast",
      startAt: new Date(t("21:30")),
      payload: {},
      rev: 99,
      createdAt: new Date(t("21:30")),
      updatedAt: new Date(t("21:30")),
    });
    const [res] = await nudges.advanceTo(t("22:30"));
    expect(res!.body).toEqual({ outcome: "skipped", reason: "a feed was already logged" });
    expect(nudges.apns.pushes).toHaveLength(0);
  });

  it("sends time-sensitive interruption-level only for must_put_down and must_wake, keeping should_wake and dream_feed active", async () => {
    const { token, familyId, babyId } = await parent();
    await request("PATCH", `/api/babies/${babyId}`, { token, body: { dreamFeed: "open" } });

    ctx.setNow(t("12:00"));
    await savePlan(familyId, [
      nap("nap-2", "13:15", { cueFrom: "13:00", mustDownBy: "13:30" }),
    ]);
    await nudges.advanceTo(t("13:30"));

    ctx.setNow(t("13:35"));
    await log(token, "sleep", t("13:35"));
    await savePlan(familyId, [
      nap("nap-2", "13:35", { shouldWakeBy: "14:45", mustWakeBy: "15:00" }),
      dreamFeed("22:30", "22:00", "23:00"),
    ]);
    await nudges.advanceTo(t("14:45"));
    await nudges.advanceTo(t("15:00"));
    await nudges.advanceTo(t("22:30"));

    expect(
      nudges.apns.pushes.map((p) => [p.payload.kind, p.payload.aps["interruption-level"]]),
    ).toEqual([
      ["must_put_down", "time-sensitive"],
      ["should_wake", "active"],
      ["must_wake", "time-sensitive"],
      ["dream_feed", "active"],
    ]);
  });

  it("must_put_down fires only when no sleep satisfies the row (never silenced by a pre-bedtime catnap or a late earlier nap), including after replan-first, and fires at the new time if moved", async () => {
    const { token, familyId } = await parent();

    // Case 1 (pre-bedtime catnap): bedtime cue 18:40, mustDownBy 19:20; a 25-min catnap 18:45-19:10
    // ended before mustDownBy and baby is still awake at 19:20 -> must NOT silence bedtime!
    ctx.setNow(t("18:00"));
    await savePlan(familyId, [
      { ...nap("bedtime", "19:00", { cueFrom: "18:40", mustDownBy: "19:20" }), kind: "bedtime" },
    ]);
    ctx.setNow(t("19:10"));
    await log(token, "sleep", t("18:45"), { endAt: t("19:10") });
    // Even if syncNudges runs after the catnap (before replan), bedtime's 19:20 alert stays pending.
    await savePlan(familyId, [
      { ...nap("bedtime", "19:00", { cueFrom: "18:40", mustDownBy: "19:20" }), kind: "bedtime" },
    ]);
    expect(pending()).toEqual([t("19:20")]);
    const [catnapBedtime] = await nudges.advanceTo(t("19:20"));
    expect(catnapBedtime!.body).toMatchObject({ outcome: "sent", devices: 1 });
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.payload.decisionId).toBe("bedtime:must_down_by");
    expect(nudges.apns.pushes[0]!.payload.aps["interruption-level"]).toBe("time-sensitive");
  });

  it("must_put_down for a nap is not silenced by a late earlier nap tied to another row, but skips when this row's own sleep ran across mustDownBy or started during replan", async () => {
    const { token, familyId } = await parent();

    // Case 1 (late earlier nap): nap-1 (tied via sleepEventId) happened late at 12:35-12:55
    // after nap-2's cue (12:30). nap-2's must_put_down at 13:00 must stay scheduled and fire.
    ctx.setNow(t("12:56"));
    const lateNap1 = await log(token, "sleep", t("12:35"), { endAt: t("12:55") });
    await savePlan(familyId, [
      { ...nap("nap-1", "11:00", {}), sleepEventId: lateNap1 },
      nap("nap-2", "12:45", { cueFrom: "12:30", mustDownBy: "13:00" }),
    ]);
    expect(pending()).toEqual([t("13:00")]);
    const [nap2Fired] = await nudges.advanceTo(t("13:00"));
    expect(nap2Fired!.body).toMatchObject({ outcome: "sent", devices: 1 });
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.payload.decisionId).toBe("nap-2:must_down_by");
    expect(nudges.apns.pushes[0]!.payload.aps["interruption-level"]).toBe("time-sensitive");

    // Case 2a (in-window real nap for this row): nap-2b cue 13:30, mustDownBy 14:00, baby took
    // a real 23-min nap 13:32-13:55 belonging to this row. Even if both re-plans fail (plan stays
    // stale), must_put_down at 14:00 is skipped without firing a time-sensitive push.
    ctx.setNow(t("13:10"));
    await savePlan(familyId, [
      nap("nap-2b", "13:45", { cueFrom: "13:30", mustDownBy: "14:00" }),
    ]);
    ctx.setNow(t("13:55"));
    await log(token, "sleep", t("13:32"), { endAt: t("13:55") });
    const replansBeforeInWindow = fakePlanner.replans.length;
    const [skippedInWindow] = await nudges.advanceTo(t("14:00"));
    expect(skippedInWindow!.body).toEqual({
      outcome: "skipped",
      reason: "this row's sleep already happened",
    });
    expect(fakePlanner.replans).toHaveLength(replansBeforeInWindow);
    expect(nudges.apns.pushes).toHaveLength(1);

    // Case 2b (delayed delivery after row's own sleep ran across mustDownBy): nap-3 mustDownBy 15:00,
    // baby slept 14:35-15:05 (30 min, ended after 15:00), QStash delivers at 15:06 -> skipped!
    ctx.setNow(t("14:00"));
    await savePlan(familyId, [
      nap("nap-3", "14:45", { cueFrom: "14:30", mustDownBy: "15:00" }),
    ]);
    ctx.setNow(t("15:05"));
    await log(token, "sleep", t("14:35"), { endAt: t("15:05") });
    const [skippedDelayed] = await nudges.advanceTo(t("15:06"));
    expect(skippedDelayed!.body).toEqual({
      outcome: "skipped",
      reason: "this row's sleep already happened",
    });
    expect(nudges.apns.pushes).toHaveLength(1);

    // Case 3 (sleep logged during replan-first): baby is awake when nap-4 must_put_down fires at
    // 16:00, and during replan-first a sleep starts and is still open -> skipped after replan.
    ctx.setNow(t("15:20"));
    await savePlan(familyId, [
      nap("nap-4", "15:45", { cueFrom: "15:30", mustDownBy: "16:00" }),
    ]);
    fakePlanner.onReplan = async () => {
      await log(token, "sleep", t("15:59"));
    };
    const [skippedDuringReplan] = await nudges.advanceTo(t("16:00"));
    expect(skippedDuringReplan!.body).toEqual({ outcome: "skipped", reason: "he is asleep" });
    expect(nudges.apns.pushes).toHaveLength(1);

    // Case 4 (moved by replan-first): baby is still awake at 17:00 and replan-first moves
    // mustDownBy to 17:20 -> nothing fires at 17:00, time-sensitive alert fires at 17:20.
    fakePlanner.onReplan = undefined;
    // End the 15:59 sleep first so baby is awake before nap-5.
    const openRows = await ctx.db.select().from(event);
    const sleep1559 = openRows.find((e) => e.type === "sleep" && e.endAt === null)!;
    ctx.setNow(t("16:30"));
    await request("PATCH", `/api/events/${sleep1559.id}`, { token, body: { endAt: t("16:25") } });
    await savePlan(familyId, [
      nap("nap-5", "16:45", { cueFrom: "16:30", mustDownBy: "17:00" }),
    ]);
    fakePlanner.script.push([
      nap("nap-5", "17:05", { cueFrom: "16:50", mustDownBy: "17:20" }),
    ]);
    const [moved] = await nudges.advanceTo(t("17:00"));
    expect(moved!.body).toEqual({ outcome: "moved", to: t("17:20") });
    expect(nudges.apns.pushes).toHaveLength(1);

    const [atNewMust] = await nudges.advanceTo(t("17:20"));
    expect(atNewMust!.body).toMatchObject({ outcome: "sent", devices: 1 });
    expect(nudges.apns.pushes).toHaveLength(2);
    expect(nudges.apns.pushes[1]!.at).toBe(t("17:20"));
    expect(nudges.apns.pushes[1]!.payload.kind).toBe("must_put_down");
    expect(nudges.apns.pushes[1]!.payload.aps["interruption-level"]).toBe("time-sensitive");
  });

  it("must_wake fires only while the sleep still runs, including after replan-first, and fires at the new time if moved", async () => {
    const { token, familyId } = await parent();

    // Case 1: sleep is running at 14:30 when replan-first starts, and ends while replan runs ->
    // skipped after replan, no time-sensitive push sent.
    ctx.setNow(t("13:00"));
    const sleep1 = await log(token, "sleep", t("13:00"));
    await savePlan(familyId, [nap("nap-2", "13:00", { mustWakeBy: "14:30" })]);
    fakePlanner.onReplan = async () => {
      await request("PATCH", `/api/events/${sleep1}`, { token, body: { endAt: t("14:29") } });
    };
    const [skippedAfterReplan] = await nudges.advanceTo(t("14:30"));
    expect(skippedAfterReplan!.body).toEqual({ outcome: "skipped", reason: "he is awake" });
    expect(nudges.apns.pushes).toHaveLength(0);

    // Case 2: sleep is still running and replan-first moves mustWakeBy later (16:30 -> 16:45) ->
    // nothing fires at 16:30; time-sensitive must_wake fires at 16:45 while sleep still runs.
    fakePlanner.onReplan = undefined;
    ctx.setNow(t("15:00"));
    const sleep2 = await log(token, "sleep", t("15:00"));
    await savePlan(familyId, [nap("nap-3", "15:00", { mustWakeBy: "16:30" })]);
    fakePlanner.script.push([nap("nap-3", "15:00", { mustWakeBy: "16:45" })]);

    const [moved] = await nudges.advanceTo(t("16:30"));
    expect(moved!.body).toEqual({ outcome: "moved", to: t("16:45") });
    expect(nudges.apns.pushes).toHaveLength(0);

    const [atNewMust] = await nudges.advanceTo(t("16:45"));
    expect(atNewMust!.body).toMatchObject({
      outcome: "sent",
      devices: 1,
      collapseId: `wake.${sleep2}`,
    });
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.at).toBe(t("16:45"));
    expect(nudges.apns.pushes[0]!.payload.kind).toBe("must_wake");
    expect(nudges.apns.pushes[0]!.payload.aps["interruption-level"]).toBe("time-sensitive");

    // Case 3: if the sleep ends between the move and the new mustWakeBy, the moved nudge skips.
    ctx.setNow(t("17:00"));
    await request("PATCH", `/api/events/${sleep2}`, { token, body: { endAt: t("16:50") } });
    const sleep3 = await log(token, "sleep", t("17:00"));
    await savePlan(familyId, [nap("nap-4", "17:00", { mustWakeBy: "18:00" })]);
    fakePlanner.script.push([nap("nap-4", "17:00", { mustWakeBy: "18:15" })]);
    const [movedAgain] = await nudges.advanceTo(t("18:00"));
    expect(movedAgain!.body).toEqual({ outcome: "moved", to: t("18:15") });

    ctx.setNow(t("18:10"));
    await request("PATCH", `/api/events/${sleep3}`, { token, body: { endAt: t("18:10") } });
    const [wokeBeforeNewMust] = await nudges.advanceTo(t("18:15"));
    expect(wokeBeforeNewMust!.body).toEqual({ outcome: "skipped", reason: "he is awake" });
    expect(nudges.apns.pushes).toHaveLength(1);
  });

  it("does not quiet anything at night", async () => {
    const { token, familyId } = await parent();
    ctx.setNow("2026-12-09T02:00:00.000Z");
    await log(token, "sleep", "2026-12-09T02:00:00.000Z");
    await savePlan(familyId, [
      {
        id: "night",
        kind: "bedtime",
        likely: "2026-12-09T02:00:00.000Z",
        gradient: { shouldWakeBy: "2026-12-09T03:00:00.000Z" },
      },
    ]);

    await nudges.advanceTo("2026-12-09T03:00:00.000Z");

    expect(nudges.apns.pushes[0]!.payload.aps).toMatchObject({
      alert: { title: "Wake him by 3:00 AM" },
      sound: "default",
      "interruption-level": "active",
    });
  });

  it("writes times in the family's time zone", async () => {
    const { token, familyId } = await parent({ timeZone: "Europe/Amsterdam" });
    ctx.setNow(t("14:00"));
    await log(token, "sleep", t("14:00"));
    await savePlan(familyId, [nap("nap-2", "14:00", { shouldWakeBy: "15:05" })]);

    await nudges.advanceTo(t("15:05"));

    expect(titles()).toEqual(["Wake him by 4:05 PM"]);
  });

  it("pushes to every device of the family", async () => {
    const { familyId } = await parent();
    const second = await ctx.signIn("apple-sub-1", { device: { apnsToken: "cd".repeat(32) } });
    expect(second.family.id).toBe(familyId);
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);

    const [res] = await nudges.advanceTo(t("13:30"));

    expect(res!.body).toMatchObject({ outcome: "sent", devices: 2 });
    const alerts = nudges.apns.pushes.filter((push) => push.headers["apns-push-type"] === "alert");
    expect(alerts.map((push) => push.deviceToken).sort()).toEqual([
      APNS_TOKEN,
      "cd".repeat(32),
    ]);
  });

  it("forgets a device token Apple no longer knows", async () => {
    const { familyId } = await parent();
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    nudges.apns.answers.push({ status: 410, headers: {}, body: '{"reason":"Unregistered"}' });

    const [res] = await nudges.advanceTo(t("13:30"));

    expect(res!.status).toBe(200);
    expect(res!.body).toEqual({ outcome: "failed", reason: "APNs: 410 Unregistered" });
    const [stored] = await ctx.db.select().from(device);
    expect(stored!.apnsToken).toBeNull();
    expect((await rows())[0]).toMatchObject({ status: "failed", detail: "APNs: 410 Unregistered" });
  });

  it("asks QStash to call again when Apple cannot be reached, and then sends once", async () => {
    const { familyId } = await parent();
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    nudges.apns.answers.push({ status: 503, headers: {}, body: '{"reason":"ServiceUnavailable"}' });

    const [first] = await nudges.advanceTo(t("13:30"));
    expect(first!.status).toBe(503);
    expect(first!.body).toEqual({ outcome: "retry", reason: "APNs: 503 ServiceUnavailable" });
    expect((await rows())[0]!.status).toBe("pending");

    // QStash tries again a little later.
    const [again] = await nudges.advanceTo("2026-12-08T13:30:12.000Z");
    expect(again!.body).toMatchObject({ outcome: "sent" });
    expect(nudges.apns.pushes).toHaveLength(1);
    // The plan was re-made once, not once per delivery.
    expect(fakePlanner.replans).toHaveLength(1);
  });

  it("takes over a nudge whose job died, and until then asks QStash to call again", async () => {
    const { familyId } = await parent();
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    const [message] = nudges.qstash.scheduled();
    // What a job leaves that died after its claim (a timeout, a crash): the row stays "firing".
    await ctx.db
      .update(nudge)
      .set({ status: "firing", claimedAt: new Date(t("13:30")), replanned: true });

    // QStash's first retry, 12 seconds later: the claim is fresh, so the answer is not a 200.
    ctx.setNow("2026-12-08T13:30:12.000Z");
    const early = await nudges.deliver(message!);
    expect(early.status).toBe(503);
    expect(early.body).toEqual({ outcome: "busy" });
    expect(message!.state).toBe("scheduled");

    // The next retry comes after the claim has run out: it takes the nudge over and sends.
    ctx.setNow("2026-12-08T13:32:40.000Z");
    const late = await nudges.deliver(message!);
    expect(late.body).toMatchObject({ outcome: "sent" });
    expect(nudges.apns.pushes).toHaveLength(1);
  });

  it("gives a nudge whose job died a new message at the next plan", async () => {
    const { familyId } = await parent();
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    await ctx.db
      .update(nudge)
      .set({ status: "firing", claimedAt: new Date(t("13:30")), replanned: true });

    // Within the two minutes of the claim a plan leaves the nudge to its job.
    ctx.setNow(t("13:31"));
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    expect((await rows()).map((row) => row.status)).toEqual(["firing"]);

    ctx.setNow(t("13:33"));
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    expect((await rows()).map((row) => row.status)).toEqual(["pending"]);
    await nudges.deliverDue();
    expect(titles()).toEqual(["Put him down now"]);

    // Long after its time such a nudge is closed, not sent.
    await ctx.db.update(nudge).set({ status: "firing", claimedAt: new Date(t("13:33")) });
    ctx.setNow(t("14:00"));
    await savePlan(familyId, []);
    expect((await rows()).map((row) => [row.status, row.detail])).toEqual([
      ["skipped", "its job died"],
    ]);
    expect(nudges.apns.pushes).toHaveLength(1);
  });

  it("sends once when QStash delivers a message twice", async () => {
    const { familyId } = await parent();
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    const [message] = nudges.qstash.scheduled();

    await nudges.advanceTo(t("13:30"));
    const again = await nudges.deliver(message!);

    expect(again.status).toBe(200);
    expect(again.body).toEqual({ outcome: "ignored" });
    expect(nudges.apns.pushes).toHaveLength(1);
  });

  it("a cancelled nudge whose message still arrives does nothing", async () => {
    const { familyId } = await parent();
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    const [old] = nudges.qstash.scheduled();
    const failures = vi.spyOn(console, "error").mockImplementation(() => {});

    // QStash is down while the new plan is saved: the cancel does not get through, and the
    // new nudge cannot be published yet.
    nudges.qstash.down = true;
    ctx.setNow(t("12:10"));
    await savePlan(familyId, [nap("nap-2", "13:35", { mustDownBy: "13:50" })]);
    expect(old!.state).toBe("scheduled");
    expect((await rows()).map((row) => [row.status, row.qstashId !== null])).toEqual([
      ["cancelled", true],
      ["pending", false],
    ]);
    expect(failures).toHaveBeenCalledTimes(2);
    failures.mockRestore();

    // The next saved plan publishes what is still missing.
    nudges.qstash.down = false;
    ctx.setNow(t("12:20"));
    await savePlan(familyId, [nap("nap-2", "13:35", { mustDownBy: "13:50" })]);
    expect(pending()).toEqual([t("13:30"), t("13:50")]);

    // The old message arrives and is ignored; the new one sends.
    const [stale, fresh] = await nudges.advanceTo(t("13:50"));
    expect(stale!.body).toEqual({ outcome: "ignored" });
    expect(fresh!.body).toMatchObject({ outcome: "sent" });
    expect(nudges.apns.pushes.map((push) => push.at)).toEqual([t("13:50")]);
  });

  it("schedules a point that passed while the plan was being made, and nothing older", async () => {
    const { familyId } = await parent();
    ctx.setNow("2026-12-08T13:30:20.000Z");

    await savePlan(familyId, [
      nap("nap-1", "09:00", { mustDownBy: "09:15" }),
      nap("nap-2", "13:15", { mustDownBy: "13:30" }),
    ]);

    expect(pending()).toEqual([t("13:30")]);
    await nudges.deliverDue();
    expect(titles()).toEqual(["Put him down now"]);
  });

  it("alerts at once for a hard limit that a new plan puts in the past, and only once", async () => {
    const { token, familyId } = await parent();
    ctx.setNow(t("14:00"));
    await log(token, "sleep", t("14:00"));
    await savePlan(familyId, [
      nap("nap-2", "14:00", { shouldWakeBy: "15:20", mustWakeBy: "15:30" }),
    ]);

    // The parent back-dates something, and the new plan says he had to be up by 15:05.
    ctx.setNow(t("15:10"));
    await savePlan(familyId, [
      nap("nap-2", "14:00", { shouldWakeBy: "14:55", mustWakeBy: "15:05" }),
    ]);
    expect(pending()).toEqual([t("15:10")]);
    await nudges.deliverDue();
    expect(nudges.apns.pushes.map((push) => [push.at, push.payload.aps.alert.title])).toEqual([
      [t("15:10"), "Wake him now"],
    ]);
    // The plan is brand new: the job does not re-make it.
    expect(fakePlanner.replans).toEqual([]);

    // Later plans with the limit still in the past do not alert again.
    ctx.setNow(t("15:20"));
    await savePlan(familyId, [
      nap("nap-2", "14:00", { shouldWakeBy: "14:55", mustWakeBy: "15:06" }),
    ]);
    expect(pending()).toEqual([]);
    await nudges.advanceTo(t("16:00"));
    expect(nudges.apns.pushes).toHaveLength(1);
  });

  it("alerts for an overdue must-put-down of this wake window only, and not for old rows", async () => {
    const { token, familyId } = await parent();
    await log(token, "sleep", t("12:00"), { endAt: t("13:00") });
    ctx.setNow(t("14:00"));
    const old = [
      // More than two hours ago: too old to alert for.
      nap("nap-1", "11:40", { mustDownBy: "11:50" }),
      // Before he last woke: the limit of an earlier wake window.
      nap("nap-2", "12:30", { mustDownBy: "12:45" }),
      // Tied to a sleep that happened.
      { ...nap("nap-2b", "13:40", { mustDownBy: "13:50" }), sleepEventId: randomUUID() },
      nap("nap-4", "17:00", { mustDownBy: "17:15" }),
    ];

    await savePlan(familyId, old);
    expect(pending()).toEqual([t("17:15")]);

    // A limit that passed in this wake window, for a sleep that has not started: due now.
    await savePlan(familyId, [...old, nap("nap-3", "13:30", { mustDownBy: "13:45" })]);
    expect(pending()).toEqual([t("14:00"), t("17:15")]);
    await nudges.deliverDue();
    expect(nudges.apns.pushes.map((push) => push.payload.decisionId)).toEqual([
      "nap-3:must_down_by",
    ]);
  });

  it("takes back the re-fire when the 10 more min answer is deleted (Undo)", async () => {
    const { token, familyId } = await parent();
    ctx.setNow(t("14:00"));
    await log(token, "sleep", t("14:00"));
    await savePlan(familyId, [nap("nap-2", "14:00", { shouldWakeBy: "15:00" })]);
    await nudges.advanceTo(t("15:00"));

    ctx.setNow(t("15:01"));
    const decision = await answer(token, nudges.apns.pushes[0]!, "ten_more");
    expect(pending()).toEqual([t("15:11")]);
    await request("DELETE", `/api/events/${decision}`, { token });
    expect(pending()).toEqual([]);

    // The parent may still ask for it again.
    ctx.setNow(t("15:02"));
    await answer(token, nudges.apns.pushes[0]!, "ten_more");
    expect(pending()).toEqual([t("15:12")]);
    await nudges.advanceTo(t("15:30"));
    expect(titles()).toEqual(["Wake him by 3:00 PM", "Wake him by 3:12 PM"]);
  });

  it("publishes a re-fire that QStash did not take at first", async () => {
    const { token, familyId } = await parent();
    ctx.setNow(t("14:00"));
    await log(token, "sleep", t("14:00"));
    await savePlan(familyId, [nap("nap-2", "14:00", { shouldWakeBy: "15:00" })]);
    await nudges.advanceTo(t("15:00"));
    const failures = vi.spyOn(console, "error").mockImplementation(() => {});

    nudges.qstash.down = true;
    ctx.setNow(t("15:01"));
    await answer(token, nudges.apns.pushes[0]!, "ten_more");
    expect(pending()).toEqual([]);
    // The publish failed, and so did the second try in the check that follows an answer.
    expect(failures).toHaveBeenCalledTimes(2);
    failures.mockRestore();

    nudges.qstash.down = false;
    ctx.setNow(t("15:02"));
    await savePlan(familyId, [nap("nap-2", "14:00", { shouldWakeBy: "15:00" })]);
    expect(pending()).toEqual([t("15:11")]);
    await nudges.advanceTo(t("15:11"));
    expect(titles()).toEqual(["Wake him by 3:00 PM", "Wake him by 3:11 PM"]);
  });

  it("closes a nudge that could not be scheduled before it was too late", async () => {
    const { familyId } = await parent();
    const failures = vi.spyOn(console, "error").mockImplementation(() => {});
    nudges.qstash.down = true;
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    failures.mockRestore();

    nudges.qstash.down = false;
    ctx.setNow(t("13:51"));
    await savePlan(familyId, []);

    expect((await rows()).map((row) => [row.status, row.detail])).toEqual([
      ["skipped", "it could not be scheduled in time"],
    ]);
    expect(pending()).toEqual([]);
  });

  it("brings a prompt back when the answer that stopped it is deleted (Undo)", async () => {
    const { token, familyId } = await parent();
    ctx.setNow(t("14:00"));
    const sleepId = await log(token, "sleep", t("14:00"));
    await savePlan(familyId, [nap("nap-2", "14:00", { shouldWakeBy: "15:00" })]);

    const decision = await log(token, "decision", t("14:00"), {
      payload: { choice: "let_sleep", sleepId },
    });
    expect(pending()).toEqual([]);

    await request("DELETE", `/api/events/${decision}`, { token });
    expect(pending()).toEqual([t("15:00")]);
  });

  it("forgets nudges that are two weeks old", async () => {
    const { familyId } = await parent();
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    await nudges.advanceTo(t("13:30"));
    expect(await rows()).toHaveLength(1);

    ctx.setNow("2026-12-22T13:29:00.000Z");
    await savePlan(familyId, []);
    expect(await rows()).toHaveLength(1);

    ctx.setNow("2026-12-22T13:31:00.000Z");
    await savePlan(familyId, []);
    expect(await rows()).toEqual([]);
  });

  it("removes the nudges with the account", async () => {
    const { token, familyId } = await parent();
    await savePlan(familyId, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    const [message] = nudges.qstash.scheduled();

    await request("DELETE", "/api/account", { token });
    expect(await rows()).toEqual([]);

    // The message is still in QStash. When it arrives, there is nothing to do.
    const res = await nudges.deliver(message!);
    expect(res.status).toBe(200);
    expect(res.body).toEqual({ outcome: "ignored" });
  });
});

describe("POST /api/jobs/nudge", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);

  beforeEach(() => fakePlanner.reset());

  async function scheduled() {
    const session = await ctx.signIn();
    await grantTestSubscription(ctx, session, "byok", "apple-sub-1");
    await request("PATCH", "/api/device", {
      token: session.token,
      body: { apnsToken: APNS_TOKEN },
    });
    await savePlan(session.family.id, [nap("nap-2", "13:15", { mustDownBy: "13:30" })]);
    ctx.setNow(t("13:30"));
    return nudges.qstash.scheduled()[0]!;
  }

  const call = (body: string, signature?: string) =>
    request("POST", "/api/jobs/nudge", {
      rawBody: body,
      headers: signature === undefined ? {} : { "upstash-signature": signature },
    });

  it("refuses a request without QStash's signature", async () => {
    const message = await scheduled();

    const res = await call(message.body);

    expect(res.status).toBe(401);
    expect(res.body).toEqual({
      error: { code: "invalid_signature", message: "The request is not from QStash." },
    });
    expect(nudges.apns.pushes).toEqual([]);
  });

  it.each([
    ["signed with another key", { key: "sig_someone_else" }],
    ["signed for another URL", { url: "https://lull.test/api/jobs/other" }],
    ["signed more than five minutes ago", { now: new Date(t("13:20")) }],
  ])("refuses a signature %s", async (_name, options) => {
    const message = await scheduled();

    const res = await call(message.body, await nudges.qstash.sign(message.body, options));

    expect(res.status).toBe(401);
    expect(nudges.apns.pushes).toEqual([]);
  });

  it("refuses a body that is not the signed one", async () => {
    const message = await scheduled();
    const other = JSON.stringify({ nudgeId: randomUUID() });

    const res = await call(other, await nudges.qstash.sign(message.body));

    expect(res.status).toBe(401);
  });

  it("accepts the next signing key, for the time after a key rotation", async () => {
    const message = await scheduled();

    const res = await call(
      message.body,
      await nudges.qstash.sign(message.body, { key: "sig_next_test_key" }),
    );

    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ outcome: "sent" });
  });

  it("answers 400 to a signed body that names no nudge, and ignores an unknown one", async () => {
    await scheduled();

    const empty = await call("{}", await nudges.qstash.sign("{}"));
    expect(empty.status).toBe(400);

    const unknown = JSON.stringify({ nudgeId: randomUUID() });
    const res = await call(unknown, await nudges.qstash.sign(unknown));
    expect(res.status).toBe(200);
    expect(res.body).toEqual({ outcome: "ignored" });
  });

  it("answers 503 on a server without the push variables, and such a server schedules nothing", async () => {
    const message = await scheduled();
    const signature = await nudges.qstash.sign(message.body);
    const publishedBefore = nudges.qstash.calls.length;
    ctx.useDeps({});

    const res = await call(message.body, signature);
    expect(res.status).toBe(503);
    expect(res.body.error.code).toBe("push_unavailable");

    const session = await ctx.signIn();
    await savePlan(session.family.id, [nap("nap-2", "13:35", { mustDownBy: "13:50" })]);
    expect(nudges.qstash.calls).toHaveLength(publishedBefore);
    expect(await ctx.db.select().from(nudge).where(eq(nudge.status, "pending"))).toHaveLength(1);
  });
});
