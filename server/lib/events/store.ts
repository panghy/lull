/**
 * Event writes and the sync read.
 *
 * Every write to `event` must go through this file. Each write locks the family row, takes
 * the next `family.rev` values and stores them in `event.rev`. Because writers of one family
 * run one after the other, an event with a higher rev was always committed later, so a pull
 * "after rev N" can never miss a write. (A plain sequence or a timestamp can: a slow
 * transaction may commit a lower value after a reader has already seen a higher one.)
 */
import { and, asc, desc, eq, gt, inArray, isNull, sql } from "drizzle-orm";

import { babyNotFound, findBabyById } from "../account";
import type { Db, Tx } from "../db/client";
import { baby, event, family, member, plan } from "../db/schema";
import { HttpError, notFound, unauthorized } from "../http";
import { matchPlannedRow } from "../planner/plans";
import type { PlanRow } from "../planner/types";
import { eventJson, type EventRow } from "../serialize";

import {
  autoCloseEnd,
  autoEndedMark,
  OpenSleepConflict,
  openSleepInfo,
  ownEndedBy,
  untouchedSinceAutoClose,
  withoutEndedBy,
  type OpenSleepContext,
} from "./open-sleep";
import {
  eventIdOf,
  parseEventInput,
  validateEventContent,
  type EventContent,
  type EventInput,
  type EventPatch,
} from "./validation";

/**
 * Who writes an event: a signed-in member, or the model on the server (no member), for
 * example in a re-plan that no request started.
 */
export interface EventWriter {
  familyId: string;
  babyId: string;
  memberId: string | null;
}

export type UpsertResult =
  | { id: string; status: "created" | "updated" | "unchanged" | "stale"; event: EventRow }
  | {
      id: string;
      status: "rejected";
      error: { code: "invalid_event" | "id_in_use"; message: string };
    };

const ID_IN_USE = "This event id is already in use.";

export interface UpsertOptions {
  /**
   * The caller sent `X-Lull-Caps: open-sleep-ask` (LUL-112): a new sleep while one is in
   * progress is refused with `OpenSleepConflict` and nothing of the push is stored. Without
   * it the new sleep is stored and the server closes the earlier one (see open-sleep.ts).
   */
  openSleepAsk?: boolean;
}

/** A sleep the server closed because a push started a new one (LUL-112). */
export interface AutoClosedSleep {
  event: EventRow;
  before: EventRow;
}

const isOpenSleep = (row: Pick<EventRow, "type" | "endAt" | "deletedAt">) =>
  row.type === "sleep" && row.endAt === null && row.deletedAt === null;

/**
 * LUL-112. The rule applies to every write whose result is an open sleep that was not open
 * before it: a new sleep, and also a sleep that is opened again (its end removed, a delete
 * undone, another event turned into a sleep). The guard relies on the family row lock that
 * every event write takes first in its transaction (`lockFamily`): under READ COMMITTED the
 * reads below run after the other writer has committed, so they see its sleep.
 */
async function loadOpenSleeps(tx: Tx, babyId: string): Promise<EventRow[]> {
  return tx
    .select()
    .from(event)
    .where(
      and(
        eq(event.babyId, babyId),
        eq(event.type, "sleep"),
        isNull(event.endAt),
        isNull(event.deletedAt),
      ),
    );
}

async function loadPlanRows(tx: Tx, babyId: string): Promise<PlanRow[]> {
  const [latestPlan] = await tx
    .select({ rows: plan.rows })
    .from(plan)
    .where(eq(plan.babyId, babyId))
    .orderBy(desc(plan.seq))
    .limit(1);
  return latestPlan ? (latestPlan.rows as PlanRow[]) : [];
}

async function loadOpenSleepContext(
  tx: Tx,
  familyId: string,
  babyRow: Pick<typeof baby.$inferSelect, "birthDate" | "dueDate">,
  planRows: PlanRow[],
): Promise<OpenSleepContext> {
  const [familyRow] = await tx
    .select({ timeZone: family.timeZone })
    .from(family)
    .where(eq(family.id, familyId));
  return {
    timeZone: familyRow?.timeZone ?? "UTC",
    birthDate: babyRow.birthDate,
    dueDate: babyRow.dueDate,
    planRows,
  };
}

