/**
 * LUL-93: chat receipts follow the app's 12/24-hour setting (`X-Lull-Hour-Cycle`, LUL-75). The
 * stored text is 24-hour ("Logged nap 14:10–15:05"): each response writes it in the request's
 * hour cycle. 12-hour (also for an app that sends no header: older builds) has AM/PM, once for
 * a range in one half of the day ("Logged nap 2:10–3:05 PM"). A receipt saved before LUL-93
 * (12-hour, no AM/PM, no mark that it is 24-hour) stays as written. (The lines the planner reads about a log change are
 * 24-hour too: chat.test, planner.test, review.test and no-ids-in-text.test pin them.)
 */
import { asc, eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { chatMessage } from "@/lib/db/schema";

import { rawRequest, request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, push, utc } from "../planner-helpers";

const H23 = { "X-Lull-Hour-Cycle": "h23" };
const H12 = { "X-Lull-Hour-Cycle": "h12" };

const receiptsOf = (messages: { kind: string; text: string }[]) =>
  messages.filter((m) => m.kind === "receipt").map((m) => m.text);

describe("LUL-93: chat receipts follow X-Lull-Hour-Cycle", () => {
  const ctx = setupApi();

  async function logged(headers: Record<string, string> = {}) {
    const session = await ctx.signInReady({ toolManifest: ["log_event@1", "edit_event@1", "delete_event@1", "reply@1"] });
    ctx.setNow(utc("15:30"));
    ctx.openrouter.script(
      calls(
        tool("log_event", { type: "sleep", startAt: at("14:10"), endAt: at("15:05"), payload: {} }),
        tool("log_event", { type: "feed_bottle", startAt: at("07:05"), payload: { takenMl: 120 } }),
      ),
      say("Logged both."),
    );
    const res = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "he napped 2:10 to 3:05 and had 120 at 7:05 this morning" },
      headers,
    });
    expect(res.status).toBe(200);
    return { session, res };
  }

  it("POST /chat: 12-hour with AM/PM with no header (older apps) and with h12", async () => {
    const { session, res } = await logged();
    expect(receiptsOf(res.body.messages)).toEqual(["Logged nap 2:10–3:05 PM", "Logged bottle 120 ml at 7:05 AM"]);
    const thread = await request("GET", "/api/chat", { token: session.token, headers: H12 });
    expect(receiptsOf(thread.body)).toEqual(["Logged nap 2:10–3:05 PM", "Logged bottle 120 ml at 7:05 AM"]);
    const old = await request("GET", "/api/chat", { token: session.token });
    expect(receiptsOf(old.body)).toEqual(["Logged nap 2:10–3:05 PM", "Logged bottle 120 ml at 7:05 AM"]);
  });

  it("POST /chat and GET /chat: 24-hour with h23", async () => {
    const { session, res } = await logged(H23);
    expect(receiptsOf(res.body.messages)).toEqual(["Logged nap 14:10–15:05", "Logged bottle 120 ml at 07:05"]);
    const thread = await request("GET", "/api/chat", { token: session.token, headers: H23 });
    expect(receiptsOf(thread.body)).toEqual(["Logged nap 14:10–15:05", "Logged bottle 120 ml at 07:05"]);
    // The Undo of a receipt is the same in either cycle.
    expect(thread.body.find((m: any) => m.kind === "receipt").undo.op).toBe("delete");
  });

  it.each([
    ["no header", {}],
    ["h12", H12],
    ["h23", H23],
  ])("stores the receipt in 24-hour form, whatever the header (%s)", async (_name, headers) => {
    const { session } = await logged(headers);
    const rows = await ctx.db
      .select()
      .from(chatMessage)
      .where(eq(chatMessage.babyId, session.baby.id))
      .orderBy(asc(chatMessage.seq));
    expect(
      rows.filter((r) => r.kind === "receipt").map((r) => (r.content as { text: string }).text),
    ).toEqual(["Logged nap 14:10–15:05", "Logged bottle 120 ml at 07:05"]);
  });

  it("an edit and a delete: the old value too, in the request's cycle", async () => {
    const session = await ctx.signInReady({ toolManifest: ["edit_event@1", "delete_event@1", "reply@1"] });
    ctx.setNow(utc("15:30"));
    const nap = event("sleep", at("14:10"), {}, at("14:50"));
    const diaper = event("diaper", at("15:00"), { kind: "wet" });
    await push(session.token, [nap, diaper]);
    ctx.openrouter.script(
      calls(
        tool("edit_event", { eventId: nap.id, endAt: at("15:05") }),
        tool("delete_event", { eventId: diaper.id }),
      ),
      say("Done."),
    );
    const res = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "the nap ended 3:05, and delete the diaper" },
      headers: H23,
    });
    expect(receiptsOf(res.body.messages)).toEqual([
      "Changed nap 14:10–15:05 (was nap 14:10–14:50)",
      "Deleted wet diaper at 15:00",
    ]);
    const twelve = await request("GET", "/api/chat", { token: session.token });
    expect(receiptsOf(twelve.body)).toEqual([
      "Changed nap 2:10–3:05 PM (was nap 2:10–2:50 PM)",
      "Deleted wet diaper at 3:00 PM",
    ]);
  });

  it("the streamed chat's done frame has the receipts in the request's cycle", async () => {
    const session = await ctx.signInReady({ toolManifest: ["log_event@1", "reply@1"] });
    ctx.setNow(utc("15:30"));
    const frames = async (headers: Record<string, string>, time: string) => {
      ctx.openrouter.script(
        calls(tool("log_event", { type: "diaper", startAt: at(time), payload: { kind: "wet" } })),
        say("Logged."),
      );
      const streamed = await rawRequest("POST", "/api/chat", {
        token: session.token,
        body: { text: "wet diaper just now" },
        headers: { ...headers, accept: "text/event-stream" },
      });
      const raw = await streamed.text();
      const done = raw
        .split(/\r?\n\r?\n/)
        .filter((frame) => frame.includes("event: done"))
        .map((frame) => JSON.parse(frame.split(/\r?\n/).find((l) => l.startsWith("data:"))!.slice(5)))[0];
      return receiptsOf(done.turn.messages);
    };
    expect(await frames(H23, "15:20")).toEqual(["Logged wet diaper at 15:20"]);
    ctx.setNow(utc("15:40"));
    expect(await frames({}, "15:35")).toEqual(["Logged wet diaper at 3:35 PM"]);
  });

  it("a receipt saved before LUL-93 (12-hour, no AM/PM, not marked 24-hour) stays as written in both cycles", async () => {
    const { session } = await logged();
    const rows = await ctx.db.select().from(chatMessage).where(eq(chatMessage.babyId, session.baby.id));
    const receipts = rows.filter((r) => r.kind === "receipt");
    // New receipts are marked: their times are 24-hour.
    expect(receipts.map((r) => (r.content as { clock?: string }).clock)).toEqual(["h24", "h24"]);
    const old = ["Logged nap 2:10–3:05", "Logged dirty diaper at 10:50"];
    for (const [index, receipt] of receipts.entries()) {
      const { clock: _clock, ...content } = receipt.content as Record<string, unknown>;
      await ctx.db
        .update(chatMessage)
        .set({ content: { ...content, text: old[index]! } })
        .where(eq(chatMessage.id, receipt.id));
    }
    for (const headers of [{}, H12, H23]) {
      const thread = await request("GET", "/api/chat", { token: session.token, headers });
      expect(receiptsOf(thread.body).sort()).toEqual([...old].sort());
    }
  });

  it("a nap across noon and a night across midnight have both AM/PM", async () => {
    const session = await ctx.signInReady({ toolManifest: ["log_event@1", "reply@1"] });
    ctx.setNow(utc("12:30"));
    ctx.openrouter.script(
      calls(
        tool("log_event", { type: "sleep", startAt: at("11:40"), endAt: at("12:20"), payload: {} }),
        tool("log_event", { type: "sleep", startAt: at("19:30", -1), endAt: at("07:00"), payload: {} }),
        tool("log_event", { type: "feed_breast", startAt: at("00:10"), endAt: at("00:25"), payload: {} }),
      ),
      say("Logged."),
    );
    const res = await request("POST", "/api/chat", { token: session.token, body: { text: "catching up" } });
    expect(receiptsOf(res.body.messages)).toEqual([
      "Logged nap 11:40 AM–12:20 PM",
      "Logged night sleep 7:30 PM–7:00 AM",
      "Logged breast feed 12:10–12:25 AM",
    ]);
    const thread = await request("GET", "/api/chat", { token: session.token, headers: H23 });
    expect(receiptsOf(thread.body)).toEqual([
      "Logged nap 11:40–12:20",
      "Logged night sleep 19:30–07:00",
      "Logged breast feed 00:10–00:25",
    ]);
  });
});
