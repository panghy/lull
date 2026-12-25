import { and, asc, desc, eq, gte, inArray, isNotNull, isNull, lt, lte, or, sql } from "drizzle-orm";

import type { Db, Tx } from "../db/client";
import {
  baby,
  device,
  event,
  family,
  liveActivityJob,
  liveActivityToken,
  member,
  plan,
  type ApnsEnvironment,
  type LiveActivityJobKind,
} from "../db/schema";
import { getDeps, type Deps } from "../deps";
import type { PlanRow } from "../planner/types";
import type { ApnsClient } from "../push/apns";
import { failureCallbackUrl, type QStashClient } from "../qstash";

import {
  computeLiveActivityJobs,
  projectLiveActivityState,
  unixSec,
  type LiveActivityProjectionInput,
} from "./project";
import { atomicBumpDeviceStartTimestamp, atomicBumpTokenTimestamp } from "./tokens";
import type { LiveActivityContentState } from "./types";

export const LIVE_ACTIVITY_JOB_PATH = "/api/jobs/live-activity";
const EVENT_LOOKBACK_MS = 36 * 3_600_000;
const JOB_CLAIM_MS = 2 * 60_000;
const JOB_EARLY_TOLERANCE_MS = 30_000;
const JOB_TOO_LATE_MS = 30 * 60_000;
const JOB_KEEP_MS = 3 * 86_400_000;
const SILENT_WAKE_EXPIRES_MS = 30 * 60_000;
const PUSH_TO_START_COOLDOWN_MS = 5 * 60_000;

export interface LiveActivityJobServices {
  qstash: QStashClient;
  jobUrl: string;
}

export function liveActivityJobServices(deps: Deps): LiveActivityJobServices | undefined {
  const { qstash, publicBaseUrl } = deps;
  if (!qstash || !publicBaseUrl) return undefined;
  return { qstash, jobUrl: publicBaseUrl + LIVE_ACTIVITY_JOB_PATH };
}

export interface LiveActivitySyncOptions {
  priority?: 5 | 10;
  /** Skip all pushes (`start`, `update`, `end`) to this device during this sync (`X-Lull-Widget-Action: commit`). */
  skipDeviceId?: string;
  /** Skip `push-to-start` for this device while still updating/ending existing tokens (originating phone on in-app writes). */
  skipStartDeviceId?: string;
  /** When set (e.g. from `onPlanSaved`), preserves an already-pending `skipDeviceId` for the same device. */
  preserveSkipForDeviceId?: string;
  /** Whether this sync may send `push-to-start` notifications (default true; false for metadata-only baby edits). */
  allowStart?: boolean;
  /** Sync QStash `live_activity_job` rows alongside APNs pushes (default true). */
  syncJobs?: boolean;
  /** Override projection/push timestamp (used by `fireLiveActivityJob` to absorb sub-second QStash skew). */
  nowOverride?: Date;
}

export interface DeletedBabyTokenSnapshot {
  deviceId: string;
  pushToken: string;
  apnsEnvironment: ApnsEnvironment;
  lastPushTimestamp: number;
  babyName: string;
  babyColorIndex: number;
  showBabyName: boolean;
}

interface PendingCoalescedSync {
  priority: 5 | 10;
  skipDeviceId: string | undefined;
  skipMixed: boolean;
  skipStartDeviceId: string | undefined;
  skipStartMixed: boolean;
  allowStart: boolean;
  syncJobs: boolean;
}

const globalForLA = globalThis as typeof globalThis & {
  __lullLiveActivityPending?: Map<string, PendingCoalescedSync>;
  __lullLiveActivityPendingStarts?: Map<string, number>;
};
const pendingByBaby = (globalForLA.__lullLiveActivityPending ??= new Map());
const pendingStarts = (globalForLA.__lullLiveActivityPendingStarts ??= new Map());

function pendingStartKey(deviceId: string, babyId: string): string {
  return `${deviceId}:${babyId}`;
}

/** Clears the in-process `push-to-start` cooldown once the device registers/removes a token or the activity ends. */
export function clearPendingPushToStart(deviceId: string, babyId?: string): void {
  if (babyId !== undefined) {
    pendingStarts.delete(pendingStartKey(deviceId, babyId));
    return;
  }
  const prefix = `${deviceId}:`;
  for (const key of pendingStarts.keys()) {
    if (key.startsWith(prefix)) pendingStarts.delete(key);
  }
}

