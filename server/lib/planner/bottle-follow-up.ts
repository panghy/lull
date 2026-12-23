import { and, eq, gt } from "drizzle-orm";

import type { Db, Tx } from "../db/client";
import { baby, event, plannerState } from "../db/schema";
import type { EventRow } from "../serialize";
import { advancePlanLogRev, latestPlanRow } from "./plans";

/** The payload keys the Home bottle follow-up card (LUL-81) may change. */
const FOLLOW_UP_KEYS = new Set(["followUp", "takenMl", "offeredMl"]);

const sameInstant = (a: Date | null | undefined, b: Date | null | undefined) =>
  (a?.getTime() ?? null) === (b?.getTime() ?? null);

const amount = (value: unknown) => (typeof value === "number" ? value : undefined);

/**
 * Taken at least half of offered (a bottle with no amounts counts as finished). "Didn't take
 * it" never is, even on a bottle with no positive amount (LUL-81 review: offered <= 0 with
 * followUp "none" re-plans).
 */
function tookHalf(payload: Record<string, unknown>): boolean {
  if (payload.followUp === "none") return false;
  const offered = amount(payload.offeredMl);
  const taken = amount(payload.takenMl) ?? offered;
  if (offered === undefined || taken === undefined) return true;
  return taken * 2 >= offered;
}

/** The bottle's amounts, one standing in for the other when only one was logged. */
function amounts(payload: Record<string, unknown>): { offered?: number; taken?: number } {
  const offered = amount(payload.offeredMl);
  const taken = amount(payload.takenMl);
  return { offered: offered ?? taken, taken: taken ?? offered };
}

/**
 * The shape of an answer to the card, or of its Undo (LUL-81 review round 3): one side has no
 * `followUp` and is finished (taken == offered, or no amounts); "all" keeps both amounts as they
 * were; "less" keeps offered. The app's event form drops `followUp` on any amount edit, so an
 * edit of an answered bottle also looks like "followUp changed": it is not this shape.
 */
function answerShape(a: Record<string, unknown>, b: Record<string, unknown>): boolean {
  if ((a.followUp === undefined) === (b.followUp === undefined)) return false;
  const [open, answer] = a.followUp === undefined ? [a, b] : [b, a];
  const was = amounts(open);
  const now = amounts(answer);
  if (was.offered !== was.taken) return false;
  switch (answer.followUp) {
    case "all":
      return was.offered === now.offered && was.taken === now.taken;
    case "less":
      return was.offered === now.offered;
    default:
      return false;
  }
}

/**
 * What a bottle edit is for the planner (LUL-81), or undefined when it is not a follow-up answer
 * at all (a normal edit). A follow-up edit is a bottle on both sides, the same times, only
 * `followUp` / `takenMl` / `offeredMl` changed, and a `followUp` on one side. Then:
 * - "quiet": an answer, or its Undo, in the card's shape (`answerShape`), with taken >= half of
 *   offered before and after: a fact for the next plan, no model turn now.
 * - "repeat": the same re-planning answer again (another phone answered the same bottle in the
 *   same sync window): `followUp` the same, under half both sides, the same offered amount.
 *   The plan made for the first answer already covers it: re-plan once per bottle.
 * - "replan": any other follow-up edit (crossing half, a new amount, an edit keeping the answer).
 */
export function bottleFollowUpKind(
  before: EventRow | undefined,
  after: EventRow,
): "quiet" | "repeat" | "replan" | undefined {
  if (!before || before.type !== "feed_bottle" || after.type !== "feed_bottle") return undefined;
  if (before.deletedAt || after.deletedAt) return undefined;
  if (!sameInstant(before.startAt, after.startAt) || !sameInstant(before.endAt, after.endAt)) {
    return undefined;
  }
  const a = (before.payload ?? {}) as Record<string, unknown>;
  const b = (after.payload ?? {}) as Record<string, unknown>;
  for (const key of new Set([...Object.keys(a), ...Object.keys(b)])) {
    if (FOLLOW_UP_KEYS.has(key)) continue;
    if (JSON.stringify(a[key]) !== JSON.stringify(b[key])) return undefined;
  }
  if (a.followUp === undefined && b.followUp === undefined) return undefined;
  if (a.followUp !== b.followUp) {
    return answerShape(a, b) && tookHalf(a) && tookHalf(b) ? "quiet" : "replan";
  }
  if (
    !tookHalf(a) &&
    !tookHalf(b) &&
    a.followUp !== undefined &&
    amount(a.offeredMl) === amount(b.offeredMl)
  ) {
    return "repeat";
  }
  return "replan";
}

