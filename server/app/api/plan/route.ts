import { z } from "zod";

import { authedRoute } from "@/lib/auth/session";
import { json, parse, readJson } from "@/lib/http";
import { currentUpdate, replanNow } from "@/lib/planner";

/** The model may take up to 30 s; see lib/llm/openrouter.ts. */
export const maxDuration = 60;

const bodySchema = z.strictObject({ reason: z.enum(["onboarding", "manual"]).optional() });

/** The current plan, status line, decision and question. */
export const GET = authedRoute(async (_request, { session }) => {
  return json(await currentUpdate(session.familyId, session.deviceId, session.deviceHeader));
});

/** Makes a plan now, without the debounce: the first plan of onboarding, or on request. */
export const POST = authedRoute(async (request, { session }) => {
  const text = await request.clone().text();
  const body = parse(bodySchema, text.trim() === "" ? {} : await readJson(request));
  return json(
    await replanNow(
      session.familyId,
      session.deviceId,
      session.memberId,
      body.reason ?? "manual",
      session.deviceHeader,
    ),
  );
});
