/**
 * Every transaction of an event push sends one query at a time. A transaction runs on one
 * database client; node-postgres only queues a query sent while another runs (the production
 * warning "client.query() when the client is already executing a query") and pg 9 refuses
 * it. PGlite serializes everything, so this test counts the queries in flight instead: a
 * Promise.all over `tx` anywhere on this path (the event write, the planner's save, the nudge
 * sync) fails it.
 */
import { afterEach, describe, expect, it, vi } from "vitest";

import type { Tx } from "@/lib/db/client";

import { request, setupApi } from "../harness";
import { setupNudges } from "../nudges-harness";
import { calls } from "../openrouter-mock";
import { at, event, gradient, LADDER, plan, push, reply, row, utc } from "../planner-helpers";
import { watchOverlap } from "../single-client";

const APNS_TOKEN = "cd".repeat(32);

describe("POST /api/events: one query at a time in each transaction", () => {
  const ctx = setupApi();
  const nudges = setupNudges(ctx);
  let restore: (() => void) | undefined;

  afterEach(() => {
    restore?.();
    restore = undefined;
  });

  /** Wraps every transaction the server opens from now on; returns the highest overlap seen. */
  function watchTransactions() {
    const peaks: number[] = [];
    const db = ctx.db;
    const original = db.transaction.bind(db);
    const spy = vi.spyOn(db, "transaction").mockImplementation(((
      body: (tx: Tx) => Promise<unknown>,
      config?: unknown,
    ) =>
      original(async (tx: Tx) => {
        const watched = watchOverlap(tx);
        try {
          return await body(watched.handle);
        } finally {
          peaks.push(watched.maxInFlight());
        }
      }, config as never)) as typeof db.transaction);
    restore = () => spy.mockRestore();
    return peaks;
  }

  it("writes the events, saves the plan and syncs the nudges without overlapping queries", async () => {
    const session = await ctx.signInReady();
    await request("PATCH", "/api/device", { token: session.token, body: { apnsToken: APNS_TOKEN } });
    ctx.setNow(utc("14:00"));
    ctx.openrouter.script(
      calls(
        plan([
          row("nap-3", "nap", at("13:50"), at("14:00"), at("14:10"), "Afternoon nap."),
          row("nap-4", "nap", at("16:30"), at("16:45"), at("17:00"), "A short catnap."),
          row("bedtime", "bedtime", at("19:00"), at("19:15"), at("19:30"), "Usual bedtime."),
        ]),
        gradient("nap-3", {
          canWakeFrom: at("14:45"),
          shouldWakeBy: at("15:00"),
          mustWakeBy: at("15:20"),
          ladder: LADDER,
        }),
        gradient("nap-4", { canWakeFrom: at("17:15") }),
        gradient("bedtime", { idealDown: at("19:05"), mustDownBy: at("19:30") }),
        reply("Asleep at 2:00."),
      ),
    );

    const peaks = watchTransactions();
    const res = await push(session.token, [
      event("sleep", at("19:30", -1), {}, at("07:00")),
      event("sleep", at("14:00"), { location: "crib" }),
    ]);

    expect(res.status).toBe(200);
    expect(res.body.update.plan.status).toBe("fresh");
    // The nudge sync ran (it schedules the prompts of the new plan) inside a transaction.
    expect(nudges.qstash.scheduled().length).toBeGreaterThan(0);
    expect(peaks.length).toBeGreaterThanOrEqual(3);
    expect(Math.max(...peaks)).toBe(1);
  });
});
