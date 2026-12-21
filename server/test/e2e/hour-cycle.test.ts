/**
 * LUL-75: the times the model writes (a decision card, the Home status line) follow the app's
 * 12/24-hour setting, sent as `X-Lull-Hour-Cycle: h12 | h23`. With no header (older apps) they
 * are 12-hour. The stored text stays 12-hour: the cycle is applied to each response.
 */
import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { plannerState } from "@/lib/db/schema";

import { rawRequest, request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, gradient, plan, row, utc } from "../planner-helpers";

const H23 = { "X-Lull-Hour-Cycle": "h23" };
const H12 = { "X-Lull-Hour-Cycle": "h12" };

function scenario() {
  const night = event("sleep", at("19:30", -1), { location: "crib" }, at("07:00"));
  const nap = event("sleep", at("08:57"), { location: "crib" });
  const rows = [
    row("nap-1", "nap", at("08:45"), at("08:57"), at("09:15"), "Morning nap.", { sleepEventId: nap.id }),
    row("nap-2", "nap", at("11:50"), at("12:15"), at("12:30"), "Midday nap."),
    row("bedtime", "bedtime", at("18:45"), at("19:00"), at("19:15"), "Bedtime."),
  ];
  return {
    events: [night, nap],
    rows,
    script: calls(
      plan(rows),
      gradient("nap-1", {
        sleepEventId: nap.id,
        canWakeFrom: at("09:30"),
        shouldWakeBy: at("09:40"),
        mustWakeBy: at("10:30"),
      }),
      tool("show_decision", {
        text: "Wake Milo by 09:40 so bedtime stays near «19:00».",
        actions: [
          { label: "Waking now", choice: "waking_now" },
          { label: "Let sleep", choice: "let_sleep" },
        ],
        rowId: "nap-1",
        point: "should_wake_by",
      }),
    ),
  };
}

const TWELVE = {
  statusLine: "Milo naps until ~9:40 AM, bedtime ≈7:00 PM.",
  card: "Wake Milo by 9:40 AM so bedtime stays near «7:00 PM».",
};
const TWENTY_FOUR = {
  statusLine: "Milo naps until ~09:40, bedtime ≈19:00.",
  card: "Wake Milo by 09:40 so bedtime stays near «19:00».",
};

describe("LUL-75: model-written times follow X-Lull-Hour-Cycle", () => {
  const ctx = setupApi();

  async function withCard(headers: Record<string, string> = {}) {
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    const s = scenario();
    ctx.openrouter.script(s.script, say("Milo naps until ~09:40, bedtime ≈19:00."));
    const res = await request("POST", "/api/events", {
      token: session.token,
      body: { events: s.events },
      headers,
    });
    expect(res.status).toBe(200);
    return { session, res };
  }

  it("POST /events: 24-hour with h23", async () => {
    const { res } = await withCard(H23);
    expect(res.body.update.statusLine).toBe(TWENTY_FOUR.statusLine);
    expect(res.body.update.decision.text).toBe(TWENTY_FOUR.card);
    expect(res.body.update.decision.pointAt).toBe(new Date(utc("09:40")).toISOString());
  });

  it("POST /events: 12-hour with no header (older apps) and with h12", async () => {
    const { session, res } = await withCard();
    expect(res.body.update.statusLine).toBe(TWELVE.statusLine);
    expect(res.body.update.decision.text).toBe(TWELVE.card);
    const pulled = await request("GET", "/api/plan", { token: session.token, headers: H12 });
    expect(pulled.body.statusLine).toBe(TWELVE.statusLine);
    expect(pulled.body.decision.text).toBe(TWELVE.card);
  });

  it("GET /plan and GET /sync: the same stored card in either cycle", async () => {
    const { session } = await withCard();
    const plan24 = await request("GET", "/api/plan", { token: session.token, headers: H23 });
    expect(plan24.body.statusLine).toBe(TWENTY_FOUR.statusLine);
    expect(plan24.body.decision.text).toBe(TWENTY_FOUR.card);
    const plan12 = await request("GET", "/api/plan", { token: session.token });
    expect(plan12.body.decision.text).toBe(TWELVE.card);

    const sync24 = await request("GET", "/api/sync", { token: session.token, headers: H23 });
    expect(sync24.body.update.statusLine).toBe(TWENTY_FOUR.statusLine);
    expect(sync24.body.update.decision.text).toBe(TWENTY_FOUR.card);
    const sync12 = await request("GET", "/api/sync", { token: session.token });
    expect(sync12.body.update.decision.text).toBe(TWELVE.card);
  });

  it("POST /chat: the turn's update in 24-hour time, as JSON and in the streamed done", async () => {
    const { session } = await withCard();
    ctx.setNow(utc("09:05"));
    ctx.openrouter.script(say("He is still asleep."));
    const plain = await request("POST", "/api/chat", { token: session.token, body: { text: "ok" }, headers: H23 });
    expect(plain.status).toBe(200);
    expect(plain.body.update.decision.text).toBe(TWENTY_FOUR.card);

    ctx.openrouter.script(say("He is still asleep."));
    const streamed = await rawRequest("POST", "/api/chat", {
      token: session.token,
      body: { text: "ok" },
      headers: { ...H23, accept: "text/event-stream" },
    });
    const raw = await streamed.text();
    const done = raw
      .split(/\r?\n\r?\n/)
      .filter((frame) => frame.includes("event: done"))
      .map((frame) => JSON.parse(frame.split(/\r?\n/).find((l) => l.startsWith("data:"))!.slice(5)))[0];
    expect(done.turn.update.decision.text).toBe(TWENTY_FOUR.card);
    expect(done.turn.update.statusLine).toBe(TWENTY_FOUR.statusLine);
  });

  it("an old app (no header) gets a card with no pointAt in 12-hour time, as stored", async () => {
    // nap-2 has no gradient: a should-wake card about it has no pointAt (as in no-ids-in-text).
    const session = await ctx.signInReady();
    ctx.setNow(utc("09:00"));
    const s = scenario();
    ctx.openrouter.script(
      calls(
        plan(s.rows),
        tool("show_decision", {
          text: "Wake Milo by 16:55",
          actions: [
            { label: "Waking now", choice: "waking_now" },
            { label: "Let sleep", choice: "let_sleep" },
          ],
          rowId: "nap-2",
          point: "should_wake_by",
        }),
      ),
      say("Milo is napping."),
    );
    const res = await request("POST", "/api/events", { token: session.token, body: { events: s.events } });
    expect(res.status).toBe(200);
    expect(res.body.update.decision.text).toBe("Wake Milo by 4:55 PM");
    expect(res.body.update.decision.pointAt).toBeUndefined();
    const [state] = await ctx.db.select().from(plannerState).where(eq(plannerState.babyId, session.baby.id));
    expect((state!.decision as { text: string; pointAt?: string }).text).toBe("Wake Milo by 4:55 PM");
    expect((state!.decision as { pointAt?: string }).pointAt).toBeUndefined();
  });

  it("keeps the stored card 12-hour, whatever the header", async () => {
    const { session } = await withCard(H23);
    const pulled = await request("GET", "/api/plan", { token: session.token });
    expect(pulled.body.decision.text).toBe(TWELVE.card);
  });
});
