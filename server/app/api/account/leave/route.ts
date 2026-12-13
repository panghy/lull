import { authedRoute } from "@/lib/auth/session";
import { getDeps } from "@/lib/deps";
import { noContent } from "@/lib/http";
import { leaveFamily } from "@/lib/invites";

/**
 * Leaves the family: removes only the caller when other caregivers remain; deletes the family
 * and its data (and revokes the caller's Apple grant) when the caller is the last member.
 */
export const POST = authedRoute(async (_request, { db, session }) => {
  await leaveFamily(db, session, getDeps());
  return noContent();
});
