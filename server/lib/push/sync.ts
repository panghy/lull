/**
 * Silent background APNs pushes to keep a family's other phones in sync.
 *
 * Whenever a parent writes an event, saves a chat turn, or a new plan is saved, the server defers
 * a silent `background` push (`content-available: 1`, priority 5, no alert/sound) to the family's
 * other devices so they pull the update right away without slowing the originating request.
 *
 * Coalesced on both edges per family (5 s window): the first change sends immediately, and any
 * changes suppressed inside the next 5 s schedule one trailing push at the end of the window so
 * the final state (such as a plan saved seconds after an event, or the end of a log burst) is
 * never dropped. Families with only one device receive none.
 */
import { and, eq } from "drizzle-orm";

import { device, member } from "../db/schema";
import { getDeps } from "../deps";

import type { ApnsResult } from "./apns";

/** Minimum spacing between silent sync pushes for one family. */
export const SYNC_PUSH_COALESCE_MS = 5_000;
/** APNs stops trying to deliver a silent sync push after this long. */
const SYNC_PUSH_EXPIRES_MS = 30 * 60_000;
const MAX_COALESCE_ENTRIES = 10_000;

export interface SyncPushOptions {
  /** Optional `X-Lull-Device` header (registered device id or APNs push token). */
  excludeDevice?: string;
  /** Authenticated session's device id (fallback when header is absent or unmatched). */
  excludeDeviceId?: string;
  /** Affected baby UUID(s), deduplicated and coalesced across the 5 s window. */
  babyIds?: string[];
  /** True when a baby was added, edited, or removed (tells other phones to refetch /api/babies). */
  babiesChanged?: boolean;
  /** True when a family member joined, left, or was removed (tells other phones to refetch /api/account). */
  membersChanged?: boolean;
}

interface PendingTrailing {
  excludeDevice?: string;
  excludeDeviceId?: string;
  /** True when a suppressed trigger had no single sender, or two different senders wrote. */
  allDevices: boolean;
  babyIds: Set<string>;
  babiesChanged: boolean;
  membersChanged: boolean;
}

function buildSyncPushPayload(
  options: Pick<SyncPushOptions, "babyIds" | "babiesChanged" | "membersChanged">,
): Record<string, unknown> {
  const babyIds = [...new Set(options.babyIds ?? [])];
  return {
    aps: { "content-available": 1 },
    kind: "sync",
    ...(babyIds.length > 0 ? { babyIds } : {}),
    ...(options.babiesChanged ? { babiesChanged: true } : {}),
    ...(options.membersChanged ? { membersChanged: true } : {}),
  };
}

const globalForSyncPush = globalThis as typeof globalThis & {
  __lullSyncPushLastSentAt?: Map<string, number>;
  __lullSyncPushTrailing?: Map<string, PendingTrailing>;
};
const lastSentAt = (globalForSyncPush.__lullSyncPushLastSentAt ??= new Map<string, number>());
const trailingPending = (globalForSyncPush.__lullSyncPushTrailing ??= new Map<
  string,
  PendingTrailing
>());

function pruneCoalesceMaps(nowMs: number): void {
  if (lastSentAt.size <= MAX_COALESCE_ENTRIES) return;
  for (const [id, sentMs] of lastSentAt) {
    if (nowMs - sentMs >= SYNC_PUSH_COALESCE_MS || nowMs < sentMs) {
      lastSentAt.delete(id);
      trailingPending.delete(id);
    }
  }
}

function describeFailures(results: ApnsResult[]): string {
  const reasons = results.flatMap((result) =>
    result.ok ? [] : [`${result.status} ${result.reason}`],
  );
  return `APNs: ${[...new Set(reasons)].join(", ")}`;
}

function excludedDeviceIds(
  familyDevices: { id: string; apnsToken: string | null }[],
  options: SyncPushOptions,
): Set<string> {
  const header = options.excludeDevice?.trim().toLowerCase();
  if (header) {
    const matched = familyDevices.filter(
      (row) => row.id.toLowerCase() === header || row.apnsToken?.toLowerCase() === header,
    );
    if (matched.length > 0) return new Set(matched.map((row) => row.id));
  }
  if (options.excludeDeviceId) return new Set([options.excludeDeviceId]);
  return new Set();
}

function senderKey(options: Pick<SyncPushOptions, "excludeDevice" | "excludeDeviceId">): string | undefined {
  return (options.excludeDevice ?? options.excludeDeviceId)?.trim().toLowerCase() || undefined;
}

/**
 * Records a suppressed change inside the coalesce window and schedules at most one trailing push
 * per family for the window's end.
 */
