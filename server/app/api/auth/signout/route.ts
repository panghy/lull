import { signOut } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { noContent } from "@/lib/http";

/** Signs this device out: its token stops working and it gets no more pushes. */
export const POST = authedRoute(async (_request, { db, session }) => {
  await signOut(db, session);
  return noContent();
});