/** The refusal for a build that asks the parent itself. Throw it inside the transaction. */
async function openSleepConflict(
  tx: Tx,
  open: EventRow,
  context: OpenSleepContext,
): Promise<OpenSleepConflict> {
  const [starter] = open.memberId
    ? await tx.select({ name: member.displayName }).from(member).where(eq(member.id, open.memberId))
    : [];
  return new OpenSleepConflict(openSleepInfo(open, context, starter?.name ?? null));
}

/** What the server writes to a sleep it closes because another one opens at `newStart`. */
function autoClosedFields(row: EventRow, newStart: Date, context: OpenSleepContext, now: Date) {
  // The server's own write, stamped "now". A real wake-up still wins: `lateRealWrite`.
  const times = wonTimes(writeTime(undefined, now), row);
  return {
    endAt: autoCloseEnd(row, newStart, context),
    payload: { ...withoutEndedBy(row.payload), ...autoEndedMark(times.updatedAt) },
    ...times,
  };
}

/**
 * What a stale write may still change on a sleep the server closed (LUL-112). The parent's
 * "woke at 3:00", or their delete, may have waited on a phone that was offline while a widget
 * started the next sleep: its clock time is then older than the server's guess, and it is
 * still what really happened. Only while nothing but the auto-close has written the sleep
 * since, and only this much of the older write: a real end that differs from the guess (the
 * mark goes), or the delete. Never its other fields. Undefined: the write is just stale.
 */
function lateRealWrite(
  stored: EventRow,
  next: { type: string; endAt: Date | null; deletedAt: Date | null },
): Partial<EventRow> | undefined {
  if (!untouchedSinceAutoClose(stored)) return undefined;
  if (next.deletedAt) return { deletedAt: next.deletedAt };
  if (
    next.type !== "sleep" ||
    next.endAt === null ||
    next.endAt.getTime() === stored.endAt!.getTime() ||
    next.endAt.getTime() < stored.startAt.getTime()
  ) {
    return undefined;
  }
  return { endAt: next.endAt, payload: withoutEndedBy(stored.payload) };
}

/**
 * Locks the family for event writes and returns its current rev. The lock is the one an
 * UPDATE of `rev` takes: it makes event writers of a family wait for each other, and does not
 * block inserts of rows that only point at the family.
 */
async function lockFamily(tx: Tx, familyId: string): Promise<number> {
  const [row] = await tx
    .select({ rev: family.rev })
    .from(family)
    .where(eq(family.id, familyId))
    .for("no key update");
  // The account was deleted after this request was authenticated.
  if (!row) throw unauthorized();
  return row.rev;
}

function sameInstant(a: Date | null, b: Date | null): boolean {
  return (a?.getTime() ?? null) === (b?.getTime() ?? null);
}

/** JSON text with object keys sorted, so two payloads compare by value. */
function canonicalJson(value: unknown): string {
  return JSON.stringify(value, (_key, inner: unknown) =>
    inner && typeof inner === "object" && !Array.isArray(inner)
      ? Object.fromEntries(Object.entries(inner).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)))
      : inner,
  );
}

/**
 * Canonical JSON fingerprint of an event's mutable content `(type, startAt, endAt, payload)`,
 * used to verify that a PATCH revert restored the exact pre-edit event before tip-snapping.
 */
export function canonicalEventFingerprint(
  ev: Pick<EventRow, "type" | "startAt" | "endAt" | "payload">,
): string {
  return canonicalJson({
    type: ev.type,
    startAt: ev.startAt.toISOString(),
    endAt: ev.endAt ? ev.endAt.toISOString() : null,
    payload: ev.payload,
  });
}

function sameContent(row: EventRow, next: EventContent & { deletedAt: Date | null }): boolean {
  return (
    row.type === next.type &&
    sameInstant(row.startAt, next.startAt) &&
    sameInstant(row.endAt, next.endAt) &&
    sameInstant(row.deletedAt, next.deletedAt) &&
    canonicalJson(row.payload) === canonicalJson(next.payload)
  );
}

