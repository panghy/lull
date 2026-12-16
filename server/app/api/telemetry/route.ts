import { authedRoute } from "@/lib/auth/session";
import { noContent, parse } from "@/lib/http";
import { enforceRateLimit } from "@/lib/rate-limit";
import {
  TELEMETRY_PRUNE_SAMPLE,
  TELEMETRY_RATE_LIMIT,
  TELEMETRY_RATE_WINDOW_MS,
  pruneProductEvents,
  readTelemetryBody,
  recordProductEvent,
  telemetrySchema,
} from "@/lib/telemetry";

/**
 * Records one funnel event. The session is only an anti-spam gate: its family, member and
 * device ids are never stored or logged with the event.
 */
export const POST = authedRoute(async (request, { db, session, now }) => {
  enforceRateLimit(
    `telemetry:device:${session.deviceId}`,
    TELEMETRY_RATE_LIMIT,
    TELEMETRY_RATE_WINDOW_MS,
  );
  const telemetry = parse(telemetrySchema, await readTelemetryBody(request));
  await recordProductEvent(db, telemetry);
  if (Math.random() < TELEMETRY_PRUNE_SAMPLE) {
    // Housekeeping only: a failed prune must not fail a write that is already stored.
    try {
      await pruneProductEvents(db, now);
    } catch {}
  }
  return noContent();
});
