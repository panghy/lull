import { resolveBaby } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { emitEventsWritten } from "@/lib/events/hooks";
import { OpenSleepConflict } from "@/lib/events/open-sleep";
import { reloadEvents, upsertEventsWithBefore, type UpsertResult } from "@/lib/events/store";
import { eventIdOf } from "@/lib/events/validation";
import { bodyInHourCycle } from "@/lib/hour-cycle";
import { badRequest, json, readJson } from "@/lib/http";
import { changedEvents, planAfterEventChange } from "@/lib/planner";
import { eventJson } from "@/lib/serialize";

/**
 * A re-plan waits for the streamed model call, up to 90 s total (20 s idle cap; see
 * lib/llm/openrouter.ts), leaving margin for debounce follow-up and deferred tasks.
 */
export const maxDuration = 120;

/** The most events one push may hold. */
const MAX_EVENTS_PER_PUSH = 500;

/**
 * Pushes events from the app. Each event is matched by its client UUID, so sending the same
 * push again adds nothing. The answer has one result per event, in the same order, and
 * `update`: the plan after these events.
 */
export const POST = authedRoute(
  async (request, { db, session, now }) => {
    const body = (await readJson(request)) as { events?: unknown } | null;
    const events = body?.events;
    if (!Array.isArray(events) || events.length === 0) {
      throw badRequest("events: send a list with at least one event");
    }
    if (events.length > MAX_EVENTS_PER_PUSH) {
      throw badRequest(`events: send at most ${MAX_EVENTS_PER_PUSH} events in one push`);
    }
    // Without an id a result cannot be matched to its event, so the whole push is refused.
    const missingId = events.findIndex((raw) => eventIdOf(raw) === undefined);
    if (missingId !== -1) throw badRequest(`events.${missingId}.id: must be a UUID`);

    const babyRow = await resolveBaby(db, session.familyId, {
      babyHeader: session.babyHeader,
      write: true,
    });
    let stored: Awaited<ReturnType<typeof upsertEventsWithBefore>>;
    try {
      stored = await upsertEventsWithBefore(db, { ...session, babyId: babyRow.id }, events, now, {
        openSleepAsk: session.openSleepAsk === true,
      });
    } catch (error) {
      // LUL-112: a sleep is in progress and this build asks the parent itself. Nothing of
      // the push was stored.
      if (error instanceof OpenSleepConflict) return json(error.body(), 409);
      throw error;
    }
    const { results, beforeById, autoClosed } = stored;
    // The nudges hear about the write first, so a decision cancels its prompts before the
    // re-plan saves a plan.
    await emitEventsWritten({
      familyId: session.familyId,
      events: [
        ...results.flatMap((result) =>
          result.status === "created" || result.status === "updated" ? [result.event] : [],
        ),
        ...autoClosed.map((closed) => closed.event),
      ],
      sourceDevice: session.deviceHeader,
      sourceDeviceId: session.deviceId,
      ...(session.widgetAction ? { widgetAction: session.widgetAction } : {}),
    });
    // A sleep the server closed for this push (LUL-112) is a change of the log like any other.
    const changes = [
      ...autoClosed.map((closed) => ({
        event: closed.event,
        change: "updated" as const,
        beforeEvent: closed.before,
      })),
      ...changedEvents(results, beforeById),
    ];
    const single = changes.length === 1 ? changes[0] : undefined;
    const { update, replanPending } = await planAfterEventChange(
      session.familyId,
      babyRow.id,
      session.deviceId,
      session.memberId,
      changes,
      {
        sourceDevice: session.deviceHeader,
        ...(single
          ? {
              beforeRev: single.beforeEvent?.rev ?? null,
              afterRev: single.event.rev,
            }
          : {}),
      },
    );
    // If the planner turn enriched any newly logged/updated sleep with a plannedRow snapshot,
    // merge only plannedRow onto the write response while keeping the write's own rev (never the
    // server-only snapshot bump, so the app's write barrier matches plan.logRev).
    const sleepIds = results.flatMap((result) =>
      (result.status === "created" || result.status === "updated") && result.event.type === "sleep"
        ? [result.id]
        : [],
    );
    const refreshed = await reloadEvents(db, babyRow.id, sleepIds);
    const finalResults =
      refreshed.size === 0
        ? results
        : results.map((result) => {
            if (result.status === "rejected") return result;
            const latest = refreshed.get(result.id);
            return latest
              ? {
                  ...result,
                  event: { ...result.event, plannedRow: latest.plannedRow },
                }
              : result;
          });
    return json(
      bodyInHourCycle(
        {
          results: finalResults.map(resultJson),
          ...(autoClosed.length > 0
            ? { autoClosed: autoClosed.map((closed) => eventJson(closed.event)) }
            : {}),
          ...(update ? { update } : {}),
          replanPending,
        },
        session.hourCycle,
      ),
    );
  },
  { allowWatch: true },
);

function resultJson(result: UpsertResult) {
  return result.status === "rejected" ? result : { ...result, event: eventJson(result.event) };
}