function clearPendingPushToStartForBaby(babyId: string): void {
  const suffix = `:${babyId}`;
  for (const key of pendingStarts.keys()) {
    if (key.endsWith(suffix)) pendingStarts.delete(key);
  }
}

/** Resets per-instance coalescing and `push-to-start` cooldown state between tests. */
export function resetLiveActivityStateForTests(): void {
  pendingByBaby.clear();
  pendingStarts.clear();
}

/** Best-effort per-instance burst coalescing via `getDeps().defer(...)`, matching `sync.ts`. */
export function scheduleLiveActivitySync(
  babyId: string,
  options: LiveActivitySyncOptions = {},
): void {
  const deps = getDeps();
  if (!deps.apns && !liveActivityJobServices(deps)) return;
  const { defer } = deps;
  const priority = options.priority ?? 10;
  const syncJobs = options.syncJobs !== false;
  const allowStart = options.allowStart !== false;
  const incomingSkipStart = options.skipStartDeviceId ?? options.skipDeviceId;
  const existing = pendingByBaby.get(babyId);
  if (existing) {
    if (priority === 10) existing.priority = 10;
    if (syncJobs) existing.syncJobs = true;
    if (!existing.skipMixed) {
      const preserved =
        options.preserveSkipForDeviceId !== undefined &&
        options.preserveSkipForDeviceId === existing.skipDeviceId;
      if (!preserved && (!options.skipDeviceId || options.skipDeviceId !== existing.skipDeviceId)) {
        existing.skipMixed = true;
        existing.skipDeviceId = undefined;
      }
    }
    if (allowStart) {
      if (!existing.allowStart) {
        existing.allowStart = true;
        existing.skipStartDeviceId = incomingSkipStart;
        existing.skipStartMixed = !incomingSkipStart;
      } else if (!existing.skipStartMixed) {
        if (!incomingSkipStart || incomingSkipStart !== existing.skipStartDeviceId) {
          existing.skipStartMixed = true;
          existing.skipStartDeviceId = undefined;
        }
      }
    }
    return;
  }
  pendingByBaby.set(babyId, {
    priority,
    skipDeviceId: options.skipDeviceId,
    skipMixed: !options.skipDeviceId,
    skipStartDeviceId: incomingSkipStart,
    skipStartMixed: !incomingSkipStart,
    allowStart,
    syncJobs,
  });
  defer(async () => {
    const entry = pendingByBaby.get(babyId);
    if (!entry) return;
    pendingByBaby.delete(babyId);
    try {
      await syncLiveActivitiesForBaby(babyId, {
        priority: entry.priority,
        ...(entry.skipMixed ? {} : { skipDeviceId: entry.skipDeviceId }),
        ...(entry.skipStartMixed ? {} : { skipStartDeviceId: entry.skipStartDeviceId }),
        allowStart: entry.allowStart,
        syncJobs: entry.syncJobs,
      });
    } catch (error) {
      console.error("live activity sync failed", { babyId }, error);
    }
  }, 0);
}

/** Schedules a Live Activity sync for every baby in `familyId`. */
export function scheduleFamilyLiveActivitySync(
  familyId: string,
  options: LiveActivitySyncOptions = {},
): void {
  const deps = getDeps();
  if (!deps.apns && !liveActivityJobServices(deps)) return;
  const { defer } = deps;
  defer(async () => {
    try {
      const { db } = getDeps();
      const babies = await db
        .select({ id: baby.id })
        .from(baby)
        .where(eq(baby.familyId, familyId));
      await Promise.all(babies.map((b) => syncLiveActivitiesForBaby(b.id, options)));
    } catch (error) {
      console.error("family live activity sync failed", { familyId }, error);
    }
  }, 0);
}

/** Schedules job sync (no immediate APNs push) for every baby in `familyId`. */
export function scheduleFamilyLiveActivityJobSync(familyId: string): void {
  const deps = getDeps();
  if (!liveActivityJobServices(deps)) return;
  const { defer } = deps;
  defer(async () => {
    try {
      const { db } = getDeps();
      const babies = await db
        .select({ id: baby.id })
        .from(baby)
        .where(eq(baby.familyId, familyId));
      await Promise.all(babies.map((b) => syncLiveActivityJobs(b.id)));
    } catch (error) {
      console.error("family live activity job sync failed", { familyId }, error);
    }
  }, 0);
}

