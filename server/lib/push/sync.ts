/**
 * Silent background APNs pushes to keep a family's other phones in sync.
 *
 * Whenever a parent writes an event, saves a chat turn, or a new plan is saved, the server sends
 * a silent `background` push (`content-available: 1`, priority 5, no alert/sound) to the family's
 * other devices so they pull the update right away instead of waiting for foregrounding.
 *
 * Pushes are coalesced to at most one per family per 5 seconds, and families with only one device
 * receive none.
 */
import { and, eq } from "drizzle-orm";

import { device, member } from "../db/schema";
import { getDeps } from "../deps";

import type { ApnsResult } from "./apns";

/** At most one silent sync push per family inside this window. */
export const SYNC_PUSH_COALESCE_MS = 5_000;
/** APNs stops trying to deliver a silent sync push after this long. */
const SYNC_PUSH_EXPIRES_MS = 30 * 60_000;
const MAX_COALESCE_ENTRIES = 10_000;

const SYNC_PUSH_PAYLOAD: Record<string, unknown> = {
  aps: { "content-available": 1 },
  kind: "sync",
};

const globalForSyncPush = globalThis as typeof globalThis & {
  __lullSyncPushLastSentAt?: Map<string, number>;
};
const lastSentAt = (globalForSyncPush.__lullSyncPushLastSentAt ??= new Map<string, number>());

function pruneCoalesceMap(nowMs: number): void {
  if (lastSentAt.size <= MAX_COALESCE_ENTRIES) return;
  for (const [id, sentMs] of lastSentAt) {
    if (nowMs - sentMs >= SYNC_PUSH_COALESCE_MS || nowMs < sentMs) {
      lastSentAt.delete(id);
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
  options: { excludeDevice?: string; excludeDeviceId?: string },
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

/**
 * Sends a silent background sync push to the family's other devices (excluding `excludeDevice`
 * from `X-Lull-Device` — matched by registered device id or APNs push token — or falling back to
 * `excludeDeviceId`; or all devices when neither is given). No-op when APNs is unconfigured, the
 * family has only one device, no target has an APNs token, or another sync push was sent inside
 * the coalesce window.
 *
 * Never throws: failures are logged and invalid tokens are dropped.
 */
export async function notifyOtherDevices(
  familyId: string,
  options: { excludeDevice?: string; excludeDeviceId?: string } = {},
): Promise<void> {
  try {
    const { db, apns, now } = getDeps();
    if (!apns) return;

    const atMs = now().getTime();
    const previous = lastSentAt.get(familyId);
    if (previous !== undefined && atMs >= previous && atMs - previous < SYNC_PUSH_COALESCE_MS) {
      return;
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

    // A single-device family has no other phone to keep in sync.
    if (familyDevices.length <= 1) return;

    const excluded = excludedDeviceIds(familyDevices, options);
    const targets = familyDevices.filter(
      (row): row is typeof row & { apnsToken: string } =>
        row.apnsToken !== null && !excluded.has(row.id),
    );
    if (targets.length === 0) return;

    // Re-check coalescing across the DB await so concurrent bursts don't double-send.
    const latest = lastSentAt.get(familyId);
    if (latest !== undefined && atMs >= latest && atMs - latest < SYNC_PUSH_COALESCE_MS) {
      return;
    }
    pruneCoalesceMap(atMs);
    lastSentAt.set(familyId, atMs);

    const expiresAt = new Date(atMs + SYNC_PUSH_EXPIRES_MS);
    const results = await Promise.all(
      targets.map((target) =>
        apns.send({
          deviceToken: target.apnsToken,
          environment: target.environment,
          payload: SYNC_PUSH_PAYLOAD,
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
