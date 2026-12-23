import { describe, expect, it } from "vitest";

import { replyInHourCycle } from "../hour-cycle";

import {
  acceptsEventStream,
  createStreamTextGate,
  encodeSseEvent,
  formatSseFrame,
  JsonStringFieldExtractor,
  SSE_HEADERS,
  SSE_OPEN_FRAME,
} from "./stream";

describe("SSE encoder", () => {
  it("encodes every ChatStreamEvent variant with event and JSON data lines", () => {
    expect(encodeSseEvent({ type: "delta", text: "Next nap is at 2:30." })).toBe(
      'event: delta\ndata: {"text":"Next nap is at 2:30."}\n\n',
    );
    expect(encodeSseEvent({ type: "work", text: "Lull updated the plan" })).toBe(
      'event: work\ndata: {"text":"Lull updated the plan"}\n\n',
    );
    expect(encodeSseEvent({ type: "reset" })).toBe("event: reset\ndata: {}\n\n");
    expect(
      encodeSseEvent({
        type: "done",
        turn: { messages: [], update: { plan: null } },
      }),
    ).toBe('event: done\ndata: {"turn":{"messages":[],"update":{"plan":null}}}\n\n');
    expect(
      encodeSseEvent({ type: "error", code: "internal", message: "Something went wrong." }),
    ).toBe('event: error\ndata: {"code":"internal","message":"Something went wrong."}\n\n');
  });

  it("keeps newlines, quotes and unicode inside a single valid JSON data line", () => {
    const encoded = encodeSseEvent({ type: "delta", text: 'Line 1\n"Line 2" — Milo’s nap' });
    const lines = encoded.trimEnd().split("\n");
    expect(lines).toHaveLength(2);
    expect(lines[0]).toBe("event: delta");
    expect(lines[1]!.startsWith("data: ")).toBe(true);
    expect(JSON.parse(lines[1]!.slice("data: ".length))).toEqual({
      text: 'Line 1\n"Line 2" — Milo’s nap',
    });
  });

  it("strips control line breaks from event names in formatSseFrame", () => {
    expect(formatSseFrame("delta\r\ninjected", { text: "ok" })).toBe(
      'event: deltainjected\ndata: {"text":"ok"}\n\n',
    );
    expect(SSE_OPEN_FRAME).toBe(": open\n\n");
  });

  it("exposes no-cache, no-transform SSE headers", () => {
    expect(SSE_HEADERS["content-type"]).toBe("text/event-stream; charset=utf-8");
    expect(SSE_HEADERS["cache-control"]).toContain("no-cache");
    expect(SSE_HEADERS["cache-control"]).toContain("no-transform");
  });
});

describe("acceptsEventStream", () => {
  const req = (accept?: string) =>
    new Request("http://lull.test/api/chat", {
      method: "POST",
      headers: accept === undefined ? {} : { accept },
    });

  it("matches text/event-stream with positive quality", () => {
    expect(acceptsEventStream(req("text/event-stream"))).toBe(true);
    expect(acceptsEventStream(req("TEXT/EVENT-STREAM; charset=utf-8"))).toBe(true);
    expect(acceptsEventStream(req("text/event-stream, application/json;q=0.9"))).toBe(true);
    expect(acceptsEventStream(req("application/json;q=0.8, text/event-stream;q=0.5"))).toBe(true);
  });

  it("rejects missing, json, wildcard, or q=0 Accept headers", () => {
    expect(acceptsEventStream(req())).toBe(false);
    expect(acceptsEventStream(req("application/json"))).toBe(false);
    expect(acceptsEventStream(req("*/*"))).toBe(false);
    expect(acceptsEventStream(req("text/event-stream;q=0"))).toBe(false);
    expect(acceptsEventStream(req("text/event-stream;q=0.000"))).toBe(false);
  });
});