function alertForStart(state: LiveActivityContentState): { title: string; body: string } {
  const phaseLabel = (() => {
    switch (state.phase) {
      case "feed_breast":
        return "Feeding";
      case "nap":
        return "Asleep";
      case "nap_stirring":
        return "Stirring";
      case "nap_wake_soon":
      case "night_wake_soon":
        return "Wake soon";
      case "nap_wake_open":
        return "Can wake";
      case "nap_should_wake":
        return "Wake soon";
      case "nap_must_wake":
        return "Wake now";
      case "put_down_soon":
        return state.isBedtime ? "Bedtime soon" : "Nap soon";
      case "put_down_ideal":
        return state.isBedtime ? "Bedtime now" : "Nap now";
      case "put_down_overdue":
        return state.isBedtime ? "Bedtime overdue" : "Nap overdue";
      case "feed_upcoming":
        return state.isDreamFeed ? "Dream feed soon" : "Feed soon";
      case "feed_due":
        return state.isDreamFeed ? "Dream feed now" : "Feed now";
      case "feed_overdue":
        return state.isDreamFeed ? "Dream feed overdue" : "Feed overdue";
    }
  })();
  const title = `${state.babyName} · ${phaseLabel}`;
  return { title, body: "Open Lull for details." };
}

async function loadProjectionInput(
  db: Db,
  babyId: string,
  now: Date,
): Promise<(LiveActivityProjectionInput & { familyId: string }) | undefined> {
  const [row] = await db
    .select({
      id: baby.id,
      familyId: baby.familyId,
      name: baby.name,
      colorIndex: baby.colorIndex,
      dreamFeed: baby.dreamFeed,
      timeZone: family.timeZone,
      volumeUnit: family.volumeUnit,
    })
    .from(baby)
    .innerJoin(family, eq(family.id, baby.familyId))
    .where(eq(baby.id, babyId))
    .limit(1);
  if (!row) return undefined;

  const since = new Date(now.getTime() - EVENT_LOOKBACK_MS);
  const [siblings, [latestPlan], recentEvents] = await Promise.all([
    db.select({ id: baby.id }).from(baby).where(eq(baby.familyId, row.familyId)),
    db.select().from(plan).where(eq(plan.babyId, babyId)).orderBy(desc(plan.seq)).limit(1),
    db
      .select()
      .from(event)
      .where(
        and(
          eq(event.babyId, babyId),
          isNull(event.deletedAt),
          lte(event.startAt, now),
          or(
            gte(event.startAt, since),
            and(inArray(event.type, ["sleep", "feed_breast"]), isNull(event.endAt)),
          ),
        ),
      )
      .orderBy(asc(event.startAt)),
  ]);

  return {
    familyId: row.familyId,
    baby: {
      id: row.id,
      name: row.name,
      colorIndex: row.colorIndex,
      dreamFeed: row.dreamFeed,
    },
    familyBabyCount: siblings.length,
    timeZone: row.timeZone,
    volumeUnit: row.volumeUnit,
    plan: latestPlan
      ? {
          rows: Array.isArray(latestPlan.rows) ? (latestPlan.rows as PlanRow[]) : [],
          logRev: latestPlan.logRev,
          night: latestPlan.night,
          nightRuledOut: latestPlan.nightRuledOut,
        }
      : null,
    events: recentEvents,
    now,
  };
}

async function sendDirectSilentWake(
  db: Db,
  apns: ApnsClient,
  target: { id: string; apnsToken: string; apnsEnvironment: ApnsEnvironment },
  babyId: string,
  now: Date,
): Promise<void> {
  const result = await apns.send({
    deviceToken: target.apnsToken,
    environment: target.apnsEnvironment,
    payload: {
      aps: { "content-available": 1 },
      kind: "sync",
      babyIds: [babyId],
      liveActivityReconcile: true,
    },
    pushType: "background",
    priority: 5,
    collapseId: `la-sync-${babyId.slice(0, 8)}`,
    expiresAt: new Date(now.getTime() + SILENT_WAKE_EXPIRES_MS),
  });
  if (!result.ok && result.unregistered) {
    await db
      .update(device)
      .set({ apnsToken: null })
      .where(and(eq(device.id, target.id), eq(device.apnsToken, target.apnsToken)));
  }
}

