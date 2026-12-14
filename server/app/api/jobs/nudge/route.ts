import { z } from "zod";

import { getDeps } from "@/lib/deps";
import { HttpError, json, parse, route } from "@/lib/http";
import { fireNudge } from "@/lib/nudges/fire";
import { nudgeServices } from "@/lib/nudges/sync";

const bodySchema = z.object({ nudgeId: z.uuid(), babyId: z.uuid().optional() });

/**
 * Seconds Vercel lets this route run. A hard-limit job waits for a re-plan, which the planner
 * bounds at 90 seconds total (20 s idle cap); without this a project with a shorter default would
 * stop the job before it has pushed.
 */
export const maxDuration = 120;

/**
 * QStash calls this at a nudge's time, with `{ "nudgeId": "…" }`. There is no device token:
 * the caller is known by QStash's signature of the body and of this route's public URL.
 *
 * The answer is 200 for everything that is decided, also "not sent". A 503 asks QStash to
 * call again: APNs could not be reached (`retry`), or another delivery holds the nudge and
 * has not finished (`busy`).
 */
export const POST = route(async (request) => {
  const services = nudgeServices(getDeps());
  if (!services) {
    throw new HttpError(503, "push_unavailable", "The server is not set up for pushes.");
  }

  const body = await request.text();
  const signed = await services.qstash.verify({
    signature: request.headers.get("upstash-signature"),
    body,
    url: services.jobUrl,
  });
  if (!signed) throw new HttpError(401, "invalid_signature", "The request is not from QStash.");

  let parsed: unknown;
  try {
    parsed = JSON.parse(body);
  } catch {
    parsed = undefined;
  }
  const { nudgeId, babyId } = parse(bodySchema, parsed);

  const result = await fireNudge(nudgeId.toLowerCase(), babyId?.toLowerCase());
  const again = result.outcome === "retry" || result.outcome === "busy";
  return json(result, again ? 503 : 200);
});
