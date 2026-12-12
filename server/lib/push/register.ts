/**
 * Connects silent sync pushes to event writes and saved plans. `getDeps()` calls this once per
 * process alongside `registerNudges()`.
 */
import { onEventsWritten } from "../events/hooks";
import { onPlanSaved } from "../planner";

import { scheduleSyncPush } from "./sync";

const globalForSyncPush = globalThis as typeof globalThis & { __lullSyncPushRegistered?: boolean };

export function registerSyncPush(): void {
  if (globalForSyncPush.__lullSyncPushRegistered) return;
  globalForSyncPush.__lullSyncPushRegistered = true;

  onEventsWritten(async ({ familyId, events, sourceDevice, sourceDeviceId }) => {
    scheduleSyncPush(familyId, {
      excludeDevice: sourceDevice,
      excludeDeviceId: sourceDeviceId,
      babyIds: [...new Set(events.map((row) => row.babyId))],
    });
  });

  onPlanSaved(async ({ plan, sourceDevice, sourceDeviceId }) => {
    scheduleSyncPush(plan.familyId, {
      excludeDevice: sourceDevice,
      excludeDeviceId: sourceDeviceId,
      babyIds: [plan.babyId],
    });
  });
}