export interface LiveActivitySyncResult {
  desired: LiveActivityContentState | null;
  started: number;
  updated: number;
  ended: number;
  jobsScheduled: number;
  jobsCancelled: number;
}

export async function syncLiveActivitiesForBaby(
  babyId: string,
  options: LiveActivitySyncOptions = {},
): Promise<LiveActivitySyncResult> {
  const deps = getDeps();
  const { db, apns } = deps;
  const now = options.nowOverride ?? deps.now();
  const nowMs = now.getTime();
  const priority = options.priority ?? 10;

  const input = await loadProjectionInput(db, babyId, now);
  if (!input) {
    return { desired: null, started: 0, updated: 0, ended: 0, jobsScheduled: 0, jobsCancelled: 0 };
  }

  const desired = projectLiveActivityState(input);
  let jobsScheduled = 0;
  let jobsCancelled = 0;
  if (options.syncJobs !== false) {
    const jobRes = await syncLiveActivityJobs(babyId, input);
    jobsScheduled = jobRes.scheduled;
    jobsCancelled = jobRes.cancelled;
  }

  if (!apns) {
    return { desired, started: 0, updated: 0, ended: 0, jobsScheduled, jobsCancelled };
  }

  const [tokens, familyDevices] = await Promise.all([
    db
      .select({
        id: liveActivityToken.id,
        deviceId: liveActivityToken.deviceId,
        activityId: liveActivityToken.activityId,
        pushToken: liveActivityToken.pushToken,
        apnsEnvironment: liveActivityToken.apnsEnvironment,
        suppressUpdatesUntil: liveActivityToken.suppressUpdatesUntil,
      })
      .from(liveActivityToken)
      .where(eq(liveActivityToken.babyId, babyId)),
    db
      .select({
        id: device.id,
        apnsToken: device.apnsToken,
        apnsEnvironment: device.apnsEnvironment,
        liveActivityStartToken: device.liveActivityStartToken,
      })
      .from(device)
      .innerJoin(member, eq(member.id, device.memberId))
      .where(eq(member.familyId, input.familyId)),
  ]);

  let started = 0;
  let updated = 0;
  let ended = 0;

  const isSuppressed = (row: { deviceId: string; suppressUpdatesUntil: Date | null }): boolean => {
    if (options.skipDeviceId && row.deviceId === options.skipDeviceId) return true;
    return row.suppressUpdatesUntil !== null && row.suppressUpdatesUntil.getTime() > nowMs;
  };

  if (desired === null) {
    clearPendingPushToStartForBaby(babyId);
    const terminalState: LiveActivityContentState = {
      schemaVersion: 1,
      babyName: input.baby.name?.trim() || "Baby",
      babyColorIndex: Math.max(0, Math.min(7, Math.trunc(input.baby.colorIndex))),
      showBabyName: true,
      ...(input.familyBabyCount >= 2 ? { isMultiBaby: true } : {}),
      phase: "nap",
    };
    await Promise.all(
      tokens.map(async (tok) => {
        if (isSuppressed(tok)) return;
        const ts = await atomicBumpTokenTimestamp(db, tok.id, now);
        if (ts === undefined) return;
        const result = await apns.send({
          deviceToken: tok.pushToken,
          environment: tok.apnsEnvironment,
          pushType: "liveactivity",
          priority: 10,
          payload: {
            aps: {
              timestamp: ts,
              event: "end",
              "dismissal-date": unixSec(now),
              "content-state": terminalState,
            },
          },
        });
        if (result.ok) {
          ended += 1;
          await db
            .delete(liveActivityToken)
            .where(and(eq(liveActivityToken.id, tok.id), eq(liveActivityToken.pushToken, tok.pushToken)));
        } else if (result.unregistered) {
          await db
            .delete(liveActivityToken)
            .where(and(eq(liveActivityToken.id, tok.id), eq(liveActivityToken.pushToken, tok.pushToken)));
        }
      }),
    );
    return { desired, started, updated, ended, jobsScheduled, jobsCancelled };
  }

  // Update devices that already have an active Live Activity for this baby.
  const activeDeviceIds = new Set(tokens.map((t) => t.deviceId));
  for (const deviceId of activeDeviceIds) {
    clearPendingPushToStart(deviceId, babyId);
  }
  await Promise.all(
    tokens.map(async (tok) => {
      if (isSuppressed(tok)) return;
      const ts = await atomicBumpTokenTimestamp(db, tok.id, now);
      if (ts === undefined) return;
      const result = await apns.send({
        deviceToken: tok.pushToken,
        environment: tok.apnsEnvironment,
        pushType: "liveactivity",
        priority,
        payload: {
          aps: {
            timestamp: ts,
            event: "update",
            "content-state": desired,
            ...(desired.staleAt !== undefined ? { "stale-date": desired.staleAt } : {}),
          },
        },
      });
      if (result.ok) {
        updated += 1;
      } else if (result.unregistered) {
        await db
          .delete(liveActivityToken)
          .where(and(eq(liveActivityToken.id, tok.id), eq(liveActivityToken.pushToken, tok.pushToken)));
      }
    }),
  );

  // Push-to-start devices in the family that do not yet have an active Live Activity for this baby.
  if (options.allowStart === false) {
    return { desired, started, updated, ended, jobsScheduled, jobsCancelled };
  }
  const startTargets = familyDevices.filter(
    (dev): dev is typeof dev & { liveActivityStartToken: string } => {
      if (
        dev.liveActivityStartToken === null ||
        activeDeviceIds.has(dev.id) ||
        dev.id === options.skipDeviceId ||
        dev.id === options.skipStartDeviceId
      ) {
        return false;
      }
      const key = pendingStartKey(dev.id, babyId);
      const pendingUntil = pendingStarts.get(key);
      if (pendingUntil !== undefined) {
        if (pendingUntil > nowMs) return false;
        pendingStarts.delete(key);
      }
      return true;
    },
  );
  // Reserve cooldown synchronously before awaiting APNs so overlapping syncs cannot double-start.
  for (const target of startTargets) {
    pendingStarts.set(pendingStartKey(target.id, babyId), nowMs + PUSH_TO_START_COOLDOWN_MS);
  }
  await Promise.all(
    startTargets.map(async (target) => {
      const key = pendingStartKey(target.id, babyId);
      const ts = await atomicBumpDeviceStartTimestamp(db, target.id, now);
      if (ts === undefined) {
        pendingStarts.delete(key);
        return;
      }
      let result: Awaited<ReturnType<ApnsClient["send"]>>;
      try {
        result = await apns.send({
          deviceToken: target.liveActivityStartToken,
          environment: target.apnsEnvironment,
          pushType: "liveactivity",
          priority: 10,
          payload: {
            aps: {
              timestamp: ts,
              event: "start",
              "content-state": desired,
              "attributes-type": "LullActivityAttributes",
              attributes: { babyId },
              ...(desired.staleAt !== undefined ? { "stale-date": desired.staleAt } : {}),
              alert: alertForStart(desired),
            },
          },
        });
      } catch (error) {
        pendingStarts.delete(key);
        throw error;
      }
      if (result.ok) {
        started += 1;
        if (target.apnsToken !== null) {
          await sendDirectSilentWake(
            db,
            apns,
            { id: target.id, apnsToken: target.apnsToken, apnsEnvironment: target.apnsEnvironment },
            babyId,
            now,
          );
        }
      } else {
        pendingStarts.delete(key);
        if (result.unregistered) {
          await db
            .update(device)
            .set({ liveActivityStartToken: null })
            .where(
              and(
                eq(device.id, target.id),
                eq(device.liveActivityStartToken, target.liveActivityStartToken),
              ),
            );
        }
      }
    }),
  );

  return { desired, started, updated, ended, jobsScheduled, jobsCancelled };
}

