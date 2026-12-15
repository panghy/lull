import { getDeps } from "../deps";
import { onEventsWritten } from "../events/hooks";
import { onPlanSaved } from "../planner";

import { scheduleLiveActivitySync } from "./sync";
import { applyWidgetActionSuppression } from "./tokens";

const globalForLAReg = globalThis as typeof globalThis & { __lullLiveActivitiesRegistered?: boolean };

export function registerLiveActivities(): void {
  if (globalForLAReg.__lullLiveActivitiesRegistered) return;
  globalForLAReg.__lullLiveActivitiesRegistered = true;

  onEventsWritten(async ({ events, sourceDeviceId, widgetAction }) => {
    const babyIds = [...new Set(events.map((row) => row.babyId))];
    if (babyIds.length === 0) return;
    const { db, now } = getDeps();
    // Stamp or clear `suppressUpdatesUntil` synchronously before `planAfterEventChange` runs.
    await applyWidgetActionSuppression(db, babyIds, sourceDeviceId, widgetAction, now());
    const skipDeviceId = widgetAction === "commit" ? sourceDeviceId : undefined;
    // On non-chat event writes, skip push-to-start back to the originating phone (it reconciles
    // locally before its async `PUT /api/live-activities` arrives), while still updating/ending
    // existing tokens and starting partner devices.
    const skipStartDeviceId = !skipDeviceId ? sourceDeviceId : undefined;
    for (const babyId of babyIds) {
      scheduleLiveActivitySync(babyId, {
        priority: 10,
        ...(skipDeviceId ? { skipDeviceId } : {}),
        ...(skipStartDeviceId ? { skipStartDeviceId } : {}),
        syncJobs: true,
      });
    }
  });

  onPlanSaved(async ({ plan, sourceDeviceId }) => {
    scheduleLiveActivitySync(plan.babyId, {
      priority: 5,
      ...(sourceDeviceId ? { preserveSkipForDeviceId: sourceDeviceId, skipStartDeviceId: sourceDeviceId } : {}),
      syncJobs: true,
    });
  });
}
