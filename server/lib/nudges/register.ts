/**
 * Connects the nudges to the rest of the server: they listen for saved plans and for event
 * writes. `getDeps()` calls this, so it has run in every process before a route does any work.
 *
 * It must not run while modules are still loading: lib/plan imports lib/deps, and a
 * registration at import time would reach into a planner module that is only half loaded.
 */
import { onEventsWritten } from "../events/hooks";
import { onPlanSaved } from "../planner";

import { handleDecisions } from "./decisions";
import { syncNudges } from "./sync";

const globalForNudges = globalThis as typeof globalThis & { __lullNudgesRegistered?: boolean };

export function registerNudges(): void {
  if (globalForNudges.__lullNudgesRegistered) return;
  globalForNudges.__lullNudgesRegistered = true;
  // A new plan replaces its pending nudges.
  onPlanSaved(async ({ plan }) => {
    await syncNudges(plan.babyId, plan);
  });
  // An answer of the parent cancels or snoozes prompts at once.
  onEventsWritten(handleDecisions);
}