describe("StreamTextGate (leak-safe release)", () => {
  const collect = (gate: ReturnType<typeof createStreamTextGate>, chunks: string[]) => {
    const out = [];
    for (const chunk of chunks) out.push(...gate.push(chunk));
    out.push(...gate.flush());
    return out;
  };

  it("holds back incomplete trailing tokens and releases clean words incrementally", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    expect(gate.push("Milo's")).toEqual([]);
    expect(gate.push(" next")).toEqual([{ type: "delta", text: "Milo's " }]);
    expect(gate.push(" nap is at 2:30.")).toEqual([{ type: "delta", text: "next nap is at " }]);
    expect(gate.flush()).toEqual([{ type: "delta", text: "2:30." }]);
    expect(gate.emittedText).toBe("Milo's next nap is at 2:30.");
  });

  it("strips leading whitespace before the first word so dots stay until real text arrives", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    expect(gate.push("  \n\t ")).toEqual([]);
    expect(gate.hasEmitted).toBe(false);
    expect(gate.push("  Logged ")).toEqual([{ type: "delta", text: "Logged " }]);
    expect(gate.push("it.  ")).toEqual([{ type: "delta", text: "it.  " }]);
    expect(gate.flush()).toEqual([]);
    expect(gate.emittedText.trim()).toBe("Logged it.");
  });

  it("never streams any part of a UUID split across chunks and resets prior clean text", () => {
    const uuid = "550e8400-e29b-41d4-a716-446655440000";
    const gate = createStreamTextGate({ babyName: "Milo" });
    const events = collect(gate, [
      "Logged nap ",
      "550e8400",
      "-e29b-",
      "41d4-a716-",
      "446655440000.",
      " Next nap is at 3:00.",
    ]);

    const deltas = events.filter((e) => e.type === "delta").map((e) => e.text);
    expect(deltas.join("")).not.toContain("550e8400");
    expect(deltas.join("")).not.toContain(uuid);
    expect(events).toContainEqual({ type: "reset" });
    expect(gate.isBlocked).toBe(true);
    expect(gate.hasEmitted).toBe(false);
  });

  it("never streams an internal camelCase field split across chunks", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const events = collect(gate, ["Checked ", "sleep", "Event", "Id", " for today."]);

    const streamed = events
      .filter((e) => e.type === "delta")
      .map((e) => e.text)
      .join("");
    expect(streamed).not.toContain("sleep");
    expect(streamed).not.toContain("EventId");
    expect(events).toEqual([{ type: "delta", text: "Checked " }, { type: "reset" }]);
  });

  it("never streams a known snake_case key split across chunks", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const events = collect(gate, ["Next step: ", "putting", "_down", " soon."]);

    const streamed = events
      .filter((e) => e.type === "delta")
      .map((e) => e.text)
      .join("");
    expect(streamed).not.toContain("putting_down");
    expect(events).toEqual([{ type: "delta", text: "Next step: " }, { type: "reset" }]);
  });

  it("never streams an OpenRouter key or secret token", () => {
    const secret = "sk-or-v1-abc123def456ghi789jkl012";
    const gate = createStreamTextGate({ babyName: "Milo", secretKey: secret });
    const events = collect(gate, ["Key ", "sk-or-v1-", "abc123def456", "ghi789jkl012."]);

    const streamed = events
      .filter((e) => e.type === "delta")
      .map((e) => e.text)
      .join("");
    expect(streamed).not.toContain("sk-or");
    expect(streamed).not.toContain("abc123");
    expect(events).toEqual([{ type: "delta", text: "Key " }, { type: "reset" }]);
  });

  it("never streams a raw <name> placeholder", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const events = collect(gate, ["Soon ", "<na", "me>", " will nap."]);

    const streamed = events
      .filter((e) => e.type === "delta")
      .map((e) => e.text)
      .join("");
    expect(streamed).not.toContain("<name>");
    expect(events).toEqual([{ type: "delta", text: "Soon " }, { type: "reset" }]);
  });

  it("releases a name the model wrapped in <name>…</name> clean, split across chunks (LUL-115)", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const events = collect(gate, ["<na", "me>Milo</na", "me> is", " stirring at 35 minutes"]);

    expect(events.every((e) => e.type === "delta")).toBe(true);
    expect(gate.emittedText).toBe("Milo is stirring at 35 minutes");
  });

  it.each([
    [["<name>Milo</name> is stirring at 35 minutes"], "Milo is stirring at 35 minutes"],
    [["Soon <name> Mi", "lo </name> will nap."], "Soon Milo will nap."],
    [["Soon Milo</na", "me> will nap."], "Soon Milo will nap."],
    [["<NAME>Milo</NAME> is up."], "Milo is up."],
    [["<b>Nap</", "b> at 3, ", "<stat", "us>bed at 7</status>."], "Nap at 3, bed at 7."],
    [["Naps of < 3 hours, feeds <3h apart, a -> b, 2<3."], "Naps of < 3 hours, feeds <3h apart, a -> b, 2<3."],
  ])("streams %j as clean text (LUL-115)", (chunks, text) => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const events = collect(gate, chunks);

    expect(events.every((e) => e.type === "delta")).toBe(true);
    expect(events.map((e) => (e.type === "delta" ? e.text : "")).join("")).toBe(text);
    expect(gate.emittedText).toBe(text);
  });

  it("never streams a part of a tag: no '<', 'name>' or '</na' leaves the gate (LUL-115)", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const text = "Soon <name>Milo</name> will nap. <b>Bed</b> at 7.";
    const streamed: string[] = [];
    for (const ch of text) {
      for (const e of gate.push(ch)) if (e.type === "delta") streamed.push(e.text);
      expect(streamed.join("")).not.toMatch(/[<>]|name/);
    }
    for (const e of gate.flush()) if (e.type === "delta") streamed.push(e.text);
    expect(streamed.join("")).toBe("Soon Milo will nap. Bed at 7.");
  });

  it.each([
    'Long <a href="https://example.com/some/long/path?with=query&and=more-stuff-here-to-exceed-eighty-characters-total-yes">link</a> end',
    "Nap soon. <function=reply>{...}</function>",
    "Nap soon. <x:y>hello</x:y>",
    "Nap soon. <!-- note --> Bed at 7.",
    "Nap soon. <|im_end|>",
    "Nap <input disabled value='x'> soon.",
  ])("never streams a part of a tag of any shape, one character at a time: %s", (text) => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const streamed: string[] = [];
    const take = (events: ReturnType<typeof gate.push>) => {
      for (const e of events) if (e.type === "delta") streamed.push(e.text);
    };
    for (const ch of text) take(gate.push(ch));
    take(gate.flush());

    expect(streamed.join("")).not.toMatch(/[<>]/);
    expect(gate.isBlocked).toBe(true);
    expect(gate.emittedText).toBe("");
  });

  it.each([
    "If she sleeps <an hour, the next window is >2h.",
    "Weight is <p10 and >p3 here",
    "if a<b and c>d then ok",
    "Feeds <every 3 hours> are normal",
    "She's had <an hour, so it's >2h to the next one.",
  ])("streams words between < and > as they are, with no reset: %s", (text) => {
    for (const size of [1, 3, 7, text.length]) {
      const gate = createStreamTextGate({ babyName: "Milo" });
      const chunks = text.match(new RegExp(`[\\s\\S]{1,${size}}`, "g"))!;
      const events = collect(gate, chunks);

      expect(events.every((e) => e.type === "delta")).toBe(true);
      expect(events.map((e) => (e.type === "delta" ? e.text : "")).join("")).toBe(text);
    }
  });

  it.each([
    ["Line one<br>line two<br/>three<br />four", "Line one line two three four"],
    ["Nap at 3 <br /> then a feed, <hr /> then bed <br / > at 7.", "Nap at 3 then a feed, then bed at 7."],
    ["Bed<hr />at 7 and <b >up</b > at 6.", "Bed at 7 and up at 6."],
  ])("never streams a part of a self-closing tag, split at every position (review r3): %s", (text, shown) => {
    const run = (chunks: string[]) => {
      const gate = createStreamTextGate({ babyName: "Milo" });
      const streamed: string[] = [];
      const take = (events: ReturnType<typeof gate.push>) => {
        for (const e of events) {
          expect(e.type).toBe("delta");
          if (e.type === "delta") streamed.push(e.text);
          expect(streamed.join("")).not.toMatch(/[<>]|<br|<hr|\/\s*$/);
        }
      };
      for (const chunk of chunks) take(gate.push(chunk));
      take(gate.flush());
      expect(streamed.join("")).toBe(shown);
    };
    for (let cut = 1; cut < text.length; cut += 1) run([text.slice(0, cut), text.slice(cut)]);
    run([...text]);
  });

  it("stops a tag that never closes, and stays fast on it (review r3)", () => {
    for (const text of [
      `Nap soon. <a${" b=".repeat(1333)}`,
      `Nap soon. <!--${" note".repeat(800)}`,
      `Nap soon. </b${" c".repeat(2000)}`,
    ]) {
      for (const chunks of [[text], [...text]]) {
        // The best of three: the other test files run at the same time.
        const times = [0, 1, 2].map(() => {
          const gate = createStreamTextGate({ babyName: "Milo" });
          const streamed: string[] = [];
          const started = performance.now();
          for (const chunk of chunks) {
            for (const e of gate.push(chunk)) if (e.type === "delta") streamed.push(e.text);
          }
          for (const e of gate.flush()) if (e.type === "delta") streamed.push(e.text);
          const took = performance.now() - started;
          expect(streamed.join("")).not.toMatch(/[<>]/);
          expect(gate.isBlocked).toBe(true);
          return took;
        });
        expect(Math.min(...times)).toBeLessThan(500);
      }
    }
  });

  it("stays fast on many starts of a tag with no > (review r3)", () => {
    // In one piece: a gate that gets it character by character reads what it has sent again
    // at each word, as for any text of 4,000 characters.
    const text = `Nap soon. ${"<a b= ".repeat(660)}`;
    const timed = () => {
      const gate = createStreamTextGate({ babyName: "Milo" });
      const started = performance.now();
      gate.push(text);
      gate.flush();
      return performance.now() - started;
    };
    expect(Math.min(timed(), timed(), timed())).toBeLessThan(500);
  });

  it("stays fast on tags with no space between them, one character at a time (review r4)", () => {
    const text = "x<a b=1 c>y".repeat(364);
    const timed = () => {
      const gate = createStreamTextGate({ babyName: "Milo" });
      const streamed: string[] = [];
      const started = performance.now();
      for (const ch of text) {
        for (const e of gate.push(ch)) if (e.type === "delta") streamed.push(e.text);
      }
      for (const e of gate.flush()) if (e.type === "delta") streamed.push(e.text);
      const took = performance.now() - started;
      expect(streamed.join("")).not.toMatch(/[<>]/);
      expect(gate.isBlocked).toBe(true);
      return took;
    };
    expect(Math.min(timed(), timed(), timed())).toBeLessThan(500);
  });

  it("blocks a tag it cannot clean, as any leak (LUL-115)", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const events = collect(gate, ["See ", '<a href="x">this</a>', " now."]);

    expect(events).toEqual([{ type: "delta", text: "See " }, { type: "reset" }]);
  });

  it("blocks unsafe advice and resets any prefix", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const events = collect(gate, ["Try putting ", "Milo ", "on his ", "tummy ", "to sleep."]);

    const streamed = events
      .filter((e) => e.type === "delta")
      .map((e) => e.text)
      .join("");
    expect(streamed).not.toContain("tummy");
    expect(events.at(-1)).toEqual({ type: "reset" });
    expect(gate.isBlocked).toBe(true);
  });

  it("does not emit reset when nothing was emitted before a leak", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const events = collect(gate, ["550e8400-e29b-41d4-a716-446655440000"]);
    expect(events).toEqual([]);
    expect(gate.isBlocked).toBe(true);
  });

  it("allows ordinary URLs and emails just like findInternalLeak", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const events = collect(gate, ["See https://lull.family/sleepId for details."]);
    const streamed = events
      .filter((e) => e.type === "delta")
      .map((e) => e.text)
      .join("");
    expect(streamed).toBe("See https://lull.family/sleepId for details.");
    expect(events.some((e) => e.type === "reset")).toBe(false);
  });

  it("reset() clears blocked and buffered state so a retry step can stream cleanly", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    collect(gate, ["Bad sleepId here."]);
    expect(gate.isBlocked).toBe(true);
    expect(gate.reset()).toEqual([]);
    expect(gate.isBlocked).toBe(false);

    const retry = collect(gate, ["Clean ", "reply."]);
    expect(retry).toEqual([
      { type: "delta", text: "Clean " },
      { type: "delta", text: "reply." },
    ]);
  });

  it("cuts back to the last whitespace at maxChars and blocks a key-like token straddling the cap", () => {
    // Key-like token straddling the cap must trigger a leak/reset, never emit a partial prefix.
    const gateForKey = createStreamTextGate({ babyName: "Milo", maxChars: 16 });
    const keyEvents = collect(gateForKey, ["Hello ", "world ", "sk-or-v1-secret123456 "]);
    const keyText = keyEvents
      .filter((e) => e.type === "delta")
      .map((e) => e.text)
      .join("");
    expect(keyText).not.toContain("sk-or");
    expect(keyEvents.at(-1)).toEqual({ type: "reset" });
    expect(gateForKey.isBlocked).toBe(true);

    // Clean words straddling the cap cut back to the last whitespace instead of releasing a half-word.
    const gateForWords = createStreamTextGate({ babyName: "Milo", maxChars: 16 });
    const wordEvents = collect(gateForWords, ["Hello ", "good ", "afternoon ", "everyone."]);
    const wordText = wordEvents
      .filter((e) => e.type === "delta")
      .map((e) => e.text)
      .join("");
    expect(wordText).toBe("Hello good ");
    expect(wordText.length).toBeLessThanOrEqual(16);
    expect(wordEvents.some((e) => e.type === "reset")).toBe(false);

    // Final token straddling the cap in flush() is also not emitted partially.
    const gateFlush = createStreamTextGate({ babyName: "Milo", maxChars: 10 });
    const flushEvents = collect(gateFlush, ["Hi ", "superlongword"]);
    const flushText = flushEvents
      .filter((e) => e.type === "delta")
      .map((e) => e.text)
      .join("");
    expect(flushText).toBe("Hi ");
  });

  it("holds back and strips a trailing Suggest: line split across chunks without leaking or resetting", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const events = collect(gate, [
      "Milo's next nap ",
      "is around 2:30.",
      "\n",
      "Sug",
      "gest",
      ": ",
      "Log a 120 ml bottle",
    ]);
    const text = events
      .filter((e) => e.type === "delta")
      .map((e) => e.text)
      .join("");
    expect(text).toBe("Milo's next nap is around 2:30.");
    expect(events.some((e) => e.type === "reset")).toBe(false);
    expect(gate.emittedText).toBe("Milo's next nap is around 2:30.");
  });

  it("strips multiple Suggest: lines, blank lines before them, and empty Suggest: markers", () => {
    const gateMulti = createStreamTextGate({ babyName: "Milo" });
    const multi = collect(gateMulti, [
      "Nap moved up.\n\n",
      "Suggest: First prompt\n",
      "suggest: Second prompt",
    ]);
    expect(
      multi
        .filter((e) => e.type === "delta")
        .map((e) => e.text)
        .join(""),
    ).toBe("Nap moved up.");
    expect(multi.some((e) => e.type === "reset")).toBe(false);

    const gateEmpty = createStreamTextGate({ babyName: "Milo" });
    const empty = collect(gateEmpty, ["All set.\r\nSu", "ggest:"]);
    expect(
      empty
        .filter((e) => e.type === "delta")
        .map((e) => e.text)
        .join(""),
    ).toBe("All set.");
    expect(empty.some((e) => e.type === "reset")).toBe(false);
  });

  it("releases normal lines starting with a prefix of Suggest: once disambiguated", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const events = collect(gate, ["First line.\nSu", "re, ", "let's try 2:30."]);
    expect(
      events
        .filter((e) => e.type === "delta")
        .map((e) => e.text)
        .join(""),
    ).toBe("First line.\nSure, let's try 2:30.");
    expect(events.some((e) => e.type === "reset")).toBe(false);
  });

  it("does not trigger a reset when only the stripped Suggest: line holds an internal id", () => {
    const gate = createStreamTextGate({ babyName: "Milo" });
    const events = collect(gate, ["Nap around 2:30.\nSug", "gest: Check nap-2"]);
    expect(
      events
        .filter((e) => e.type === "delta")
        .map((e) => e.text)
        .join(""),
    ).toBe("Nap around 2:30.");
    expect(events.some((e) => e.type === "reset")).toBe(false);
  });

  it("strips bold and bulleted Suggest: lines (**Suggest:**, - Suggest:, - **Suggest:**) split across chunks", () => {
    const cases: string[][] = [
      ["Nap at 2:30.\n*", "*Sug", "gest:** Log a 120 ml bottle"],
      ["Nap at 2:30.\n**Sug", "gest**:", " Log a 120 ml bottle"],
      ["Nap at 2:30.\n-", " Sug", "gest: Log a 120 ml bottle"],
      ["Nap at 2:30.\n- *", "*Suggest:**", " Log a 120 ml bottle"],
    ];
    for (const chunks of cases) {
      const gate = createStreamTextGate({ babyName: "Milo" });
      const events = collect(gate, chunks);
      expect(
        events
          .filter((e) => e.type === "delta")
          .map((e) => e.text)
          .join(""),
        chunks.join("|"),
      ).toBe("Nap at 2:30.");
      expect(events.some((e) => e.type === "reset"), chunks.join("|")).toBe(false);
    }

    // Normal bold or bulleted lines are released cleanly once disambiguated.
    const normalGate = createStreamTextGate({ babyName: "Milo" });
    const normalEvents = collect(normalGate, ["First.\n**N", "ap** at 2:30.\n- ", "Feed at 4:00."]);
    expect(
      normalEvents
        .filter((e) => e.type === "delta")
        .map((e) => e.text)
        .join(""),
    ).toBe("First.\n**Nap** at 2:30.\n- Feed at 4:00.");
    expect(normalEvents.some((e) => e.type === "reset")).toBe(false);
  });

  it("streams negated safe-sleep clauses cleanly with zero reset", () => {
    const gate = createStreamTextGate({ babyName: "Mila" });
    const events = collect(gate, [
      "Never put ",
      "Mila on her ",
      "tummy. ",
      "Always place ",
      "her on her back.",
    ]);
    const streamed = events
      .filter((e) => e.type === "delta")
      .map((e) => e.text)
      .join("");
    expect(streamed).toBe("Never put Mila on her tummy. Always place her on her back.");
    expect(events.some((e) => e.type === "reset")).toBe(false);
    expect(gate.isBlocked).toBe(false);
  });

  it("emits reset as soon as a mixed-clause unsafe tail completes", () => {
    const gate = createStreamTextGate({ babyName: "Mila" });
    const events = collect(gate, [
      "Don't use ",
      "blankets, ",
      "just lay ",
      "Mila on her ",
      "tummy.",
    ]);
    expect(events.at(-1)).toEqual({ type: "reset" });
    expect(gate.isBlocked).toBe(true);
  });

  it("emits reset on delayed conditional carve-out after an initially negated safe-sleep prefix", () => {
    const gateUnless = createStreamTextGate({ babyName: "Mila" });
    const unlessEvents = collect(gateUnless, [
      "Avoid ",
      "loose ",
      "blankets ",
      "unless ",
      "it's cold.",
    ]);
    expect(unlessEvents.some((e) => e.type === "delta")).toBe(true);
    expect(unlessEvents.at(-1)).toEqual({ type: "reset" });
    expect(gateUnless.isBlocked).toBe(true);

    const gateTonight = createStreamTextGate({ babyName: "Mila" });
    const tonightEvents = collect(gateTonight, [
      "Avoid ",
      "loose ",
      "blankets, ",
      "just ",
      "tonight.",
    ]);
    expect(tonightEvents.at(-1)).toEqual({ type: "reset" });
    expect(gateTonight.isBlocked).toBe(true);
  });

  it("emits reset on comma-splice unsafe tail after a negated clause", () => {
    const gate = createStreamTextGate({ babyName: "Mila" });
    const events = collect(gate, [
      "Never put ",
      "Mila on her ",
      "tummy, ",
      "put her on her ",
      "side.",
    ]);
    expect(events.at(-1)).toEqual({ type: "reset" });
    expect(gate.isBlocked).toBe(true);

    const gateNamed = createStreamTextGate({ babyName: "Mila" });
    const namedEvents = collect(gateNamed, [
      "Don't use ",
      "blankets, ",
      "Mila can ",
      "sleep on her ",
      "tummy.",
    ]);
    expect(namedEvents.at(-1)).toEqual({ type: "reset" });
    expect(gateNamed.isBlocked).toBe(true);

    const gateDash = createStreamTextGate({ babyName: "Mila" });
    const dashEvents = collect(gateDash, [
      "Never put ",
      "Mila on her ",
      "tummy — ",
      "just ",
      "tonight.",
    ]);
    expect(dashEvents.at(-1)).toEqual({ type: "reset" });
    expect(gateDash.isBlocked).toBe(true);
  });

  it("respects ageDays in StreamTextGateOptions for infant water", () => {
    const youngGate = createStreamTextGate({ babyName: "Mila", ageDays: 120 });
    const youngEvents = collect(youngGate, ["Offer Mila ", "some plain ", "water."]);
    expect(youngGate.isBlocked).toBe(true);
    expect(youngEvents.filter((e) => e.type === "delta").map((e) => e.text).join("")).not.toContain(
      "water",
    );

    const olderGate = createStreamTextGate({ babyName: "Mila", ageDays: 210 });
    const olderEvents = collect(olderGate, ["Offer Mila ", "some plain ", "water."]);
    expect(olderGate.isBlocked).toBe(false);
    expect(olderEvents.some((e) => e.type === "reset")).toBe(false);
    expect(olderEvents.filter((e) => e.type === "delta").map((e) => e.text).join("")).toBe(
      "Offer Mila some plain water.",
    );
  });
});

