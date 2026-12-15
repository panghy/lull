import { authedRoute } from "@/lib/auth/session";
import { json, ownerRequired } from "@/lib/http";
import { createInvite } from "@/lib/invites";
import { enforceRateLimit } from "@/lib/rate-limit";

const CREATE_LIMIT = 10;
const CREATE_WINDOW_MS = 60 * 60_000;

/** Creates a 24-hour single-use caregiver invite for the caller's family (owner only). */
export const POST = authedRoute(async (_request, { db, session, now }) => {
  // Reject non-owners before touching the shared family rate-limit bucket.
  if (session.role !== "owner") throw ownerRequired();
  enforceRateLimit(`invite:create:${session.familyId}`, CREATE_LIMIT, CREATE_WINDOW_MS);
  const created = await createInvite(db, session, now);
  return json(
    {
      invite: {
        id: created.id,
        token: created.token,
        url: created.url,
        expiresAt: created.expiresAt.toISOString(),
      },
    },
    201,
  );
});
