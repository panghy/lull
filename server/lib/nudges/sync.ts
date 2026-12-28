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
import { and, asc, desc, eq, gte, inArray, isNull, lt, ne, or, sql } from "drizzle-orm";

import { resolveEntitlement } from "../billing/entitlement";
import type { ApnsClient } from "../push/apns";
import type { Db, Tx } from "../db/client";
import {
  baby,
  family,
  member,
  nudge,
  plan,
  type DreamFeedPreference,
  type VolumeUnit,
} from "../db/schema";
import { getDeps, type Deps } from "../deps";
import { visibleLength, writtenName, type BabyNaming } from "../pronoun";
import { failureCallbackUrl, type QStashClient } from "../qstash";

import { feedPrepCopy, KIND_RULES, MAX_NAME_IN_ALERT, nudgeCopy } from "./kinds";
import {
  coveredFeedRowIds,
  feedPrepPoints,
  findFeedPrepRowForNudge,
  isBottlePrepRow,
  isFeedPrepSkipped,
  isSameFeedPrepSlot,
  matchingPoint,
  planPoints,
  planRows,
  rowForSleep,
  sleepSatisfiesPutDown,
  type PlanPoint,
  type PlanRowTimes,
} from "./points";
import { mayFire } from "./policy";
import {
  readHasBottleVolumeHistory,
  readHistory,
  readRecentFeedPrepSkips,
  readRecentFeeds,
  readSleepState,
  subjectOf,
  type SleepState,
} from "./subject";

export const NUDGE_JOB_PATH = "/api/jobs/nudge";
/**
 * A point up to this long in the past still gets its nudge, at once: a plan takes the model
 * up to 30 s to make, and a point must not be lost because it passed in that time.
 */
export const GRACE_MS = 90_000;
/** A point the new plan puts this much later, or more, has moved. Less is "now". */
export const MOVED_AFTER_MS = 60_000;
/** A job that runs this long after its time (QStash retries) no longer sends. */
export const TOO_LATE_MS = 20 * 60_000;
/** A claim older than this was left by a job that died. Another delivery may take it. */
export const CLAIM_MS = 2 * 60_000;
/** An act point the plan puts up to this long in the past still gets its alert, once. */
export const OVERDUE_MS = 2 * 3_600_000;
/** Nudge rows are the memory of the no-nag rules. No rule looks back further than a day. */
export const KEEP_MS = 14 * 86_400_000;

