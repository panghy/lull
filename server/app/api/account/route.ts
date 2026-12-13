import { accountPatchSchema, getAccount, patchAccount } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { getDeps } from "@/lib/deps";
import { json, noContent, parse, readJson } from "@/lib/http";
import { leaveFamily } from "@/lib/invites";
import { memberJson } from "@/lib/serialize";

/** Returns the signed-in member and all members of the family (for "Logged by" and roles). */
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
 * Deletes the caller's account. Shares `leaveFamily` with `autoPromoteLastOwner: true` (App Store
 * 5.1.1(v): deletion is never blocked):
 * - When other members remain, if the caller is the last owner the oldest remaining member is
 *   promoted to `owner`; then only the caller's Apple grant is revoked, their member row and
 *   devices are removed, their references are nulled, and a `membersChanged` sync push is sent.
 * - When the caller is the last member, their Apple grant is revoked and the family and all its
 *   data are deleted. There is no undo.
 */
export const DELETE = authedRoute(async (_request, { db, session }) => {
  await leaveFamily(db, session, getDeps(), { autoPromoteLastOwner: true });
  return noContent();
});
