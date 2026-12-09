import { authedRoute } from "@/lib/auth/session";
import { emitEventsWritten } from "@/lib/events/hooks";
import { upsertEvents, type UpsertResult } from "@/lib/events/store";
import { eventIdOf } from "@/lib/events/validation";
import { badRequest, json, readJson } from "@/lib/http";
import { eventJson } from "@/lib/serialize";

/** The most events one push may hold. */
const MAX_EVENTS_PER_PUSH = 500;

/**
 * Pushes events from the app. Each event is matched by its client UUID, so sending the same
 * push again adds nothing. The answer has one result per event, in the same order.
 */
export const POST = authedRoute(async (request, { db, session, now }) => {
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

  const results = await upsertEvents(db, session, events, now);
  await emitEventsWritten({
    familyId: session.familyId,
    events: results.flatMap((result) =>
      result.status === "created" || result.status === "updated" ? [result.event] : [],
    ),
  });
  return json({ results: results.map(resultJson) });
});

function resultJson(result: UpsertResult) {
  return result.status === "rejected" ? result : { ...result, event: eventJson(result.event) };
}
