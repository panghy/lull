import { z } from "zod";

import { getDeps } from "@/lib/deps";
import { HttpError, json, parse, route } from "@/lib/http";
import { fireLiveActivityJob, liveActivityJobServices } from "@/lib/live-activities/sync";

const bodySchema = z.object({ jobId: z.uuid(), babyId: z.uuid().optional() });

export const maxDuration = 60;

/**
 * QStash calls this at a scheduled Live Activity lead-time or boundary transition.
 * Authenticated strictly via QStash's `Upstash-Signature`.
 */
export const POST = route(async (request) => {
  const services = liveActivityJobServices(getDeps());
  if (!services) {
    throw new HttpError(503, "push_unavailable", "The server is not set up for Live Activity jobs.");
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
  const { jobId, babyId } = parse(bodySchema, parsed);

  const result = await fireLiveActivityJob(jobId.toLowerCase(), babyId?.toLowerCase());
  return json(result, result.outcome === "busy" ? 503 : 200);
});
