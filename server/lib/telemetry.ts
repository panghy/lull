import { lt, sql } from "drizzle-orm";
import { z } from "zod";

import type { Db } from "./db/client";
import { productEvent, type ProductEventName } from "./db/schema";
import { HttpError, badRequest } from "./http";

export const MAX_TELEMETRY_BODY_BYTES = 4096;
export const TELEMETRY_RATE_LIMIT = 60;
export const TELEMETRY_RATE_WINDOW_MS = 60 * 60_000;
export const TELEMETRY_RETENTION_DAYS = 90;
export const TELEMETRY_PRUNE_SAMPLE = 0.01;
const PRUNE_BATCH = 500;

const source = z.enum(["onboarding", "home", "chat", "settings"]);
const tier = z.enum(["standard", "pro", "byok"]);
const billingPeriod = z.enum(["annual", "monthly"]);

const event = <N extends ProductEventName, S extends z.ZodRawShape>(name: N, properties: S) =>
  z.strictObject({
    anonId: z.uuid(),
    event: z.literal(name),
    properties: z.strictObject(properties),
    appVersion: z.string().regex(/^[0-9A-Za-z._ ()-]{1,40}$/).optional(),
    osVersion: z.string().regex(/^(iOS|iPadOS) [0-9.]{1,16}$/).optional(),
  });

/** The closed event taxonomy. Properties are enums and booleans only: no free text. */
export const telemetrySchema = z.discriminatedUnion("event", [
  event("sign_in_completed", {
    source: z.enum(["sign_in", "join_invite"]),
    is_new_family: z.boolean(),
  }),
  event("onboarding_started", { step: z.literal("baby") }),
  event("baby_added", { source: z.enum(["onboarding", "add_baby"]) }),
  event("paywall_viewed", { source, billing_period: billingPeriod }),
  event("paywall_plan_tapped", {
    source,
    tier: z.enum(["standard", "pro", "byok", "free"]),
    billing_period: billingPeriod.optional(),
  }),
  event("purchase_started", { source, tier, billing_period: billingPeriod }),
  event("purchase_completed", { source, tier, billing_period: billingPeriod, is_trial: z.boolean() }),
  event("purchase_cancelled", {
    source,
    tier,
    billing_period: billingPeriod,
    reason: z.enum(["user_cancelled", "pending", "failed"]),
  }),
  event("first_event_logged", {
    event_type: z.enum([
      "sleep",
      "feed_bottle",
      "feed_breast",
      "diaper",
      "cue",
      "stir",
      "settled",
      "day_start",
      "note",
      "status",
    ]),
    source: z.enum(["tap", "chat", "widget", "onboarding"]),
  }),
  event("qr_invite_shared", { method: z.enum(["qr_displayed", "share_link"]) }),
  event("rating_prompt_shown", {}),
]);

export type TelemetryEvent = z.output<typeof telemetrySchema>;

/** Reads a telemetry body, checking the byte length before parsing. */
export async function readTelemetryBody(request: Request): Promise<unknown> {
  const text = await request.text();
  if (Buffer.byteLength(text, "utf8") > MAX_TELEMETRY_BODY_BYTES) {
    throw new HttpError(413, "payload_too_large", "The request body is too large.");
  }
  try {
    return JSON.parse(text);
  } catch {
    throw badRequest("The request body must be JSON.");
  }
}

/** Stores one event. Takes no session: nothing that identifies the family reaches the table. */
export async function recordProductEvent(db: Db, telemetry: TelemetryEvent): Promise<void> {
  await db.insert(productEvent).values({
    anonId: telemetry.anonId,
    eventName: telemetry.event,
    properties: telemetry.properties as Record<string, string | boolean>,
    appVersion: telemetry.appVersion ?? null,
    osVersion: telemetry.osVersion ?? null,
  });
}

/** Deletes up to 500 events older than the retention window. */
export async function pruneProductEvents(db: Db, now: Date): Promise<void> {
  const cutoff = new Date(now.getTime() - TELEMETRY_RETENTION_DAYS * 86_400_000);
  const stale = db
    .select({ id: productEvent.id })
    .from(productEvent)
    .where(lt(productEvent.createdAt, cutoff))
    .limit(PRUNE_BATCH);
  await db.delete(productEvent).where(sql`${productEvent.id} IN (${stale})`);
}
