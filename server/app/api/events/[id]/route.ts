import { resolveBaby } from "@/lib/account";
import { authedRoute, type Session, type WidgetAction } from "@/lib/auth/session";
import type { Db } from "@/lib/db/client";
import { emitEventsWritten } from "@/lib/events/hooks";
import { OpenSleepConflict } from "@/lib/events/open-sleep";
import {
  deleteEventWithBefore,
  patchEventWithBefore,
  reloadEvents,
  type AutoClosedSleep,
} from "@/lib/events/store";
import { parseEventId, parseEventPatch, parseInstant } from "@/lib/events/validation";
import { bodyInHourCycle } from "@/lib/hour-cycle";
import { badRequest, json, readJson } from "@/lib/http";
import { planAfterEventChange } from "@/lib/planner";
import { eventJson, type EventRow } from "@/lib/serialize";

/**
 * A re-plan waits for the streamed model call, up to 90 s total (20 s idle cap; see
 * lib/llm/openrouter.ts), leaving margin for debounce follow-up and deferred tasks.
 */
export const maxDuration = 120;

type Params = { id: string };

function eventId(params: Params): string {
  const id = parseEventId(params.id);
  if (!id) throw badRequest("The event id must be a UUID.");
  return id;
}

/** The answer to an edit or a delete: the event, and the plan after the change. */
async function answer(
  db: Db,
  session: {
    familyId: string;
    deviceId: string;
    memberId: string;
    deviceHeader?: string;
    widgetAction?: WidgetAction;
    hourCycle?: Session["hourCycle"];
  },
  babyId: string,
  before: EventRow,
  row: EventRow,
  change: "updated" | "deleted",
  /** LUL-112: the sleeps the server closed because this edit opened a sleep. */
  autoClosed: AutoClosedSleep[] = [],
) {
  const beforeRev = before.rev;
  // An edit or delete that changed nothing did not bump `rev`, and needs no new plan or push.
  const changed = row.rev !== beforeRev;
  // The nudges hear about the write first, so a decision cancels its prompts before the
  // re-plan saves a plan.
  if (changed) {
    await emitEventsWritten({
      familyId: session.familyId,
      events: [row, ...autoClosed.map((closed) => closed.event)],
      sourceDevice: session.deviceHeader,
      sourceDeviceId: session.deviceId,
      ...(session.widgetAction ? { widgetAction: session.widgetAction } : {}),
    });
  }
  const { update, replanPending } = await planAfterEventChange(
    session.familyId,
    babyId,
    session.deviceId,
    session.memberId,
    changed
      ? [
          ...autoClosed.map((closed) => ({
            event: closed.event,
            change: "updated" as const,
            beforeEvent: closed.before,
          })),
          { event: row, change, beforeEvent: before },
        ]
      : [],
    // An edit that also closed another sleep is not one the planner can rewind as a whole.
    autoClosed.length > 0
      ? { sourceDevice: session.deviceHeader }
      : { sourceDevice: session.deviceHeader, beforeRev, afterRev: row.rev },
  );
  // Merge only plannedRow from the post-plan reload so the response keeps this write's own rev
  // (never a server-only snapshot bump, so the app's write barrier matches plan.logRev).
  const reloaded =
    change === "updated" && row.type === "sleep"
      ? (await reloadEvents(db, babyId, [row.id])).get(row.id)
      : undefined;
  const finalRow = reloaded ? { ...row, plannedRow: reloaded.plannedRow } : row;
  return json(
    bodyInHourCycle(
      {
        event: eventJson(finalRow),
        ...(autoClosed.length > 0
          ? { autoClosed: autoClosed.map((closed) => eventJson(closed.event)) }
          : {}),
        ...(update ? { update } : {}),
        replanPending,
      },
      session.hourCycle,
    ),
  );
}

/** Edits an event: any of type, startAt, endAt, payload. */
export const PATCH = authedRoute<Params>(
  async (request, { db, session, now }, params) => {
    const id = eventId(params);
    const patch = parseEventPatch(await readJson(request));
    if (!patch.ok) throw badRequest(patch.message);
    const babyRow = await resolveBaby(db, session.familyId, {
      babyHeader: session.babyHeader,
      write: true,
    });
    let stored: Awaited<ReturnType<typeof patchEventWithBefore>>;
    try {
      stored = await patchEventWithBefore(
        db,
        { ...session, babyId: babyRow.id },
        id,
        patch.value,
        now,
        { openSleepAsk: session.openSleepAsk === true },
      );
    } catch (error) {
      // LUL-112: this edit would open a second sleep, and this build asks the parent itself.
      if (error instanceof OpenSleepConflict) return json(error.body(), 409);
      throw error;
    }
    return answer(
      db,
      session,
      babyRow.id,
      stored.before,
      stored.event,
      "updated",
      stored.autoClosed,
    );
  },
  { allowWatch: true },
);

/**
 * Deletes an event. The answer is the event with `deletedAt` set. `?updatedAt=` carries the
 * app's clock, like `updatedAt` on a push.
 */
export const DELETE = authedRoute<Params>(
  async (request, { db, session, now }, params) => {
    const id = eventId(params);
    // In a query string an unencoded "+" is read as a space, so "+01:00" arrives as " 01:00".
    const raw = new URL(request.url).searchParams
      .get("updatedAt")
      ?.replace(/ (\d{2}:\d{2})$/, "+$1");
    const clientTime = raw === undefined ? undefined : parseInstant(raw);
    if (raw !== undefined && !clientTime) {
      throw badRequest("updatedAt: must be an ISO 8601 time with a time zone");
    }
    const babyRow = await resolveBaby(db, session.familyId, {
      babyHeader: session.babyHeader,
      write: true,
    });
    const { event: deleted, before } = await deleteEventWithBefore(
      db,
      { ...session, babyId: babyRow.id },
      id,
      clientTime,
      now,
    );
    return answer(db, session, babyRow.id, before, deleted, "deleted");
  },
  { allowWatch: true },
);
