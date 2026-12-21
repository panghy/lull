/** LUL-115: markup the model writes ("<name>Milo</name>", "<b>Nap</b>") never reaches the parent. */
import { describe, expect, it } from "vitest";

import {
  cleanParentMarkup,
  cleanParentMarkupIn,
  findInternalLeak,
  holdsNamePlaceholder,
  internalLeakInTool,
  markupCutIndex,
  markupHoldIndex,
  statusLineFromReply,
  stripInternalLeaks,
  stripInternalLeaksInTool,
  stripParentMarkup,
  writeBabyName,
} from "./guards";

describe("writeBabyName", () => {
  it("unwraps the name the model wrapped in the placeholder's tag (the Dec 21 status line)", () => {
    expect(writeBabyName("<name>Milo</name> is stirring at 35 minutes", "Milo")).toBe(
      "Milo is stirring at 35 minutes",
    );
    expect(
      statusLineFromReply(writeBabyName("<name>Milo</name> is stirring at 35 minutes.", "Milo")),
    ).toBe("Milo is stirring at 35 minutes.");
  });

  it.each([
    ["<name> is asleep.", "Milo is asleep."],
    ["Wake <name> by 4:00. <name>'s nap is next.", "Wake Milo by 4:00. Milo's nap is next."],
    ["Milo</name> is asleep.", "Milo is asleep."],
    ["<NAME>Milo</NAME> is asleep.", "Milo is asleep."],
    ["<Name> Milo </Name> is asleep.", "Milo is asleep."],
    ["<name>the baby</name> is asleep.", "the baby is asleep."],
    ["<name></name> is asleep.", "Milo is asleep."],
    ["<NAME> is asleep.", "Milo is asleep."],
    ["<name>Milo</name> and <name>Milo</name>'s nap", "Milo and Milo's nap"],
  ])("%s", (text, shown) => {
    expect(writeBabyName(text, "Milo")).toBe(shown);
  });

  it("takes the caller's fallback for a baby with no name", () => {
    expect(writeBabyName("Wake <name> by 4:00.", "your baby")).toBe("Wake your baby by 4:00.");
    expect(writeBabyName("<name>Milo</name> is up.", "your baby")).toBe("Milo is up.");
  });
});

describe("cleanParentMarkup", () => {
  it.each([
    ["<b>Nap</b> at 3", "Nap at 3"],
    ["<status>Nap at 3</status>", "Nap at 3"],
    ["<STRONG>Nap</STRONG> at <em>3</em>", "Nap at 3"],
    ["Nap at 3.<br>Bed at 7.", "Nap at 3. Bed at 7."],
    ["Nap at 3.<br/>Bed at 7.", "Nap at 3. Bed at 7."],
    ["<p>Nap at 3.</p><p>Bed at 7.</p>", "Nap at 3. Bed at 7."],
    ["<name>Milo</name> is up", "Milo is up"],
  ])("strips simple tags and keeps the words: %s", (text, shown) => {
    expect(cleanParentMarkup(text)).toBe(shown);
  });

  it.each([
    "< 3 hours",
    "feeds <3h apart",
    "a -> b",
    "2<3",
    "2 < 3 and 5 > 4",
    "<3",
    "Under 3 hours (<3h) is fine -> keep going",
    "See <https://lull.baby/help> or mail <help@lull.baby>.",
    "Naps of < 30 min and > 2 h both count.",
  ])("leaves text that is not a tag alone: %s", (text) => {
    expect(cleanParentMarkup(text)).toBe(text);
    expect(findInternalLeak(text)).toBeUndefined();
    expect(stripInternalLeaks(text)).toBe(text);
  });

  it("leaves a bare placeholder for the caller (written in, or refused)", () => {
    expect(cleanParentMarkup("<name> is up")).toBe("<name> is up");
    expect(cleanParentMarkup("<NAME> is up")).toBe("<name> is up");
    expect(holdsNamePlaceholder("<NAME> is up")).toBe(true);
    expect(holdsNamePlaceholder({ rows: [{ why: "Wake <Name>" }] })).toBe(true);
    expect(holdsNamePlaceholder("a nap in name only")).toBe(false);
  });

  it("leaves a tag with attributes to the leak path", () => {
    const text = 'See <a href="x">this</a> now';
    expect(cleanParentMarkup(text)).toBe('See <a href="x">this now');
    expect(findInternalLeak(cleanParentMarkup(text))).toBe('<a href="x">');
    expect(findInternalLeak(text)).toBe('<a href="x">');
    expect(stripInternalLeaks(text)).toBe("See this now");
  });

  it("does not call the bare placeholder a leak (it has its own handling)", () => {
    expect(findInternalLeak("<name> is up")).toBeUndefined();
  });

  it("reads a tool call's status line and whys for tags", () => {
    expect(
      internalLeakInTool("update_plan", {
        statusLine: '<span class="x">Nap</span> at 3',
        rows: [],
      }),
    ).toBe('<span class="x">');
    expect(
      internalLeakInTool("update_plan", {
        rows: [{ why: '<font color="red">Short nap</font>' }],
      }),
    ).toBe('<font color="red">');
  });
});

