/**
 * A planner turn takes the lease before it reads the plan (review of #36, N1).
 *
 * A read of the plan saves the night without the model (lib/planner/settle.ts). It saves
 * nothing while a turn holds the lease, because a plan saved under a turn makes that turn's
 * plan lose and costs one more model call. That only works when a turn that has read the plan
 * already holds the lease. The turn after an event, and the one at the end of the debounce
 * window, read first and claimed afterwards.
 */
import { eq, getTableName, type Table } from "drizzle-orm";
import { describe, expect, it } from "vitest";

import type { Db } from "@/lib/db/client";
import { family, plannerState } from "@/lib/db/schema";

import { setupApi } from "../harness";
import { calls, say } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

/** The database, with a note of every table that is read from or written to, in order. */
function recording(db: Db, log: string[]): Db {
  const bound = (target: object, key: string | symbol) => {
    const value = Reflect.get(target, key) as unknown;
    return typeof value === "function" ? value.bind(target) : value;
  };
  return new Proxy(db, {
    get(target, key) {
      if (key === "insert") {
        return (table: Table) => {
          log.push(`write ${getTableName(table)}`);
          return target.insert(table as never);
        };
      }
      if (key === "select") {
        return (...args: unknown[]) => {
          const builder = (target.select as (...fields: unknown[]) => object)(...args);
          return new Proxy(builder, {
            get(inner, innerKey) {
              if (innerKey !== "from") return bound(inner, innerKey);
              return (table: Table) => {
                log.push(`read ${getTableName(table)}`);
                return (inner as { from: (source: Table) => unknown }).from(table);
              };
            },
          });
        };
      }
      return bound(target, key);
    },
  }) as Db;
}

describe("a planner turn takes the lease before it reads the plan", () => {
  const ctx = setupApi();
  const NAP = [row("nap-2", "nap", at("12:30"), at("12:45"), at("13:00"), "Midday nap.")];

  /** A family with a plan, made at 11:00. */
  async function withPlan() {
    const session = await ctx.signInReady();
    const token = session.token as string;
    ctx.setNow(utc("11:00"));
    ctx.openrouter.script(calls(plan(NAP), reply("Nap around 12:45.")));
    const first = await push(token, [event("sleep", at("09:30"), {}, at("11:00"))]);
    expect(first.body.update.plan.status).toBe("fresh");
    return { token, familyId: session.family.id };
  }
  /** Where the lease is claimed, and where the plan is first read, in what the server did. */
  const order = (log: string[]) => ({
    claim: log.indexOf("write planner_state"),
    plan: log.indexOf("read plan"),
  });

  it("holds for the turn that an event starts", async () => {
    const { token } = await withPlan();
    const log: string[] = [];
    ctx.useDeps({ db: recording(ctx.db, log) });

    // A minute later, outside the 20 seconds: this event plans at once.
    ctx.setNow(utc("11:01"));
    ctx.openrouter.script(say("Noted."));
    const calledBefore = ctx.openrouter.chats.length;
    await push(token, [event("cue", at("11:01"), { kind: "yawning" })]);

    expect(ctx.openrouter.chats).toHaveLength(calledBefore + 1);
    const { claim, plan: read } = order(log);
    expect(claim).toBeGreaterThanOrEqual(0);
    expect(read).toBeGreaterThan(claim);
  });

  it("holds for the turn at the end of the 20 seconds", async () => {
    const { token } = await withPlan();
    // Ten seconds after the first call: this event waits.
    ctx.setNow(new Date(Date.parse(utc("11:00")) + 10_000).toISOString());
    const calledBefore = ctx.openrouter.chats.length;
    const cue = event("cue", at("11:00"), { kind: "yawning" });
    const waiting = await push(token, [cue]);
    expect(waiting.body.update.replanAt).toBeDefined();
    expect(ctx.openrouter.chats).toHaveLength(calledBefore);

    const log: string[] = [];
    ctx.useDeps({ db: recording(ctx.db, log) });
    ctx.openrouter.script(say("Noted."));
    await ctx.advance(20_000);

    // The waiting call ran, and it was told about the event that waited.
    expect(ctx.openrouter.chats).toHaveLength(calledBefore + 1);
    expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("Cue at 11:00: yawning");
    const { claim, plan: read } = order(log);
    expect(claim).toBeGreaterThanOrEqual(0);
    expect(read).toBeGreaterThan(claim);
  });

  it("still plans nothing, and claims nothing, for a family that cannot plan", async () => {
    const { token, familyId } = await withPlan();
    await ctx.advance(60_000);
    await ctx.db
      .update(family)
      .set({ openrouterKeyEncrypted: null })
      .where(eq(family.id, familyId));
    const log: string[] = [];
    ctx.useDeps({ db: recording(ctx.db, log) });
    const calledBefore = ctx.openrouter.chats.length;

    await push(token, [event("cue", at("11:01"), { kind: "yawning" })]);

    expect(ctx.openrouter.chats).toHaveLength(calledBefore);
    expect(log).not.toContain("write planner_state");
  });

  it("clears the pending mark without claiming when a waiting family can no longer plan", async () => {
    const { token, familyId } = await withPlan();
    ctx.setNow(new Date(Date.parse(utc("11:00")) + 10_000).toISOString());
    const waiting = await push(token, [event("cue", at("11:00"), { kind: "yawning" })]);
    expect(waiting.body.update.replanAt).toBeDefined();

    await ctx.db
      .update(family)
      .set({ openrouterKeyEncrypted: null })
      .where(eq(family.id, familyId));
    const log: string[] = [];
    ctx.useDeps({ db: recording(ctx.db, log) });
    const calledBefore = ctx.openrouter.chats.length;

    await ctx.advance(20_000);

    expect(ctx.openrouter.chats).toHaveLength(calledBefore);
    expect(log).not.toContain("write planner_state");
    const [state] = await ctx.db.select().from(plannerState);
    expect(state!.pendingSince).toBeNull();
    expect(state!.pendingEventIds).toEqual([]);
  });
});
