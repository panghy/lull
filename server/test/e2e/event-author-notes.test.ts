import { randomUUID } from "node:crypto";

import { describe, expect, it } from "vitest";

import { messageText } from "@/lib/llm/cache";

import { newDeviceToken } from "@/lib/auth/session";
import { device, member } from "@/lib/db/schema";
import { findInternalLeak } from "@/lib/planner/guards";
import { eventJson } from "@/lib/serialize";

import { request, setupApi } from "../harness";
import { calls, tool } from "../openrouter-mock";
import { at, event, push, reply, utc } from "../planner-helpers";

describe("event author (memberId), family members, display name, and event notes", () => {
  const ctx = setupApi();

  it("returns memberId on serialized events across writes and sync, and exposes family members + PATCH displayName on /api/account", async () => {
    const first = await ctx.signIn("sub-parent-1", { displayName: "Alex" });
    const otherFamily = await ctx.signIn("sub-other-family", { displayName: "Jordan" });

    // Add a second member to the first family with no initial displayName (e.g. Apple omitted it).
    const [secondMember] = await ctx.db
      .insert(member)
      .values({
        familyId: first.family.id,
        appleSub: "sub-parent-2",
        displayName: null,
        role: "caregiver",
        createdAt: new Date("2026-12-08T12:01:00.000Z"),
      })
      .returning();
    const { token: secondToken, tokenHash } = newDeviceToken();
    await ctx.db.insert(device).values({
      memberId: secondMember!.id,
      tokenHash,
      platform: "iphone",
      createdAt: ctx.now(),
      lastSeenAt: ctx.now(),
    });

    // Unauthenticated requests are refused.
    expect((await request("GET", "/api/account")).status).toBe(401);
    expect(
      (await request("PATCH", "/api/account", { body: { displayName: "Sam" } })).status,
    ).toBe(401);

    // GET /api/account lists only the caller's family members, oldest first, plus caller's own member.
    const acc1 = await request("GET", "/api/account", { token: first.token });
    expect(acc1.status).toBe(200);
    expect(acc1.body).toEqual({
      member: {
        id: first.member.id,
        displayName: "Alex",
        role: "owner",
        feedPrepEnabled: null,
        feedPrepLeadMin: 15,
      },
      members: [
        { id: first.member.id, displayName: "Alex", role: "owner" },
        { id: secondMember!.id, displayName: null, role: "caregiver" },
      ],
      feedPrepServerEnabled: true,
    });
    expect(acc1.body.members.some((m: { id: string }) => m.id === otherFamily.member.id)).toBe(
      false,
    );

    // PATCH /api/account sets ONLY the caller's own displayName (trimmed, 1–40 chars).
    const badNames = [
      {},
      { displayName: "" },
      { displayName: "   " },
      { displayName: "x".repeat(41) },
      { displayName: "Sam\nSmith" },
      { displayName: "Sam\u0000" },
      { displayName: 123 },
      { displayName: "Sam", extra: true },
    ];
    for (const body of badNames) {
      const bad = await request("PATCH", "/api/account", { token: secondToken, body });
      expect(bad.status, JSON.stringify(body)).toBe(400);
    }

    const patched = await request("PATCH", "/api/account", {
      token: secondToken,
      body: { displayName: "  Sam  " },
    });
    expect(patched.status).toBe(200);
    expect(patched.body).toEqual({
      member: {
        id: secondMember!.id,
        displayName: "Sam",
        role: "caregiver",
        feedPrepEnabled: null,
        feedPrepLeadMin: 15,
      },
      members: [
        { id: first.member.id, displayName: "Alex", role: "owner" },
        { id: secondMember!.id, displayName: "Sam", role: "caregiver" },
      ],
      feedPrepServerEnabled: true,
    });

    // Exact 40-char name succeeds and first member's name is untouched.
    const name40 = "A".repeat(40);
    const patched40 = await request("PATCH", "/api/account", {
      token: secondToken,
      body: { displayName: `  ${name40}  ` },
    });
    expect(patched40.status).toBe(200);
    expect(patched40.body.member.displayName).toBe(name40);
    expect(patched40.body.members[0].displayName).toBe("Alex");

    // Both members log events -> serialized events carry each author's memberId on push, patch, delete, and sync.
    const bottle = event("feed_bottle", at("09:00"), {
      milk: "formula",
      takenMl: 120,
      note: "  Finished quickly  ",
    });
    const diaper = event("diaper", at("09:30"), { kind: "wet", note: "  heavy  " });

    const p1 = await push(first.token, [bottle]);
    expect(p1.status).toBe(200);
    expect(p1.body.results[0].event).toMatchObject({
      id: bottle.id,
      memberId: first.member.id,
      payload: { milk: "formula", takenMl: 120, note: "Finished quickly" },
    });

    const p2 = await push(secondToken, [diaper]);
    expect(p2.status).toBe(200);
    expect(p2.body.results[0].event).toMatchObject({
      id: diaper.id,
      memberId: secondMember!.id,
      payload: { kind: "wet", note: "heavy" },
    });

    const edited = await request("PATCH", `/api/events/${bottle.id}`, {
      token: secondToken,
      body: { payload: { milk: "formula", takenMl: 120, note: "  Spit up slightly  " } },
    });
    expect(edited.status).toBe(200);
    expect(edited.body.event).toMatchObject({
      id: bottle.id,
      memberId: first.member.id,
      payload: { milk: "formula", takenMl: 120, note: "Spit up slightly" },
    });

    const sync = await request("GET", "/api/sync", { token: first.token });
    expect(sync.status).toBe(200);
    expect(
      sync.body.events.map((e: ReturnType<typeof eventJson>) => ({
        id: e.id,
        memberId: e.memberId,
        note: e.payload.note,
      })),
    ).toEqual([
      { id: diaper.id, memberId: secondMember!.id, note: "heavy" },
      { id: bottle.id, memberId: first.member.id, note: "Spit up slightly" },
    ]);

    // Deleting an event still returns memberId.
    const deleted = await request("DELETE", `/api/events/${diaper.id}`, { token: first.token });
    expect(deleted.status).toBe(200);
    expect(deleted.body.event.memberId).toBe(secondMember!.id);
  });

  it("validates payload.note on HTTP writes and lets the planner log/edit/read notes without id-leak interference or leaking memberId", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));

    // Invalid notes on POST /api/events are rejected per item; invalid note on PATCH returns 400.
    const badNoteId = randomUUID();
    const goodSleep = event("sleep", at("09:00"), { location: "crib", note: "  fell asleep fast  " }, at("10:00"));
    ctx.openrouter.script(calls(reply("Logged nap.")));
    const pushRes = await push(token, [
      goodSleep,
      {
        id: badNoteId,
        type: "feed_bottle",
        startAt: at("10:15"),
        payload: { milk: "formula", note: "bad\ncontrol" },
      },
    ]);
    expect(pushRes.status).toBe(200);
    expect(pushRes.body.results[0]).toMatchObject({
      status: "created",
      event: { id: goodSleep.id, payload: { location: "crib", note: "fell asleep fast" } },
    });
    expect(pushRes.body.results[1]).toMatchObject({
      id: badNoteId,
      status: "rejected",
      error: { code: "invalid_event" },
    });

    const badPatch = await request("PATCH", `/api/events/${goodSleep.id}`, {
      token,
      body: { payload: { location: "crib", note: "x".repeat(281) } },
    });
    expect(badPatch.status).toBe(400);

    // Chat turn: planner attaches parent's own words as payload.note via log_event & edit_event
    // (even if the note contains tokens like "feed_bottle" or an email, it is not blocked/stripped),
    // and get_events returns notes without ever exposing memberId.
    ctx.setNow(utc("11:05"));
    const parentWords = "Mixed feed_bottle formula; emailed care_team@clinic.org about spit up";
    ctx.openrouter.script(
      calls(
        tool("log_event", {
          type: "feed_bottle",
          startAt: at("10:30"),
          payload: { milk: "formula", takenMl: 130, note: `  ${parentWords}  ` },
        }),
        tool("edit_event", {
          eventId: goodSleep.id,
          payload: { location: "crib", note: "  Woke happy  " },
        }),
        tool("get_events", {
          from: at("08:00"),
          to: at("12:00"),
        }),
      ),
      { text: "Logged the 130 ml bottle and updated the nap note." },
    );

    const chat = await request("POST", "/api/chat", {
      token,
      body: { text: "He took 130 ml at 10:30 and woke happy from his nap." },
    });
    expect(chat.status).toBe(200);

    // Check get_events tool response sent back to the model: has notes, never memberId!
    const lastChatCall = ctx.openrouter.chats.at(-1)!;
    const getEventsToolMsg = lastChatCall.body.messages
      .filter((m) => m.role === "tool")
      .map((m) => JSON.parse(messageText(m.content) || "{}") as Record<string, unknown>)
      .find((parsed) => Array.isArray(parsed.events));
    expect(getEventsToolMsg).toBeDefined();
    const modelEvents = getEventsToolMsg!.events as Array<Record<string, unknown>>;
    expect(modelEvents).toHaveLength(2);
    expect(modelEvents.every((e) => !("memberId" in e))).toBe(true);
    expect(modelEvents.find((e) => e.type === "feed_bottle")?.payload).toMatchObject({
      note: parentWords,
    });
    expect(modelEvents.find((e) => e.type === "sleep")?.payload).toMatchObject({
      note: "Woke happy",
    });

    // And memberId is still caught by the id-leak detector if a model ever writes it in parent text.
    expect(findInternalLeak("Logged by memberId 123.")).toBe("memberId");
  });
});
