/**
 * Keeps the scheduled nudges in step with the plan.
 *
 * After every saved plan, and after an answer of the parent, the pending nudges are compared
 * with the points of the newest plan: a nudge whose kind and time did not change stays, the
 * others are cancelled in QStash, and new points are published. One QStash message per nudge
 * calls `POST /api/jobs/nudge` at its time (fire.ts).
 *
 * QStash is not the source of truth. The `nudge` row is: a message that arrives for a row
 * that is no longer `pending` does nothing, so a cancel that fails is harmless.
 */
import { and, desc, eq, gte, inArray, lt, ne, or, sql } from "drizzle-orm";

import type { ApnsClient } from "../push/apns";
import type { Db, Tx } from "../db/client";
import { baby, family, nudge, plan } from "../db/schema";
import { getDeps, type Deps } from "../deps";
import type { QStashClient } from "../qstash";

import { KIND_RULES, nudgeCopy } from "./kinds";
import { matchingPoint, planPoints, planRows, rowForSleep, type PlanPoint } from "./points";
import { mayFire } from "./policy";
import { readHistory, readSleepState, subjectOf } from "./subject";

export const NUDGE_JOB_PATH = "/api/jobs/nudge";
/**
 * A point up to this long in the past still gets its nudge, at once: a plan takes the model
 * up to 30 s to make, and a point must not be lost because it passed in that time.
 */
export const GRACE_MS = 90_000;
/** A point the new plan puts this much later, or more, has moved. Less is "now". */
export const MOVED_AFTER_MS = 60_000;
/** Nudge rows are the memory of the no-nag rules. No rule looks back further than a day. */
export const KEEP_MS = 14 * 86_400_000;

/** What the nudges need of a plan: the stored row, or the planner's `SavedPlan`. */
export interface PlanRecord {
  id: string;
  rows: unknown;
  createdAt: Date;
}
export type NudgeRecord = typeof nudge.$inferSelect;

/** What the nudges need from outside. All three, or nothing is scheduled or sent. */
export interface NudgeServices {
  qstash: QStashClient;
  apns: ApnsClient;
  /** The URL QStash calls for a nudge. */
  jobUrl: string;
}

export function nudgeServices(deps: Deps): NudgeServices | undefined {
  const { qstash, apns, publicBaseUrl } = deps;
  if (!qstash || !apns || !publicBaseUrl) return undefined;
  return { qstash, apns, jobUrl: publicBaseUrl + NUDGE_JOB_PATH };
}

/** One sync at a time per baby. Held to the end of the transaction. */
export async function lockNudges(tx: Tx, babyId: string): Promise<void> {
  await tx.execute(sql`SELECT pg_advisory_xact_lock(hashtextextended(${`nudges:${babyId}`}, 0))`);
}

export async function latestPlan(db: Db | Tx, babyId: string): Promise<PlanRecord | undefined> {
  const [row] = await db
    .select()
    .from(plan)
    .where(eq(plan.babyId, babyId))
    .orderBy(desc(plan.createdAt))
    .limit(1);
  return row;
}

export async function familyOfBaby(
  db: Db | Tx,
  babyId: string,
): Promise<{ familyId: string; timeZone: string } | undefined> {
  const [row] = await db
    .select({ familyId: family.id, timeZone: family.timeZone })
    .from(baby)
    .innerJoin(family, eq(family.id, baby.familyId))
    .where(eq(baby.id, babyId))
    .limit(1);
  return row;
}

export interface SyncResult {
  /** False when QStash, APNs or the public URL is not configured: nothing was done. */
  configured: boolean;
  kept: number;
  scheduled: number;
  cancelled: number;
}

/**
 * Brings the pending nudges of a baby in step with a plan: `saved` when the planner has just
 * saved one, or else the newest stored plan.
 */
