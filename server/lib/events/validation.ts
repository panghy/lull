import { z } from "zod";

import type { EventSource, EventType } from "../db/schema";
import { describeIssue } from "../http";
import { findUnstorableText, UNSTORABLE_TEXT } from "../text";

/** The MVP event types (MVP cut E4). Solids, routine steps and resettle attempts come later. */
export const EVENT_TYPES = [
  "sleep",
  "feed_breast",
  "feed_bottle",
  "diaper",
  "cue",
  "stir",
  "settled",
  "day_start",
  "decision",
  "note",
  "status",
] as const satisfies readonly EventType[];

export const EVENT_SOURCES = [
  "tap",
  "chat",
  "watch",
  "siri",
  "widget",
  "import",
  "model",
] as const satisfies readonly EventSource[];

/** Size limit for one payload, as JSON text. */
export const MAX_PAYLOAD_CHARS = 8192;
/** Max length of an optional plain-text note on a feed, diaper, or sleep event. */
export const MAX_EVENT_NOTE_CHARS = 280;

const MIN_TIME = Date.parse("2000-01-01T00:00:00Z");
const MAX_TIME = Date.parse("2100-01-01T00:00:00Z");

/** A name such as "yawning" or "let_sleep": the app and the model may add new ones. */
const slug = z
  .string()
  .regex(/^[a-z][a-z0-9_]{0,39}$/, "must be a lower-case name like rubbing_eyes");
/** Stir detail slug: lower-case letters, digits, underscores; max 32 chars, up to 8 per stir. */
export const STIR_DETAIL_PATTERN = /^[a-z][a-z0-9_]{0,31}$/;
export const MAX_STIR_DETAILS = 8;
const stirDetailSlug = z
  .string()
  .regex(STIR_DETAIL_PATTERN, "must be a lower-case name like eyes_open (max 32 characters)");
const millilitres = z.number().min(0).max(1000);
/** Optional plain-text note on feeds, diapers, and sleeps: trimmed, <=280 chars, no control chars. */
const eventNote = z
  .string()
  .refine((value) => !/\p{Cc}/u.test(value), "must not contain control characters")
  .transform((value) => value.trim())
  .refine(
    (value) => value.length <= MAX_EVENT_NOTE_CHARS,
    `must be at most ${MAX_EVENT_NOTE_CHARS} characters`,
  )
  .transform((value) => (value === "" ? undefined : value));
const uuidText = z
  .string()
  .regex(
    /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/,
    "must be a UUID",
  )
  .transform((value) => value.toLowerCase());

/** An ISO 8601 time with "Z" or an offset. A time without a zone is ambiguous, so it is refused. */
const instant = z.iso
  .datetime({ offset: true, message: "must be an ISO 8601 time with a time zone" })
  .transform((value) => new Date(value))
  .refine((value) => value.getTime() >= MIN_TIME && value.getTime() < MAX_TIME, {
    message: "must be between the years 2000 and 2100",
  });

/**
 * Payload fields per event type (spec 4.2). Known fields are checked; unknown fields are kept,
 * so a newer app or the model can send more without a server change.
 */
export const PAYLOAD_SCHEMAS = {
  sleep: z.looseObject({
    location: z.enum(["crib", "contact", "stroller", "car"]).optional(),
    settled: z.enum(["pacifier", "rocked", "fed", "own"]).optional(),
    note: eventNote.optional(),
  }),
  feed_breast: z.looseObject({
    sides: z
      .array(z.enum(["left", "right"]))
      .max(2)
      .optional(),
    note: eventNote.optional(),
  }),
  feed_bottle: z.looseObject({
    milk: z.enum(["breast_milk", "formula"]).optional(),
    offeredMl: millilitres.optional(),
    takenMl: millilitres.optional(),
    /** LUL-81: the Home follow-up card's answer (Took it all / Took less / Didn't take it). */
    followUp: z.enum(["all", "less", "none"]).optional(),
    note: eventNote.optional(),
  }),
  diaper: z.looseObject({
    kind: z.enum(["wet", "dirty", "both"]),
    note: eventNote.optional(),
  }),
  cue: z.looseObject({ kind: slug, note: z.string().max(500).optional() }),
  stir: z.looseObject({
    level: z.enum(["stirring", "fussing", "crying", "awake"]),
    /** The sleep this stir belongs to. */
    sleepId: uuidText.optional(),
    /** Optional multi-select details owned by the app (e.g. "eyes_open", "hungry_cues"). */
    details: z.array(stirDetailSlug).max(MAX_STIR_DETAILS).optional(),
  }),
  settled: z.looseObject({
    /** Optional sleep this settle belongs to (back asleep after a stir). */
    sleepId: uuidText.optional(),
  }),
  day_start: z.looseObject({}),
  decision: z.looseObject({ promptId: z.string().min(1).max(100).optional(), choice: slug }),
  note: z.looseObject({
    text: z
      .string()
      .max(4000)
      .refine((value) => value.trim() !== "", "must not be empty"),
  }),
  status: z.looseObject({
    kind: z.enum(["teething", "sick", "travel", "regression"]),
    details: z.record(z.string(), z.unknown()).optional(),
  }),
} satisfies Record<EventType, z.ZodType>;

