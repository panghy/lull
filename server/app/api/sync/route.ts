import { findFamily, resolveBaby } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { resolveEntitlement } from "@/lib/billing/entitlement";
import { isManagedTier } from "@/lib/billing/products";
import { listChanges } from "@/lib/events/store";
import { bodyInHourCycle } from "@/lib/hour-cycle";
import { badRequest, json } from "@/lib/http";
import { currentUpdate } from "@/lib/planner";
import { babyJson, eventJson, familyJson } from "@/lib/serialize";

/** A pull at the end of a debounce window runs the waiting planner call (up to 90 s total). */
export const maxDuration = 120;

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
 * Pulls the family, the baby and the events written after the cursor `since`, and with the
 * last page the `update`: plan, status line, open decision and question.
 * Without `since` it returns everything from the start. Pass the returned `cursor` as `since`
 * next time; while `hasMore` is true, pull again at once.
 */
export const GET = authedRoute(
  async (request, { db, session, now }) => {
    const query = new URL(request.url).searchParams;
    const since = wholeNumber(query.get("since"), "since", 0, Number.MAX_SAFE_INTEGER) ?? 0;
    const limit = wholeNumber(query.get("limit"), "limit", 1, MAX_LIMIT) ?? DEFAULT_LIMIT;

    const [familyRow, babyRow, entitlement] = await Promise.all([
      findFamily(db, session.familyId),
      resolveBaby(db, session.familyId, { babyHeader: session.babyHeader }),
      resolveEntitlement(db, session.familyId, now),
    ]);
    const page = await listChanges(db, babyRow.id, since, limit);

    const body = {
      // A Watch gets an explicit allowlist, never the full family projection.
      family:
        session.platform === "watch"
          ? { id: familyRow.id, timeZone: familyRow.timeZone, volumeUnit: familyRow.volumeUnit }
          : familyJson(familyRow, {
              managed: isManagedTier(entitlement.tier) && !familyRow.preferByok,
            }),
      baby: babyJson(babyRow),
      events: page.events.map(eventJson),
      // Text, so the app treats it as opaque and no client loses digits.
      cursor: String(page.cursor),
      hasMore: page.hasMore,
      // The plan belongs to the whole log, so it comes with the last page only.
      ...(page.hasMore
        ? {}
        : {
            update: await currentUpdate(
              session.familyId,
              babyRow.id,
              session.deviceId,
              session.deviceHeader,
            ),
          }),
      serverTime: now.toISOString(),
    };
    return json(bodyInHourCycle(body, session.hourCycle));
  },
  { allowWatch: true },
);
