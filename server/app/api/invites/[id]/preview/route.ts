import { getDeps } from "@/lib/deps";
import { json, route } from "@/lib/http";
import { previewInvite } from "@/lib/invites";
import { clientIp, enforceRateLimit } from "@/lib/rate-limit";

type Params = { id: string };

const PREVIEW_LIMIT = 30;
const PREVIEW_WINDOW_MS = 15 * 60_000;

/**
 * Unauthenticated preview of a caregiver invite: returns only the inviter's display name and the
 * family's baby names, and nothing else.
 */
export const GET = route<Params>(async (request, params) => {
  enforceRateLimit(`invite:preview:${clientIp(request)}`, PREVIEW_LIMIT, PREVIEW_WINDOW_MS);
  const { db, now } = getDeps();
  const preview = await previewInvite(db, params.id, now());
  return json(preview);
});
