import type { EventRow } from "../serialize";

/** The payload keys the Home bottle follow-up card (LUL-81) may change. */
const FOLLOW_UP_KEYS = new Set(["followUp", "takenMl", "offeredMl"]);

const sameInstant = (a: Date | null | undefined, b: Date | null | undefined) =>
  (a?.getTime() ?? null) === (b?.getTime() ?? null);

/** Taken at least half of offered (a bottle with no amounts counts as finished). */
function tookHalf(payload: Record<string, unknown>): boolean {
  const offered = typeof payload.offeredMl === "number" ? payload.offeredMl : undefined;
  const taken = typeof payload.takenMl === "number" ? payload.takenMl : offered;
  if (offered === undefined || taken === undefined) return true;
  return taken * 2 >= offered;
}

/**
 * LUL-81: an answer to the bottle follow-up card (or its Undo) that is only a quiet fact for
 * the next plan, so it is stored and pushed with no model turn. Strict: a bottle on both
 * sides, the same times, only `followUp` / `takenMl` / `offeredMl` changed, a `followUp`
 * on one side, and taken >= half of offered both before and after (so an answer, or the
 * Undo of one, that crosses the threshold re-plans). Anything else is a normal edit.
 */
export function isQuietBottleFollowUp(before: EventRow | undefined, after: EventRow): boolean {
  if (!before || before.type !== "feed_bottle" || after.type !== "feed_bottle") return false;
  if (!sameInstant(before.startAt, after.startAt) || !sameInstant(before.endAt, after.endAt)) {
    return false;
  }
  const a = (before.payload ?? {}) as Record<string, unknown>;
  const b = (after.payload ?? {}) as Record<string, unknown>;
  for (const key of new Set([...Object.keys(a), ...Object.keys(b)])) {
    if (FOLLOW_UP_KEYS.has(key)) continue;
    if (JSON.stringify(a[key]) !== JSON.stringify(b[key])) return false;
  }
  if (a.followUp === undefined && b.followUp === undefined) return false;
  return tookHalf(a) && tookHalf(b);
}
