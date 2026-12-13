import { authedRoute } from "@/lib/auth/session";
import { noContent } from "@/lib/http";
import { cancelInvite } from "@/lib/invites";

type Params = { id: string };

/** Cancels an unused caregiver invite belonging to the caller's family. */
export const DELETE = authedRoute<Params>(async (_request, { db, session }, params) => {
  await cancelInvite(db, session, params.id);
  return noContent();
});
