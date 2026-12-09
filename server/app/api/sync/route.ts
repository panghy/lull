import { findBaby, findFamily } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { listChanges } from "@/lib/events/store";
import { badRequest, json } from "@/lib/http";
import { babyJson, eventJson, familyJson } from "@/lib/serialize";

const DEFAULT_LIMIT = 500;
const MAX_LIMIT = 1000;

function wholeNumber(
  value: string | null,
  name: string,
  min: number,
  max: number,
): number | undefined {
  if (value === null) return undefined;
  const parsed = /^\d{1,15}$/.test(value) ? Number(value) : Number.NaN;
  if (!(parsed >= min && parsed <= max)) {
    throw badRequest(`${name}: must be a whole number from ${min} to ${max}`);
  }
  return parsed;
}

/**
 * Pulls the family, the baby and the events written after the cursor `since`.
 * Without `since` it returns everything from the start. Pass the returned `cursor` as `since`
 * next time; while `hasMore` is true, pull again at once.
 */
export const GET = authedRoute(async (request, { db, session }) => {
  const query = new URL(request.url).searchParams;
  const since = wholeNumber(query.get("since"), "since", 0, Number.MAX_SAFE_INTEGER) ?? 0;
  const limit = wholeNumber(query.get("limit"), "limit", 1, MAX_LIMIT) ?? DEFAULT_LIMIT;

  const familyRow = await findFamily(db, session.familyId);
  const babyRow = await findBaby(db, session.familyId);
  const page = await listChanges(db, session.familyId, since, limit);

  return json({
    family: familyJson(familyRow),
    baby: babyJson(babyRow),
    events: page.events.map(eventJson),
    // Text, so the app treats it as opaque and no client loses digits.
    cursor: String(page.cursor),
    hasMore: page.hasMore,
  });
});