/**
 * How long after a stored write the phone's own times are still compared (see `isStale`).
 * A late or retried request is seconds or minutes late. Ten minutes covers that and keeps a
 * phone whose clock was set back, but is still ahead, from being refused for long.
 */
const REORDER_WINDOW_MS = 10 * 60_000;

/**
 * When a write happened, for "the last write wins".
 *
 * - `at` goes into `updated_at`: the writer's clock, but never ahead of the server's, so that
 *   a fast clock cannot win for ever.
 * - `client` goes into `client_updated_at`: the app's clock as it was sent, or null when the
 *   server stamps the write.
 * - `ahead` says the app's clock was at or ahead of the server's, so `at` is just "now".
 */
interface WriteTime {
  at: Date;
  client: Date | null;
  ahead: boolean;
}

function writeTime(clientTime: Date | undefined, now: Date): WriteTime {
  if (!clientTime) return { at: now, client: null, ahead: false };
  const ahead = clientTime.getTime() >= now.getTime();
  return { at: ahead ? now : clientTime, client: clientTime, ahead };
}

/**
 * True when a write with this time must lose against the stored row.
 *
 * - Stamped by the server: it is "now" and always wins.
 * - A phone clock behind the server: it loses unless it is after the stored time. A tie goes
 *   to the stored row.
 * - A phone clock ahead of the server: its stored time would be "now", which says nothing
 *   about order. So it is compared with the phone time of the stored write, when there is one
 *   and that write is recent. This is what keeps a late or retried request with an older
 *   version from replacing a newer one. In every other case it wins.
 */
function isStale(time: WriteTime, stored: EventRow, now: Date): boolean {
  if (!time.client) return false;
  if (!time.ahead) return time.at.getTime() <= stored.updatedAt.getTime();
  return (
    stored.clientUpdatedAt !== null &&
    time.client.getTime() <= stored.clientUpdatedAt.getTime() &&
    now.getTime() - stored.updatedAt.getTime() <= REORDER_WINDOW_MS
  );
}

/** The times to store for a write that won. `updated_at` never moves back. */
function wonTimes(time: WriteTime, stored: EventRow | undefined) {
  const at = stored && stored.updatedAt.getTime() > time.at.getTime() ? stored.updatedAt : time.at;
  return { updatedAt: at, clientUpdatedAt: time.client };
}

/**
 * Stores a push from the app. Events are matched by their client UUID:
 *
 * - new id: stored ("created")
 * - same content as stored: nothing is written ("unchanged"), so a repeated push adds nothing
 * - `updatedAt` not after the stored one: nothing is written ("stale"), the stored event wins
 * - otherwise: the stored event is replaced ("updated")
 *
 * One bad event is "rejected" on its own and the rest are stored, so an offline queue never
 * gets stuck. The caller must have checked that every raw event has a UUID id.
 *
 * A sleep that this push opens (a new one, or one it opens again) while the baby has a sleep
 * in progress (LUL-112): the whole push is applied first and the rule is judged once, on
 * what it leaves behind. So the order inside a push does not matter ([the open sleep ended,
 * a new sleep] and the reverse are both fine), [a new sleep, the same sleep ended] opens
 * nothing, and a version that lost as stale does not count. Else, with `openSleepAsk`, the whole push is
 * refused (`OpenSleepConflict`); without it the other sleep is closed here, in the same
 * transaction, and comes back in `autoClosed` unless the push itself wrote that sleep (then
 * it is in `results`). The family lock makes two such pushes wait for each other, so they
 * never leave two open sleeps.
 */
