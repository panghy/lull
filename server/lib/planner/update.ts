/**
 * The `update` the app gets after an event, a chat turn or a pull (ios/API.md "Update"):
 * the plan in force, the status line, the open decision and question, and the active statuses.
 */
import { questionJson } from "../questions";

import { activeStatusKinds, openDecision, type PlanningContext } from "./context";
import { cardTimes } from "./decision-card";
import { canonicalizeDecisionActions, FLAGGED_PLAN_NOTE, likelyUnloggedSleep } from "./guards";
import { publicNight } from "./night";
import { nextPlanAt } from "./state";
import type { PlanRow } from "./types";

export function planJson(
  row: NonNullable<PlanningContext["plan"]>,
  unlogged: { lastWakeAt: Date } | null = null,
) {
  return {
    id: row.id,
    rows: row.rows as PlanRow[],
    ...(row.dayStart ? { dayStart: row.dayStart.toISOString() } : {}),
    // Always there: the app shows its night view while `night` has no `endedAt`.
    night: publicNight(row.night),
    status: row.status,
    // LUL-110: a flagged plan shows one plain line. The stored note is the bounds check's own
    // words, for the server only, so it is never sent (not for a plan saved before this either).
    ...(row.status === "flagged" ? { note: FLAGGED_PLAN_NOTE } : {}),
    // LUL-110: no sleep is logged since a wake that is past the wake-window limit of this age.
    // Read from the log as it is now, so it is gone as soon as a sleep is logged after it.
    ...(unlogged ? { likelyUnloggedSleep: { lastWakeAt: unlogged.lastWakeAt.toISOString() } } : {}),
    logRev: row.logRev ?? 0,
    createdAt: row.createdAt.toISOString(),
  };
}

export function updateJson(context: PlanningContext) {
  const decision = openDecision(context);
  const question = context.question ? questionJson(context.question, context.now) : undefined;
  const replanAt = nextPlanAt(context.state, context.now);
  const unlogged = context.reference
    ? likelyUnloggedSleep({
        now: context.now,
        lastWakeAt: context.day.lastWakeAt,
        reference: context.reference.row,
      })
    : null;
  return {
    ...(context.plan ? { plan: planJson(context.plan, unlogged) } : {}),
    // LUL-82: an explicit null once the planner state has no line (it was cleared), so an app
    // can tell "no line" from "not sent". Apps up to now read null as absent and keep theirs.
    // Absent only while there is no planner state yet.
    // LUL-75: its times 12-hour like a card's ("16:55" → "4:55 PM"); a bare "4:00" has no
    // time behind it and stays. The response writes them in the app's hour cycle.
    ...(context.state
      ? {
          statusLine: context.state.statusLine
            ? cardTimes(context.state.statusLine, context.timeZone)
            : null,
        }
      : {}),
    // Omitted when none is open: the app clears its card.
    ...(decision
      ? {
          decision: {
            id: decision.id,
            text: decision.text,
            actions: canonicalizeDecisionActions(decision.actions, context.baby.pronoun),
            ...(decision.deadline ? { deadline: decision.deadline } : {}),
            // LUL-74: the time the card is about (ISO), for an app that formats it itself.
            ...(decision.pointAt ? { pointAt: decision.pointAt } : {}),
          },
        }
      : {}),
    ...(question ? { question } : {}),
    activeStatuses: activeStatusKinds(context),
    // A planner call is running, or one is waiting for the end of the debounce window: the
    // app pulls again at this time.
    ...(replanAt ? { replanAt: replanAt.toISOString() } : {}),
  };
}
