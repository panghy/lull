import { resolveBaby } from "@/lib/account";
import { authedRoute } from "@/lib/auth/session";
import { parseEventId } from "@/lib/events/validation";
import { json, notFound, parse, readJson } from "@/lib/http";
import { answerQuestion } from "@/lib/planner";
import { answersBodySchema } from "@/lib/questions";

export const maxDuration = 120;

type Params = { id: string };

/** Answers or skips items of a question set. Items left out stay open. */
export const POST = authedRoute<Params>(async (request, { db, session }, params) => {
  const id = parseEventId(params.id);
  if (!id) throw notFound("There is no such question.");
  const { answers } = parse(answersBodySchema, await readJson(request));
  const baby = await resolveBaby(db, session.familyId, {
    babyHeader: session.babyHeader,
    write: true,
  });
  return json(
    await answerQuestion(
      session.familyId,
      baby.id,
      session.deviceId,
      session.memberId,
      id,
      answers.map((answer) => ({
        itemId: answer.itemId,
        ...(answer.option ? { option: answer.option } : {}),
        ...(answer.text ? { text: answer.text } : {}),
        skipped: answer.skipped === true,
      })),
      session.deviceHeader,
    ),
  );
});
