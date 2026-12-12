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

import { request, setupApi } from "../harness";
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
    failTableReadAfterClaim?: { table: string; error: Error; once?: boolean };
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
  const wrapDb = (raw: object, inTx: boolean): object =>
    new Proxy(raw, {
      get(target, key) {
        if (key === "transaction" && !inTx) {
          return async (cb: (tx: unknown) => Promise<unknown>, ...rest: unknown[]) => {
            const wasClaimed = claimed;
            const result = await (target as Db).transaction(
              (tx) => cb(wrapDb(tx as unknown as object, true)),
              ...(rest as []),
            );
            if (!wasClaimed && claimed && !hookRan && hooks.afterClaim) {
              hookRan = true;
              await hooks.afterClaim();
            }
            return result;
          };
        }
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
            const builder = (target as Db).insert(table as never);
            if (name === "planner_state" && !claimed) {
              claimed = true;
              if (!inTx && hooks.afterClaim) return wrapInsertChain(builder);
            }
            return builder;
          };
        }
        if (key === "select") {
          return (...args: unknown[]) => {
            const builder = ((target as Db).select as (...fields: unknown[]) => object)(...args);
            return new Proxy(builder, {
              get(inner, innerKey) {
                if (innerKey !== "from") return bound(inner, innerKey);
                return (table: Table) => {
                  const name = getTableName(table);
                  log.push(`read ${name}`);
                  if (claimed) {
                    if (name === "plan" && hooks.failEveryPlanReadAfterClaim) {
                      failedRead = true;
                      throw hooks.failEveryPlanReadAfterClaim;
                    }
                    if (name === "plan" && !failedRead && hooks.failPlanReadAfterClaim) {
                      failedRead = true;
                      throw hooks.failPlanReadAfterClaim;
                    }
                    if (
                      hooks.failTableReadAfterClaim &&
                      name === hooks.failTableReadAfterClaim.table &&
                      (!hooks.failTableReadAfterClaim.once || !failedRead)
                    ) {
                      failedRead = true;
                      throw hooks.failTableReadAfterClaim.error;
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
    });
  return wrapDb(db, false) as Db;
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

    it("keeps GET /api/plan returning 200 and enforces the retry cap across app pulls", async () => {
      // Re-review of #40: an app pull at replanAt must not answer 500 when a pending replan's
      // prepare fails (e.g. model_price read), nor reset the retry cap across pulls.
      const { token } = await withPlan();
      const log: string[] = [];
      ctx.useDeps({
        db: recording(ctx.db, log, {
          failTableReadAfterClaim: {
            table: "model_price",
            error: new Error("model_price down"),
          },
        }),
      });
      const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
      try {
        ctx.setNow(utc("11:01"));
        const calledBefore = ctx.openrouter.chats.length;
        const pushed = await push(token, [event("cue", at("11:01"), { kind: "yawning" })]);
        expect(pushed.status).toBe(200);
        expect(pushed.body.update.replanAt).toBeDefined();

        // First pull at replanAt (+20 s) runs the one retry, catches prepare's error, returns
        // 200 with the current plan, gives up, and clears the pending mark (no replanAt).
        const start = Date.parse(utc("11:01"));
        ctx.setNow(new Date(start + 20_000).toISOString());
        const pull1 = await request("GET", "/api/plan", { token });
        expect(pull1.status).toBe(200);
        expect(pull1.body.plan.status).toBe("fresh");
        expect(pull1.body.replanAt).toBeUndefined();

        const [afterPull] = await ctx.db.select().from(plannerState);
        expect(afterPull!.leaseUntil).toBeNull();
        expect(afterPull!.pendingSince).toBeNull();
        expect(afterPull!.pendingEventIds).toEqual([]);
        expect(afterPull!.pendingFailures).toBe(0);

        // Further pulls every 20 s answer 200 with zero extra planner_state writes or claims.
        const writesAfterCap = log.filter((entry) => entry === "write planner_state").length;
        for (let i = 2; i <= 6; i += 1) {
          ctx.setNow(new Date(start + i * 20_000).toISOString());
          const pull = await request("GET", "/api/plan", { token });
          expect(pull.status).toBe(200);
          expect(pull.body.plan.status).toBe("fresh");
          expect(pull.body.replanAt).toBeUndefined();
        }
        expect(log.filter((entry) => entry === "write planner_state").length).toBe(writesAfterCap);
        expect(ctx.openrouter.chats).toHaveLength(calledBefore);
      } finally {
        errorSpy.mockRestore();
      }
    });

    it("resets the persisted failure count after a successful retry so later failures still retry", async () => {
      const { token } = await withPlan();
      const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
      try {
        // First transient failure: re-marks once, then succeeds on pull at +20 s.
        ctx.useDeps({
          db: recording(ctx.db, [], {
            failTableReadAfterClaim: {
              table: "model_price",
              error: new Error("model_price blip 1"),
              once: true,
            },
          }),
        });
        ctx.setNow(utc("11:01"));
        const calledBefore = ctx.openrouter.chats.length;
        const cue1 = event("cue", at("11:01"), { kind: "yawning" });
        await push(token, [cue1]);
        expect((await ctx.db.select().from(plannerState))[0]!.pendingFailures).toBe(1);

        ctx.useDeps({ db: ctx.db });
        ctx.openrouter.script(say("First retry ok."));
        ctx.setNow(new Date(Date.parse(utc("11:01")) + 20_000).toISOString());
        const pull1 = await request("GET", "/api/plan", { token });
        expect(pull1.status).toBe(200);
        expect(ctx.openrouter.chats).toHaveLength(calledBefore + 1);
        expect((await ctx.db.select().from(plannerState))[0]!.pendingFailures).toBe(0);

        // Second transient failure later: must still get its one retry (counter was reset).
        ctx.useDeps({
          db: recording(ctx.db, [], {
            failTableReadAfterClaim: {
              table: "model_price",
              error: new Error("model_price blip 2"),
              once: true,
            },
          }),
        });
        ctx.setNow(utc("11:02"));
        const cue2 = event("cue", at("11:02"), { kind: "eye_rubbing" });
        await push(token, [cue2]);
        const [afterSecondFail] = await ctx.db.select().from(plannerState);
        expect(afterSecondFail!.pendingSince).not.toBeNull();
        expect(afterSecondFail!.pendingEventIds).toContain(cue2.id);

        ctx.useDeps({ db: ctx.db });
        ctx.openrouter.script(say("Second retry ok."));
        ctx.setNow(new Date(Date.parse(utc("11:02")) + 20_000).toISOString());
        const pull2 = await request("GET", "/api/plan", { token });
        expect(pull2.status).toBe(200);
        expect(ctx.openrouter.chats).toHaveLength(calledBefore + 2);
        expect(String(ctx.openrouter.chats.at(-1)!.last.content)).toContain(
          "Cue at 11:02: eye rubbing",
        );
      } finally {
        errorSpy.mockRestore();
      }
    });

    it("resets pendingFailures after a successful manual replan (POST /api/plan)", async () => {
      // Review of #44, nice-to-have 1.
      const { token } = await withPlan();
      const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
      try {
        ctx.useDeps({
          db: recording(ctx.db, [], {
            failTableReadAfterClaim: {
              table: "model_price",
              error: new Error("model_price blip 1"),
              once: true,
            },
          }),
        });
        ctx.setNow(utc("11:01"));
        await push(token, [event("cue", at("11:01"), { kind: "yawning" })]);
        expect((await ctx.db.select().from(plannerState))[0]!.pendingFailures).toBe(1);

        // A manual re-plan succeeds and must reset pendingFailures to 0.
        ctx.useDeps({ db: ctx.db });
        ctx.setNow(new Date(Date.parse(utc("11:01")) + 5_000).toISOString());
        ctx.openrouter.script(calls(plan(NAP), reply("Fresh plan.")));
        const manual = await request("POST", "/api/plan", {
          token,
          body: { reason: "manual" },
        });
        expect(manual.status).toBe(200);
        expect((await ctx.db.select().from(plannerState))[0]!.pendingFailures).toBe(0);

        // A new event 9 minutes later with one transient failure must still get its retry.
        ctx.useDeps({
          db: recording(ctx.db, [], {
            failTableReadAfterClaim: {
              table: "model_price",
              error: new Error("model_price blip 2"),
              once: true,
            },
          }),
        });
        ctx.setNow(utc("11:10"));
        const calledBefore = ctx.openrouter.chats.length;
        const cue2 = event("cue", at("11:10"), { kind: "eye_rubbing" });
        await push(token, [cue2]);
        const [afterSecondFail] = await ctx.db.select().from(plannerState);
        expect(afterSecondFail!.pendingSince).not.toBeNull();
        expect(afterSecondFail!.pendingEventIds).toContain(cue2.id);
        expect(afterSecondFail!.pendingFailures).toBe(1);

        ctx.useDeps({ db: ctx.db });
        ctx.openrouter.script(say("Retried after manual replan."));
        await ctx.advance(20_000);
        expect(ctx.openrouter.chats).toHaveLength(calledBefore + 1);
      } finally {
        errorSpy.mockRestore();
      }
    });

    it("resets pendingFailures after a successful chat turn (POST /api/chat)", async () => {
      // Review of #44, nice-to-have 1.
      const { token } = await withPlan();
      const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
      try {
        ctx.useDeps({
          db: recording(ctx.db, [], {
            failTableReadAfterClaim: {
              table: "model_price",
              error: new Error("model_price blip 1"),
              once: true,
            },
          }),
        });
        ctx.setNow(utc("11:01"));
        await push(token, [event("cue", at("11:01"), { kind: "yawning" })]);
        expect((await ctx.db.select().from(plannerState))[0]!.pendingFailures).toBe(1);

        // A chat turn succeeds and must reset pendingFailures to 0.
        ctx.useDeps({ db: ctx.db });
        ctx.openrouter.script(say("He looks good for a nap soon."));
        const chatted = await request("POST", "/api/chat", {
          token,
          body: { text: "How is he doing?" },
        });
        expect(chatted.status).toBe(200);
        expect((await ctx.db.select().from(plannerState))[0]!.pendingFailures).toBe(0);
      } finally {
        errorSpy.mockRestore();
      }
    });
  });
});
