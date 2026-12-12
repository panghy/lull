import { z } from "zod";

import { findBaby } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { listChat } from "@/lib/chat/store";
import { json, parse, readJson } from "@/lib/http";
import { chatTurn } from "@/lib/planner";
import { isStorableText, UNSTORABLE_TEXT } from "@/lib/text";

export const maxDuration = 60;

const bodySchema = z.strictObject({
  text: z.string().trim().min(1).max(4000).refine(isStorableText, UNSTORABLE_TEXT),
});

/** The thread as the parent sees it: hidden work collapsed, receipts kept. */
export const GET = authedRoute(async (_request, { db, session, now }) => {
  const baby = await findBaby(db, session.familyId);
  return json(await listChat(db, baby.id, now));
});

/** A parent message. The answer holds the new rows, the plan update and events the model wrote. */
export const POST = authedRoute(async (request, { session }) => {
  const { text } = parse(bodySchema, await readJson(request));
  return json(
    await chatTurn(session.familyId, session.deviceId, session.memberId, text, session.deviceHeader),
  );
});
