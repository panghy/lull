import { z } from "zod";

import { resolveBaby } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { updateInHourCycle } from "@/lib/hour-cycle";
import { json, parse, readJson } from "@/lib/http";
import { currentUpdate, replanNow } from "@/lib/planner";

/** Streamed model calls allow up to 90 s total (20 s idle cap); see lib/llm/openrouter.ts. */
export const maxDuration = 120;

const bodySchema = z.strictObject({ reason: z.enum(["onboarding", "manual"]).optional() });

/** The current plan, status line, decision and question. */
export const GET = authedRoute(async (_request, { db, session }) => {
  const babyRow = await resolveBaby(db, session.familyId, { babyHeader: session.babyHeader });
  return json(
    updateInHourCycle(
      await currentUpdate(session.familyId, babyRow.id, session.deviceId, session.deviceHeader),
      session.hourCycle,
    ),
  );
});

/** Makes a plan now, without the debounce: the first plan of onboarding, or on request. */
export const POST = authedRoute(async (request, { db, session }) => {
  const text = await request.clone().text();
  const body = parse(bodySchema, text.trim() === "" ? {} : await readJson(request));
  const babyRow = await resolveBaby(db, session.familyId, {
    babyHeader: session.babyHeader,
    write: true,
  });
  return json(
    updateInHourCycle(
      await replanNow(
        session.familyId,
        babyRow.id,
        session.deviceId,
        session.memberId,
        body.reason ?? "manual",
        session.deviceHeader,
      ),
      session.hourCycle,
    ),
  );
});
