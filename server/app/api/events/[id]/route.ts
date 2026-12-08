import { authedRoute } from "@/lib/auth/session";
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
  return json({ event: eventJson(await patchEvent(db, session, id, patch.value, now)) });
});

/**
 * Deletes an event. The answer is the event with `deletedAt` set. `?updatedAt=` carries the
 * app's clock, like `updatedAt` on a push.
 */
export const DELETE = authedRoute<Params>(async (request, { db, session, now }, params) => {
  const id = eventId(params);
  const raw = new URL(request.url).searchParams.get("updatedAt");
  const clientTime = raw === null ? undefined : parseInstant(raw);
  if (raw !== null && !clientTime) {
    throw badRequest("updatedAt: must be an ISO 8601 time with a time zone");
  }
  return json({ event: eventJson(await deleteEvent(db, session, id, clientTime, now)) });
});
