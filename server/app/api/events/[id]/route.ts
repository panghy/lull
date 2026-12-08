import { authedRoute } from "@/lib/auth/session";
import { deleteEvent, patchEvent } from "@/lib/events/store";
import { parseEventId, parseEventPatch } from "@/lib/events/validation";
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

/** Deletes an event. The answer is the event with `deletedAt` set. */
export const DELETE = authedRoute<Params>(async (_request, { db, session, now }, params) => {
  return json({ event: eventJson(await deleteEvent(db, session, eventId(params), now)) });
});
