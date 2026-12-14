import { resolveBaby } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { json } from "@/lib/http";
import { onboardingQuestions } from "@/lib/planner";

export const maxDuration = 120;

/**
 * The model's first questions for this baby (spec 7, step 4): three to six in one set.
 * Asking again while that set is open returns the same set without a model call.
 */
export const POST = authedRoute(async (_request, { db, session }) => {
  const baby = await resolveBaby(db, session.familyId, {
    babyHeader: session.babyHeader,
    write: true,
  });
  return json(
    await onboardingQuestions(session.familyId, baby.id, session.deviceId, session.memberId),
  );
});
