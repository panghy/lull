import { authedRoute } from "@/lib/auth/session";
import { emitEventsWritten } from "@/lib/events/hooks";
import { deleteEvent, patchEvent } from "@/lib/events/store";
import { parseEventId, parseEventPatch, parseInstant } from "@/lib/events/validation";
import { badRequest, json, readJson } from "@/lib/http";
import { eventJson } from "@/lib/serialize";

type Params = { id: string };

function eventId(params: Params): string {
  const id = parseEventId(params.id);
  if (!id) throw badRequest("The event id must be a UUID.");
  return id;
}

/** Edits an event: any of type, startAt, endAt, payload. */
export const PATCH = authedRoute<Params>(async (request, { db, session, now }, params) => {
  const id = eventId(params);
  const patch = parseEventPatch(await readJson(request));
  if (!patch.ok) throw badRequest(patch.message);
  const event = await patchEvent(db, session, id, patch.value, now);
  await emitEventsWritten({ familyId: session.familyId, events: [event] });
  return json({ event: eventJson(event) });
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
  const event = await deleteEvent(db, session, id, clientTime, now);
  await emitEventsWritten({ familyId: session.familyId, events: [event] });
  return json({ event: eventJson(event) });
});
