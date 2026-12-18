/**
 * The time of the next sleep in the model's words. The app's headline shows the next sleep at
 * its put-down time (idealDown, or likely when the row has none): "Next nap around 10:35".
 * The model wrote "about 10:40", the row's likely. The server tells the model which time the
 * app shows, in the prompt and in the result of the call that sets it.
 */
import { describe, expect, it } from "vitest";

import { messageText } from "@/lib/llm/cache";

import { setupApi } from "../harness";
import { calls, say } from "../openrouter-mock";
import { at, event, gradient, plan, push, reply, row, utc } from "../planner-helpers";

describe("the time of the next sleep, as the app shows it", () => {
  const ctx = setupApi();
  const morning = () => [
    event("sleep", at("19:30", -1), {}, at("07:00")),
    event("sleep", at("09:30"), {}, at("10:00")),
  ];
  const NAP = row("nap-2", "nap", at("10:30"), at("10:40"), at("10:55"), "Second nap.");
  const BEDTIME = row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:40"), "Bedtime.");
  /** The rest of the day, so the plan is inside the bounds. */
  const LATER = [
    row("nap-3", "nap", at("13:15"), at("13:30"), at("13:45"), "Third nap."),
    row("nap-4", "nap", at("16:15"), at("16:30"), at("16:45"), "A catnap."),
    BEDTIME,
  ];
  const IDS = ["nap-2", "nap-3", "nap-4", "bedtime"];
  /** The results of the tool calls of the step before the last request. */
  const results = () =>
    ctx.openrouter.chats
      .at(-1)!
      .body.messages.filter((message) => message.role === "tool")
      .map((message) => JSON.parse(messageText(message.content)));

  it("tells the model the shown time when it sets an idealDown that is not likely", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:05"));
    ctx.openrouter.script(
      calls(plan([NAP, ...LATER])),
      calls(gradient("nap-2", { idealDown: at("10:35"), mustDownBy: at("10:55") })),
      say("Next nap around 10:35."),
    );

    await push(session.token, morning());

    expect(results().at(-1)).toEqual({
      saved: true,
      note: "The app shows nap-2 around 10:35 (its idealDown), not 10:40. Say 10:35 when you tell the parent when it is.",
    });
  });

  it("tells it too when a moved row carries its zones along", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:05"));
    ctx.openrouter.script(
      calls(
        plan([NAP, ...LATER]),
        gradient("nap-2", { idealDown: at("10:35"), mustDownBy: at("10:55") }),
        reply("Next nap around 10:35."),
      ),
    );
    await push(session.token, morning());

    // A yawn: the model moves the nap ten minutes earlier, without new zones.
    ctx.setNow(utc("10:12"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("10:20"), at("10:30"), at("10:45"), "A little earlier."),
          ...LATER,
        ]),
      ),
      say("Nap a little earlier, around 10:25."),
    );
    await push(session.token, [event("cue", at("10:12"), { kind: "yawning" })]);

    expect(results().at(-1)).toEqual({
      saved: true,
      rows: IDS,
      totals: expect.any(Object),
      note: "The app shows nap-2 around 10:25 (its idealDown), not 10:30. Say 10:25 when you tell the parent when it is.",
    });
  });

  it("says nothing when the two times are the same, or the row has no idealDown", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:05"));
    ctx.openrouter.script(
      calls(plan([NAP, ...LATER])),
      calls(gradient("nap-2", { idealDown: at("10:40"), mustDownBy: at("10:55") })),
      say("Next nap around 10:40."),
    );

    await push(session.token, morning());

    expect(results()).toEqual([
      { saved: true, rows: IDS, totals: expect.any(Object) },
      { saved: true },
    ]);
  });

  it("does not repeat it when the model sets the zones of a later sleep", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:05"));
    ctx.openrouter.script(
      calls(plan([NAP, ...LATER])),
      calls(gradient("nap-2", { idealDown: at("10:35"), mustDownBy: at("10:55") })),
      calls(gradient("bedtime", { idealDown: at("19:05"), mustDownBy: at("19:30") })),
      say("Next nap around 10:35."),
    );

    await push(session.token, morning());

    // The note came with the call for nap-2; the call for bedtime has none.
    expect(results().map((result) => result.note !== undefined)).toEqual([false, true, false]);
  });

  describe("which sleep is the next one, as the app picks it", () => {
    // Review of #29, N2. The app takes the first sleep row that is not over: its mustDownBy
    // (or latest) is still ahead, or its likely is.
    async function nextIsStillNap2(zones: Record<string, string>, later: string) {
      const session = await ctx.signInReady();
      ctx.setNow(utc("10:05"));
      ctx.openrouter.script(
        calls(plan([NAP, ...LATER])),
        calls(gradient("nap-2", zones)),
        say("Next nap soon."),
      );
      await push(session.token, morning());

      // Still awake. The model sets the zones of the nap after.
      ctx.setNow(utc(later));
      ctx.openrouter.script(
        calls(gradient("nap-3", { idealDown: at("13:25"), mustDownBy: at("13:45") })),
        say("Third nap around 1:25."),
      );
      await push(session.token, [event("cue", at(later), { kind: "yawning" })]);
      return results().at(-1);
    }

    it("is a row past its latest while its mustDownBy is still ahead", async () => {
      // 11:00: nap-2 was due by 10:55, and must be down by 11:10. Home still shows nap-2.
      const result = await nextIsStillNap2(
        { idealDown: at("10:35"), mustDownBy: at("11:10") },
        "11:00",
      );

      expect(result).toEqual({ saved: true });
    });

    it("is a row past its mustDownBy while its likely is still ahead", async () => {
      const result = await nextIsStillNap2(
        { idealDown: at("10:20"), mustDownBy: at("10:30") },
        "10:35",
      );

      expect(result).toEqual({ saved: true });
    });

    it("is the row after once both have passed", async () => {
      const result = await nextIsStillNap2(
        { idealDown: at("10:35"), mustDownBy: at("11:10") },
        "11:10",
      );

      expect(result).toEqual({
        saved: true,
        note: "The app shows nap-3 around 13:25 (its idealDown), not 13:30. Say 13:25 when you tell the parent when it is.",
      });
    });
  });

  it("says it for the next sleep only: the app shows a later sleep at its likely", async () => {
    const session = await ctx.signInReady();
    ctx.setNow(utc("10:05"));
    ctx.openrouter.script(
      calls(plan([NAP, ...LATER])),
      calls(gradient("bedtime", { idealDown: at("19:05"), mustDownBy: at("19:30") })),
      say("Next nap around 10:40."),
    );

    await push(session.token, morning());

    expect(results().at(-1)).toEqual({ saved: true });
  });
});
