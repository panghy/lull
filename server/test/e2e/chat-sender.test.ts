import { describe, expect, it } from "vitest";

import { newDeviceToken } from "@/lib/auth/session";
import { chatMessage, device, member } from "@/lib/db/schema";

import { request, setupApi } from "../harness";
import { say } from "../openrouter-mock";
import { utc } from "../planner-helpers";

describe("chat sender (memberId on parent rows)", () => {
  const ctx = setupApi();

  it("carries memberId on parent rows only in GET /api/chat (never on POST turn rows or other kinds) and omits it when null", async () => {
    const first = await ctx.signInReady({ sub: "chat-sender-1" });
    ctx.setNow(utc("15:30"));
    const [second] = await ctx.db
      .insert(member)
      .values({
        familyId: first.family.id,
        appleSub: "chat-sender-2",
        displayName: "Sam",
        role: "caregiver",
        createdAt: new Date("2026-12-08T12:01:00.000Z"),
      })
      .returning();
    const { token: secondToken, tokenHash } = newDeviceToken();
    await ctx.db.insert(device).values({
      memberId: second!.id,
      tokenHash,
      platform: "iphone",
      createdAt: ctx.now(),
      lastSeenAt: ctx.now(),
    });
    ctx.openrouter.script(say("Hi from Lull."));
    const sent = await request("POST", "/api/chat", {
      token: first.token,
      body: { text: "first message" },
    });
    expect(sent.status, JSON.stringify(sent.body)).toBe(200);
    for (const m of sent.body.messages) {
      if (m.kind !== "parent") expect(m).not.toHaveProperty("memberId");
    }

    ctx.openrouter.script(say("Hello again."));
    await request("POST", "/api/chat", { token: secondToken, body: { text: "second message" } });

    const thread = await request("GET", "/api/chat", { token: first.token });
    expect(thread.status).toBe(200);
    const parents = thread.body.filter((m: { kind: string }) => m.kind === "parent");
    expect(parents.map((m: { text: string; memberId?: string }) => [m.text, m.memberId])).toEqual([
      ["first message", first.member.id],
      ["second message", second!.id],
    ]);
    for (const m of thread.body) {
      if (m.kind !== "parent") expect(m).not.toHaveProperty("memberId");
    }

    // a legacy parent row with no author omits the field
    const babyId = (await ctx.db.select().from(chatMessage).limit(1))[0]!.babyId;
    await ctx.db.insert(chatMessage).values({
      babyId,
      memberId: null,
      kind: "parent",
      visible: true,
      content: { text: "legacy" },
    });
    const again = await request("GET", "/api/chat", { token: first.token });
    const legacy = again.body.find((m: { text: string }) => m.text === "legacy");
    expect(legacy).toBeDefined();
    expect(legacy).not.toHaveProperty("memberId");
  });
});