export async function upsertEventsWithBefore(
  db: Db,
  session: EventWriter,
  rawEvents: unknown[],
  now: Date,
  options: UpsertOptions = {},
): Promise<{
  results: UpsertResult[];
  beforeById: Map<string, EventRow>;
  autoClosed: AutoClosedSleep[];
}> {
  const parsed = rawEvents.map((raw) => ({ id: eventIdOf(raw)!, input: parseEventInput(raw) }));
  const ids = [...new Set(parsed.map((item) => item.id))];

  return db.transaction(async (tx) => {
    let rev = await lockFamily(tx, session.familyId);
    const babyRow = await findBabyById(tx, session.familyId, session.babyId);
    if (!babyRow) throw babyNotFound();

    const stored = await tx
      .select({ row: event })
      .from(event)
      .where(inArray(event.id, ids));
    const state = new Map<string, EventRow>();
    const beforeById = new Map<string, EventRow>();
    const foreign = new Set<string>();
    for (const { row } of stored) {
      if (row.babyId === babyRow.id) {
        state.set(row.id, row);
        beforeById.set(row.id, row);
      } else {
        foreign.add(row.id);
      }
    }

    const needsPlanSnapshot = parsed.some(
      ({ id, input }) =>
        input.ok &&
        !foreign.has(id) &&
        !state.has(id) &&
        input.value.type === "sleep" &&
        input.value.deletedAt === null,
    );
    // LUL-112: the sleeps in progress that this push does not name, read only when the push
    // may open a sleep. `state` holds the ones it does name.
    const mayOpenSleep = parsed.some(
      ({ id, input }) => input.ok && !foreign.has(id) && isOpenSleep(input.value),
    );
    const latestPlanRows =
      needsPlanSnapshot || mayOpenSleep ? await loadPlanRows(tx, babyRow.id) : [];
    const claimedRowIds = new Set<string>();
    const openOutside = new Map<string, EventRow>();
    let openSleepContext: OpenSleepContext | undefined;
    if (mayOpenSleep) {
      for (const row of await loadOpenSleeps(tx, babyRow.id)) {
        if (!state.has(row.id)) openOutside.set(row.id, row);
      }
      openSleepContext = await loadOpenSleepContext(
        tx,
        session.familyId,
        babyRow,
        latestPlanRows,
      );
    }
    const autoBefore = new Map<string, EventRow>();

    const dirty = new Set<string>();
    const outcomes: { id: string; status: UpsertResult["status"]; message?: string }[] = [];
    for (const { id, input } of parsed) {
      if (!input.ok) {
        outcomes.push({ id, status: "rejected", message: input.message });
        continue;
      }
      if (foreign.has(id)) {
        outcomes.push({ id, status: "rejected" });
        continue;
      }
      // `state` holds what this push has applied so far, so a second version of one event in
      // the same push is compared with the first one, not with the row in the database.
      const status = applyInput(
        state,
        input.value,
        babyRow.id,
        session.memberId,
        now,
        latestPlanRows,
        claimedRowIds,
      );
      if (status === "created" || status === "updated") dirty.add(id);
      outcomes.push({ id, status });
    }

    // LUL-112, on the state the push leaves behind: the sleeps it opened (open now, not open
    // before it). The one that started last stays open; every other sleep in progress is a
    // conflict for a build that asks, and is closed for one that does not.
    if (openSleepContext) {
      const wasOpen = (id: string) => {
        const before = beforeById.get(id);
        return before !== undefined && isOpenSleep(before);
      };
      const opened = [...dirty]
        .map((id) => state.get(id)!)
        .filter((row) => isOpenSleep(row) && !wasOpen(row.id));
      if (opened.length > 0) {
        const openedIds = new Set(opened.map((row) => row.id));
        const keeper = opened.reduce((best, row) =>
          row.startAt.getTime() >= best.startAt.getTime() ? row : best,
        );
        // A sleep that was in progress before the push comes first: it is the one to ask about.
        const inProgress = [...openOutside.values(), ...state.values()]
          .filter((row) => row.id !== keeper.id && isOpenSleep(row))
          .sort(
            (a, b) =>
              Number(openedIds.has(a.id)) - Number(openedIds.has(b.id)) ||
              b.startAt.getTime() - a.startAt.getTime(),
          );
        if (inProgress.length > 0 && options.openSleepAsk) {
          // Thrown inside the transaction: nothing of this push is stored.
          throw await openSleepConflict(tx, inProgress[0]!, openSleepContext);
        }
        for (const row of inProgress) {
          autoBefore.set(row.id, beforeById.get(row.id) ?? row);
          state.set(row.id, {
            ...row,
            ...autoClosedFields(row, keeper.startAt, openSleepContext, now),
          });
          dirty.add(row.id);
        }
      }
    }

    if (dirty.size > 0) {
      const rows = [...dirty].map((id) => ({ ...state.get(id)!, rev: ++rev }));
      for (const row of rows) state.set(row.id, row);
      const written = await tx
        .insert(event)
        .values(rows)
        .onConflictDoUpdate({
          target: event.id,
          set: {
            type: sql.raw("excluded.type"),
            startAt: sql.raw("excluded.start_at"),
            endAt: sql.raw("excluded.end_at"),
            payload: sql.raw("excluded.payload"),
            updatedAt: sql.raw("excluded.updated_at"),
            clientUpdatedAt: sql.raw("excluded.client_updated_at"),
            deletedAt: sql.raw("excluded.deleted_at"),
            plannedRow: sql.raw("excluded.planned_row"),
            rev: sql.raw("excluded.rev"),
          },
          // Never overwrite a row of another family, even if it appeared after the read above.
          setWhere: sql`${event.babyId} = excluded.baby_id`,
        })
        .returning({ id: event.id });
      const writtenIds = new Set(written.map((row) => row.id));
      for (const id of dirty) {
        if (!writtenIds.has(id)) foreign.add(id);
      }
      await tx.update(family).set({ rev }).where(eq(family.id, session.familyId));
    }

    const results = outcomes.map(({ id, status, message }): UpsertResult => {
      if (status === "rejected" && message !== undefined) {
        return { id, status, error: { code: "invalid_event", message } };
      }
      if (status === "rejected" || foreign.has(id)) {
        return { id, status: "rejected", error: { code: "id_in_use", message: ID_IN_USE } };
      }
      return { id, status, event: state.get(id)! };
    });
    // A sleep the push itself created or changed is in `results` already.
    const written = new Set(
      outcomes
        .filter(({ status }) => status === "created" || status === "updated")
        .map(({ id }) => id),
    );
    const autoClosed = [...autoBefore]
      .filter(([id]) => !written.has(id) && !foreign.has(id))
      .map(([id, before]) => ({ event: state.get(id)!, before }));
    return { results, beforeById, autoClosed };
  });
}

