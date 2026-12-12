import { eq } from "drizzle-orm";
import { describe, expect, it, vi } from "vitest";

import { device } from "@/lib/db/schema";
import { replan } from "@/lib/planner";

import { request, setupApi } from "../harness";
import { APNS_TOPIC, setupNudges } from "../nudges-harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

const TOKEN_A = "aa".repeat(32);
const TOKEN_B = "bb".repeat(32);
const TOKEN_C = "cc".repeat(32);

describe("silent background sync pushes", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);

  /** Signs in a family with two phones registered for APNs (phone A and phone B). */
  async function twoPhones(options: { ready?: boolean; sub?: string } = {}) {
    const sub = options.sub ?? "apple-sub-1";
    const first = options.ready ? await ctx.signInReady({ sub }) : await ctx.signIn(sub);
    await request("PATCH", "/api/device", {
      token: first.token,
      body: { apnsToken: TOKEN_A },
    });
    const second = await ctx.signIn(sub, { device: { apnsToken: TOKEN_B } });
    expect(second.family.id).toBe(first.family.id);
    return {
      familyId: first.family.id as string,
      phoneA: first,
      phoneB: second,
    };
  }

  function samplePlan() {
    return plan([
      row("nap-2", "nap", at("14:00"), at("14:15"), at("14:30"), "Afternoon nap."),
      row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Usual bedtime."),
    ]);
  }

  it("sends a silent background push to the other device with exact APNs headers and payload", async () => {
    const { phoneA } = await twoPhones();
    ctx.setNow(utc("12:00"));

    const res = await push(phoneA.token, [
      event("feed_bottle", at("12:00"), { milk: "formula", takenMl: 120 }),
    ]);
    expect(res.status).toBe(200);
    expect(res.body.results[0].status).toBe("created");

    expect(nudges.apns.pushes).toHaveLength(1);
    const sent = nudges.apns.pushes[0]!;
    expect(sent.deviceToken).toBe(TOKEN_B);
    expect(sent.origin).toBe("https://api.push.apple.com");
    expect(sent.headers).toMatchObject({
      "apns-topic": APNS_TOPIC,
      "apns-push-type": "background",
      "apns-priority": "5",
      "apns-collapse-id": "sync",
      "content-type": "application/json",
    });
    expect(sent.payload).toEqual({
      aps: { "content-available": 1 },
      kind: "sync",
    });
    expect(sent.payload.aps.alert).toBeUndefined();
    expect(sent.payload.aps.sound).toBeUndefined();
    expect(sent.payload.aps.category).toBeUndefined();
    expect(sent.payload.aps["interruption-level"]).toBeUndefined();
  });

  it("skips the device named by the X-Lull-Device header (push token or device id)", async () => {
    const { phoneA, phoneB } = await twoPhones({ ready: true });
    ctx.setNow(utc("12:00"));

    // 1) X-Lull-Device with phone B's APNs push token (uppercase) skips phone B and pushes to A.
    ctx.openrouter.script(calls(samplePlan(), reply("Logged.")));
    const byToken = await request("POST", "/api/events", {
      token: phoneA.token,
      headers: { "X-Lull-Device": TOKEN_B.toUpperCase() },
      body: {
        events: [event("feed_bottle", at("12:00"), { milk: "formula", takenMl: 100 })],
      },
    });
    expect(byToken.status).toBe(200);
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.deviceToken).toBe(TOKEN_A);

    // 2) X-Lull-Device with phone B's registered device id skips phone B on chat too.
    await ctx.advance(10_000);
    ctx.openrouter.script(calls(reply("Noted.")));
    const byId = await request("POST", "/api/chat", {
      token: phoneA.token,
      headers: { "X-Lull-Device": phoneB.device.id },
      body: { text: "Quick note." },
    });
    expect(byId.status).toBe(200);
    expect(nudges.apns.pushes).toHaveLength(2);
    expect(nudges.apns.pushes[1]!.deviceToken).toBe(TOKEN_A);

    // 3) X-Lull-Device with phone B's push token skips phone B on POST /api/plan too.
    await ctx.advance(10_000);
    ctx.openrouter.script(calls(samplePlan(), reply("Plan updated.")));
    const byPlan = await request("POST", "/api/plan", {
      token: phoneA.token,
      headers: { "X-Lull-Device": TOKEN_B },
      body: { reason: "manual" },
    });
    expect(byPlan.status).toBe(200);
    expect(nudges.apns.pushes).toHaveLength(3);
    expect(nudges.apns.pushes[2]!.deviceToken).toBe(TOKEN_A);

    // 4) An unrecognized X-Lull-Device (e.g. a newly rotated token) falls back to session.deviceId.
    await ctx.advance(10_000);
    ctx.openrouter.script(calls(samplePlan(), reply("Diaper logged.")));
    const unknownHeader = await request("POST", "/api/events", {
      token: phoneA.token,
      headers: { "X-Lull-Device": "ff".repeat(32) },
      body: {
        events: [event("diaper", at("12:01"), { kind: "wet" })],
      },
    });
    expect(unknownHeader.status).toBe(200);
    expect(nudges.apns.pushes).toHaveLength(4);
    expect(nudges.apns.pushes[3]!.deviceToken).toBe(TOKEN_B);
  });

  it("pushes to all other devices on create, edit, and delete, and skips no-op writes", async () => {
    const { phoneA, phoneB } = await twoPhones();
    await ctx.signIn("apple-sub-1", {
      device: { apnsToken: TOKEN_C, apnsEnvironment: "sandbox" },
    });
    ctx.setNow(utc("12:00"));

    const feed = event("feed_bottle", at("12:00"), { milk: "formula", takenMl: 100 });
    const created = await push(phoneA.token, [feed]);
    expect(created.body.results[0].status).toBe("created");

    // Both B and C receive the push, with their own APNs environment; A does not.
    expect(nudges.apns.pushes).toHaveLength(2);
    expect(nudges.apns.pushes.map((p) => [p.deviceToken, p.origin]).sort()).toEqual([
      [TOKEN_B, "https://api.push.apple.com"],
      [TOKEN_C, "https://api.sandbox.push.apple.com"],
    ]);

    // Repeating the identical push (unchanged) sends no push, even after the coalesce window.
    await ctx.advance(10_000);
    await push(phoneA.token, [feed]);
    expect(nudges.apns.pushes).toHaveLength(2);

    // Edit from phone B notifies A and C (not B).
    await ctx.advance(10_000);
    const patched = await request("PATCH", `/api/events/${feed.id}`, {
      token: phoneB.token,
      body: { payload: { milk: "formula", takenMl: 130 } },
    });
    expect(patched.status).toBe(200);
    expect(nudges.apns.pushes).toHaveLength(4);
    expect(
      nudges.apns.pushes
        .slice(2)
        .map((p) => p.deviceToken)
        .sort(),
    ).toEqual([TOKEN_A, TOKEN_C]);

    // No-op edit with identical payload sends no push.
    await ctx.advance(10_000);
    const noop = await request("PATCH", `/api/events/${feed.id}`, {
      token: phoneB.token,
      body: { payload: { milk: "formula", takenMl: 130 } },
    });
    expect(noop.status).toBe(200);
    expect(nudges.apns.pushes).toHaveLength(4);

    // Delete from phone A notifies B and C (not A).
    await ctx.advance(10_000);
    const deleted = await request("DELETE", `/api/events/${feed.id}`, {
      token: phoneA.token,
    });
    expect(deleted.status).toBe(200);
    expect(nudges.apns.pushes).toHaveLength(6);
    expect(
      nudges.apns.pushes
        .slice(4)
        .map((p) => p.deviceToken)
        .sort(),
    ).toEqual([TOKEN_B, TOKEN_C]);

    // Repeating the delete (already deleted) sends no push.
    await ctx.advance(10_000);
    const deletedAgain = await request("DELETE", `/api/events/${feed.id}`, {
      token: phoneA.token,
    });
    expect(deletedAgain.status).toBe(200);
    expect(nudges.apns.pushes).toHaveLength(6);
  });

  it("sends no sync push when the family has only one device", async () => {
    const solo = await ctx.signInReady({ sub: "apple-sub-solo" });
    await request("PATCH", "/api/device", {
      token: solo.token,
      body: { apnsToken: TOKEN_A },
    });
    ctx.setNow(utc("12:00"));

    ctx.openrouter.script(
      calls(samplePlan(), reply("Plan updated.")),
      calls(reply("Sounds good.")),
      calls(samplePlan(), reply("Refreshed.")),
    );

    await push(solo.token, [event("feed_bottle", at("12:00"), { milk: "formula", takenMl: 120 })]);
    await ctx.advance(10_000);
    await request("POST", "/api/chat", {
      token: solo.token,
      body: { text: "He seems sleepy." },
    });
    await ctx.advance(10_000);
    await replan(solo.family.id, { kind: "manual" });

    expect(nudges.apns.pushes).toEqual([]);
  });

  it("coalesces a burst of logs and an immediate plan save to one push per 5 s", async () => {
    const { phoneA } = await twoPhones({ ready: true });
    ctx.setNow(utc("12:00"));

    // Event push triggers both emitEventsWritten and a synchronous plan save (onPlanSaved).
    ctx.openrouter.script(calls(samplePlan(), reply("Logged and planned.")));
    await push(phoneA.token, [event("feed_bottle", at("12:00"), { milk: "formula", takenMl: 120 })]);
    // More rapid logs 2 s and 4 s later stay within the 5 s coalesce window.
    await ctx.advance(2_000);
    await push(phoneA.token, [event("diaper", at("12:00"), { kind: "wet" })]);
    await ctx.advance(2_000);
    await push(phoneA.token, [event("cue", at("12:00"), { kind: "yawning" })]);

    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.deviceToken).toBe(TOKEN_B);

    // Once 5 s have elapsed since the first push, another change sends a new sync push.
    await ctx.advance(2_000); // 6 s total since first push
    await push(phoneA.token, [event("diaper", at("12:01"), { kind: "dirty" })]);
    expect(nudges.apns.pushes).toHaveLength(2);
    expect(nudges.apns.pushes[1]!.deviceToken).toBe(TOKEN_B);

    // When the 20 s debounce window ends and the deferred plan saves, the phones are notified.
    ctx.openrouter.script(calls(samplePlan(), reply("Debounced plan ready.")));
    await ctx.advance(20_000);
    expect(nudges.apns.pushes).toHaveLength(4);
    expect(
      nudges.apns.pushes
        .slice(2)
        .map((p) => p.deviceToken)
        .sort(),
    ).toEqual([TOKEN_A, TOKEN_B]);
  });

  it("notifies the other device when a plan is saved via POST /api/plan, and all devices on a background replan", async () => {
    const { familyId, phoneA } = await twoPhones({ ready: true });
    ctx.setNow(utc("12:00"));

    ctx.openrouter.script(
      calls(samplePlan(), reply("Manual plan ready.")),
      calls(samplePlan(), reply("Background replan ready.")),
    );

    const manual = await request("POST", "/api/plan", {
      token: phoneA.token,
      body: { reason: "manual" },
    });
    expect(manual.status).toBe(200);
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.deviceToken).toBe(TOKEN_B);

    // Background replan without an originating device notifies every phone in the family.
    await ctx.advance(10_000);
    await replan(familyId, { kind: "morning" });
    expect(nudges.apns.pushes).toHaveLength(3);
    expect(
      nudges.apns.pushes
        .slice(1)
        .map((p) => p.deviceToken)
        .sort(),
    ).toEqual([TOKEN_A, TOKEN_B]);
  });

  it("notifies the other device after a chat turn or question answer saves", async () => {
    const { phoneA, phoneB } = await twoPhones({ ready: true });
    ctx.setNow(utc("12:00"));

    // Chat turn that only replies (no plan saved) still pushes to phone B.
    ctx.openrouter.script(
      calls(reply("Keep the room dim and calm.")),
      calls(
        tool("ask_question", {
          questions: [{ text: "How did bedtime go?", options: ["Easy", "Hard"] }],
          expiresInMin: 15,
        }),
        reply("Quick question."),
      ),
      say("Got it, thanks!"),
    );

    const chat = await request("POST", "/api/chat", {
      token: phoneA.token,
      body: { text: "Any tips for a fussy afternoon?" },
    });
    expect(chat.status).toBe(200);
    expect(nudges.apns.pushes).toHaveLength(1);
    expect(nudges.apns.pushes[0]!.deviceToken).toBe(TOKEN_B);

    // Ask a question from phone A, then phone B answers it -> notifies phone A.
    await ctx.advance(10_000);
    const asked = await request("POST", "/api/chat", {
      token: phoneA.token,
      body: { text: "Ask me a check-in question." },
    });
    expect(asked.status).toBe(200);
    const questionId = asked.body.update.question.id as string;
    const itemId = asked.body.update.question.items[0].id as string;
    expect(nudges.apns.pushes).toHaveLength(2);
    expect(nudges.apns.pushes[1]!.deviceToken).toBe(TOKEN_B);

    await ctx.advance(10_000);
    const answered = await request("POST", `/api/questions/${questionId}/answers`, {
      token: phoneB.token,
      body: { answers: [{ itemId, option: "Easy" }] },
    });
    expect(answered.status).toBe(200);
    expect(nudges.apns.pushes).toHaveLength(3);
    expect(nudges.apns.pushes[2]!.deviceToken).toBe(TOKEN_A);
  });

  it("drops an unregistered token and logs APNs failures without failing the request", async () => {
    const { phoneA, phoneB } = await twoPhones();
    ctx.setNow(utc("12:00"));
    const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      // 1) 410 Unregistered clears phone B's apnsToken and logs, request stays 200.
      nudges.apns.answers.push({ status: 410, headers: {}, body: '{"reason":"Unregistered"}' });
      const first = await push(phoneA.token, [
        event("feed_bottle", at("12:00"), { milk: "formula", takenMl: 90 }),
      ]);
      expect(first.status).toBe(200);
      expect(errorSpy).toHaveBeenCalled();

      const [storedB] = await ctx.db
        .select({ apnsToken: device.apnsToken })
        .from(device)
        .where(eq(device.id, phoneB.device.id));
      expect(storedB!.apnsToken).toBeNull();

      // 2) Re-register token B, then APNs 503 logs and does not fail the request or wipe the token.
      await request("PATCH", "/api/device", {
        token: phoneB.token,
        body: { apnsToken: TOKEN_B },
      });
      await ctx.advance(10_000);
      errorSpy.mockClear();
      nudges.apns.answers.push({
        status: 503,
        headers: {},
        body: '{"reason":"ServiceUnavailable"}',
      });

      const second = await push(phoneA.token, [
        event("diaper", at("12:01"), { kind: "wet" }),
      ]);
      expect(second.status).toBe(200);
      expect(errorSpy).toHaveBeenCalled();

      const [stillStored] = await ctx.db
        .select({ apnsToken: device.apnsToken })
        .from(device)
        .where(eq(device.id, phoneB.device.id));
      expect(stillStored!.apnsToken).toBe(TOKEN_B);
    } finally {
      errorSpy.mockRestore();
    }
  });
});