/**
 * Pushes `event: "end"` (`dismissal-date: now`) for captured tokens of a deleted baby.
 * Called after `deleteBabyById` commits (tokens were read before cascade deletion).
 */
export async function endDeletedBabyLiveActivities(
  snapshots: DeletedBabyTokenSnapshot[],
): Promise<number> {
  const { apns, now } = getDeps();
  if (!apns || snapshots.length === 0) return 0;
  const at = now();
  const nowSec = unixSec(at);
  let ended = 0;
  await Promise.all(
    snapshots.map(async (snap) => {
      const ts = Math.max(nowSec, snap.lastPushTimestamp + 1);
      const result = await apns.send({
        deviceToken: snap.pushToken,
        environment: snap.apnsEnvironment,
        pushType: "liveactivity",
        priority: 10,
        payload: {
          aps: {
            timestamp: ts,
            event: "end",
            "dismissal-date": nowSec,
            "content-state": {
              schemaVersion: 1,
              babyName: snap.babyName,
              babyColorIndex: snap.babyColorIndex,
              showBabyName: snap.showBabyName,
              phase: "nap",
            } satisfies LiveActivityContentState,
          },
        },
      });
      if (result.ok) ended += 1;
    }),
  );
  return ended;
}

/* ---- QStash Live Activity Jobs ------------------------------------------------------------ */

