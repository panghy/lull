import { describe, expect, it } from "vitest";

import {
  DEFAULT_CHAT_SUGGESTION,
  DEFAULT_CHAT_SUGGESTIONS,
  defaultChatSuggestion,
  extractChatSuggestion,
} from "./suggestion";

describe("extractChatSuggestion", () => {
  it("extracts a final Suggest: line and strips it plus preceding blank lines from the body", () => {
    const res = extractChatSuggestion(
      "Milo's next nap is around 2:30.\n\nSuggest: When should bedtime be?",
      { babyName: "Milo" },
    );
    expect(res).toEqual({
      text: "Milo's next nap is around 2:30.",
      suggestion: "When should bedtime be?",
    });
  });

  it("matches case-insensitively and unwraps surrounding quotes, bullets, or markdown", () => {
    expect(
      extractChatSuggestion('Logged.\nsuggest: "Log a 120 ml bottle"', { babyName: "Milo" }),
    ).toEqual({
      text: "Logged.",
      suggestion: "Log a 120 ml bottle",
    });
    expect(
      extractChatSuggestion("Logged.\r\n  SUGGEST: - **What does the ring show?**", {
        babyName: "Milo",
      }),
    ).toEqual({
      text: "Logged.",
      suggestion: "What does the ring show?",
    });
  });

  it("strips bold and bulleted Suggest: marker variants (**Suggest:**, - Suggest:, - **Suggest:**)", () => {
    for (const raw of [
      "Nap at 2:30.\n**Suggest:** Log a 120 ml bottle",
      "Nap at 2:30.\n**Suggest**: Log a 120 ml bottle",
      "Nap at 2:30.\n**Suggest: Log a 120 ml bottle**",
      "Nap at 2:30.\n- Suggest: Log a 120 ml bottle",
      "Nap at 2:30.\n* Suggest: Log a 120 ml bottle",
      "Nap at 2:30.\n- **Suggest:** Log a 120 ml bottle",
      "Nap at 2:30.\n- **Suggest**: Log a 120 ml bottle",
    ]) {
      expect(extractChatSuggestion(raw, { babyName: "Milo" }), raw).toEqual({
        text: "Nap at 2:30.",
        suggestion: "Log a 120 ml bottle",
      });
    }
  });

  it("rotates default fallback suggestions deterministically by turn index", () => {
    expect(DEFAULT_CHAT_SUGGESTIONS).toEqual([
      "What can you do?",
      "How is today going?",
      "Log a feed for me",
    ]);
    expect(defaultChatSuggestion()).toBe("What can you do?");
    expect(defaultChatSuggestion(0)).toBe("What can you do?");
    expect(defaultChatSuggestion(1)).toBe("How is today going?");
    expect(defaultChatSuggestion(2)).toBe("Log a feed for me");
    expect(defaultChatSuggestion(3)).toBe("What can you do?");
  });

  it("returns suggestion: null when the marker is missing", () => {
    expect(extractChatSuggestion("Milo's next nap is around 2:30.")).toEqual({
      text: "Milo's next nap is around 2:30.",
      suggestion: null,
    });
    expect(DEFAULT_CHAT_SUGGESTION).toBe("What can you do?");
  });

  it("strips all Suggest: lines when multiple appear and keeps the first", () => {
    const res = extractChatSuggestion(
      "Nap moved to 2:45.\nSuggest: Log a 120 ml bottle\nSuggest: What does the ring show?",
      { babyName: "Milo" },
    );
    expect(res).toEqual({
      text: "Nap moved to 2:45.",
      suggestion: "Log a 120 ml bottle",
    });
  });

  it("strips malformed, empty, punctuation-only, or overly long Suggest: lines and returns null", () => {
    for (const bad of [
      "Nap at 2:30.\nSuggest:",
      "Nap at 2:30.\nSuggest:    ",
      'Nap at 2:30.\nSuggest: "..."',
      "Nap at 2:30.\nSuggest: This is a way too long follow-up prompt with way more than ten words in it so it should not fit a chip",
      "Nap at 2:30.\nSuggest: " + "a".repeat(70),
    ]) {
      const res = extractChatSuggestion(bad, { babyName: "Milo" });
      expect(res.text, bad).toBe("Nap at 2:30.");
      expect(res.suggestion, bad).toBeNull();
    }
  });

  it("rejects suggestions that leak internal ids, secret keys, or unsafe/medical advice", () => {
    const secret = "sk-or-v1-secret-9999999999999999";
    for (const bad of [
      "Check nap-2 timing?",
      "Edit sleepEventId now?",
      "Use putting_down next?",
      `My key is ${secret}`,
      "Put Milo on his tummy?",
      "Give 5 ml of Tylenol?",
      "What dose of ibuprofen?",
      "Should I give medication?",
    ]) {
      const res = extractChatSuggestion(`All set.\nSuggest: ${bad}`, {
        babyName: "Milo",
        secretKey: secret,
      });
      expect(res.text, bad).toBe("All set.");
      expect(res.suggestion, bad).toBeNull();
    }

    // Non-medical Lull status/feature suggestions are allowed.
    for (const ok of [
      "Milo is teething today",
      "Milo seems unwell today",
      "Log a 120 ml bottle",
      "What does the ring show?",
      "Turn on dream feed",
    ]) {
      const res = extractChatSuggestion(`All set.\nSuggest: ${ok}`, { babyName: "Milo" });
      expect(res.suggestion, ok).toBe(ok);
    }
  });

  it("unwraps <name>Milo</name> and strips simple tags in a suggestion (LUL-115)", () => {
    expect(
      extractChatSuggestion("All set.\nSuggest: When will <name>Milo</name> nap next?", {
        babyName: "Milo",
      }).suggestion,
    ).toBe("When will Milo nap next?");
    expect(
      extractChatSuggestion("All set.\nSuggest: When will <name>Milo</name> nap next?", {
        babyName: null,
      }).suggestion,
    ).toBe("When will Milo nap next?");
    expect(
      extractChatSuggestion("All set.\nSuggest: When is the <b>next</b> nap?", { babyName: "Milo" })
        .suggestion,
    ).toBe("When is the next nap?");
    expect(
      extractChatSuggestion('All set.\nSuggest: When is the <a href="x">next</a> nap?', {
        babyName: "Milo",
      }).suggestion,
    ).toBeNull();
  });

  it("replaces <name> placeholder in suggestions when babyName is known and rejects when unknown", () => {
    expect(
      extractChatSuggestion("All set.\nSuggest: When will <name> nap next?", { babyName: "Milo" }),
    ).toEqual({
      text: "All set.",
      suggestion: "When will Milo nap next?",
    });
    expect(
      extractChatSuggestion("All set.\nSuggest: When will <name> nap next?", { babyName: null }),
    ).toEqual({
      text: "All set.",
      suggestion: null,
    });
  });
});