const payloadObject = z.record(z.string(), z.unknown());

/** The part of an event the app can edit. */
export interface EventContent {
  type: EventType;
  startAt: Date;
  endAt: Date | null;
  payload: Record<string, unknown>;
}

export interface EventInput extends EventContent {
  id: string;
  /** Used when the event is first stored. Default: tap. */
  source?: EventSource;
  /** The app's clock at the last change. Absent: the server's time is used. */
  updatedAt?: Date;
  deletedAt: Date | null;
}

export interface EventPatch {
  type?: EventType;
  startAt?: Date;
  endAt?: Date | null;
  payload?: Record<string, unknown>;
  updatedAt?: Date;
}

export type Parsed<T> = { ok: true; value: T } | { ok: false; message: string };

const inputSchema = z.object({
  id: uuidText,
  type: z.enum(EVENT_TYPES),
  startAt: instant,
  endAt: instant.nullish().transform((value) => value ?? null),
  payload: payloadObject.optional().transform((value) => value ?? {}),
  source: z.enum(EVENT_SOURCES).optional(),
  updatedAt: instant.optional(),
  deletedAt: instant.nullish().transform((value) => value ?? null),
});

const patchSchema = z
  .strictObject({
    type: z.enum(EVENT_TYPES).optional(),
    startAt: instant.optional(),
    endAt: instant.nullable().optional(),
    payload: payloadObject.optional(),
    updatedAt: instant.optional(),
  })
  .refine(
    (patch) =>
      patch.type !== undefined ||
      patch.startAt !== undefined ||
      patch.endAt !== undefined ||
      patch.payload !== undefined,
    { message: "send at least one of type, startAt, endAt, payload" },
  );

/** Checks an event as a whole: the payload for its type, its size, and end after start. */
export function validateEventContent(content: EventContent): Parsed<EventContent> {
  if (content.endAt && content.endAt.getTime() < content.startAt.getTime()) {
    return { ok: false, message: "endAt: must not be before startAt" };
  }
  const payload = PAYLOAD_SCHEMAS[content.type].safeParse(content.payload);
  if (!payload.success) {
    return { ok: false, message: `payload.${describeIssue(payload.error)}` };
  }
  const cleaned = Object.fromEntries(
    Object.entries(payload.data as Record<string, unknown>).filter(([, v]) => v !== undefined),
  );
  if (JSON.stringify(cleaned).length > MAX_PAYLOAD_CHARS) {
    return {
      ok: false,
      message: `payload: must be at most ${MAX_PAYLOAD_CHARS} characters of JSON`,
    };
  }
  const unstorable = findUnstorableText(cleaned, "payload");
  if (unstorable !== undefined) return { ok: false, message: `${unstorable}: ${UNSTORABLE_TEXT}` };
  return { ok: true, value: { ...content, payload: cleaned } };
}

/** Parses one event of a push. Unknown top-level fields are ignored. */
export function parseEventInput(raw: unknown): Parsed<EventInput> {
  const base = inputSchema.safeParse(raw);
  if (!base.success) return { ok: false, message: describeIssue(base.error) };

  const content = validateEventContent(base.data);
  if (!content.ok) return content;
  return { ok: true, value: { ...base.data, payload: content.value.payload } };
}

/** Parses the body of an edit. Fields that cannot be edited are refused. */
export function parseEventPatch(raw: unknown): Parsed<EventPatch> {
  const patch = patchSchema.safeParse(raw);
  if (!patch.success) return { ok: false, message: describeIssue(patch.error) };
  return { ok: true, value: patch.data };
}

/** Parses one time value, for example from a query string. */
export function parseInstant(raw: string): Date | undefined {
  const parsed = instant.safeParse(raw);
  return parsed.success ? parsed.data : undefined;
}

/** The id of a raw event, lower-cased, or undefined when it has no UUID id. */
export function eventIdOf(raw: unknown): string | undefined {
  const id = uuidText.safeParse((raw as { id?: unknown } | null)?.id);
  return id.success ? id.data : undefined;
}

export function parseEventId(raw: string): string | undefined {
  const id = uuidText.safeParse(raw);
  return id.success ? id.data : undefined;
}