describe("cleanParentMarkupIn", () => {
  it("cleans every text of a tool call and keeps the rest as it is", () => {
    const args = {
      statusLine: "<name>Milo</name> is stirring at 35 minutes",
      rows: [{ id: "nap-2", kind: "nap", why: "<b>Short</b> nap, feeds <3h apart", n: 3 }],
    };
    expect(cleanParentMarkupIn(args)).toEqual({
      statusLine: "Milo is stirring at 35 minutes",
      rows: [{ id: "nap-2", kind: "nap", why: "Short nap, feeds <3h apart", n: 3 }],
    });
  });

  it("returns the same value when nothing changed", () => {
    const args = { statusLine: "Milo is up, a -> b", rows: [{ why: "< 3 hours" }] };
    expect(cleanParentMarkupIn(args)).toBe(args);
  });

  it("keeps a text that would be left empty, for the leak check to refuse", () => {
    expect(cleanParentMarkupIn({ text: "<b></b>" })).toEqual({ text: "<b></b>" });
    expect(findInternalLeak("<b></b>")).toBe("<b>");
  });
});

describe("markupHoldIndex", () => {
  it.each([
    ["Soon <na", 5],
    ["Soon <name>Milo</na", 5],
    ["Soon <name>Milo", 5],
    ["Soon <name> Milo </name", 5],
    ["Soon </na", 5],
    ["Nap <b", 4],
    ['See <a href="x', 4],
  ])("holds an unfinished tag: %s", (text, index) => {
    expect(markupHoldIndex(text)).toBe(index);
  });

  it.each(["Soon <name>Milo</name> is", "feeds <3h", "a < b", "a -> b", "Nap <b>at</b> 3", "2<3"])(
    "holds nothing of: %s",
    (text) => {
      expect(markupHoldIndex(text)).toBe(text.length);
    },
  );

  it("stops waiting for </name> after a short text", () => {
    const text = `<name> ${"is asleep and will stay so ".repeat(4)}`;
    expect(markupHoldIndex(text)).toBe(text.length);
  });

  it.each([
    ['See <a href="x">this</a>', 4],
    ["Soon <name> Milo </name>", 5],
    ["Soon <name> Milo </name> is up", 28],
    ["Soon <name> Mi", 5],
    ["Nap at <b", 7],
    ["feeds <3h apart", 10],
    ["Nap", 0],
  ])("cuts a streamed text after a space that is not inside a tag: %s", (text, index) => {
    expect(markupCutIndex(text)).toBe(index);
  });
});

/** The reviewer's strings (r2): a tag of any shape is caught, and words are never deleted. */
const ODD_TAGS = [
  'Long <a href="https://example.com/some/long/path?with=query&and=more-stuff-here-to-exceed-eighty-characters-total-yes">link</a> end',
  "<function=reply>{...}</function>",
  "<x:y>hello</x:y>",
  "<!-- note -->",
  "<|im_end|>",
  "Nap at 3 <|im_end|>",
  "Nap <!-- note --> at 3",
  "Nap at 3</x:y>",
  "<?xml version='1.0'?> Nap at 3",
  "Nap <span\nclass='x'>at 3</span>",
];
const NOT_TAGS = [
  "If she sleeps <an hour, the next window is >2h.",
  "Weight is <p10 and >p3 here",
  "if a<b and c>d then ok",
  "Feeds <every 3 hours> are normal",
  "Naps of < 3 hours, feeds <3h apart, a -> b, 2<3.",
  "She's had <an hour, so it's >2h to the next one.",
];
const TAG_LIKE = /<[a-z/!?|]/i;