/** What the nudges need of a plan: the stored row, or the planner's `SavedPlan`. */
export interface PlanRecord {
  id: string;
  seq?: number;
  rows: unknown;
  logRev: number;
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

/**
 * Server kill switch for `feed_prep` pushes. When true, the server skips scheduling/firing
 * `feed_prep` nudges and cancels pending ones; v1.1.4+ clients fall back to local reminders.
 */
export function isFeedPrepPushesDisabled(
  deps: Pick<Deps, "feedPrepPushesDisabled"> = getDeps(),
): boolean {
  if (deps.feedPrepPushesDisabled !== undefined) return deps.feedPrepPushesDisabled;
  const raw = process.env.LULL_FEED_PREP_PUSHES_DISABLED;
  return raw === "1" || raw === "true";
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
    .orderBy(desc(plan.seq))
    .limit(1);
  return row;
}

function usableAlertName(name: string | null): string | null {
  const written = writtenName(name);
  return written !== "" && visibleLength(written) <= MAX_NAME_IN_ALERT ? written : null;
}

export async function familyOfBaby(
  db: Db | Tx,
  babyId: string,
): Promise<
  | ({
      familyId: string;
      timeZone: string;
      volumeUnit: VolumeUnit;
      dreamFeed: DreamFeedPreference | null;
      alertPrefix?: string;
    } & BabyNaming)
  | undefined
> {
  const [row] = await db
    .select({
      familyId: family.id,
      timeZone: family.timeZone,
      volumeUnit: family.volumeUnit,
      name: baby.name,
      pronoun: baby.pronoun,
      dreamFeed: baby.dreamFeed,
    })
    .from(baby)
    .innerJoin(family, eq(family.id, baby.familyId))
    .where(eq(baby.id, babyId))
    .limit(1);
  if (!row) return undefined;

  const siblings = await db
    .select({ id: baby.id, name: baby.name })
    .from(baby)
    .where(eq(baby.familyId, row.familyId))
    .orderBy(asc(baby.createdAt), asc(baby.id));
  if (siblings.length < 2) return row;

  const ownName = usableAlertName(row.name);
  if (ownName) return { ...row, alertPrefix: ownName };

  let unnamedOrdinal = 0;
  for (const sibling of siblings) {
    if (usableAlertName(sibling.name) === null) unnamedOrdinal += 1;
    if (sibling.id === babyId) break;
  }
  return {
    ...row,
    alertPrefix: unnamedOrdinal <= 1 ? "Baby" : `Baby ${unnamedOrdinal}`,
  };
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
    if (
      saved &&
      newest &&
      (saved.seq !== undefined && newest.seq !== undefined
        ? newest.seq > saved.seq
        : newest.createdAt.getTime() > saved.createdAt.getTime())
    ) {
      return undefined;
    }
    const current = saved ?? newest;
    if (!home) return undefined;

    // Defense-in-depth: lapsed/free families get no scheduled nudges; cancel any leftover pending ones.
    const entitlement = await resolveEntitlement(tx, home.familyId, now);
    if (!entitlement.isActive) {
      const pending = await tx
        .select()
        .from(nudge)
        .where(and(eq(nudge.babyId, babyId), eq(nudge.status, "pending")));
      if (pending.length > 0) {
        await tx
          .update(nudge)
          .set({ status: "cancelled", detail: "subscription lapsed" })
          .where(
            and(
              inArray(
                nudge.id,
                pending.map((row) => row.id),
              ),
              eq(nudge.status, "pending"),
            ),
          );
      }
      return {
        kept: 0,
        publish: [] as NudgeRecord[],
        publishAgain: [] as NudgeRecord[],
        cancel: pending,
      };
    }
    if (!current) return undefined;

    const rows = planRows(current.rows);
    const dreamFeedOpen = home.dreamFeed === "open";
    const feedPrepDisabled = isFeedPrepPushesDisabled(deps);
    const optedInMembers = feedPrepDisabled
      ? []
      : await tx
          .select({ id: member.id, feedPrepLeadMin: member.feedPrepLeadMin })
          .from(member)
          .where(and(eq(member.familyId, home.familyId), eq(member.feedPrepEnabled, true)));
    const optedInMemberIds = new Set(optedInMembers.map((m) => m.id));
    const feeds =
      dreamFeedOpen || optedInMembers.length > 0
        ? await readRecentFeeds(tx, babyId, now, current.logRev)
        : [];
    const hasBottleHistory =
      optedInMembers.length > 0 ? await readHasBottleVolumeHistory(tx, babyId, now) : false;
    const feedPrepSkips =
      optedInMembers.length > 0 ? await readRecentFeedPrepSkips(tx, babyId, now) : [];
    const coveredFeeds = coveredFeedRowIds(rows, feeds, dreamFeedOpen);

    let points = planPoints(rows, { dreamFeedOpen, feeds }).filter(
      (point) => point.at.getTime() > now.getTime() - GRACE_MS,
    );
    const prepPoints =
      optedInMembers.length > 0
        ? feedPrepPoints(rows, {
            babyId,
            now,
            graceMs: GRACE_MS,
            members: optedInMembers,
            hasBottleHistory,
            volumeUnit: home.volumeUnit,
            dreamFeedOpen,
            feeds,
            skippedDecisions: feedPrepSkips,
          })
        : [];

    // For the sleep in progress more is known now: he needs no "put him down" for it, and a
    // wake prompt the no-nag rules already forbid is not scheduled. Also skip `must_put_down`
    // for a row whose own real sleep already ran across `mustDownBy`.
    const state = await readSleepState(tx, babyId, now);
    const rowsById = new Map(rows.map((row) => [row.id, row]));
    points = points.filter((point) => {
      if (point.kind !== "must_put_down") return true;
      const matched = rowsById.get(point.rowId);
      return !(matched && sleepSatisfiesPutDown(rows, matched, state.recentSleeps));
    });
    const sleepRow = state.open && rowForSleep(rows, state.open);
    const found = subjectOf("should_wake", state, babyId);
    if (sleepRow && "subject" in found) {
      const history = await readHistory(tx, babyId, found.subject);
      points = points.filter((point) => {
        if (point.rowId !== sleepRow.id) return true;
        if (KIND_RULES[point.kind].group === "down") return false;
        if (KIND_RULES[point.kind].group !== "wake") return true;
        return mayFire({ kind: point.kind, origin: "plan", rowId: point.rowId }, history, point.at)
          .send;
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

    // A claim that is older than two minutes was left by a job that died. Its nudge gets a
    // new message, or is closed when its time is long past.
    for (const row of live) {
      const claimedAt = row.claimedAt?.getTime() ?? 0;
      if (row.status !== "firing" || now.getTime() - claimedAt <= CLAIM_MS) continue;
      const late = now.getTime() - row.fireAt.getTime() > TOO_LATE_MS;
      row.status = late ? "skipped" : "pending";
      row.detail = late ? "its job died" : row.detail;
      row.claimedAt = null;
      row.qstashId = late ? row.qstashId : null;
      await tx
        .update(nudge)
        .set({ status: row.status, detail: row.detail, claimedAt: null, qstashId: row.qstashId })
        .where(and(eq(nudge.id, row.id), eq(nudge.status, "firing")));
    }

    // A hard limit the plan puts in the past (a back-dated sleep, a shifted plan): the alert
    // is due now, if none went for it and none is on its way.
    const overdue = overdueActPoint(rows, state, now);
    if (overdue) {
      const found = subjectOf(overdue.kind, state, babyId);
      const history = "subject" in found ? await readHistory(tx, babyId, found.subject) : undefined;
      const onItsWay = live.some(
        (row) =>
          row.kind === overdue.kind &&
          (row.status === "firing" ||
            (row.status === "pending" && row.fireAt.getTime() <= now.getTime())),
      );
      const dueNow =
        history !== undefined &&
        !onItsWay &&
        !points.some((point) => point.kind === overdue.kind && point.rowId === overdue.rowId) &&
        !history.sent.some((sent) => sent.kind === overdue.kind) &&
        mayFire({ kind: overdue.kind, origin: "plan", rowId: overdue.rowId }, history, now).send;
      if (dueNow) points.unshift({ ...overdue, at: now });
    }

    // A job that is re-making the plan right now (fire.ts) looks for its point in the new
    // plan. If the point moved later, the nudge made here takes its place, and must not
    // re-make the plan again at its own time. If not, the job sends the alert itself.
    const continued = new Set<PlanPoint>();
    const sentByJob = new Set<PlanPoint>();
    for (const firing of live) {
      if (firing.status !== "firing" || firing.origin !== "plan" || firing.kind === "feed_prep") {
        continue;
      }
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
          row.memberId === null &&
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
      const copy = nudgeCopy(point.kind, point.at, home.timeZone, home, {
        alertPrefix: home.alertPrefix,
      });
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
          // No re-plan at its time: the plan was re-made for it just now, or is brand new.
          replanned: continued.has(point) || point.at.getTime() <= now.getTime(),
          createdAt: now,
        })
        .returning();
      created.push(row!);
    }

    // Per-caregiver `feed_prep` nudges: diff by `(memberId, kind, origin, fireAt, slot)` so
    // changing Member A's prefs never cancels Member B's nudges, and never re-schedule a slot
    // that was already sent for this member (even after a ±30 min re-plan shift).
    const priorSentPrep =
      prepPoints.length > 0
        ? await tx
            .select({
              memberId: nudge.memberId,
              rowId: nudge.rowId,
              collapseId: nudge.collapseId,
            })
            .from(nudge)
            .where(
              and(
                eq(nudge.babyId, babyId),
                eq(nudge.kind, "feed_prep"),
                eq(nudge.origin, "plan"),
                eq(nudge.status, "sent"),
                inArray(nudge.memberId, [...optedInMemberIds]),
                gte(nudge.sentAt, new Date(now.getTime() - 24 * 3_600_000)),
              ),
            )
        : [];
    for (const point of prepPoints) {
      const same = live.find(
        (row) =>
          row.origin === "plan" &&
          row.kind === "feed_prep" &&
          row.memberId === point.memberId &&
          isSameFeedPrepSlot(row, point) &&
          row.fireAt.getTime() === point.at.getTime(),
      );
      if (same) {
        kept.add(same.id);
        if (
          same.status === "pending" &&
          (same.planId !== current.id ||
            same.rowId !== point.rowId ||
            same.collapseId !== point.collapseId)
        ) {
          await tx
            .update(nudge)
            .set({ planId: current.id, rowId: point.rowId, collapseId: point.collapseId })
            .where(eq(nudge.id, same.id));
        }
        continue;
      }
      if (
        priorSentPrep.some(
          (sent) => sent.memberId === point.memberId && isSameFeedPrepSlot(sent, point),
        )
      ) {
        continue;
      }
      const copy = feedPrepCopy(point.row, home.timeZone, home.volumeUnit, home, {
        alertPrefix: home.alertPrefix,
        hasBottleHistory,
      });
      const [row] = await tx
        .insert(nudge)
        .values({
          babyId,
          memberId: point.memberId,
          planId: current.id,
          rowId: point.rowId,
          fireAt: point.at,
          kind: "feed_prep",
          origin: "plan",
          title: copy.title,
          text: copy.body,
          collapseId: point.collapseId,
          status: "pending",
          replanned: true,
          createdAt: now,
        })
        .returning();
      created.push(row!);
    }

    // Pending nudges the new plan no longer has. One whose time has come is left to its job.
    const droppedPlan = live.filter(
      (row) =>
        row.status === "pending" &&
        row.origin === "plan" &&
        row.kind !== "feed_prep" &&
        !kept.has(row.id) &&
        row.fireAt.getTime() > now.getTime(),
    );
    const cancelledPrepDisabled = feedPrepDisabled
      ? live.filter((row) => row.status === "pending" && row.kind === "feed_prep")
      : [];
    const droppedPrepPlan = feedPrepDisabled
      ? []
      : live.filter(
          (row) =>
            row.status === "pending" &&
            row.origin === "plan" &&
            row.kind === "feed_prep" &&
            !kept.has(row.id),
        );
    const droppedPrepSnoozes = feedPrepDisabled
      ? []
      : live.filter((row) => {
          if (row.status !== "pending" || row.origin !== "snooze" || row.kind !== "feed_prep") {
            return false;
          }
          if (!row.memberId || !optedInMemberIds.has(row.memberId)) return true;
          const matchedRow = findFeedPrepRowForNudge(rows, babyId, row);
          if (!matchedRow) return true;
          if (!isBottlePrepRow(matchedRow, hasBottleHistory, home.volumeUnit)) return true;
          if (!matchedRow.likely || matchedRow.likely.getTime() <= now.getTime()) return true;
          if (coveredFeeds.has(matchedRow.id)) return true;
          if (isFeedPrepSkipped(matchedRow, feedPrepSkips)) return true;
          return false;
        });

    const replaced = [...droppedPlan, ...droppedPrepPlan];
    if (replaced.length > 0) {
      await tx
        .update(nudge)
        .set({ status: "cancelled", detail: "replaced by a newer plan" })
        .where(
          and(
            inArray(
              nudge.id,
              replaced.map((row) => row.id),
            ),
            eq(nudge.status, "pending"),
          ),
        );
    }
    if (cancelledPrepDisabled.length > 0) {
      await tx
        .update(nudge)
        .set({ status: "cancelled", detail: "feed prep pushes disabled" })
        .where(
          and(
            inArray(
              nudge.id,
              cancelledPrepDisabled.map((row) => row.id),
            ),
            eq(nudge.status, "pending"),
          ),
        );
    }
    if (droppedPrepSnoozes.length > 0) {
      await tx
        .update(nudge)
        .set({ status: "cancelled", detail: "feed prep no longer applies" })
        .where(
          and(
            inArray(
              nudge.id,
              droppedPrepSnoozes.map((row) => row.id),
            ),
            eq(nudge.status, "pending"),
          ),
        );
    }
    const dropped = [...replaced, ...cancelledPrepDisabled, ...droppedPrepSnoozes];

    // A snooze is the parent's own request: it stays (unless cancelled above), and follows the newest plan.
    await tx
      .update(nudge)
      .set({ planId: current.id })
      .where(
        and(eq(nudge.babyId, babyId), eq(nudge.status, "pending"), eq(nudge.origin, "snooze")),
      );

    await tx
      .delete(nudge)
      .where(and(eq(nudge.babyId, babyId), lt(nudge.fireAt, new Date(now.getTime() - KEEP_MS))));

    // A nudge that has no QStash message gets one: QStash was down when it was stored (a plan
    // nudge or a "10 more min" re-fire), or its job died. One that is long past is closed.
    const gone = new Set(dropped.map((row) => row.id));
    const orphans = live.filter(
      (row) => row.status === "pending" && row.qstashId === null && !gone.has(row.id),
    );
    const tooLate = orphans.filter((row) => now.getTime() - row.fireAt.getTime() > TOO_LATE_MS);
    if (tooLate.length > 0) {
      await tx
        .update(nudge)
        .set({ status: "skipped", detail: "it could not be scheduled in time" })
        .where(
          and(
            inArray(
              nudge.id,
              tooLate.map((row) => row.id),
            ),
            eq(nudge.status, "pending"),
          ),
        );
    }
    return {
      publish: created,
      publishAgain: orphans.filter((row) => !tooLate.includes(row)),
      cancel: dropped,
      kept: kept.size,
    };
  });
  if (!diff) return { configured: true, kept: 0, scheduled: 0, cancelled: 0 };

