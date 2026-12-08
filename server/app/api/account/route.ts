import { deleteAccount } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { noContent } from "@/lib/http";

/** Deletes the account: the family and every row that belongs to it. There is no undo. */
export const DELETE = authedRoute(async (_request, { db, session }) => {
  await deleteAccount(db, session);
  return noContent();
});