/** An answer to the bottle follow-up card (or its Undo) that needs no model turn of its own. */
export function isQuietBottleFollowUp(before: EventRow | undefined, after: EventRow): boolean {
  return bottleFollowUpKind(before, after) === "quiet";
}

/**
 * Decides a bottle follow-up edit inside the `baby` + `planner_state` lock (the order every
 * turn's save and Undo take). A quiet answer, or a repeat answer whose first answer is already
 * planned, is stored with no model turn AND the plan in force has its `logRev` advanced to the
 * edit's rev in the same transaction, so the answering phone's write barrier clears with no app
 * special case. With a planner call running (lease), or any re-plan still pending, it is not
 * handled here: the caller takes the normal pending path, and the plan that turn saves covers
 * the answer (a running turn coalesces a repeat answer at commit, see `coalescedBottleRepeats`).
 */
export async function settleBottleFollowUp(
  db: Db,
  babyId: string,
  before: EventRow | undefined,
  after: EventRow,
  now: Date,
): Promise<boolean> {
  const kind = bottleFollowUpKind(before, after);
  if (kind !== "quiet" && kind !== "repeat") return false;
  return db.transaction(async (tx) => {
    const [exists] = await tx
      .select({ id: baby.id })
      .from(baby)
      .where(eq(baby.id, babyId))
      .for("no key update");
    if (!exists) return false;
    const [state] = await tx
      .select()
      .from(plannerState)
      .where(eq(plannerState.babyId, babyId))
      .for("no key update");
    const leaseActive = state?.leaseUntil != null && state.leaseUntil.getTime() > now.getTime();
    const pending =
      state != null &&
      (state.pendingEventIds.length > 0 ||
        state.pendingSince !== null ||
        state.pendingReason !== null ||
        state.retryAfter !== null);
    if (leaseActive || pending) return false;
    const latest = await latestPlanRow(tx, babyId);
    // A repeat is only a no-op once the plan has seen the first answer.
    if (kind === "repeat" && (!latest || latest.logRev < before!.rev)) return false;
    if (latest) await advancePlanLogRev(tx, latest.id, after.rev);
    return true;
  });
}

/**
 * At a plan turn's commit (inside its `planner_state` lock): the log writes since the turn read
 * the log (`rev > turnLogRev`) that are only answers the turn needs no new turn for, compared
 * with the bottle as the turn saw it: a repeat answer to a bottle it saw answered (another
 * phone, same sync window), or a quiet answer (Took it all during the bottle's own re-plan).
 * The turn covers them: its plan takes their rev, and their ids leave the pending queue, so the
 * bottle re-plans once. Any other newer write: none (the normal follow-up turn runs).
 */
export async function coalescedBottleRepeats(
  tx: Tx,
  babyId: string,
  seen: readonly EventRow[],
  turnLogRev: number,
): Promise<{ ids: string[]; rev: number } | undefined> {
  const newer = await tx
    .select()
    .from(event)
    .where(and(eq(event.babyId, babyId), gt(event.rev, turnLogRev)));
  if (newer.length === 0) return undefined;
  const byId = new Map(seen.map((row) => [row.id, row]));
  for (const row of newer) {
    const kind = bottleFollowUpKind(byId.get(row.id), row as EventRow);
    if (kind !== "repeat" && kind !== "quiet") return undefined;
  }
  return {
    ids: newer.map((row) => row.id),
    rev: Math.max(...newer.map((row) => row.rev)),
  };
}

/**
 * The `planner_state` change when a turn absorbs answers (`coalescedBottleRepeats`): their ids
 * leave the pending queue. The wake (`pendingSince`, `retryAfter`) goes too only when nothing
 * else is pending and `pendingSince` is no older than the turn's server claim/lease start time
 * (`claimedAt`, server clock): an older one is another wake (the restore after a cancelled turn,
 * see `index.ts`) and stays. Comparing against the server claim time rather than the absorbed
 * rows' client-stamped `event.updated_at` keeps an offline phone's past clock from wiping an
 * older wake (LUL-101). Undefined when none of them is pending.
 */
export function pendingAfterAbsorb(
  state: { pendingEventIds: string[]; pendingReason: string | null; pendingSince: Date | null },
  absorbed: { ids: string[] },
  claimedAt: Date,
): { pendingEventIds: string[]; pendingSince?: null; retryAfter?: null } | undefined {
  const left = state.pendingEventIds.filter((id) => !absorbed.ids.includes(id));
  if (left.length === state.pendingEventIds.length) return undefined;
  const ownWake =
    state.pendingSince === null || state.pendingSince.getTime() >= claimedAt.getTime();
  return left.length === 0 && state.pendingReason === null && ownWake
    ? { pendingEventIds: [], pendingSince: null, retryAfter: null }
    : { pendingEventIds: left };
}