  // QStash is called after the commit, so no transaction waits on the network.
  const scheduled =
    (await publishNudges(db, services, diff.publish)) +
    (await publishNudges(db, services, diff.publishAgain, now));
  await cancelMessages(services, diff.cancel);
  return { configured: true, kept: diff.kept, scheduled, cancelled: diff.cancel.length };
}

/**
 * The act point of what is going on now that the plan puts in the past, beyond the grace of
 * `GRACE_MS`: must wake of the sleep in progress, or must put down of the sleep he should be
 * in by now. Undefined when there is none, or when it passed more than `OVERDUE_MS` ago.
 */
function overdueActPoint(
  rows: PlanRowTimes[],
  state: SleepState,
  now: Date,
): PlanPoint | undefined {
  const overdue = (at: Date | undefined, since: Date | undefined): at is Date =>
    at !== undefined &&
    at.getTime() <= now.getTime() - GRACE_MS &&
    at.getTime() >= now.getTime() - OVERDUE_MS &&
    at.getTime() >= (since?.getTime() ?? 0);

  if (state.open) {
    const row = rowForSleep(rows, state.open);
    return row && overdue(row.mustWakeBy, state.open.startAt)
      ? { kind: "must_wake", at: row.mustWakeBy, rowId: row.id }
      : undefined;
  }
  // Awake: the latest must-put-down time that passed in this wake window, of a sleep that
  // has not started.
  let latest: PlanPoint | undefined;
  for (const row of rows) {
    if ((row.kind !== "nap" && row.kind !== "bedtime") || row.sleepEventId) continue;
    if (sleepSatisfiesPutDown(rows, row, state.recentSleeps)) continue;
    if (!overdue(row.mustDownBy, state.lastEnded?.endAt)) continue;
    if (!latest || row.mustDownBy.getTime() > latest.at.getTime()) {
      latest = { kind: "must_put_down", at: row.mustDownBy, rowId: row.id };
    }
  }
  return latest;
}

/**
 * Publishes one QStash message per nudge and stores its id. Returns how many were published.
 * `again` is set for a nudge that may have had a message before: QStash drops a message whose
 * deduplication id it saw in the last 10 minutes, so the second one needs its own id.
 */
function failureCallbackFromJobUrl(jobUrl: string): string | undefined {
  try {
    return failureCallbackUrl(new URL(jobUrl).origin);
  } catch {
    return undefined;
  }
}

export async function publishNudges(
  db: Db,
  services: NudgeServices,
  rows: NudgeRecord[],
  again?: Date,
): Promise<number> {
  const failureCallback = failureCallbackFromJobUrl(services.jobUrl);
  const results = await Promise.all(
    rows.map(async (row) => {
      try {
        const messageId = await services.qstash.publish({
          url: services.jobUrl,
          body: JSON.stringify({ nudgeId: row.id, babyId: row.babyId }),
          notBefore: row.fireAt,
          deduplicationId: again ? `nudge-${row.id}-${again.getTime()}` : `nudge-${row.id}`,
          ...(failureCallback ? { failureCallback } : {}),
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