async function lockJobs(tx: Tx, babyId: string): Promise<void> {
  await tx.execute(sql`SELECT pg_advisory_xact_lock(hashtextextended(${`la_jobs:${babyId}`}, 0))`);
}

export async function syncLiveActivityJobs(
  babyId: string,
  input?: LiveActivityProjectionInput & { familyId: string },
): Promise<{ configured: boolean; scheduled: number; cancelled: number }> {
  const deps = getDeps();
  const services = liveActivityJobServices(deps);
  if (!services) return { configured: false, scheduled: 0, cancelled: 0 };
  const { db } = deps;
  const now = deps.now();

  const resolved = input ?? (await loadProjectionInput(db, babyId, now));
  if (!resolved) return { configured: true, scheduled: 0, cancelled: 0 };

  const [hasStartToken, hasActiveToken] = await Promise.all([
    db
      .select({ id: device.id })
      .from(device)
      .innerJoin(member, eq(member.id, device.memberId))
      .where(and(eq(member.familyId, resolved.familyId), isNotNull(device.liveActivityStartToken)))
      .limit(1),
    db
      .select({ id: liveActivityToken.id })
      .from(liveActivityToken)
      .where(eq(liveActivityToken.babyId, babyId))
      .limit(1),
  ]);
  const hasAnyTarget = hasStartToken.length > 0 || hasActiveToken.length > 0;
  const desiredJobs = hasAnyTarget ? computeLiveActivityJobs(resolved) : [];

  const diff = await db.transaction(async (tx) => {
    await lockJobs(tx, babyId);
    const pending = await tx
      .select()
      .from(liveActivityJob)
      .where(and(eq(liveActivityJob.babyId, babyId), eq(liveActivityJob.status, "pending")));

    const keptIds = new Set<string>();
    const created: (typeof liveActivityJob.$inferSelect)[] = [];

    for (const spec of desiredJobs) {
      const match = pending.find(
        (row) =>
          row.kind === spec.kind &&
          (row.planRowId ?? null) === (spec.planRowId ?? null) &&
          Math.abs(row.fireAt.getTime() - spec.fireAt.getTime()) < 1000,
      );
      if (match) {
        keptIds.add(match.id);
        continue;
      }
      const [inserted] = await tx
        .insert(liveActivityJob)
        .values({
          babyId,
          kind: spec.kind,
          planRowId: spec.planRowId,
          fireAt: spec.fireAt,
          status: "pending",
          createdAt: now,
        })
        .returning();
      if (inserted) created.push(inserted);
    }

    const dropped = pending.filter(
      (row) => !keptIds.has(row.id) && row.fireAt.getTime() > now.getTime(),
    );
    if (dropped.length > 0) {
      await tx
        .update(liveActivityJob)
        .set({ status: "cancelled" })
        .where(
          and(
            inArray(
              liveActivityJob.id,
              dropped.map((r) => r.id),
            ),
            eq(liveActivityJob.status, "pending"),
          ),
        );
    }

    const orphans = pending.filter(
      (row) => keptIds.has(row.id) && row.qstashId === null && row.fireAt.getTime() > now.getTime(),
    );

    await tx
      .delete(liveActivityJob)
      .where(
        and(
          eq(liveActivityJob.babyId, babyId),
          lt(liveActivityJob.fireAt, new Date(now.getTime() - JOB_KEEP_MS)),
        ),
      );

    return { publish: created, publishAgain: orphans, cancel: dropped };
  });

  const failureCallback = (() => {
    try {
      return failureCallbackUrl(new URL(services.jobUrl).origin);
    } catch {
      return undefined;
    }
  })();

  const publishBatch = async (
    rows: (typeof liveActivityJob.$inferSelect)[],
    again?: Date,
  ): Promise<number> => {
    const results = await Promise.all(
      rows.map(async (row) => {
        try {
          const messageId = await services.qstash.publish({
            url: services.jobUrl,
            body: JSON.stringify({ jobId: row.id, babyId: row.babyId }),
            notBefore: new Date(Math.ceil(row.fireAt.getTime() / 1000) * 1000),
            deduplicationId: again ? `la-job-${row.id}-${again.getTime()}` : `la-job-${row.id}`,
            ...(failureCallback ? { failureCallback } : {}),
          });
          await db
            .update(liveActivityJob)
            .set({ qstashId: messageId })
            .where(eq(liveActivityJob.id, row.id));
          return true;
        } catch (error) {
          console.error(`live activity job ${row.id}: could not be scheduled`, error);
          return false;
        }
      }),
    );
    return results.filter(Boolean).length;
  };

  const scheduled =
    (await publishBatch(diff.publish)) + (await publishBatch(diff.publishAgain, now));

  await Promise.all(
    diff.cancel.map(async (row) => {
      if (!row.qstashId) return;
      try {
        await services.qstash.cancel(row.qstashId);
      } catch (error) {
        console.error(`live activity job ${row.id}: QStash cancel failed`, error);
      }
    }),
  );

  return { configured: true, scheduled, cancelled: diff.cancel.length };
}

