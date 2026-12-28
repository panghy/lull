import { accountPatchSchema, getAccount, listBabies, patchAccount } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { getDeps } from "@/lib/deps";
import { json, noContent, parse, readJson } from "@/lib/http";
import { leaveFamily } from "@/lib/invites";
import { isFeedPrepPushesDisabled, syncNudges } from "@/lib/nudges/sync";
import { scheduleSyncPush } from "@/lib/push/sync";
import { memberJson, selfMemberJson } from "@/lib/serialize";

/** Returns the signed-in member (with private feed prep prefs) and all members of the family. */
export const GET = authedRoute(async (_request, { db, session }) => {
  const { member, members } = await getAccount(db, session);
  return json({
    member: selfMemberJson(member),
    members: members.map(memberJson),
    feedPrepServerEnabled: !isFeedPrepPushesDisabled(getDeps()),
  });
});

/** Updates the signed-in member's own display name and/or feed prep preferences. */
export const PATCH = authedRoute(async (request, { db, session }) => {
  const patch = parse(accountPatchSchema, await readJson(request));
  const { member, members, feedPrepChanged } = await patchAccount(db, session, patch);
  if (feedPrepChanged) {
    const babies = await listBabies(db, session.familyId);
    for (const b of babies) {
      await syncNudges(b.id);
    }
    scheduleSyncPush(session.familyId, {
      excludeDevice: session.deviceHeader,
      excludeDeviceId: session.deviceId,
      membersChanged: true,
    });
  }
  return json({
    member: selfMemberJson(member),
    members: members.map(memberJson),
    feedPrepServerEnabled: !isFeedPrepPushesDisabled(getDeps()),
  });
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