export async function syncNudges(babyId: string, saved?: PlanRecord): Promise<SyncResult> {
  const deps = getDeps();
  const services = nudgeServices(deps);
  if (!services) return { configured: false, kept: 0, scheduled: 0, cancelled: 0 };
  const { db } = deps;
  const now = deps.now();

  const diff = await db.transaction(async (tx) => {
    await lockNudges(tx, babyId);
    const home = await familyOfBaby(tx, babyId);
    const newest = await latestPlan(tx, babyId);
    // A newer plan has its own sync. Running this one after it would bring old times back.
    if (saved && newest && newest.createdAt.getTime() > saved.createdAt.getTime()) return undefined;
    const current = saved ?? newest;
    if (!home || !current) return undefined;

    const rows = planRows(current.rows);
    let points = planPoints(rows).filter((point) => point.at.getTime() > now.getTime() - GRACE_MS);

    // For the sleep in progress more is known now: he needs no "put him down" for it, and a
    // wake prompt the no-nag rules already forbid is not scheduled.
    const state = await readSleepState(tx, babyId, now);
    const sleepRow = state.open && rowForSleep(rows, state.open);
    const found = subjectOf("should_wake", state, babyId);
    if (sleepRow && "subject" in found) {
      const history = await readHistory(tx, babyId, found.subject);
      points = points.filter((point) => {
        if (point.rowId !== sleepRow.id) return true;
        if (KIND_RULES[point.kind].group === "down") return false;
        if (KIND_RULES[point.kind].group !== "wake") return true;
        return mayFire({ kind: point.kind, origin: "plan" }, history, point.at).send;
      });
    }

    const live = await tx
      .select()
      .from(nudge)
      .where(
        and(
          eq(nudge.babyId, babyId),
          ne(nudge.status, "cancelled"),
          or(
            inArray(nudge.status, ["pending", "firing"]),
            gte(nudge.fireAt, new Date(now.getTime() - GRACE_MS)),
          ),
        ),
      );

    // A job that is re-making the plan right now (fire.ts) looks for its point in the new
    // plan. If the point moved later, the nudge made here takes its place, and must not
    // re-make the plan again at its own time. If not, the job sends the alert itself.
    const continued = new Set<PlanPoint>();
    const sentByJob = new Set<PlanPoint>();
    for (const firing of live) {
      if (firing.status !== "firing" || firing.origin !== "plan") continue;
      const match = matchingPoint(points, firing);
      if (!match) continue;
      const moved = match.at.getTime() - now.getTime() > MOVED_AFTER_MS;
      (moved ? continued : sentByJob).add(match);
    }

    const kept = new Set<string>();
    const created: NudgeRecord[] = [];
    for (const point of points) {
      if (sentByJob.has(point)) continue;
      const same = live.find(
        (row) =>
          row.origin === "plan" &&
          row.kind === point.kind &&
          row.fireAt.getTime() === point.at.getTime(),
      );
      if (same) {
        kept.add(same.id);
        if (
          same.status === "pending" &&
          (same.planId !== current.id || same.rowId !== point.rowId)
        ) {
          await tx
            .update(nudge)
            .set({ planId: current.id, rowId: point.rowId })
            .where(eq(nudge.id, same.id));
        }
        continue;
      }
      const copy = nudgeCopy(point.kind, point.at, home.timeZone);
      const [row] = await tx
        .insert(nudge)
        .values({
          babyId,
          planId: current.id,
          rowId: point.rowId,
          fireAt: point.at,
          kind: point.kind,
          origin: "plan",
          title: copy.title,
          text: copy.body,
          status: "pending",
          replanned: continued.has(point),
          createdAt: now,
        })
        .returning();
      created.push(row!);
    }

    // Pending nudges the new plan no longer has. One whose time has come is left to its job.
    const dropped = live.filter(
      (row) =>
        row.status === "pending" &&
        row.origin === "plan" &&
        !kept.has(row.id) &&
        row.fireAt.getTime() > now.getTime(),
    );
    if (dropped.length > 0) {
      await tx
        .update(nudge)
        .set({ status: "cancelled", detail: "replaced by a newer plan" })
        .where(
          and(
            inArray(
              nudge.id,
              dropped.map((row) => row.id),
            ),
            eq(nudge.status, "pending"),
          ),
        );
    }

    // A snooze is the parent's own request: it stays, and follows the newest plan.
    await tx
      .update(nudge)
      .set({ planId: current.id })
      .where(
        and(eq(nudge.babyId, babyId), eq(nudge.status, "pending"), eq(nudge.origin, "snooze")),
      );

    await tx
      .delete(nudge)
      .where(and(eq(nudge.babyId, babyId), lt(nudge.fireAt, new Date(now.getTime() - KEEP_MS))));

    // A nudge an earlier sync stored but could not publish (QStash was down) gets another try.
    const unpublished = live.filter(
      (row) => row.status === "pending" && row.qstashId === null && kept.has(row.id),
    );
    return { publish: [...created, ...unpublished], cancel: dropped, kept: kept.size };
  });
  if (!diff) return { configured: true, kept: 0, scheduled: 0, cancelled: 0 };

  // QStash is called after the commit, so no transaction waits on the network.
  const scheduled = await publishNudges(db, services, diff.publish);
  await cancelMessages(services, diff.cancel);
  return { configured: true, kept: diff.kept, scheduled, cancelled: diff.cancel.length };
}

/** Publishes one QStash message per nudge and stores its id. Returns how many were published. */
export async function publishNudges(
  db: Db,
  services: NudgeServices,
  rows: NudgeRecord[],
): Promise<number> {
  const results = await Promise.all(
    rows.map(async (row) => {
      try {
        const messageId = await services.qstash.publish({
          url: services.jobUrl,
          body: JSON.stringify({ nudgeId: row.id }),
          notBefore: row.fireAt,
          deduplicationId: `nudge-${row.id}`,
        });
        await db.update(nudge).set({ qstashId: messageId }).where(eq(nudge.id, row.id));
        return true;
      } catch (error) {
        // The row stays pending without a message; the next sync publishes it again.
        console.error(`nudge ${row.id}: could not be scheduled`, error);
        return false;
      }
    }),
  );
  return results.filter(Boolean).length;
}

/** Removes the QStash messages of cancelled nudges. A failure only costs one wasted delivery. */
export async function cancelMessages(services: NudgeServices, rows: NudgeRecord[]): Promise<void> {
  await Promise.all(
    rows.map(async (row) => {
      if (!row.qstashId) return;
      try {
        await services.qstash.cancel(row.qstashId);
      } catch (error) {
        console.error(`nudge ${row.id}: its QStash message could not be cancelled`, error);
      }
    }),
  );
}

/** Cancels pending nudges by id, in the database and in QStash. */
export async function cancelNudges(
  db: Db,
  services: NudgeServices,
  rows: NudgeRecord[],
  detail: string,
): Promise<void> {
  if (rows.length === 0) return;
  const cancelled = await db
    .update(nudge)
    .set({ status: "cancelled", detail })
    .where(
      and(
        inArray(
          nudge.id,
          rows.map((row) => row.id),
        ),
        eq(nudge.status, "pending"),
      ),
    )
    .returning();
  await cancelMessages(services, cancelled);
}