describe("a tag of any shape (review r2)", () => {
  it.each(ODD_TAGS)("is a leak, and goes as the last resort: %s", (text) => {
    expect(findInternalLeak(text)).toBeDefined();
    expect(findInternalLeak(cleanParentMarkup(text))).toBeDefined();
    const stripped = stripInternalLeaks(text);
    expect(stripped).not.toMatch(TAG_LIKE);
    expect(findInternalLeak(stripped)).toBeUndefined();
  });

  it("keeps the words around a tag it removes as the last resort", () => {
    expect(stripInternalLeaks(ODD_TAGS[0]!)).toBe("Long link end");
    expect(stripInternalLeaks("Nap <!-- note --> at 3")).toBe("Nap at 3");
    expect(stripInternalLeaks("<x:y>hello</x:y>")).toBe("hello");
  });

  it.each(ODD_TAGS)("is held whole in a stream, at every cut: %s", (text) => {
    for (let cut = 1; cut < text.length; cut += 1) {
      // What is released holds no tag, or a whole one: the leak check then stops it.
      const released = stripParentMarkup(text.slice(0, markupCutIndex(text.slice(0, cut))));
      if (findInternalLeak(released) === undefined) expect(released).not.toMatch(TAG_LIKE);
    }
  });
});

describe("words between < and > that are not a tag (review r2)", () => {
  it.each(NOT_TAGS)("are not touched, and are no leak: %s", (text) => {
    expect(cleanParentMarkup(text)).toBe(text);
    expect(writeBabyName(text, "Milo")).toBe(text);
    expect(findInternalLeak(text)).toBeUndefined();
    expect(stripInternalLeaks(text)).toBe(text);
    expect(cleanParentMarkupIn({ statusLine: text })).toEqual({ statusLine: text });
  });

  it.each(NOT_TAGS)("are not held back for good in a stream: %s", (text) => {
    expect(markupHoldIndex(text)).toBe(text.length);
  });
});

describe("writeBabyName: the name is written once (review r2)", () => {
  it.each([
    ["<name>Milo is stirring", "Milo is stirring"],
    ["<name> Milo is stirring", "Milo is stirring"],
    ["<name>milo is stirring", "Milo is stirring"],
    ["<name>\nMilo\n</name> ok", "Milo ok"],
    ["<name>Mi<b>lo</b></name> x", "Milo x"],
    ["Soon <name>Milo's nap. Then <name> eats.", "Soon Milo's nap. Then Milo eats."],
    ["<name>Milos is another child", "MiloMilos is another child"],
    ["<name> is up", "Milo is up"],
  ])("%j → %j", (text, shown) => {
    expect(writeBabyName(text, "Milo")).toBe(shown);
  });

  it("reads a name with a sign of its own", () => {
    expect(writeBabyName("<name>Zoë-Mae (2) sleeps", "Zoë-Mae (2)")).toBe("Zoë-Mae (2) sleeps");
  });
});

describe("an event's note (review r2)", () => {
  it("reads a note and a note event's text for tags, and nothing else of the payload", () => {
    const sleepId = "0b0e6c0e-1111-4222-8333-444455556666";
    expect(
      internalLeakInTool("log_event", { type: "diaper", payload: { note: 'A <a href="x">lot</a>' } }),
    ).toBe('<a href="x">');
    expect(
      internalLeakInTool("edit_event", { eventId: sleepId, payload: { text: "<|im_end|>" } }),
    ).toBe("<|im_end|>");
    // The parent's own words: an id-like word in a note is no leak (event-author-notes).
    expect(
      internalLeakInTool("log_event", { type: "stir", payload: { sleepId, note: "feed_bottle" } }),
    ).toBeUndefined();
  });

  it("takes the tag out of a note as the last resort", () => {
    expect(
      stripInternalLeaksInTool("log_event", {
        type: "diaper",
        payload: { kind: "wet", note: 'A <a href="x">lot</a>, feed_bottle after' },
      }),
    ).toEqual({
      ok: true,
      args: { type: "diaper", payload: { kind: "wet", note: "A lot, feed_bottle after" } },
    });
  });
});

