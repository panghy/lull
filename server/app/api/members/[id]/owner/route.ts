import { authedRoute } from "@/lib/auth/session";
import { json } from "@/lib/http";
import { promoteMemberToOwner } from "@/lib/invites";
import { memberJson } from "@/lib/serialize";

/** Promotes another family member to `owner` (owner only). */
export const POST = authedRoute(async (_request, { db, session }, params: { id: string }) => {
  const { member, members } = await promoteMemberToOwner(db, session, params.id);
  return json({ member: memberJson(member), members: members.map(memberJson) });
});
