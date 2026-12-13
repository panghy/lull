import { authedRoute } from "@/lib/auth/session";
import { noContent } from "@/lib/http";
import { removeMember } from "@/lib/invites";

type Params = { id: string };

/** Removes another caregiver from the family and revokes their sessions and push tokens. */
export const DELETE = authedRoute<Params>(async (_request, { db, session }, params) => {
  await removeMember(db, session, params.id);
  return noContent();
});