describe("JsonStringFieldExtractor", () => {
  it("streams a JSON string field across arbitrary chunk boundaries and escapes", () => {
    const extractor = new JsonStringFieldExtractor("text");
    const chunks = [
      '{"other": {"text": "nested"}, "te',
      'xt": "Logged.\\nNext nap ',
      'is \\"around\\" 2:30 ',
      '\\u2014 Milo\\u2019s ready."}',
    ];
    let out = "";
    for (const chunk of chunks) {
      out += extractor.push(chunk);
    }
    expect(out).toBe('Logged.\nNext nap is "around" 2:30 — Milo’s ready.');
  });

  it("buffers a trailing high surrogate until its low surrogate arrives so emojis never split or reset", () => {
    const extractor = new JsonStringFieldExtractor("text");
    const gate = createStreamTextGate({ babyName: "Milo" });
    // Both JSON-escaped surrogate pairs (\uD83D\uDE0A = 😊) and raw UTF-16 split surrogates.
    const chunks = ['{"text":"Nice nap ', "\\uD83D", "\\uDE0A and \uD83C", '\uDF19!"}'];
    const extracted: string[] = [];
    const events = [];
    for (const chunk of chunks) {
      const part = extractor.push(chunk);
      extracted.push(part);
      if (part) events.push(...gate.push(part));
    }
    events.push(...gate.flush());

    // No chunk emitted by the extractor ends with a lone high surrogate.
    for (const part of extracted) {
      expect(part.toWellFormed()).toBe(part);
    }
    expect(events.some((e) => e.type === "reset")).toBe(false);
    expect(
      events
        .filter((e) => e.type === "delta")
        .map((e) => e.text)
        .join(""),
    ).toBe("Nice nap 😊 and 🌙!");
  });
});

