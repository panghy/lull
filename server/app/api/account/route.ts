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
 * Deletes the caller's account. Shares `leaveFamily`:
 * - When other members remain, revokes only the caller's Apple grant, removes only their member
 *   row and devices, nulls their references, and pushes a `membersChanged` sync (refusing with
 *   `409 owner_must_transfer` if the caller is the last owner).
 * - When the caller is the last member, revokes their Apple grant and deletes the family and all
 *   its data. There is no undo.
 */
export const DELETE = authedRoute(async (_request, { db, session }) => {
  await leaveFamily(db, session, getDeps());
  return noContent();
});