export async function upsertEvents(
  db: Db,
  session: EventWriter,
  rawEvents: unknown[],
  now: Date,
  options: UpsertOptions = {},
): Promise<UpsertResult[]> {
  return (await upsertEventsWithBefore(db, session, rawEvents, now, options)).results;
}

/** Applies one parsed event to the in-memory state of this push and says what happened. */
function applyInput(
  state: Map<string, EventRow>,
  rawInput: EventInput,
  babyId: string,
  memberId: string | null,
  now: Date,
  latestPlanRows: PlanRow[],
  claimedRowIds: Set<string>,
): "created" | "updated" | "unchanged" | "stale" {
  const current = state.get(rawInput.id);
  // The mark of a sleep the server closed is the server's: see `ownEndedBy`.
  const input = { ...rawInput, payload: ownEndedBy(rawInput, current) };
  const time = writeTime(input.updatedAt, now);

  if (!current) {
    const matched =
      input.type === "sleep" && input.deletedAt === null
        ? matchPlannedRow(latestPlanRows, input.startAt, claimedRowIds)
        : undefined;
    if (matched) claimedRowIds.add(matched.id);
    state.set(input.id, {
      id: input.id,
      babyId,
      type: input.type,
      startAt: input.startAt,
      endAt: input.endAt,
      payload: input.payload,
      source: input.source ?? "tap",
      importJobId: null,
      memberId,
      createdAt: now,
      ...wonTimes(time, undefined),
      deletedAt: input.deletedAt,
      plannedRow: matched ?? null,
      rev: 0,
    });
    return "created";
  }
  if (sameContent(current, input)) return "unchanged";
  if (isStale(time, current, now)) {
    const late = lateRealWrite(current, input);
    if (!late) return "stale";
    state.set(input.id, { ...current, ...late, ...wonTimes(time, current) });
    return "updated";
  }

  state.set(input.id, {
    ...current,
    type: input.type,
    startAt: input.startAt,
    endAt: input.endAt,
    payload: input.payload,
    ...wonTimes(time, current),
    deletedAt: input.deletedAt,
    plannedRow: input.type === "sleep" ? current.plannedRow : null,
  });
  return "updated";
}

