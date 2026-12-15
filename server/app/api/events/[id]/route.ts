import { and, eq } from "drizzle-orm";

import { resolveBaby } from "@/lib/account";
import { authedRoute, type WidgetAction } from "@/lib/auth/session";
import type { Db } from "@/lib/db/client";
import { event } from "@/lib/db/schema";
import { emitEventsWritten } from "@/lib/events/hooks";
import { deleteEvent, patchEvent, reloadEvents } from "@/lib/events/store";
import { parseEventId, parseEventPatch, parseInstant } from "@/lib/events/validation";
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
  },
  babyId: string,
  beforeRev: number | null,
  row: EventRow,
  change: "updated" | "deleted",
) {
  // An edit or delete that changed nothing did not bump `rev`, and needs no new plan or push.
  const changed = beforeRev === null || row.rev !== beforeRev;
  // The nudges hear about the write first, so a decision cancels its prompts before the
  // re-plan saves a plan.
  if (changed) {
    await emitEventsWritten({
      familyId: session.familyId,
      events: [row],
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
    changed ? [{ event: row, change }] : [],
    { sourceDevice: session.deviceHeader, beforeRev, afterRev: row.rev },
  );
  // Merge only plannedRow from the post-plan reload so the response keeps this write's own rev
  // (never a server-only snapshot bump, so the app's write barrier matches plan.logRev).
  const reloaded =
    change === "updated" && row.type === "sleep"
      ? (await reloadEvents(db, babyId, [row.id])).get(row.id)
      : undefined;
  const finalRow = reloaded ? { ...row, plannedRow: reloaded.plannedRow } : row;
  return json({
    event: eventJson(finalRow),
    ...(update ? { update } : {}),
    replanPending,
  });
}

/** The stored event's revision before the change, or null when there is no such event. */
async function currentRev(db: Db, babyId: string, id: string): Promise<number | null> {
  const [row] = await db
    .select({ rev: event.rev })
    .from(event)
    .where(and(eq(event.id, id), eq(event.babyId, babyId)))
    .limit(1);
  return row?.rev ?? null;
}

/** Edits an event: any of type, startAt, endAt, payload. */
export const PATCH = authedRoute<Params>(async (request, { db, session, now }, params) => {
  const id = eventId(params);
  const patch = parseEventPatch(await readJson(request));
  if (!patch.ok) throw badRequest(patch.message);
  const babyRow = await resolveBaby(db, session.familyId, {
    babyHeader: session.babyHeader,
    write: true,
  });
  const before = await currentRev(db, babyRow.id, id);
  return answer(
    db,
    session,
    babyRow.id,
    before,
    await patchEvent(db, { ...session, babyId: babyRow.id }, id, patch.value, now),
    "updated",
  );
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
  const babyRow = await resolveBaby(db, session.familyId, {
    babyHeader: session.babyHeader,
    write: true,
  });
  const before = await currentRev(db, babyRow.id, id);
  return answer(
    db,
    session,
    babyRow.id,
    before,
    await deleteEvent(db, { ...session, babyId: babyRow.id }, id, clientTime, now),
    "deleted",
  );
});
