import { deleteAccount } from "@/lib/account";
import { revokeAppleGrants } from "@/lib/auth/apple-grant";
import { authedRoute } from "@/lib/auth/session";
import { getDeps } from "@/lib/deps";
import { noContent } from "@/lib/http";

/**
 * Deletes the account: the family and every row that belongs to it. There is no undo.
 *
 * First the server gives the Sign in with Apple authorization back to Apple, as Apple
 * requires of apps that offer account deletion. A failed revoke does not stop the deletion.
 */
export const DELETE = authedRoute(async (_request, { db, session }) => {
  await revokeAppleGrants(getDeps(), session.familyId);
  await deleteAccount(db, session);
  return noContent();
});