/** Finds a live or deleted event of the caller's family. */
async function findOwnEvent(
  tx: Tx,
  session: EventWriter,
  id: string,
): Promise<EventRow | undefined> {
  const [found] = await tx
    .select({ row: event })
    .from(event)
    .where(and(eq(event.id, id), eq(event.babyId, session.babyId)))
    .limit(1);
  return found?.row;
}

async function writeEvent(
  tx: Tx,
  session: EventWriter,
  rev: number,
  id: string,
  changes: Partial<EventRow>,
): Promise<EventRow> {
  const [row] = await tx
    .update(event)
    .set({ ...changes, rev: rev + 1 })
    .where(eq(event.id, id))
    .returning();
  await tx
    .update(family)
    .set({ rev: rev + 1 })
    .where(eq(family.id, session.familyId));
  return row!;
}

/**
 * Edits the fields that are present. The edited event is checked as a whole. An edit that
 * changes nothing writes nothing. An edit with an `updatedAt` that is not after the stored
 * one is refused with a 409 that carries the stored event.
 *
 * An edit that opens a sleep (it removes the end, or turns another event into a sleep with
 * no end) while the baby has a sleep in progress follows the rule of a push (LUL-112):
 * `OpenSleepConflict` with `openSleepAsk`, else the other sleep is closed in this
 * transaction and returned in `autoClosed`.
 */
export async function patchEventWithBefore(
  db: Db,
  session: EventWriter,
  id: string,
  patch: EventPatch,
  now: Date,
  options: UpsertOptions = {},
): Promise<{ event: EventRow; before: EventRow; autoClosed: AutoClosedSleep[] }> {
  return db.transaction(async (tx) => {
    const rev = await lockFamily(tx, session.familyId);
    const current = await findOwnEvent(tx, session, id);
    if (!current || current.deletedAt) throw notFound("There is no such event.");

    const next = validateEventContent({
      type: patch.type ?? current.type,
      startAt: patch.startAt ?? current.startAt,
      endAt: patch.endAt === undefined ? current.endAt : patch.endAt,
      payload: patch.payload ?? current.payload,
    });
    if (!next.ok) throw new HttpError(400, "invalid_request", next.message);
    // Editing the end of a sleep the server closed removes its mark (LUL-112).
    let content = { ...next.value, payload: ownEndedBy(next.value, current) };
    if (sameContent(current, { ...content, deletedAt: null })) {
      return { event: current, before: current, autoClosed: [] };
    }

    const time = writeTime(patch.updatedAt, now);
    if (isStale(time, current, now)) {
      // Only a real end this edit sets may still land on the server's guess (`lateRealWrite`).
      const late = patch.endAt
        ? lateRealWrite(current, { type: content.type, endAt: patch.endAt, deletedAt: null })
        : undefined;
      if (!late) throw staleError(current);
      content = {
        type: current.type,
        startAt: current.startAt,
        endAt: late.endAt!,
        payload: late.payload as Record<string, unknown>,
      };
    }
    const autoClosed: AutoClosedSleep[] = [];
    let nextRev = rev;
    if (isOpenSleep({ ...content, deletedAt: null }) && !isOpenSleep(current)) {
      const inProgress = (await loadOpenSleeps(tx, session.babyId))
        .filter((row) => row.id !== id)
        .sort((a, b) => b.startAt.getTime() - a.startAt.getTime());
      if (inProgress.length > 0) {
        const babyRow = await findBabyById(tx, session.familyId, session.babyId);
        if (!babyRow) throw babyNotFound();
        const context = await loadOpenSleepContext(
          tx,
          session.familyId,
          babyRow,
          await loadPlanRows(tx, session.babyId),
        );
        if (options.openSleepAsk) throw await openSleepConflict(tx, inProgress[0]!, context);
        for (const row of inProgress) {
          const closed = await writeEvent(
            tx,
            session,
            nextRev,
            row.id,
            autoClosedFields(row, content.startAt, context, now),
          );
          nextRev += 1;
          autoClosed.push({ event: closed, before: row });
        }
      }
    }
    const updated = await writeEvent(tx, session, nextRev, id, {
      ...content,
      ...(content.type !== "sleep" && current.plannedRow !== null ? { plannedRow: null } : {}),
      ...wonTimes(time, current),
    });
    return { event: updated, before: current, autoClosed };
  });
}