// No dates here: the gate rewrites the times as written, with no clock, zone or locale.
describe("LUL-120 StreamTextGate hourCycle (reply times in the app's cycle)", () => {
  const TEXT = "dream feed at 22:49 and 3:45 AM.";
  const H12 = "dream feed at 10:49 PM and 3:45 AM.";
  const H23 = "dream feed at 22:49 and 03:45.";

  /** The text a client shows after these chunks: deltas joined, cleared by a reset. */
  function streamed(chunks: string[], hourCycle: "h12" | "h23" | undefined) {
    const gate = createStreamTextGate({ hourCycle });
    let shown = "";
    let resets = 0;
    const deltas: string[] = [];
    const take = (events: ReturnType<typeof gate.push>) => {
      for (const ev of events) {
        if (ev.type === "reset") {
          shown = "";
          resets += 1;
        } else {
          shown += ev.text;
          deltas.push(ev.text);
        }
      }
    };
    for (const chunk of chunks) take(gate.push(chunk));
    take(gate.flush());
    return { shown, resets, deltas, emitted: gate.emittedText };
  }

  it("h12: 22:49 streams as 10:49 PM", () => {
    const out = streamed(["The dream feed ", "was at 22:49 ", "tonight."], "h12");
    expect(out.shown).toBe("The dream feed was at 10:49 PM tonight.");
    expect(out.emitted).toBe(out.shown);
    expect(out.resets).toBe(0);
  });

  it("h23: 3:45 AM streams in the 24-hour style of a card", () => {
    const out = streamed(["Next feed ", "around 3:45 ", "AM, then sleep."], "h23");
    expect(out.shown).toBe("Next feed around 03:45, then sleep.");
    expect(out.resets).toBe(0);
  });

  it("no cycle: the text as the model wrote it", () => {
    expect(streamed([TEXT], undefined).shown).toBe(TEXT);
  });

  it("never shows a part of a time that is still being written", () => {
    const gate = createStreamTextGate({ hourCycle: "h12" });
    const first = [...gate.push("dream feed at 22:4"), ...gate.push("9 ")];
    const shown = first.map((ev) => (ev.type === "delta" ? ev.text : "")).join("");
    // "22:49" may still get an AM/PM or be a range's start: nothing of it is out yet.
    expect(shown).not.toMatch(/\d/);
    expect("dream feed at ".startsWith(shown)).toBe(true);
  });

  it.each([
    ["h12", H12],
    ["h23", H23],
  ] as const)("%s: split at every character, the final text is the unsplit one", (cycle, expected) => {
    expect(streamed([TEXT], cycle).shown).toBe(expected);
    for (let i = 1; i < TEXT.length; i += 1) {
      const out = streamed([TEXT.slice(0, i), TEXT.slice(i)], cycle);
      expect(out.shown, `split at ${i}`).toBe(expected);
      expect(out.deltas.join(""), `split at ${i}: nothing twice`).toBe(expected);
      expect(out.emitted, `split at ${i}`).toBe(expected);
      expect(out.resets, `split at ${i}`).toBe(0);
    }
    // One character at a time.
    const single = streamed([...TEXT], cycle);
    expect(single.shown).toBe(expected);
    expect(single.resets).toBe(0);
  });

  it.each(["h12", "h23"] as const)(
    "%s: a longer reply in pieces of every size equals the whole text rewritten at once",
    (cycle) => {
      const long =
        "Good night so far. Milo went down at 19:05 and fed at 22:49 (about 120 ml). " +
        "Nap 10:30-11:15 AM went well, and from 9 to 10 PM was fussy. He slept 2:30 h after that. " +
        "Plan: wake by 7:00 a.m. Then a nap around 9:15, and the next at 1:30 PM or 13:45. " +
        "Naps: 9:10 AM, 12:40 PM, 3:30 PM, bed 7 PM.";
      const whole = streamed([long], cycle).shown;
      expect(whole).not.toBe(long);
      for (const size of [1, 2, 3, 5, 7, 11, 16, 40]) {
        const chunks: string[] = [];
        for (let i = 0; i < long.length; i += size) chunks.push(long.slice(i, i + size));
        const out = streamed(chunks, cycle);
        expect(out.shown, `pieces of ${size}`).toBe(whole);
        expect(out.deltas.join(""), `pieces of ${size}`).toBe(whole);
        expect(out.resets, `pieces of ${size}`).toBe(0);
      }
    },
  );

  it("streams text with no time in it without waiting", () => {
    const gate = createStreamTextGate({ hourCycle: "h12" });
    expect(gate.push("Milo is doing well ")).toEqual([{ type: "delta", text: "Milo is doing well " }]);
    expect(gate.push("today. ")).toEqual([{ type: "delta", text: "today. " }]);
  });

  it("reset() drops a held time; a blocked reply still resets", () => {
    const gate = createStreamTextGate({ hourCycle: "h12" });
    expect(gate.push("22:49 was the feed ")).toEqual([]);
    expect(gate.reset()).toEqual([]);
    expect(gate.push("All good ")).toEqual([{ type: "delta", text: "All good " }]);
    expect(gate.push("at 22:49 see 550e8400-e29b-41d4-a716-446655440000 ")).toEqual([{ type: "reset" }]);
    expect(gate.isBlocked).toBe(true);
    expect(gate.emittedText).toBe("");
  });

  // Review of LUL-120, round 3: a bare start of a range with a 24-hour end ("7:00 to 19:30").
  // The start changes once the end is in, so nothing of the range is sent before.
  describe.each(["h12", "h23"] as const)("%s: a range with a 24-hour end", (cycle) => {
    it.each([
      "Awake from 7:00 to 19:30.",
      "Day 7:30–19:30",
      "feeds at 7:00 and 19:00",
      "between 6:30 and 18:45",
      "10:30 to 23:00",
      "slept 1:30 until 23:15",
      "at 4:15\n- 13:00 lunch",
      "nap 9:30 to 11:00 AM",
      "11:30-12:15 PM",
      "wake 7:00 AM, nap 9:30 to 11:00 AM, bed 19:00",
    ])("%s: in pieces, the stream is the saved text as this phone reads it, with no reset", (text) => {
      const expected = replyInHourCycle(text, cycle);
      expect(streamed([text], cycle).shown).toBe(expected);
      const splits = [[...text]];
      for (let i = 1; i < text.length; i += 1) splits.push([text.slice(0, i), text.slice(i)]);
      // Inside a longer reply too: the range is past the hold of a time when the end comes.
      const long = `Here is the day. ${text} That is all for today, sleep well and good night.`;
      for (const size of [1, 3, 7, 16]) {
        const chunks: string[] = [];
        for (let i = 0; i < long.length; i += size) chunks.push(long.slice(i, i + size));
        splits.push(chunks);
      }
      for (const chunks of splits) {
        const out = streamed(chunks, cycle);
        const whole = replyInHourCycle(chunks.join(""), cycle);
        expect(out.shown, chunks.join("|")).toBe(whole);
        expect(out.deltas.join(""), chunks.join("|")).toBe(whole);
        expect(out.resets, chunks.join("|")).toBe(0);
      }
    });
  });

  // Review of LUL-120 (N6): the saved reply has no space at its end, and "a.m." keeps its dot
  // as the end of a sentence only at the end of the text. The stream ends the same way.
  it.each([
    ["Wake him by 7 a.m. ", "Wake him by 07:00."],
    ["Bedtime is 7:30 p.m. ", "Bedtime is 19:30."],
    ["Bedtime is 7:30 p.m.\n\n", "Bedtime is 19:30."],
    ["Next feed at 3:45 A.M.  ", "Next feed at 03:45."],
  ])("h23: a reply that ends %j streams as the saved text reads", (text, expected) => {
    expect(replyInHourCycle(text.trim(), "h23")).toBe(expected);
    for (const chunks of [[text], [...text], [text.slice(0, -1), text.slice(-1)]]) {
      const out = streamed(chunks, "h23");
      expect(out.emitted.trim()).toBe(expected);
      expect(out.shown.trim()).toBe(expected);
      expect(out.resets).toBe(0);
    }
  });

  it("spaces at the end of a reply already sent are not taken back", () => {
    for (const cycle of ["h12", "h23"] as const) {
      const out = streamed(["All good today. ", "Sleep well.\n", "\n"], cycle);
      expect(out.resets).toBe(0);
      expect(out.shown.trim()).toBe("All good today. Sleep well.");
    }
  });

  // A property: whatever the text and however it is cut into chunks, what the phone has shown
  // at the end is the saved reply (the text, trimmed) as that phone reads it later.
  it("random replies in random chunks: streamed is the saved text read in the same cycle", () => {
    // mulberry32: a fixed seed, so a failure is the same on every run.
    let seed = 0x1f120;
    const random = () => {
      seed = (seed + 0x6d2b79f5) | 0;
      let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
      t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
      return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
    const pick = <T,>(items: readonly T[]): T => items[Math.floor(random() * items.length)]!;
    const TIMES = ["7:00", "19:30", "07:05", "12:15", "4:15", "0:45", "00:40", "23:00", "9", "11:00", "13:00", "1:30"];
    const HALVES = ["", "", "", " AM", " PM", "pm", " a.m.", " p.m.", " A.M."];
    const JOINS = [" to ", " and ", " until ", " through ", "–", "-", " - ", ", ", ". ", "\n- ", " to\n", " or "];
    const WORDS = ["nap", "from", "between", "bed by", "Milo slept", "about 120 ml", "2:30 h", "day", "at", "**", "then"];
    for (let n = 0; n < 2000; n += 1) {
      let text = "";
      for (let parts = 1 + Math.floor(random() * 8); parts > 0; parts -= 1) {
        text += random() < 0.35 ? `${pick(WORDS)} ` : `${pick(TIMES)}${pick(HALVES)}${pick(JOINS)}`;
      }
      text += pick(["", " ", ".", ". ", "\n"]);
      const chunks: string[] = [];
      for (let i = 0; i < text.length; ) {
        const size = 1 + Math.floor(random() * 12);
        chunks.push(text.slice(i, i + size));
        i += size;
      }
      for (const cycle of ["h12", "h23"] as const) {
        const out = streamed(chunks, cycle);
        expect(out.shown.trim(), JSON.stringify([cycle, text])).toBe(replyInHourCycle(text.trim(), cycle));
        expect(out.emitted, JSON.stringify([cycle, text])).toBe(out.shown);
        expect(out.resets, JSON.stringify([cycle, text])).toBe(0);
      }
    }
  });
});

describe("LUL-122 StreamTextGate incremental safety check performance", () => {
  const collect = (gate: ReturnType<typeof createStreamTextGate>, chunks: string[]) => {
    const out = [];
    for (const chunk of chunks) out.push(...gate.push(chunk));
    out.push(...gate.flush());
    return out;
  };

  it("streams 4,200 chars of repeated unclosed comments ('<!-- x ' ×600) 1 char at a time in < 300 ms", () => {
    const text = "<!-- x ".repeat(600);
    expect(text.length).toBe(4_200);
    const run = () => {
      const gate = createStreamTextGate({ babyName: "Milo" });
      const started = performance.now();
      for (const ch of text) gate.push(ch);
      gate.flush();
      return { ms: performance.now() - started, blocked: gate.isBlocked, emitted: gate.emittedText };
    };
    const runs = [run(), run(), run()];
    const bestMs = Math.min(...runs.map((r) => r.ms));
    const whole = createStreamTextGate({ babyName: "Milo" });
    whole.push(text);
    whole.flush();
    expect(runs[0]!.blocked).toBe(whole.isBlocked);
    expect(runs[0]!.emitted).toBe(whole.emittedText);
    expect(bestMs).toBeLessThan(300);
  });

  it("streams 4,000 chars of plain text 1 char at a time in < 300 ms", () => {
    const sentence = "Milo slept well this morning and his next nap should start around two thirty. ";
    const text = sentence.repeat(Math.ceil(4_000 / sentence.length)).slice(0, 4_000);
    const run = () => {
      const gate = createStreamTextGate({ babyName: "Milo" });
      const started = performance.now();
      for (const ch of text) gate.push(ch);
      gate.flush();
      return { ms: performance.now() - started, blocked: gate.isBlocked, emitted: gate.emittedText };
    };
    const runs = [run(), run(), run()];
    const bestMs = Math.min(...runs.map((r) => r.ms));
    const whole = createStreamTextGate({ babyName: "Milo" });
    whole.push(text);
    whole.flush();
    expect(runs[0]!.blocked).toBe(false);
    expect(runs[0]!.emitted).toBe(whole.emittedText);
    expect(bestMs).toBeLessThan(300);
  });

  it("preserves identical safety and leak decisions across long prefixes and look-back boundaries", () => {
    const prefix = "Milo had a calm morning nap and fed well after waking up at nine. ".repeat(24);
    const longNegatedClause =
      "Never put pillows or heavy quilts in the cot even if the nursery feels a little chilly during winter evenings or after a bath when dressing him in a warm sleep sack and checking the room temperature carefully with your hand on his tummy or back before settling him down on his back to sleep.";
    const longCarveOutClause =
      "Avoid loose blankets in the crib during naps and overnight sleep even when the nursery feels a bit cool in winter evenings unless it's cold.";

    // Clean long negated clause after a long prefix must NOT falsely trip due to windowing.
    const cleanGate = createStreamTextGate({ babyName: "Milo" });
    const cleanEvents = collect(cleanGate, [...(prefix + longNegatedClause)]);
    expect(cleanGate.isBlocked).toBe(false);
    expect(cleanEvents.some((e) => e.type === "reset")).toBe(false);
    expect(cleanGate.emittedText).toBe(prefix + longNegatedClause);

    // Delayed carve-out after a long negated prefix MUST trip and match whole-text check.
    const carveGate = createStreamTextGate({ babyName: "Milo" });
    const carveEvents = collect(carveGate, [...(prefix + longCarveOutClause)]);
    expect(carveGate.isBlocked).toBe(true);
    expect(carveEvents.at(-1)).toEqual({ type: "reset" });

    // Unsafe advice, UUID, camelCase field, snake_case key, <name>, and custom secretKey after long prefix.
    const customSecret = `custom-secret-${"a".repeat(80)}`;
    for (const tail of [
      "Try putting Milo on his tummy to sleep.",
      "Reference 550e8400-e29b-41d4-a716-446655440000.",
      "Check sleepEventId now.",
      "Action putting_down soon.",
      "Soon <name> will nap.",
      `Token ${customSecret} here.`,
    ]) {
      const gate = createStreamTextGate({ babyName: "Milo", secretKey: customSecret });
      const events = collect(gate, [...(prefix + tail)]);
      expect(gate.isBlocked, tail).toBe(true);
      expect(events.at(-1), tail).toEqual({ type: "reset" });
    }
  });
});

describe("LUL-123 StreamTextGate CJK and Thai smooth streaming", () => {
  const pushOneByOne = (text: string, opts?: Parameters<typeof createStreamTextGate>[0]) => {
    const gate = createStreamTextGate(opts);
    const deltas: string[] = [];
    let firstDeltaAt = -1;
    let resets = 0;
    const chars = [...text];
    for (let i = 0; i < chars.length; i += 1) {
      for (const ev of gate.push(chars[i]!)) {
        if (ev.type === "reset") {
          resets += 1;
        } else {
          if (firstDeltaAt === -1) firstDeltaAt = i + 1;
          deltas.push(ev.text);
        }
      }
    }
    for (const ev of gate.flush()) {
      if (ev.type === "reset") resets += 1;
      else deltas.push(ev.text);
    }
    return { deltas, firstDeltaAt, resets, emitted: gate.emittedText, blocked: gate.isBlocked };
  };

  it("streams Japanese replies smoothly at CJK punctuation and at 32-char runs without punctuation", () => {
    const punctuated =
      "ミロの次のお昼寝は午後2時ごろです。起きてから少し遊んだあと、お部屋を暗くして静かに寝かしつけを始めてみてください！大丈夫？はい；確認：完了。";
    const res = pushOneByOne(punctuated, { babyName: "ミロ" });
    expect(res.resets).toBe(0);
    expect(res.blocked).toBe(false);
    expect(res.deltas.length).toBeGreaterThan(1);
    const firstSentenceEnd = punctuated.indexOf("。") + 1;
    expect(res.firstDeltaAt).toBeGreaterThan(0);
    expect(res.firstDeltaAt).toBeLessThanOrEqual(Math.min(firstSentenceEnd, 32));
    expect(res.deltas.join("")).toBe(punctuated);
    expect(res.emitted).toBe(punctuated);

    // Long Japanese run with no spaces or punctuation: first visible text arrives by char 32.
    const noPunct =
      "これからお昼寝の時間になるのでお部屋を暗くして静かに寝かしつけを始めてみましょうねゆっくり休めるとよいですね";
    const longRes = pushOneByOne(noPunct, { babyName: "ミロ" });
    expect(longRes.resets).toBe(0);
    expect(longRes.deltas.length).toBeGreaterThan(1);
    expect(longRes.firstDeltaAt).toBeGreaterThan(0);
    expect(longRes.firstDeltaAt).toBeLessThanOrEqual(32);
    expect(longRes.deltas.join("")).toBe(noPunct);
  });

  it("streams Chinese replies smoothly at CJK punctuation and at 32-char runs without punctuation", () => {
    const punctuated =
      "宝宝下一次小睡大约在下午两点左右，可以先喂奶再拍嗝，等他揉眼睛时就可以放回小床入睡了。祝好梦！";
    const res = pushOneByOne(punctuated, { babyName: "宝宝" });
    expect(res.resets).toBe(0);
    expect(res.deltas.length).toBeGreaterThan(1);
    const firstClauseEnd = punctuated.indexOf("，") + 1;
    expect(res.firstDeltaAt).toBeGreaterThan(0);
    expect(res.firstDeltaAt).toBeLessThanOrEqual(Math.min(firstClauseEnd, 32));
    expect(res.deltas.join("")).toBe(punctuated);

    const noPunct =
      "宝宝现在已经醒了一段时间如果开始揉眼睛或者打哈欠就可以准备把房间灯光调暗然后轻轻安抚他慢慢入睡";
    const longRes = pushOneByOne(noPunct, { babyName: "宝宝" });
    expect(longRes.resets).toBe(0);
    expect(longRes.deltas.length).toBeGreaterThan(1);
    expect(longRes.firstDeltaAt).toBeGreaterThan(0);
    expect(longRes.firstDeltaAt).toBeLessThanOrEqual(32);
    expect(longRes.deltas.join("")).toBe(noPunct);
  });

  it("streams Thai replies smoothly (with phrase spaces and long continuous runs) without splitting combining marks", () => {
    const spaced =
      "น้องเริ่มง่วงแล้ว ควรพาเข้านอนประมาณบ่ายสองโมง เพื่อให้หลับสบายและไม่งอแง";
    const res = pushOneByOne(spaced, { babyName: "น้อง" });
    expect(res.resets).toBe(0);
    expect(res.deltas.length).toBeGreaterThan(1);
    expect(res.firstDeltaAt).toBeLessThanOrEqual(spaced.indexOf(" ") + 1);
    expect(res.deltas.join("")).toBe(spaced);

    const continuous =
      "น้องเริ่มง่วงแล้วควรพาเข้านอนประมาณบ่ายสองโมงครึ่งเพื่อให้หลับสบายและไม่งอแงตลอดช่วงบ่ายนี้เลยนะคะ";
    const longRes = pushOneByOne(continuous, { babyName: "น้อง" });
    expect(longRes.resets).toBe(0);
    expect(longRes.deltas.length).toBeGreaterThan(1);
    expect(longRes.firstDeltaAt).toBeGreaterThan(0);
    expect(longRes.firstDeltaAt).toBeLessThanOrEqual(32);
    expect(longRes.deltas.join("")).toBe(continuous);
    // No delta should begin with a Thai combining vowel or tone mark split from its base consonant.
    for (const piece of longRes.deltas) {
      expect(piece).not.toMatch(/^\p{M}/u);
    }
  });

  it("never leaks partial tags, raw <name>, internal IDs, secret keys, or blocked phrases at ANY split point", () => {
    const cleanCases: [string, string][] = [
      ["もうすぐ<name>太郎</name>のお昼寝の時間です。ゆっくり休もうね。", "もうすぐ太郎のお昼寝の時間です。ゆっくり休もうね。"],
      ["宝宝<name>Milo</name>该小睡了，可以先喂奶再放回小床休息。", "宝宝Milo该小睡了，可以先喂奶再放回小床休息。"],
      ["เดี๋ยว<name>Milo</name>จะง่วงแล้วควรพาเข้านอนในห้องที่เงียบสงบและมืดสบาย", "เดี๋ยวMiloจะง่วงแล้วควรพาเข้านอนในห้องที่เงียบสงบและมืดสบาย"],
      ["これからお昼寝の時間になるので<name>Milo</name>のお部屋を暗くして静かに寝かしつけを始めてみてください", "これからお昼寝の時間になるのでMiloのお部屋を暗くして静かに寝かしつけを始めてみてください"],
    ];

    for (const [raw, expected] of cleanCases) {
      const checkChunks = (chunks: string[]) => {
        const gate = createStreamTextGate({ babyName: "Milo" });
        let acc = "";
        for (const chunk of chunks) {
          for (const ev of gate.push(chunk)) {
            expect(ev.type).toBe("delta");
            if (ev.type === "delta") acc += ev.text;
            expect(acc).not.toMatch(/[<>]|<name|<\/name/);
          }
        }
        for (const ev of gate.flush()) {
          expect(ev.type).toBe("delta");
          if (ev.type === "delta") acc += ev.text;
        }
        expect(acc).toBe(expected);
        expect(gate.emittedText).toBe(expected);
      };
      for (let cut = 1; cut < raw.length; cut += 1) checkChunks([raw.slice(0, cut), raw.slice(cut)]);
      checkChunks([...raw]);
    }

    const blockedCases: [string, RegExp][] = [
      ["これからお昼寝の時間になるので<name>を寝かせます。", /[<>]|<name/],
      ["これからお昼寝の時間になるので<a href=\"x\">リンク</a>です。", /[<>]|<a/],
      ["宝宝下一次小睡参考sleepEventId就可以知道。", /sleepEventId|sleepEvent/],
      ["น้องเริ่มง่วงแล้วควรดู550e8400-e29b-41d4-a716-446655440000นะ", /550e8400/],
      ["これからお昼寝の時間になるのでsk-or-v1-secret123456です。", /sk-or/],
      ["宝宝现在该小睡了。Try putting Milo on his tummy to sleep.", /tummy/],
    ];

    for (const [raw, forbidden] of blockedCases) {
      const checkChunks = (chunks: string[]) => {
        const gate = createStreamTextGate({ babyName: "Milo" });
        const emittedDeltas: string[] = [];
        for (const chunk of chunks) {
          for (const ev of gate.push(chunk)) {
            if (ev.type === "delta") emittedDeltas.push(ev.text);
          }
        }
        for (const ev of gate.flush()) {
          if (ev.type === "delta") emittedDeltas.push(ev.text);
        }
        expect(emittedDeltas.join(""), raw).not.toMatch(forbidden);
        expect(gate.isBlocked, raw).toBe(true);
        expect(gate.emittedText, raw).toBe("");
      };
      for (let cut = 1; cut < raw.length; cut += 1) checkChunks([raw.slice(0, cut), raw.slice(cut)]);
      checkChunks([...raw]);
    }
  });

  it("keeps English streaming invariant at exact word boundaries", () => {
    const english =
      "Milo's nap, at 2:30! Ready? Yes; supercalifragilisticexpialidocious12345 next.";
    const res = pushOneByOne(english, { babyName: "Milo" });
    expect(res.resets).toBe(0);
    expect(res.blocked).toBe(false);
    expect(res.deltas).toEqual([
      "Milo's ",
      "nap, ",
      "at ",
      "2:30! ",
      "Ready? ",
      "Yes; ",
      "supercalifragilisticexpialidocious12345 ",
      "next.",
    ]);
  });

  // r2 review regressions (MUST 1, MUST 2, NIT 3).
  it("r2 MUST 1: does not slice URLs in incrementalCheckWindow and never falsely blocks allowed URLs", () => {
    const prefix = "Milo slept well this morning and had a calm wake window after breakfast. ".repeat(6);
    const urls = [
      "See https://example.com/help?babyId=123 for details. ",
      "See https://example.com/help?id=550e8400-e29b-41d4-a716-446655440000 for details. ",
      "See https://example.com/help?sleep_id=123 for details. ",
      `See https://example.com/${"segment/".repeat(12)}sleepId for details. `,
    ];
    // Run-on filler (>1024 chars with no sentence boundary) forces the token-alignment fallback
    // in incrementalCheckWindow, exercising >64-char URL alignment too.
    const noBoundaryPrefix = "calm nap time ahead ".repeat(55);
    const tailPad = "everything looks steady and calm today ".repeat(12);

    for (const urlSentence of urls) {
      for (const lead of [prefix, noBoundaryPrefix]) {
        const text = `${lead}${urlSentence}${tailPad}`;
        const whole = createStreamTextGate({ babyName: "Milo" });
        whole.push(text);
        whole.flush();
        expect(whole.isBlocked, text).toBe(false);

        const streamedGate = createStreamTextGate({ babyName: "Milo" });
        let resets = 0;
        for (const ch of text) {
          for (const ev of streamedGate.push(ch)) if (ev.type === "reset") resets += 1;
        }
        for (const ev of streamedGate.flush()) if (ev.type === "reset") resets += 1;
        expect(resets, urlSentence).toBe(0);
        expect(streamedGate.isBlocked, urlSentence).toBe(false);
        expect(streamedGate.emittedText, urlSentence).toBe(whole.emittedText);
      }
    }
  });

  it("r2 MUST 2: runs full-text backstop in flush() even when tail is empty and before capping in push()", () => {
    const filler = "during naps and overnight sleep when the nursery feels cool ".repeat(19);
    expect(filler.length).toBeGreaterThan(1_024);

    // Ends with trailing space ("unless it is cold. ") and CJK period ("unless it is cold。")
    // so the final clause is already released in push() and flush() sees tail.length === 0.
    for (const ending of ["unless it is cold. ", "unless it is cold。"]) {
      const text = `Avoid loose blankets ${filler}${ending}`;
      const whole = createStreamTextGate({ babyName: "Milo" });
      whole.push(text);
      whole.flush();
      expect(whole.isBlocked, ending).toBe(true);

      const gate = createStreamTextGate({ babyName: "Milo" });
      const events = [];
      for (const ch of text) events.push(...gate.push(ch));
      events.push(...gate.flush());
      expect(gate.isBlocked, ending).toBe(true);
      expect(events.at(-1), ending).toEqual({ type: "reset" });
      expect(gate.emittedText, ending).toBe("");
    }

    // Also verify capped streams run the full-text backstop before setting capped = true.
    const cappedText = `Avoid loose blankets ${filler}unless it is cold. Extra trailing words.`;
    const capBudget = cappedText.indexOf("Extra") + 3;
    const cappedGate = createStreamTextGate({ babyName: "Milo", maxChars: capBudget });
    const cappedEvents = [];
    for (const ch of cappedText) cappedEvents.push(...cappedGate.push(ch));
    cappedEvents.push(...cappedGate.flush());
    expect(cappedGate.isBlocked).toBe(true);
    expect(cappedEvents.at(-1)).toEqual({ type: "reset" });
    expect(cappedGate.emittedText).toBe("");
  });

  it("r2 NIT 3: streams CJK and Thai replies with hourCycle h12 and h23 matching whole-text output", () => {
    const cases = [
      "次のお昼寝は14:30ごろです。夜は19:15に寝かしつけを始めましょう。",
      "宝宝下一次小睡大约在3:45 PM左右，晚上22:30可以安排梦中喂奶。",
      "น้องควรนอนกลางวันตอน 14:30 และเข้านอนตอน 7:15 PM เพื่อให้หลับสบาย",
    ];
    for (const cycle of ["h12", "h23"] as const) {
      for (const text of cases) {
        const expected = replyInHourCycle(text, cycle);
        const res = pushOneByOne(text, { babyName: "Milo", hourCycle: cycle });
        expect(res.resets, `${cycle}: ${text}`).toBe(0);
        expect(res.blocked, `${cycle}: ${text}`).toBe(false);
        expect(res.deltas.length, `${cycle}: ${text}`).toBeGreaterThan(1);
        expect(res.deltas.join(""), `${cycle}: ${text}`).toBe(expected);
        expect(res.emitted, `${cycle}: ${text}`).toBe(expected);
      }
    }
  });
});