describe("a self-closing tag with a space (review r3)", () => {
  it.each([
    ["Line one<br>line two<br/>three<br />four", "Line one line two three four"],
    ["Bed<hr />at 7", "Bed at 7"],
    ["Nap <br / > at 3", "Nap at 3"],
  ])("goes whole: %s", (text, shown) => {
    expect(cleanParentMarkup(text)).toBe(shown);
    expect(findInternalLeak(text)).toBeDefined();
    expect(stripInternalLeaks(text)).toBe(shown);
  });

  it.each(["three<br />four", "three <hr /> four", "a <b >b</b > c"])(
    "is never cut in two in a stream: %s",
    (text) => {
      for (let cut = 1; cut <= text.length; cut += 1) {
        const released = stripParentMarkup(text.slice(0, markupCutIndex(text.slice(0, cut))));
        expect(released).not.toMatch(/[<>/]/);
      }
    },
  );
});

describe("a long text with no closing > is read in linear time (review r3)", () => {
  const N = 120_000;
  const fill = (unit: string) => unit.repeat(Math.ceil(N / unit.length));
  it.each([
    ["<a b= b= …", `<a${fill(" b=")}`],
    ["<a b=<a b=…", fill("<a b= ")],
    ["<!--<!--…", fill("<!-- x ")],
    ["</a </a …", fill("</a ")],
    ["<name><name>…", fill("<name> Milo ")],
    ["<a href = …", `<a${fill(" href = ")}`],
    ["<a       …", `<a${fill(" ")}b`],
    ["<a b= … >", `<a${fill(" b=")}>`],
    ["< < < <", fill("<a ")],
    ["<a b=1><a b=1>…", fill("<a b=1>")],
    ["x<a b=1 c>y…", fill("x<a b=1 c>y")],
    ["<b ><b >…", fill("<b >")],
    ["<name> Milo </name>…", fill("<name> Milo </name>")],
  ])("%s", (_label, text) => {
    // The best of three: the other test files run at the same time. A read that grows with
    // the square of the length takes seconds here.
    const times = [0, 1, 2].map(() => {
      const started = performance.now();
      cleanParentMarkup(text);
      findInternalLeak(text);
      stripInternalLeaks(text);
      markupCutIndex(text);
      return performance.now() - started;
    });
    // A read that grows with the square of the length takes ~14 s; a slow runner stays under this.
    expect(Math.min(...times)).toBeLessThan(2000);
  });

  it("calls a tag that never closes a leak, and takes its start out as the last resort", () => {
    const text = `See <a${" b=".repeat(200)}`;
    expect(findInternalLeak(text)).toBe("<a");
    expect(stripInternalLeaks(text)).not.toContain("<");
    expect(findInternalLeak(`Nap <!--${" note".repeat(100)}`)).toBe("<!--");
    // A short one at the end of a text is not: it may be words ("sleeps <an hour = fine").
    expect(findInternalLeak("sleeps <an hour = fine")).toBeUndefined();
  });
});

describe("a status event's details (review r3)", () => {
  const details = (fever: string) => ({
    type: "status",
    payload: { kind: "sick", details: { fever, answers: ["a bit less", { wet: "fewer" }] } },
  });

  it("reads the nested texts for tags", () => {
    expect(internalLeakInTool("log_event", details('<a href="x">none</a>'))).toBe('<a href="x">');
    expect(
      internalLeakInTool("log_event", {
        type: "status",
        payload: { kind: "sick", details: { answers: ["a bit less", { wet: "<|im_end|>" }] } },
      }),
    ).toBe("<|im_end|>");
    expect(internalLeakInTool("log_event", details("none, feed_bottle as usual"))).toBeUndefined();
  });

  it("takes the tags out of the nested texts as the last resort", () => {
    expect(stripInternalLeaksInTool("log_event", details('<a href="x">none</a>'))).toEqual({
      ok: true,
      args: details("none"),
    });
  });
});