export async function patchEvent(
  db: Db,
  session: EventWriter,
  id: string,
  patch: EventPatch,
  now: Date,
  options: UpsertOptions = {},
): Promise<EventRow> {
  return (await patchEventWithBefore(db, session, id, patch, now, options)).event;
}

/** Reloads a small set of events by id for a baby (e.g. after a turn enriches plannedRow). */
export async function reloadEvents(
  db: Db,
  babyId: string,
  ids: string[],
): Promise<Map<string, EventRow>> {
  if (ids.length === 0) return new Map();
  const rows = await db
    .select()
    .from(event)
    .where(and(eq(event.babyId, babyId), inArray(event.id, ids)));
  return new Map(rows.map((row) => [row.id, row]));
}

function staleError(current: EventRow): HttpError {
  return new HttpError(409, "stale", "The stored event is newer than this change.", {
    event: eventJson(current),
  });
}

/**
 * Marks an event deleted. Deleting it again changes nothing. `clientTime` is the app's clock,
 * for an app that also sends `updatedAt` on its pushes; a delete that is not after the stored
 * event is refused with a 409.
 */
export async function deleteEventWithBefore(
  db: Db,
  session: EventWriter,
  id: string,
  clientTime: Date | undefined,
  now: Date,
): Promise<{ event: EventRow; before: EventRow }> {
  return db.transaction(async (tx) => {
    const rev = await lockFamily(tx, session.familyId);
    const current = await findOwnEvent(tx, session, id);
    if (!current) throw notFound("There is no such event.");
    if (current.deletedAt) return { event: current, before: current };

    const time = writeTime(clientTime, now);
    // A delete that waited offline still removes a sleep that only the server has closed.
    if (isStale(time, current, now) && !untouchedSinceAutoClose(current)) {
      throw staleError(current);
    }
    const times = wonTimes(time, current);
    const deleted = await writeEvent(tx, session, rev, id, { deletedAt: times.updatedAt, ...times });
    return { event: deleted, before: current };
  });
}

export async function deleteEvent(
  db: Db,
  session: EventWriter,
  id: string,
  clientTime: Date | undefined,
  now: Date,
): Promise<EventRow> {
  return (await deleteEventWithBefore(db, session, id, clientTime, now)).event;
}

export interface ChangePage {
  events: EventRow[];
  /** Pass as `since` on the next pull. */
  cursor: number;
  hasMore: boolean;
}

/**
 * One baby's events written after `since`, oldest write first. Deleted events are included
 * with `deletedAt` set, so the app can drop them.
 */
export async function listChanges(
  db: Db,
  babyId: string,
  since: number,
  limit: number,
): Promise<ChangePage> {
  const rows = await db
    .select({ row: event })
    .from(event)
    .where(and(eq(event.babyId, babyId), gt(event.rev, since)))
    .orderBy(asc(event.rev))
    .limit(limit + 1);

  const events = rows.slice(0, limit).map(({ row }) => row);
  return {
    events,
    cursor: events.at(-1)?.rev ?? since,
    hasMore: rows.length > limit,
  };
}