export type LiveActivityJobFireResult =
  | { outcome: "ignored" }
  | { outcome: "busy" }
  | { outcome: "skipped"; reason: string }
  | {
      outcome: "fired";
      kind: LiveActivityJobKind;
      phase: LiveActivityContentState["phase"] | null;
      started: number;
      updated: number;
      ended: number;
    };

export async function fireLiveActivityJob(
  jobId: string,
  babyId?: string,
): Promise<LiveActivityJobFireResult> {
  const deps = getDeps();
  const { db } = deps;
  const now = deps.now();

  const matches = babyId
    ? and(eq(liveActivityJob.id, jobId), eq(liveActivityJob.babyId, babyId))
    : eq(liveActivityJob.id, jobId);

  const [claimed] = await db
    .update(liveActivityJob)
    .set({ status: "firing", claimedAt: now })
    .where(
      and(
        matches,
        or(
          eq(liveActivityJob.status, "pending"),
          and(
            eq(liveActivityJob.status, "firing"),
            lt(liveActivityJob.claimedAt, new Date(now.getTime() - JOB_CLAIM_MS)),
          ),
        ),
      ),
    )
    .returning();

  if (!claimed) {
    const [other] = await db
      .select({ status: liveActivityJob.status })
      .from(liveActivityJob)
      .where(matches)
      .limit(1);
    return { outcome: other?.status === "firing" ? "busy" : "ignored" };
  }

  try {
    if (now.getTime() - claimed.fireAt.getTime() > JOB_TOO_LATE_MS) {
      await db
        .update(liveActivityJob)
        .set({ status: "skipped" })
        .where(eq(liveActivityJob.id, claimed.id));
      return { outcome: "skipped", reason: "too late" };
    }

    const earlyMs = claimed.fireAt.getTime() - now.getTime();
    if (earlyMs > JOB_EARLY_TOLERANCE_MS) {
      await db
        .update(liveActivityJob)
        .set({ status: "pending", claimedAt: null })
        .where(
          and(
            eq(liveActivityJob.id, claimed.id),
            eq(liveActivityJob.status, "firing"),
            eq(liveActivityJob.claimedAt, now),
          ),
        );
      return { outcome: "busy" };
    }

    const effectiveNow = earlyMs > 0 ? claimed.fireAt : now;
    const res = await syncLiveActivitiesForBaby(claimed.babyId, {
      priority: 10,
      syncJobs: false,
      nowOverride: effectiveNow,
    });
    await db
      .update(liveActivityJob)
      .set({ status: "fired" })
      .where(eq(liveActivityJob.id, claimed.id));
    return {
      outcome: "fired",
      kind: claimed.kind,
      phase: res.desired?.phase ?? null,
      started: res.started,
      updated: res.updated,
      ended: res.ended,
    };
  } catch (error) {
    await db
      .update(liveActivityJob)
      .set({ status: "pending", claimedAt: null })
      .where(
        and(
          eq(liveActivityJob.id, claimed.id),
          eq(liveActivityJob.status, "firing"),
          eq(liveActivityJob.claimedAt, now),
        ),
      );
    throw error;
  }
}
