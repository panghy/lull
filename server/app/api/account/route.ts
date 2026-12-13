import { accountPatchSchema, deleteAccount, getAccount, patchAccount } from "@/lib/account";
import { revokeAppleGrants } from "@/lib/auth/apple-grant";
import { authedRoute } from "@/lib/auth/session";
import { getDeps } from "@/lib/deps";
import { json, noContent, parse, readJson } from "@/lib/http";
import { memberJson } from "@/lib/serialize";

/** Returns the signed-in member and all members of the family (for "Logged by"). */
export const GET = authedRoute(async (_request, { db, session }) => {
  const { member, members } = await getAccount(db, session);
  return json({ member: memberJson(member), members: members.map(memberJson) });
});

/** Sets the signed-in member's own display name (trimmed, 1–40 characters). */
export const PATCH = authedRoute(async (request, { db, session }) => {
  const patch = parse(accountPatchSchema, await readJson(request));
  const { member, members } = await patchAccount(db, session, patch);
  return json({ member: memberJson(member), members: members.map(memberJson) });
});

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
