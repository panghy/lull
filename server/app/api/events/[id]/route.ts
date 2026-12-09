import { eq } from "drizzle-orm";

import { authedRoute } from "@/lib/auth/session";
import type { Db } from "@/lib/db/client";
import { event } from "@/lib/db/schema";
import { emitEventsWritten } from "@/lib/events/hooks";
import { deleteEvent, patchEvent } from "@/lib/events/store";
import { parseEventId, parseEventPatch, parseInstant } from "@/lib/events/validation";
import { badRequest, json, readJson } from "@/lib/http";
import { planAfterEventsSafely } from "@/lib/planner";
import { eventJson, type EventRow } from "@/lib/serialize";

/**
 * A re-plan waits for the model, up to 30 s (lib/llm/openrouter.ts). After the answer the
 * function may stay up for the call at the end of the debounce window: 20 s and one more call.
 */
export const maxDuration = 90;

type Params = { id: string };

function eventId(params: Params): string {
  const id = parseEventId(params.id);
  if (!id) throw badRequest("The event id must be a UUID.");
  return id;
}

/** The answer to an edit or a delete: the event, and the plan after the change. */
async function answer(
  session: { familyId: string; deviceId: string; memberId: string },
  before: Date | null,
  row: EventRow,
  change: "updated" | "deleted",
) {
  // The nudges hear about the write first, so a decision cancels its prompts before the
  // re-plan saves a plan.
  await emitEventsWritten({ familyId: session.familyId, events: [row] });
  // An edit that changed nothing wrote nothing, and needs no new plan.
  const changed = before === null || row.updatedAt.getTime() !== before.getTime();
  const update = await planAfterEventsSafely(
    session.familyId,
    session.deviceId,
    session.memberId,
    changed ? [{ event: row, change }] : [],
  );
  return json({ event: eventJson(row), ...(update ? { update } : {}) });
}

/** When the stored event last changed, or null when there is no such event. */
async function lastChange(db: Db, id: string): Promise<Date | null> {
  const [row] = await db
    .select({ updatedAt: event.updatedAt })
    .from(event)
    .where(eq(event.id, id))
    .limit(1);
  return row?.updatedAt ?? null;
}

/** Edits an event: any of type, startAt, endAt, payload. */
export const PATCH = authedRoute<Params>(async (request, { db, session, now }, params) => {
  const id = eventId(params);
  const patch = parseEventPatch(await readJson(request));
  if (!patch.ok) throw badRequest(patch.message);
  const before = await lastChange(db, id);
  return answer(session, before, await patchEvent(db, session, id, patch.value, now), "updated");
});

/**
 * Deletes an event. The answer is the event with `deletedAt` set. `?updatedAt=` carries the
 * app's clock, like `updatedAt` on a push.
 */
export const DELETE = authedRoute<Params>(async (request, { db, session, now }, params) => {
  const id = eventId(params);
  // In a query string an unencoded "+" is read as a space, so "+01:00" arrives as " 01:00".
  const raw = new URL(request.url).searchParams.get("updatedAt")?.replace(/ (\d{2}:\d{2})$/, "+$1");
  const clientTime = raw === undefined ? undefined : parseInstant(raw);
  if (raw !== undefined && !clientTime) {
    throw badRequest("updatedAt: must be an ISO 8601 time with a time zone");
  }
  const before = await lastChange(db, id);
  return answer(session, before, await deleteEvent(db, session, id, clientTime, now), "deleted");
});
