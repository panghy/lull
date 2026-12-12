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
import { describe, expect, it, vi } from "vitest";

import type { Db } from "@/lib/db/client";
import { family, plannerState } from "@/lib/db/schema";

import { setupApi } from "../harness";
import { calls, say } from "../openrouter-mock";
import { at, event, plan, push, reply, row, utc } from "../planner-helpers";

/**
 * The database, with a note of every table that is read from or written to, in order.
 * Optional hooks run once right after the first `planner_state` write (the claim) or fail
 * the first `plan` read after that write.
 */
function recording(
  db: Db,
  log: string[],
  hooks: {
    afterClaim?: () => Promise<void>;
    failPlanReadAfterClaim?: Error;
    failEveryPlanReadAfterClaim?: Error;
    failMarkPendingAfterError?: Error;
  } = {},
): Db {
  let claimed = false;
  let hookRan = false;
  let failedRead = false;
  let markFailed = false;
  const bound = (target: object, key: string | symbol) => {
    const value = Reflect.get(target, key) as unknown;
    return typeof value === "function" ? value.bind(target) : value;
  };
  const wrapInsertChain = (chain: object): object =>
    new Proxy(chain, {
      get(inner, innerKey) {
        if (innerKey === "then") {
          const then = Reflect.get(inner, innerKey) as (...args: unknown[]) => unknown;
          return (onFulfilled?: (v: unknown) => unknown, onRejected?: (e: unknown) => unknown) =>
            then.call(
              inner,
              async (value: unknown) => {
                if (!hookRan && hooks.afterClaim) {
                  hookRan = true;
                  await hooks.afterClaim();
                }
                return onFulfilled ? onFulfilled(value) : value;
              },
              onRejected,
            );
        }
        const value = bound(inner, innerKey);
        if (typeof value !== "function") return value;
        return (...args: unknown[]) => {
          const next = (value as (...a: unknown[]) => unknown)(...args);
          return next && typeof next === "object" ? wrapInsertChain(next) : next;
        };
      },
    });
  return new Proxy(db, {
    get(target, key) {
      if (key === "insert") {
        return (table: Table) => {
          const name = getTableName(table);
          log.push(`write ${name}`);
          if (
            name === "planner_state" &&
            failedRead &&
            !markFailed &&
            hooks.failMarkPendingAfterError
          ) {
            markFailed = true;
            throw hooks.failMarkPendingAfterError;
          }
          const builder = target.insert(table as never);
          if (name === "planner_state" && !claimed) {
            claimed = true;
            if (hooks.afterClaim) return wrapInsertChain(builder);
          }
          return builder;
        };
      }
      if (key === "select") {
        return (...args: unknown[]) => {
          const builder = (target.select as (...fields: unknown[]) => object)(...args);
          return new Proxy(builder, {
            get(inner, innerKey) {
              if (innerKey !== "from") return bound(inner, innerKey);
              return (table: Table) => {
                const name = getTableName(table);
                log.push(`read ${name}`);
                if (name === "plan" && claimed) {
                  if (hooks.failEveryPlanReadAfterClaim) {
                    failedRead = true;
                    throw hooks.failEveryPlanReadAfterClaim;
                  }
                  if (!failedRead && hooks.failPlanReadAfterClaim) {
                    failedRead = true;
                    throw hooks.failPlanReadAfterClaim;
                  }
                }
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

  describe("re-marks pending events when prepare fails or the key disappears after the claim", () => {
    // Review of #40, nice-to-have 1.
    it("re-marks an event turn when prepare throws after the claim, and runs on retry", async () => {
      const { token } = await withPlan();
      const log: string[] = [];
      ctx.useDeps({
        db: recording(ctx.db, log, { failPlanReadAfterClaim: new Error("transient db error") }),
      });

      ctx.setNow(utc("11:01"));
      const calledBefore = ctx.openrouter.chats.length;
      const cue = event("cue", at("11:01"), { kind: "yawning" });
      const res = await push(token, [cue]);

      expect(res.status).toBe(200);
      expect(ctx.openrouter.chats).toHaveLength(calledBefore);
      const [afterFail] = await ctx.db.select().from(plannerState);
      expect(afterFail!.leaseUntil).toBeNull();
      expect(afterFail!.pendingSince).not.toBeNull();
      expect(afterFail!.pendingEventIds).toContain(cue.id);
      expect(res.body.update.replanAt).toBeDefined();

      // When the 20 s retry fires, the event is planned for.
      ctx.useDeps({ db: ctx.db });
      ctx.openrouter.script(say("Noted on retry."));
      await ctx.advance(20_000);
      expect(ctx.openrouter.chats).toHaveLength(calledBefore + 1);
      expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("Cue at 11:01: yawning");
      const [afterRetry] = await ctx.db.select().from(plannerState);
      expect(afterRetry!.pendingSince).toBeNull();
    });

    it("re-marks an event turn when the key is removed between readiness and prepare", async () => {
      const { token, familyId } = await withPlan();
      const log: string[] = [];
      ctx.useDeps({
        db: recording(ctx.db, log, {
          afterClaim: async () => {
            await ctx.db
              .update(family)
              .set({ openrouterKeyEncrypted: null })
              .where(eq(family.id, familyId));
          },
        }),
      });

      ctx.setNow(utc("11:01"));
      const calledBefore = ctx.openrouter.chats.length;
      const cue = event("cue", at("11:01"), { kind: "yawning" });
      await push(token, [cue]);

      expect(ctx.openrouter.chats).toHaveLength(calledBefore);
      const [state] = await ctx.db.select().from(plannerState);
      expect(state!.leaseUntil).toBeNull();
      expect(state!.pendingSince).not.toBeNull();
      expect(state!.pendingEventIds).toContain(cue.id);
    });

    it("re-marks a pending replan when prepare throws after the claim, and runs on retry", async () => {
      const { token } = await withPlan();
      ctx.setNow(new Date(Date.parse(utc("11:00")) + 10_000).toISOString());
      const calledBefore = ctx.openrouter.chats.length;
      const cue = event("cue", at("11:00"), { kind: "yawning" });
      await push(token, [cue]);

      const log: string[] = [];
      ctx.useDeps({
        db: recording(ctx.db, log, { failPlanReadAfterClaim: new Error("transient db error") }),
      });

      await expect(ctx.advance(20_000)).rejects.toThrow("transient db error");
      expect(ctx.openrouter.chats).toHaveLength(calledBefore);
      const [afterFail] = await ctx.db.select().from(plannerState);
      expect(afterFail!.leaseUntil).toBeNull();
      expect(afterFail!.pendingSince).not.toBeNull();
      expect(afterFail!.pendingEventIds).toContain(cue.id);

      // The re-scheduled retry runs after the debounce window and sees the event.
      ctx.useDeps({ db: ctx.db });
      ctx.openrouter.script(say("Noted on retry."));
      await ctx.advance(20_000);
      expect(ctx.openrouter.chats).toHaveLength(calledBefore + 1);
      expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain("Cue at 11:00: yawning");
      const [afterRetry] = await ctx.db.select().from(plannerState);
      expect(afterRetry!.pendingSince).toBeNull();
    });

    it("re-marks a pending replan when the key is removed between readiness and prepare", async () => {
      const { token, familyId } = await withPlan();
      ctx.setNow(new Date(Date.parse(utc("11:00")) + 10_000).toISOString());
      const calledBefore = ctx.openrouter.chats.length;
      const cue = event("cue", at("11:00"), { kind: "yawning" });
      await push(token, [cue]);

      const log: string[] = [];
      ctx.useDeps({
        db: recording(ctx.db, log, {
          afterClaim: async () => {
            await ctx.db
              .update(family)
              .set({ openrouterKeyEncrypted: null })
              .where(eq(family.id, familyId));
          },
        }),
      });

      await ctx.advance(20_000);
      expect(ctx.openrouter.chats).toHaveLength(calledBefore);
      const [state] = await ctx.db.select().from(plannerState);
      expect(state!.leaseUntil).toBeNull();
      expect(state!.pendingSince).not.toBeNull();
      expect(state!.pendingEventIds).toContain(cue.id);
    });

    it("stops after one retry under a persistent prepare failure from an event turn", async () => {
      // Re-review of #40: a persistent failure must not retry every 20 s forever.
      const { token } = await withPlan();
      const log: string[] = [];
      ctx.useDeps({
        db: recording(ctx.db, log, {
          failEveryPlanReadAfterClaim: new Error("persistent db error"),
        }),
      });
      const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
      try {
        ctx.setNow(utc("11:01"));
        const calledBefore = ctx.openrouter.chats.length;
        const cue = event("cue", at("11:01"), { kind: "yawning" });
        await push(token, [cue]);

        // First retry runs at +20 s, fails again, logs giving up, and clears the pending mark.
        await expect(ctx.advance(20_000)).rejects.toThrow("persistent db error");
        const [afterRetry] = await ctx.db.select().from(plannerState);
        expect(afterRetry!.leaseUntil).toBeNull();
        expect(afterRetry!.pendingSince).toBeNull();
        expect(afterRetry!.pendingEventIds).toEqual([]);
        expect(errorSpy.mock.calls.some((args) => String(args[0]).includes("giving up"))).toBe(
          true,
        );

        // Further time passing triggers no more retries or planner_state writes.
        const writesAfterRetry = log.filter((entry) => entry === "write planner_state").length;
        for (let i = 0; i < 5; i += 1) {
          await ctx.advance(20_000);
        }
        expect(log.filter((entry) => entry === "write planner_state").length).toBe(
          writesAfterRetry,
        );
        expect(ctx.openrouter.chats).toHaveLength(calledBefore);
      } finally {
        errorSpy.mockRestore();
      }
    });

    it("stops after one retry under a persistent prepare failure from a debounced replan", async () => {
      const { token } = await withPlan();
      ctx.setNow(new Date(Date.parse(utc("11:00")) + 10_000).toISOString());
      const calledBefore = ctx.openrouter.chats.length;
      await push(token, [event("cue", at("11:00"), { kind: "yawning" })]);

      const log: string[] = [];
      ctx.useDeps({
        db: recording(ctx.db, log, {
          failEveryPlanReadAfterClaim: new Error("persistent db error"),
        }),
      });
      const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
      try {
        // Attempt 1 (the debounced replan) fails and re-marks once.
        await expect(ctx.advance(20_000)).rejects.toThrow("persistent db error");
        expect((await ctx.db.select().from(plannerState))[0]!.pendingSince).not.toBeNull();

        // Retry fails, logs giving up, and does not re-mark again.
        await expect(ctx.advance(20_000)).rejects.toThrow("persistent db error");
        const [afterRetry] = await ctx.db.select().from(plannerState);
        expect(afterRetry!.leaseUntil).toBeNull();
        expect(afterRetry!.pendingSince).toBeNull();
        expect(afterRetry!.pendingEventIds).toEqual([]);

        const writesAfterRetry = log.filter((entry) => entry === "write planner_state").length;
        for (let i = 0; i < 5; i += 1) {
          await ctx.advance(20_000);
        }
        expect(log.filter((entry) => entry === "write planner_state").length).toBe(
          writesAfterRetry,
        );
        expect(ctx.openrouter.chats).toHaveLength(calledBefore);
      } finally {
        errorSpy.mockRestore();
      }
    });

    it("logs with console.error when re-marking fails, without hiding the prepare error", async () => {
      const { token } = await withPlan();
      ctx.setNow(new Date(Date.parse(utc("11:00")) + 10_000).toISOString());
      await push(token, [event("cue", at("11:00"), { kind: "yawning" })]);

      const log: string[] = [];
      ctx.useDeps({
        db: recording(ctx.db, log, {
          failPlanReadAfterClaim: new Error("prepare boom"),
          failMarkPendingAfterError: new Error("restore boom"),
        }),
      });
      const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
      try {
        await expect(ctx.advance(20_000)).rejects.toThrow("prepare boom");
        expect(
          errorSpy.mock.calls.some((args) =>
            args.some((arg) => String(arg).includes("restore boom")),
          ),
        ).toBe(true);
      } finally {
        errorSpy.mockRestore();
      }
    });
  });
});
