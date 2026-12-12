/**
 * Connects silent sync pushes to event writes and saved plans. `getDeps()` calls this once per
 * process alongside `registerNudges()`.
 */
import { onEventsWritten } from "../events/hooks";
import { onPlanSaved } from "../planner";

import { notifyOtherDevices } from "./sync";

const globalForSyncPush = globalThis as typeof globalThis & { __lullSyncPushRegistered?: boolean };

export function registerSyncPush(): void {
  if (globalForSyncPush.__lullSyncPushRegistered) return;
  globalForSyncPush.__lullSyncPushRegistered = true;

  onEventsWritten(async ({ familyId, sourceDevice, sourceDeviceId }) => {
    await notifyOtherDevices(familyId, {
      excludeDevice: sourceDevice,
      excludeDeviceId: sourceDeviceId,
    });
  });

  onPlanSaved(async ({ plan, sourceDevice, sourceDeviceId }) => {
    await notifyOtherDevices(plan.familyId, {
      excludeDevice: sourceDevice,
      excludeDeviceId: sourceDeviceId,
    });
  });
}
