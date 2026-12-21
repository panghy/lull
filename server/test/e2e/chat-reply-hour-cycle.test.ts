/**
 * LUL-120: the model's chat reply follows the app's 12/24-hour setting (`X-Lull-Hour-Cycle`,
 * LUL-75). One reply mixed both ("dream feed at 22:49 … around 3:45 AM"). The server writes
 * every time that says which half of the day it is in the request's cycle, in the streamed
 * deltas and in the message of the response, which are the same text. A bare "4:15" stays
 * (LUL-99). The reply is saved 12-hour and sent to each phone in that phone's own cycle, like a
 * receipt (LUL-93).
 *
 * The clock is set in UTC (`utc`) and the family zone is pinned (America/New_York); the times under test
 * are the ones written in the reply text, which no zone or locale changes.
 */
import { asc, eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import { chatMessage } from "@/lib/db/schema";

import { rawRequest, request, setupApi } from "../harness";
import { utc } from "../planner-helpers";

const H23 = { "X-Lull-Hour-Cycle": "h23" };
const H12 = { "X-Lull-Hour-Cycle": "h12" };
const SSE = { accept: "text/event-stream" };

const BUG = "I moved the dream feed at 22:49 and the next feed is around 3:45 AM. Watch from 4:15.";
const BUG_H12 = "I moved the dream feed at 10:49 PM and the next feed is around 3:45 AM. Watch from 4:15.";
const BUG_H23 = "I moved the dream feed at 22:49 and the next feed is around 03:45. Watch from 4:15.";

interface SseEvent {
  event: string;
  data: any;
}

function parseSse(raw: string): SseEvent[] {
  const out: SseEvent[] = [];
  for (const frame of raw.split(/\r?\n\r?\n/)) {
    let event = "message";
    const data: string[] = [];
    for (const line of frame.split(/\r?\n/)) {
      if (line.startsWith(":")) continue;
      if (line.startsWith("event:")) event = line.slice("event:".length).trim();
      else if (line.startsWith("data:")) data.push(line.slice("data:".length).trimStart());
    }
    if (data.length > 0) out.push({ event, data: JSON.parse(data.join("\n")) });
  }
  return out;
}

const modelTexts = (messages: { kind: string; text: string }[]) =>
  messages.filter((m) => m.kind === "model").map((m) => m.text);

describe("LUL-120: the chat reply follows X-Lull-Hour-Cycle", () => {
  const ctx = setupApi();

  async function storedReplies(session: { familyId?: string }) {
    const rows = await ctx.db.select().from(chatMessage).orderBy(asc(chatMessage.createdAt));
    void session;
    return rows
      .filter((row) => row.kind === "model_text")
      .map((row) => (row.content as { text?: string }).text);
  }

  async function ask(headers: Record<string, string>, text = BUG) {
    const session = await ctx.signInReady({ timeZone: "America/New_York" });
    ctx.setNow(utc("15:30"));
    ctx.openrouter.script({ text });
    const res = await request("POST", "/api/chat", {
      token: session.token,
      body: { text: "How did the night go?" },
      headers,
    });
    expect(res.status).toBe(200);
    return { session, res };
  }

  async function askStreamed(headers: Record<string, string>, chunks: string[]) {
    const session = await ctx.signInReady({ timeZone: "America/New_York" });
    ctx.setNow(utc("15:30"));
    ctx.openrouter.script({ text: chunks.join(""), chunks });
    const raw = await rawRequest("POST", "/api/chat", {
      token: session.token,
      headers: { ...SSE, ...headers },
      body: { text: "How did the night go?" },
    });
    expect(raw.status).toBe(200);
    const events = parseSse(await raw.text());
    const done = events.find((e) => e.event === "done");
    return {
      session,
      deltas: events.filter((e) => e.event === "delta").map((e) => e.data.text as string),
      resets: events.filter((e) => e.event === "reset").length,
      doneTexts: modelTexts(done?.data.turn.messages ?? []),
    };
  }

  it("h12: 22:49 in the reply is 10:49 PM, in the response and as saved", async () => {
    const { session, res } = await ask(H12);
    expect(modelTexts(res.body.messages)).toEqual([BUG_H12]);
    expect(await storedReplies(session)).toEqual([BUG_H12]);
    const thread = await request("GET", "/api/chat", { token: session.token, headers: H12 });
    expect(modelTexts(thread.body)).toEqual([BUG_H12]);
  });

  it("h23: 3:45 AM in the reply is 03:45, in the response and as saved", async () => {
    const { session, res } = await ask(H23);
    expect(modelTexts(res.body.messages)).toEqual([BUG_H23]);
    // Saved 12-hour, whatever the asking phone's setting: see the review tests below.
    expect(await storedReplies(session)).toEqual([BUG_H12]);
  });

  it("no header (older apps): 12-hour, the default of LUL-75", async () => {
    const { res } = await ask({});
    expect(modelTexts(res.body.messages)).toEqual([BUG_H12]);
  });

  it("no header: a reply already 12-hour, with a bare time, is not changed", async () => {
    const text = "Milo's next nap is around 4:15. Bedtime is 7:30 PM, after a 2:30 h nap.";
    const { res } = await ask({}, text);
    expect(modelTexts(res.body.messages)).toEqual([text]);
  });

  it.each([
    ["h12", H12, BUG_H12],
    ["h23", H23, BUG_H23],
  ] as const)(
    "%s streamed: times split across chunks come out whole, and the saved reply is the stream",
    async (_cycle, headers, expected) => {
      const chunks = ["I moved the dream feed at 22:4", "9 and the next feed is around 3:4", "5 A", "M. Watch from 4:15."];
      const { session, deltas, resets, doneTexts } = await askStreamed(headers, chunks);
      expect(resets).toBe(0);
      expect(deltas.join("")).toBe(expected);
      expect(doneTexts).toEqual([expected]);
      expect(await storedReplies(session)).toEqual([BUG_H12]);
    },
  );

  it("each phone reads a saved reply in its own setting: A (h23) asks, B (h12) reads 12-hour", async () => {
    const { session: phoneA, res } = await ask(H23);
    expect(modelTexts(res.body.messages)).toEqual([BUG_H23]);
    // A second phone of the same parent, in the same family and zone.
    const phoneB = await ctx.signIn("apple-sub-1", { timeZone: "America/New_York" });
    expect(phoneB.device.id).not.toBe(phoneA.device.id);

    const onB = await request("GET", "/api/chat", { token: phoneB.token, headers: H12 });
    expect(modelTexts(onB.body)).toEqual([BUG_H12]);
    const onA = await request("GET", "/api/chat", { token: phoneA.token, headers: H23 });
    expect(modelTexts(onA.body)).toEqual([BUG_H23]);
    // An older app (no header) reads 12-hour; the parent's own message is as typed.
    const old = await request("GET", "/api/chat", { token: phoneB.token });
    expect(modelTexts(old.body)).toEqual([BUG_H12]);
    expect(old.body.filter((m: any) => m.kind === "parent").map((m: any) => m.text)).toEqual([
      "How did the night go?",
    ]);
  });

  it("the other way: A (h12) asks, B (h23) reads 24-hour", async () => {
    const { session: phoneA } = await ask(H12);
    const phoneB = await ctx.signIn("apple-sub-1", { timeZone: "America/New_York" });
    const onB = await request("GET", "/api/chat", { token: phoneB.token, headers: H23 });
    expect(modelTexts(onB.body)).toEqual([BUG_H23]);
    const onA = await request("GET", "/api/chat", { token: phoneA.token, headers: H12 });
    expect(modelTexts(onA.body)).toEqual([BUG_H12]);
  });

  // Review of LUL-120. A reply saved in 24-hour form lost its AM/PM for a 12-hour reader:
  // 24-hour time writes 10:00 to 12:59 with no leading zero ("11:00", "12:15"), which reads back
  // as a bare time (LUL-99) and stays. So the reply is always saved 12-hour, which loses nothing.
  describe("saved from a 24-hour phone, read on a 12-hour one", () => {
    it.each([
      // what the model wrote, 12-hour (as saved), 24-hour
      ["Nap ends at 11:00 AM.", "Nap ends at 11:00 AM.", "Nap ends at 11:00."],
      ["Lunch at 12:15 PM.", "Lunch at 12:15 PM.", "Lunch at 12:15."],
      ["Nap 11:30-12:15 PM.", "Nap 11:30-12:15 PM.", "Nap 11:30-12:15."],
      ["Feed at 12:00 PM.", "Feed at 12:00 PM.", "Feed at 12:00."],
      ["Midnight feed 12:05 AM, then 00:40.", "Midnight feed 12:05 AM, then 12:40 AM.", "Midnight feed 00:05, then 00:40."],
      [
        "Plan: wake 7:00 AM, nap 9:30 to 11:00 AM, bed 19:00.",
        "Plan: wake 7:00 AM, nap 9:30 to 11:00 AM, bed 7:00 PM.",
        "Plan: wake 07:00, nap 09:30 to 11:00, bed 19:00.",
      ],
    ])("%s", async (written, h12, h23) => {
      const { session: phoneA, res } = await ask(H23, written);
      expect(modelTexts(res.body.messages)).toEqual([h23]);
      expect(await storedReplies(phoneA)).toEqual([h12]);
      const phoneB = await ctx.signIn("apple-sub-1", { timeZone: "America/New_York" });
      const onB = await request("GET", "/api/chat", { token: phoneB.token, headers: H12 });
      expect(modelTexts(onB.body)).toEqual([h12]);
      const old = await request("GET", "/api/chat", { token: phoneB.token });
      expect(modelTexts(old.body)).toEqual([h12]);
      const onA = await request("GET", "/api/chat", { token: phoneA.token, headers: H23 });
      expect(modelTexts(onA.body)).toEqual([h23]);
    });

    it("streamed to the 24-hour phone: the deltas are the done text, with no reset; saved 12-hour", async () => {
      const chunks = ["Plan: wake 7:00 A", "M, nap 9:3", "0 to 11:00 AM, lunch 12:1", "5 PM, bed 19:", "00."];
      const h23 = "Plan: wake 07:00, nap 09:30 to 11:00, lunch 12:15, bed 19:00.";
      const h12 = "Plan: wake 7:00 AM, nap 9:30 to 11:00 AM, lunch 12:15 PM, bed 7:00 PM.";
      const { session, deltas, resets, doneTexts } = await askStreamed(H23, chunks);
      expect(resets).toBe(0);
      expect(deltas.join("")).toBe(h23);
      expect(doneTexts).toEqual([h23]);
      expect(await storedReplies(session)).toEqual([h12]);
      const onB = await request("GET", "/api/chat", { token: session.token, headers: H12 });
      expect(modelTexts(onB.body)).toEqual([h12]);
    });
  });

  // Review of LUL-120: the reply is cut at 4,000 characters as the model wrote it, then its
  // times are rewritten. Cut after, "22:49" at the end was "10:49" or "10:49 P".
  describe("a reply at the 4,000-character cap", () => {
    const CAP = 4_000;
    /** A reply of `length` characters that ends with `ending`, with one earlier 24-hour time. */
    const endingWith = (ending: string, length = CAP) => {
      const start = "Fed at 13:10. ";
      const filler = "All calm tonight. ".repeat(300).slice(0, length - start.length - ending.length);
      return start + filler.replace(/.$/, " ") + ending;
    };

    it("h12: a 24-hour time at the end keeps its PM, in the response, as saved and when read", async () => {
      const written = endingWith("Dream feed at 22:49");
      expect(written).toHaveLength(CAP);
      const { session, res } = await ask(H12, written);
      const [shown] = modelTexts(res.body.messages);
      expect(shown!.startsWith("Fed at 1:10 PM. All calm")).toBe(true);
      expect(shown!.slice(-22)).toBe("Dream feed at 10:49 PM");
      expect(await storedReplies(session)).toEqual([shown]);
      const onH23 = await request("GET", "/api/chat", { token: session.token, headers: H23 });
      expect(modelTexts(onH23.body)[0]!.slice(-19)).toBe("Dream feed at 22:49");
      expect(modelTexts(onH23.body)[0]).toHaveLength(CAP);
    });

    it("h12: text past the cap is dropped before the rewrite, so the last time is whole", async () => {
      const written = endingWith("Dream feed at 22:49") + " and then some more words after it.";
      const { session, res } = await ask(H12, written);
      const [shown] = modelTexts(res.body.messages);
      expect(shown!.slice(-22)).toBe("Dream feed at 10:49 PM");
      expect(await storedReplies(session)).toEqual([shown]);
    });

    it.each([
      ["h12", H12, "Dream feed at 22:49", "Dream feed at 10:49 PM"],
      ["h23", H23, "Dream feed at 10:49 PM", "Dream feed at 22:49"],
    ] as const)("%s streamed: the deltas are the done text, with no reset", async (_c, headers, ending, shownEnding) => {
      const written = endingWith(ending);
      const chunks: string[] = [];
      for (let i = 0; i < written.length; i += 97) chunks.push(written.slice(i, i + 97));
      const { deltas, resets, doneTexts } = await askStreamed(headers, chunks);
      expect(resets).toBe(0);
      expect(doneTexts).toHaveLength(1);
      expect(deltas.join("")).toBe(doneTexts[0]);
      expect(doneTexts[0]!.endsWith(shownEnding)).toBe(true);
    });
  });
});
