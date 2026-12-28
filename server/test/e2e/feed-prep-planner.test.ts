import { randomUUID } from "node:crypto";

import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { plan, plannerState } from "@/lib/db/schema";
import { contextForModel, loadContext } from "@/lib/planner/context";

import { request, setupApi } from "../harness";

const t = (clock: string) => `2026-12-08T${clock}:00.000Z`;

describe("feed_prep decisions: zero planner cost, no decision-card clearing, excluded from model context (MUST-1)", () => {
  const ctx = setupApi();

  it("POST /api/events for feed_prep skip and ten_more makes 0 LLM calls, preserves unrelated open decision card, and omits them from model context", async () => {
    const session = await ctx.signInReady({ timeZone: "UTC", tier: "standard" });
    const babyId = session.baby.id as string;
    const familyId = session.family.id as string;

    // Seed an existing plan with a bottle feed and an unrelated open sleep decision card.
    await ctx.db.insert(plan).values({
      babyId,
      rows: [
        {
          id: "nap-2",
          kind: "nap",
          earliest: t("14:45"),
          likely: t("15:00"),
          latest: t("15:15"),
          gradient: { mustDownBy: t("15:15"), ladder: [] },
        },
        {
          id: "feed-1",
          kind: "feed",
          method: "bottle",
          earliest: t("14:25"),
          likely: t("14:40"),
          latest: t("14:55"),
          volumeMl: { min: 110, max: 130 },
        },
      ],
      trigger: "event",
      status: "fresh",
      createdAt: ctx.now(),
    });
    const openSleepCard = {
      id: "nap-2:must_down_by",
      text: "Time to put Milo down?",
      actions: [{ id: "a1", label: "Skip", choice: "skip" }],
      deadline: t("16:00"),
      rowId: "nap-2",
      point: "must_down_by",
      shownAt: t("11:55"),
    };
    await ctx.db
      .insert(plannerState)
      .values({ babyId, decision: openSleepCard })
      .onConflictDoUpdate({ target: plannerState.babyId, set: { decision: openSleepCard } });

    const earliestSec = Math.floor(new Date(t("14:25")).getTime() / 1000);
    const skipId = randomUUID();
    const snoozeId = randomUUID();

    // Log feed_prep ten_more and skip through the real POST /api/events route (no fakePlanner mock).
    const res1 = await request("POST", "/api/events", {
      token: session.token,
      body: {
        events: [
          {
            id: snoozeId,
            type: "decision",
            startAt: t("12:00"),
            payload: {
              choice: "ten_more",
              promptId: "feed-1:feed_prep",
              category: "PREPARE_BOTTLE",
              prediction: `feed-1@${earliestSec}`,
            },
          },
        ],
      },
    });
    expect(res1.status).toBe(200);

    const res2 = await request("POST", "/api/events", {
      token: session.token,
      body: {
        events: [
          {
            id: skipId,
            type: "decision",
            startAt: t("12:00"),
            payload: {
              choice: "skip",
              promptId: "feed-1:feed_prep",
              category: "PREPARE_BOTTLE",
              prediction: `feed-1@${earliestSec}`,
            },
          },
        ],
      },
    });
    expect(res2.status).toBe(200);

    // Advance past debounce window -> still 0 LLM calls.
    await ctx.advance(60_000);
    expect(ctx.openrouter.chats).toHaveLength(0);

    // Unrelated open sleep decision card is still intact.
    const [stateAfter] = await ctx.db
      .select({ decision: plannerState.decision })
      .from(plannerState)
      .where(eq(plannerState.babyId, babyId));
    expect(stateAfter?.decision).toEqual(openSleepCard);

    // Also add a normal sleep decision directly to confirm non-feed_prep decisions DO appear.
    const realDecisionId = randomUUID();
    await ctx.db.insert((await import("@/lib/db/schema")).event).values({
      id: realDecisionId,
      babyId,
      memberId: session.member.id,
      type: "decision",
      startAt: new Date(t("11:50")),
      payload: { choice: "let_sleep", promptId: "nap-1:should_wake_by", category: "WAKE" },
      source: "tap",
      updatedAt: new Date(t("11:50")),
      rev: 99,
    });

    const planningCtx = await loadContext(ctx.db, familyId, ctx.now(), babyId);
    const modelCtx = contextForModel(planningCtx);
    const eventsLast24h = modelCtx.eventsLast24h as { id: string }[];
    const modelEventIds = eventsLast24h.map((e) => e.id);
    expect(modelEventIds).not.toContain(skipId);
    expect(modelEventIds).not.toContain(snoozeId);
    expect(modelEventIds).toContain(realDecisionId);
  });
});