function queueTrailing(
  familyId: string,
  options: SyncPushOptions,
  atMs: number,
  windowStartMs: number,
): void {
  const existing = trailingPending.get(familyId);
  if (existing) {
    if (!existing.allDevices) {
      const incoming = senderKey(options);
      const prior = senderKey(existing);
      if (!incoming || incoming !== prior) {
        existing.allDevices = true;
        existing.excludeDevice = undefined;
        existing.excludeDeviceId = undefined;
      }
    }
    for (const id of options.babyIds ?? []) existing.babyIds.add(id);
    if (options.babiesChanged) existing.babiesChanged = true;
    if (options.membersChanged) existing.membersChanged = true;
    return;
  }
  const hasSender = senderKey(options) !== undefined;
  trailingPending.set(familyId, {
    ...(hasSender
      ? { excludeDevice: options.excludeDevice, excludeDeviceId: options.excludeDeviceId }
      : {}),
    allDevices: !hasSender,
    babyIds: new Set(options.babyIds ?? []),
    babiesChanged: Boolean(options.babiesChanged),
    membersChanged: Boolean(options.membersChanged),
  });
  const remainingMs = Math.max(0, SYNC_PUSH_COALESCE_MS - (atMs - windowStartMs));
  getDeps().defer(() => flushTrailing(familyId), remainingMs);
}

async function flushTrailing(familyId: string): Promise<void> {
  const entry = trailingPending.get(familyId);
  if (!entry) return;
  trailingPending.delete(familyId);
  // Reserve the next coalesce window before awaiting the device query so a change arriving right
  // at the window boundary queues behind this flush instead of sending a simultaneous push.
  const atMs = getDeps().now().getTime();
  pruneCoalesceMaps(atMs);
  lastSentAt.set(familyId, atMs);
  await sendSyncPushNow(
    familyId,
    {
      ...(entry.allDevices
        ? {}
        : { excludeDevice: entry.excludeDevice, excludeDeviceId: entry.excludeDeviceId }),
      ...(entry.babyIds.size > 0 ? { babyIds: [...entry.babyIds] } : {}),
      ...(entry.babiesChanged ? { babiesChanged: true } : {}),
      ...(entry.membersChanged ? { membersChanged: true } : {}),
    },
    true,
  );
}

async function sendSyncPushNow(
  familyId: string,
  options: SyncPushOptions,
  isTrailing: boolean,
): Promise<void> {
  try {
    const { db, apns, now } = getDeps();
    if (!apns) return;

    const atMs = now().getTime();
    if (!isTrailing) {
      const previous = lastSentAt.get(familyId);
      if (previous !== undefined && atMs >= previous && atMs - previous < SYNC_PUSH_COALESCE_MS) {
        queueTrailing(familyId, options, atMs, previous);
        return;
      }
      trailingPending.delete(familyId);
    }

    const familyDevices = await db
      .select({
        id: device.id,
        apnsToken: device.apnsToken,
        environment: device.apnsEnvironment,
      })
      .from(device)
      .innerJoin(member, eq(member.id, device.memberId))
      .where(eq(member.familyId, familyId));

    // A single-device family has no other phone to keep in sync — unless a departing caregiver
    // just left (`membersChanged` with no excluded local sender), in which case the remaining
    // device must be notified.
    if (familyDevices.length <= 1 && !options.membersChanged) return;

    const excluded = excludedDeviceIds(familyDevices, options);
    const targets = familyDevices.filter(
      (row): row is typeof row & { apnsToken: string } =>
        row.apnsToken !== null && !excluded.has(row.id),
    );
    if (targets.length === 0) return;

    // Re-check coalescing across the DB await so concurrent bursts queue a trailing push instead
    // of double-sending or dropping the second change.
    if (!isTrailing) {
      const latest = lastSentAt.get(familyId);
      if (latest !== undefined && atMs >= latest && atMs - latest < SYNC_PUSH_COALESCE_MS) {
        queueTrailing(familyId, options, atMs, latest);
        return;
      }
    }
    pruneCoalesceMaps(atMs);
    lastSentAt.set(familyId, atMs);

    const payload = buildSyncPushPayload(options);
    const expiresAt = new Date(atMs + SYNC_PUSH_EXPIRES_MS);
    const results = await Promise.all(
      targets.map((target) =>
        apns.send({
          deviceToken: target.apnsToken,
          environment: target.environment,
          payload,
          pushType: "background",
          priority: 5,
          collapseId: "sync",
          expiresAt,
        }),
      ),
    );

    // Drop tokens Apple no longer recognizes, unless the device registered a new one since.
    await Promise.all(
      targets.map(async (target, index) => {
        const result = results[index]!;
        if (result.ok || !result.unregistered) return;
        await db
          .update(device)
          .set({ apnsToken: null })
          .where(and(eq(device.id, target.id), eq(device.apnsToken, target.apnsToken)));
      }),
    );

    if (results.some((result) => !result.ok)) {
      console.error("silent sync push failed", {
        familyId,
        reason: describeFailures(results),
      });
    }
  } catch (error) {
    console.error("silent sync push failed", error);
  }
}

/**
 * Defers a silent background sync push via `defer(..., 0)` (Next.js `after()` in production) so
 * event writes, plan saves, and chat turns never wait on APNs. No-op when APNs is unconfigured.
 */
export function scheduleSyncPush(familyId: string, options: SyncPushOptions = {}): void {
  const { apns, defer } = getDeps();
  if (!apns) return;
  defer(() => notifyOtherDevices(familyId, options), 0);
}

/**
 * Sends a silent background sync push (or queues one trailing push at the end of the 5 s coalesce
 * window). Never throws: failures are logged and invalid tokens are dropped.
 */
export async function notifyOtherDevices(
  familyId: string,
  options: SyncPushOptions = {},
): Promise<void> {
  await sendSyncPushNow(familyId, options, false);
}
