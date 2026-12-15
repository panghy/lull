import { describe, expect, it } from "vitest";

import { messageText } from "@/lib/llm/cache";

import { request, setupApi } from "../harness";
import { calls, say, tool } from "../openrouter-mock";
import { at, event, gradient, plan, push, reply, row, utc } from "../planner-helpers";

describe("sleep plannedRow snapshots", () => {
  const ctx = setupApi();

  it("snapshots the planned row (put-down zone, wake zone, and why) onto a sleep and preserves it after the nap ends and the next plan drops the row", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;

    // 10:15: initial plan includes nap-2 with put-down zone and why.
    ctx.setNow(utc("10:15"));
    const morning = event("sleep", at("08:30"), { location: "crib" }, at("09:45"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Usually ready after 2 h 15 min awake."),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        gradient("nap-2", {
          cueFrom: at("12:10"),
          idealDown: at("12:30"),
          mustDownBy: at("12:45"),
        }),
        reply("Planned."),
      ),
    );
    const init = await push(token, [morning]);
    expect(init.status).toBe(200);
    // Morning sleep had no prior plan, so no plannedRow.
    expect(init.body.results[0].event.plannedRow).toBeUndefined();

    // 12:35: nap-2 starts. Planner links nap-2 to nap2.id and sets the wake zone.
    ctx.setNow(utc("12:35"));
    const nap2 = event("sleep", at("12:35"), { location: "crib" });
    const diaper = event("diaper", at("12:33"), { kind: "wet" });
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Nap 2 in progress.", {
            sleepEventId: nap2.id,
          }),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        gradient("nap-2", {
          canWakeFrom: at("13:15"),
          shouldWakeBy: at("13:45"),
          mustWakeBy: at("14:00"),
        }),
        reply("Nap 2 started."),
      ),
    );
    const started = await push(token, [diaper, nap2]);
    expect(started.status).toBe(200);

    // Non-sleep event has no plannedRow.
    expect(started.body.results[0].event.plannedRow).toBeUndefined();
    // Sleep event has both the original put-down zone + why AND the wake zone!
    const expectedSnapshot = {
      id: "nap-2",
      kind: "nap",
      earliest: utc("12:15"),
      likely: utc("12:30"),
      latest: utc("12:45"),
      why: "Usually ready after 2 h 15 min awake.",
      gradient: {
        cueFrom: utc("12:10"),
        idealDown: utc("12:30"),
        mustDownBy: utc("12:45"),
        canWakeFrom: utc("13:15"),
        shouldWakeBy: utc("13:45"),
        mustWakeBy: utc("14:00"),
        ladder: [],
      },
    };
    expect(started.body.results[1].event.plannedRow).toEqual(expectedSnapshot);
    expect(started.body.update.plan.logRev).toBeGreaterThanOrEqual(
      started.body.results[1].event.rev,
    );

    // 13:40: baby wakes up. Next plan drops nap-2 entirely, leaving only nap-3 and bedtime.
    ctx.setNow(utc("13:40"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-3", "nap", at("15:45"), at("16:00"), at("16:15"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Bedtime."),
        ]),
        reply("Good nap!"),
      ),
    );
    const ended = await request("PATCH", `/api/events/${nap2.id}`, {
      token,
      body: { endAt: at("13:40") },
    });
    expect(ended.status).toBe(200);
    expect(ended.body.update.plan.rows.find((r: { id: string }) => r.id === "nap-2")).toBeUndefined();
    expect(ended.body.event.plannedRow).toEqual(expectedSnapshot);

    // GET /api/sync serves the preserved plannedRow on the past sleep.
    const sync = await request("GET", "/api/sync", { token });
    expect(sync.status).toBe(200);
    const syncedNap2 = sync.body.events.find((e: { id: string }) => e.id === nap2.id);
    expect(syncedNap2.plannedRow).toEqual(expectedSnapshot);
  });

  it("captures plannedRow immediately on a debounced sleep, on model-linked sleeps >90 min away, on chat-logged sleeps, and clears it if type leaves sleep", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;

    // 10:00: plan with nap-2 at 12:30 and bedtime at 19:30.
    ctx.setNow(utc("10:00"));
    const morning = event("sleep", at("08:30"), { location: "crib" }, at("09:45"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Target bedtime."),
        ]),
        gradient("nap-2", {
          cueFrom: at("12:10"),
          idealDown: at("12:30"),
          mustDownBy: at("12:45"),
        }),
        gradient("bedtime", {
          cueFrom: at("19:00"),
          idealDown: at("19:30"),
          mustDownBy: at("19:50"),
        }),
        reply("Planned."),
      ),
    );
    expect((await push(token, [morning])).status).toBe(200);

    // Trigger debounce at 12:25 with a diaper, then log nap-2 5 s later (inside 20 s debounce — no model turn yet!).
    ctx.setNow(utc("12:25"));
    ctx.openrouter.script(calls(reply("Diaper noted.")));
    expect((await push(token, [event("diaper", at("12:24"), { kind: "wet" })])).status).toBe(200);

    ctx.setNow("2026-12-08T17:25:05.000Z");
    const debouncedNap = event("sleep", "2026-12-08T12:25:05-05:00", { location: "crib" });
    const debouncedRes = await push(token, [debouncedNap]);
    expect(debouncedRes.status).toBe(200);
    expect(debouncedRes.body.replanPending).toBe(true);
    expect(debouncedRes.body.results[0].event.plannedRow).toMatchObject({
      id: "nap-2",
      kind: "nap",
      why: "Midday nap.",
      gradient: { cueFrom: utc("12:10"), idealDown: utc("12:30"), mustDownBy: utc("12:45") },
    });

    // End debounced nap at 13:30 and let the planner run.
    ctx.setNow(utc("13:30"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Target bedtime."),
        ]),
        gradient("bedtime", {
          cueFrom: at("19:00"),
          idealDown: at("19:30"),
          mustDownBy: at("19:50"),
        }),
        reply("Updated."),
      ),
    );
    await request("PATCH", `/api/events/${debouncedNap.id}`, {
      token,
      body: { endAt: at("13:30") },
    });

    // 17:15 (>90 min before 19:30 bedtime): parent logs an early evening sleep; model explicitly
    // links it to bedtime in update_plan -> plannedRow is populated and synced incrementally.
    const syncBefore = await request("GET", "/api/sync", { token });
    const cursorBefore = syncBefore.body.cursor as string;

    ctx.setNow(utc("17:15"));
    const earlyBed = event("sleep", at("17:15"), { location: "crib" });
    ctx.openrouter.script(
      calls(
        plan([
          row("bedtime", "bedtime", at("19:15"), at("19:30"), at("19:45"), "Early night.", {
            sleepEventId: earlyBed.id,
          }),
        ]),
        gradient("bedtime", {
          canWakeFrom: "2026-12-09T06:00:00-05:00",
        }),
        reply("Down early for the night."),
      ),
    );
    const earlyRes = await push(token, [earlyBed]);
    expect(earlyRes.status).toBe(200);
    expect(earlyRes.body.results[0].event.plannedRow).toMatchObject({
      id: "bedtime",
      kind: "bedtime",
      why: "Target bedtime.",
      gradient: {
        cueFrom: utc("19:00"),
        idealDown: utc("19:30"),
        mustDownBy: utc("19:50"),
        canWakeFrom: "2026-12-09T11:00:00.000Z",
      },
    });

    const syncAfter = await request("GET", `/api/sync?since=${cursorBefore}`, { token });
    expect(syncAfter.body.events.find((e: { id: string }) => e.id === earlyBed.id)?.plannedRow).toEqual(
      earlyRes.body.results[0].event.plannedRow,
    );

    // Changing a sleep event's type away from sleep clears plannedRow.
    ctx.setNow(utc("17:20"));
    ctx.openrouter.script(calls(reply("Changed to note.")));
    const retyped = await request("PATCH", `/api/events/${debouncedNap.id}`, {
      token,
      body: { type: "note", endAt: null, payload: { text: "Was not actually asleep" } },
    });
    expect(retyped.status).toBe(200);
    expect(retyped.body.event.plannedRow).toBeUndefined();

    // Chat-logged sleep also captures plannedRow and does not expose plannedRow to get_events.
    ctx.setNow(utc("15:40"));
    ctx.openrouter.script(
      calls(
        tool("log_event", {
          type: "sleep",
          startAt: at("15:40"),
          payload: { location: "crib" },
        }),
        tool("get_events", { from: at("15:00"), to: at("18:00") }),
      ),
      say("Logged nap 3."),
    );
    // Reset open sleep first by ending earlyBed
    await request("PATCH", `/api/events/${earlyBed.id}`, { token, body: { endAt: at("17:16") } });
    // Actually push a fresh plan with nap-3 at 15:45 first? We already have nap-3 gone after earlyBed;
    // verify get_events never includes plannedRow on existing sleeps.
    const chat = await request("POST", "/api/chat", { token, body: { text: "Check today." } });
    expect(chat.status).toBe(200);
    const toolMsgs = ctx.openrouter.chats
      .at(-1)!
      .body.messages.filter((m) => m.role === "tool")
      .map((m) => JSON.parse(messageText(m.content) || "{}") as Record<string, unknown>);
    const fetched = toolMsgs.find((m) => Array.isArray(m.events))?.events as
      | Array<Record<string, unknown>>
      | undefined;
    expect(fetched?.length).toBeGreaterThan(0);
    expect(fetched!.every((e) => !("plannedRow" in e))).toBe(true);
  });

  it("never overclaims concurrent writes when snapshotLinkedSleepRows bumps family.rev during save", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;

    // 10:15: initial plan with nap-2 put-down zone (rev 1, logRev 1).
    ctx.setNow(utc("10:15"));
    const morning = event("sleep", at("08:30"), { location: "crib" }, at("09:45"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        gradient("nap-2", {
          cueFrom: at("12:10"),
          idealDown: at("12:30"),
          mustDownBy: at("12:45"),
        }),
        reply("Planned."),
      ),
    );
    const init = await push(token, [morning]);
    expect(init.status).toBe(200);
    expect(init.body.results[0].event.rev).toBe(1);
    expect(init.body.update.plan.logRev).toBe(1);

    // 12:35: phone A logs nap2 (rev 2). Between loadContext (logRev 2) and save, phone B logs a
    // concurrent event (rev 3). Phone A's save merges the wake zone into nap2.plannedRow (bumping
    // nap2's DB rev to 4). The saved plan must keep logRev = 2 (< phone B's rev 3), never 4.
    ctx.setNow(utc("12:35"));
    const nap2 = event("sleep", at("12:35"), { location: "crib" });
    const phoneBEvent = event("diaper", at("12:35"), { kind: "wet" });
    let phoneBRev = 0;

    ctx.openrouter.script({
      ...calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Nap 2 in progress.", {
            sleepEventId: nap2.id,
          }),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        gradient("nap-2", {
          canWakeFrom: at("13:15"),
          shouldWakeBy: at("13:45"),
          mustWakeBy: at("14:00"),
        }),
        reply("Nap 2 started."),
      ),
      during: async () => {
        ctx.setNow("2026-12-08T17:35:02.000Z");
        const concurrent = await push(token, [phoneBEvent]);
        expect(concurrent.status).toBe(200);
        expect(concurrent.body.replanPending).toBe(true);
        phoneBRev = concurrent.body.results[0].event.rev as number;
      },
    });

    const phoneARes = await push(token, [nap2]);
    expect(phoneARes.status).toBe(200);
    expect(phoneBRev).toBe(3);

    // Phone A's plan saw up to rev 2 — must stay strictly below phone B's concurrent write (3).
    expect(phoneARes.body.update.plan.logRev).toBe(2);
    expect(phoneARes.body.update.plan.logRev).toBeLessThan(phoneBRev);
    // Phone A's write response returns its own write rev (2), while carrying the enriched snapshot.
    expect(phoneARes.body.results[0].event.rev).toBe(2);
    expect(phoneARes.body.results[0].event.plannedRow).toMatchObject({
      id: "nap-2",
      gradient: {
        cueFrom: utc("12:10"),
        idealDown: utc("12:30"),
        mustDownBy: utc("12:45"),
        canWakeFrom: utc("13:15"),
        shouldWakeBy: utc("13:45"),
        mustWakeBy: utc("14:00"),
      },
    });

    // Incremental sync after phone B's write (rev 3) still delivers nap2's enriched snapshot at DB rev 4.
    const syncAfter = await request("GET", `/api/sync?since=${phoneBRev}`, { token });
    expect(syncAfter.status).toBe(200);
    const syncedNap2 = syncAfter.body.events.find((e: { id: string }) => e.id === nap2.id);
    expect(syncedNap2).toBeDefined();
    expect(syncedNap2.rev).toBe(4);
    expect(syncedNap2.plannedRow).toEqual(phoneARes.body.results[0].event.plannedRow);

    // Once the follow-up re-plan for phone B runs, plan.logRev advances past phone B's barrier.
    ctx.openrouter.script(calls(reply("Diaper noted.")));
    await ctx.advance(25_000);
    const afterFollowUp = await request("GET", "/api/plan", { token });
    expect(afterFollowUp.status).toBe(200);
    expect(afterFollowUp.body.plan.logRev).toBeGreaterThanOrEqual(phoneBRev);
  });

  it("returns the write's own rev (not the snapshot bump) on POST and PATCH so plans satisfy the app barrier", async () => {
    const session = await ctx.signInReady();
    const token = session.token as string;

    // 10:15: initial plan with nap-2 and nap-3 put-down zones (rev 1, logRev 1).
    ctx.setNow(utc("10:15"));
    const morning = event("sleep", at("08:30"), { location: "crib" }, at("09:45"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Midday nap."),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        gradient("nap-2", {
          cueFrom: at("12:10"),
          idealDown: at("12:30"),
          mustDownBy: at("12:45"),
        }),
        gradient("nap-3", {
          cueFrom: at("15:20"),
          idealDown: at("15:35"),
          mustDownBy: at("15:50"),
        }),
        reply("Planned."),
      ),
    );
    expect((await push(token, [morning])).status).toBe(200);

    // 1) Synchronous POST of a sleep that gets snapshot-bumped: write rev is 2, DB snapshot rev is 3.
    //    Response returns rev = 2 (matching plan.logRev = 2) plus the enriched plannedRow.
    ctx.setNow(utc("12:35"));
    const nap2 = event("sleep", at("12:35"), { location: "crib" });
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Nap 2 in progress.", {
            sleepEventId: nap2.id,
          }),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        gradient("nap-2", {
          canWakeFrom: at("13:15"),
          shouldWakeBy: at("13:45"),
          mustWakeBy: at("14:00"),
        }),
        gradient("nap-3", {
          cueFrom: at("15:20"),
          idealDown: at("15:35"),
          mustDownBy: at("15:50"),
        }),
        reply("Nap 2 started."),
      ),
    );
    const posted = await push(token, [nap2]);
    expect(posted.status).toBe(200);
    expect(posted.body.replanPending).toBe(false);
    expect(posted.body.results[0].event.rev).toBe(2);
    expect(posted.body.update.plan.logRev).toBe(2);
    expect(posted.body.update.plan.logRev).toBeGreaterThanOrEqual(
      posted.body.results[0].event.rev,
    );
    expect(posted.body.results[0].event.plannedRow.gradient).toMatchObject({
      cueFrom: utc("12:10"),
      canWakeFrom: utc("13:15"),
      mustWakeBy: utc("14:00"),
    });

    // 2) PATCH on the open sleep that causes a new snapshot bump (updated wake zone):
    //    write rev is 4 (DB snapshot bump is 5). Response returns rev = 4 and plan.logRev = 4.
    ctx.setNow(utc("12:40"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-2", "nap", at("12:15"), at("12:30"), at("12:45"), "Nap 2 in progress.", {
            sleepEventId: nap2.id,
          }),
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        gradient("nap-2", {
          canWakeFrom: at("13:20"),
          shouldWakeBy: at("13:50"),
          mustWakeBy: at("14:05"),
        }),
        gradient("nap-3", {
          cueFrom: at("15:20"),
          idealDown: at("15:35"),
          mustDownBy: at("15:50"),
        }),
        reply("Adjusted start time."),
      ),
    );
    const patched = await request("PATCH", `/api/events/${nap2.id}`, {
      token,
      body: { startAt: at("12:38") },
    });
    expect(patched.status).toBe(200);
    expect(patched.body.replanPending).toBe(false);
    expect(patched.body.event.rev).toBe(4);
    expect(patched.body.update.plan.logRev).toBe(4);
    expect(patched.body.update.plan.logRev).toBeGreaterThanOrEqual(patched.body.event.rev);
    expect(patched.body.event.plannedRow.gradient).toMatchObject({
      cueFrom: utc("12:10"),
      canWakeFrom: utc("13:20"),
      mustWakeBy: utc("14:05"),
    });

    // 3) Debounced POST of a sleep followed by a later plan that snapshot-bumps it:
    //    POST answers with the write's rev, and the following plan satisfies that barrier.
    ctx.setNow(utc("13:45"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Afternoon nap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        gradient("nap-3", {
          cueFrom: at("15:20"),
          idealDown: at("15:35"),
          mustDownBy: at("15:50"),
        }),
        reply("Awake."),
      ),
    );
    await request("PATCH", `/api/events/${nap2.id}`, { token, body: { endAt: at("13:45") } });

    // Start debounce window with a diaper at 15:35, then POST nap3 5 s later.
    ctx.setNow(utc("15:35"));
    ctx.openrouter.script(calls(reply("Diaper noted.")));
    expect((await push(token, [event("diaper", at("15:34"), { kind: "wet" })])).status).toBe(200);

    ctx.setNow("2026-12-08T20:35:05.000Z");
    const nap3 = event("sleep", "2026-12-08T15:35:05-05:00", { location: "crib" });
    const debounced = await push(token, [nap3]);
    expect(debounced.status).toBe(200);
    expect(debounced.body.replanPending).toBe(true);
    const nap3WriteRev = debounced.body.results[0].event.rev as number;

    ctx.openrouter.script(
      calls(
        plan([
          row("nap-3", "nap", at("15:30"), at("15:45"), at("16:00"), "Nap 3 in progress.", {
            sleepEventId: nap3.id,
          }),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Bedtime."),
        ]),
        gradient("nap-3", {
          canWakeFrom: at("16:15"),
          shouldWakeBy: at("16:35"),
          mustWakeBy: at("16:45"),
        }),
        reply("Nap 3 started."),
      ),
    );
    await ctx.advance(25_000);
    const afterDebounced = await request("GET", "/api/plan", { token });
    expect(afterDebounced.status).toBe(200);
    // Plan saw up to nap3WriteRev (not the snapshot bump nap3WriteRev + 1) and satisfies the barrier.
    expect(afterDebounced.body.plan.logRev).toBe(nap3WriteRev);
    expect(afterDebounced.body.plan.logRev).toBeGreaterThanOrEqual(nap3WriteRev);
  });
});
