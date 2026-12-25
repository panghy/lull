/**
 * The tools the model can call (spec 5.3), version 1 of each.
 *
 * These definitions are the single source. `pnpm schemas:generate` writes them as JSON Schema
 * to `shared/schemas/`, where the app reads them; `lib/tools/schemas.test.ts` fails when the
 * files and this file differ. To change a tool the app renders, add a new version: an installed
 * app only gets the versions its manifest lists.
 *
 * Keep the schemas plain (no transforms): they are sent to the model as JSON Schema, and what
 * a schema cannot say is checked in `lib/tools/handlers.ts`.
 */
import { z } from "zod";

import { EVENT_TYPES } from "../events/validation";

/** The choices of a decision. The app, the push actions and the model share this list. */
export const DECISION_CHOICES = [
  "waking_now",
  "ten_more",
  "let_sleep",
  "putting_down",
  "not_tired",
  "feeding",
  "skip",
] as const;
export type DecisionChoice = (typeof DECISION_CHOICES)[number];

/** The points of a sleep where the app prompts the parent (spec 5.6). */
export const GRADIENT_POINTS = [
  "must_down_by",
  "should_wake_by",
  "must_wake_by",
  "dream_feed",
] as const;
export type GradientPoint = (typeof GRADIENT_POINTS)[number];

export const PLAN_ROW_KINDS = ["nap", "bedtime", "dream_feed", "feed"] as const;
export const FEED_METHODS = ["bottle", "breast"] as const;
export type FeedMethod = (typeof FEED_METHODS)[number];
export const MAX_PLAN_ROWS = 24;
export const LADDER_EFFORTS = ["real", "light", "minimal", "none"] as const;

/** Said on every field that takes one of a fixed list of values. */
const PLAIN_VALUE = "One plain value from the list, without extra quotes";

const TIME_PATTERN = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d{1,3})?)?(Z|[+-]\d{2}:\d{2})$/;
/** A time. `what` says which one; every time field tells the model the format. */
const time = (what?: string) =>
  z
    .string()
    .regex(TIME_PATTERN)
    .describe(
      `${what ? `${what}. ` : ""}ISO 8601 with its offset, for example 2026-12-08T15:10:00-05:00`,
    );
const rowId = () =>
  z
    .string()
    .regex(/^[a-z][a-z0-9-]{0,31}$/)
    .describe('The id of a plan row, for example "nap-2", "bedtime" or "dream-feed"');
const eventId = () =>
  z
    .string()
    .regex(/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/)
    .describe("The id of a logged event, as shown in the context or by get_events");
const eventType = () => z.enum(EVENT_TYPES);
/** What the model may add to the log. A decision is the parent's own tap, never the model's. */
const loggableType = () => z.enum(EVENT_TYPES.filter((type) => type !== "decision"));
const payload = () =>
  z
    .record(z.string(), z.unknown())
    .describe(
      "Fields by type. sleep: location (crib, contact, stroller, car), settled (pacifier, " +
        "rocked, fed, own), note (optional plain text, <=280 chars). feed_breast: sides (left, " +
        "right), note (optional plain text, <=280 chars). feed_bottle: milk (breast_milk, " +
        "formula), offeredMl, takenMl, note (optional plain text, <=280 chars). diaper: kind " +
        "(wet, dirty, both), note (optional plain text, <=280 chars). cue: kind (a lower-case " +
        "name such as yawning), note. stir: level (stirring, fussing, crying, awake), sleepId. " +
        "settled: sleepId (optional, back asleep after a stir). day_start: empty object {} (parent started the day). " +
        "note: text. status: kind (teething, sick, travel, regression), details (the answers " +
        "of the check-in).",
    );

const ladderStep = z.strictObject({
  fromMin: z
    .number()
    .int()
    .min(0)
    .max(900)
    .describe("Minutes into the sleep where this step starts"),
  toMin: z
    .number()
    .int()
    .min(1)
    .max(900)
    .optional()
    .describe("Where it ends; leave out for the last step"),
  effort: z.enum(LADDER_EFFORTS),
  steps: z.array(z.string().min(1).max(120)).max(6).describe("What to try, in order"),
  limitMin: z.number().int().min(0).max(60).optional().describe("How long to keep trying"),
  then: z.string().min(1).max(200).describe("What to do if it does not work, and what it changes"),
});

const planRow = z.strictObject({
  id: rowId().describe(
    'Keep the id of a row from the current plan when it is the same sleep or feed: "nap-1", ' +
      '"nap-2", "bedtime", "dream-feed", "feed-1", "feed-2", "feed-n1"',
  ),
  kind: z.enum(PLAN_ROW_KINDS),
  earliest: time("The earliest the baby may fall asleep (or the feed may start)"),
  likely: time("When the baby most likely falls asleep (or the feed starts)"),
  latest: time("The latest the baby should fall asleep (or the feed should start)"),
  hardLimit: time("Only when a real limit exists, such as a wake-by time").optional(),
  durationMin: z
    .number()
    .int()
    .min(15)
    .max(900)
    .optional()
    .describe(
      "For a sleep row (nap or bedtime): expected sleep duration in minutes (15-900). Leave out for feed rows",
    ),
  method: z
    .enum(FEED_METHODS)
    .optional()
    .describe('For a feed row: "bottle" or "breast". Leave out for sleeps or when mixed/unclear'),
  volumeMl: z
    .strictObject({ min: z.number().min(0).max(500), max: z.number().min(0).max(500) })
    .optional()
    .describe("For a bottle feed or dream_feed row: the expected volume range in ml (0-500)"),
  dueNow: z
    .boolean()
    .optional()
    .describe(
      'For a feed row: set true when a predicted feed is overdue with nothing logged yet (and set likely to now) so the app shows "Feed now"',
    ),
  dueAt: z.string().optional().describe("Set by the server; ignored"),
  why: z
    .string()
    .min(1)
    .max(200)
    .describe(
      "One short plain-language sentence explaining why this sleep or feed is placed here, shown on the card",
    ),
  confidence: z.enum(["low", "medium", "high"]).optional(),
  sleepEventId: eventId()
    .optional()
    .describe(
      "For the sleep that is in progress: the id of its logged sleep event. Its start is no " +
        "longer a plan: the server keeps the times this row was planned with, or the time the " +
        "sleep started. Say when it should end with set_sleep_gradient, not with these times",
    ),
});

/** The Home status line a plan change sends (update_plan and edit_plan_rows, LUL-82). */
const statusLine = () =>
  z
    .string()
    .min(1)
    .max(160)
    .optional()
    .describe(
      "One calm line for the Home status card: the plan as it is now, after this change. " +
        'Clock times with AM/PM ("7:00 PM")',
    );

export const TOOL_ARGS = {
  update_plan: z.strictObject({
    rows: z
      .array(planRow)
      .min(1)
      .max(MAX_PLAN_ROWS)
      .describe(
        "Every planned sleep, dream feed and predicted milk feed from now to tomorrow morning, in time order",
      ),
    statusLine: statusLine(),
  }),

  edit_plan_rows: z.strictObject({
    edits: z
      .array(
        z.strictObject({
          rowId: rowId().describe('The id of a row of the plan as it is now, for example "feed-2"'),
          earliest: time("New earliest start").optional(),
          likely: time("New likely start").optional(),
          latest: time("New latest start").optional(),
          volumeMl: z
            .strictObject({ min: z.number().min(0).max(500), max: z.number().min(0).max(500) })
            .optional()
            .describe("For a bottle feed or dream_feed row: the new expected volume range in ml"),
          why: z
            .string()
            .min(1)
            .max(200)
            .optional()
            .describe("A new card sentence, when the row's reason changed (no ids)"),
          dueNow: z
            .boolean()
            .optional()
            .describe("For a feed row: false clears dueNow; true only with likely at or near now"),
          remove: z.boolean().optional().describe("true removes the row; send no other field with it"),
        }),
      )
      .min(1)
      .max(MAX_PLAN_ROWS)
      .describe("One edit per row. Rows that are not named stay exactly as they are"),
    // LUL-82: a chat edit changes the plan, so it brings the Home line along.
    statusLine: statusLine(),
  }),

  set_sleep_gradient: z.strictObject({
    rowId: rowId(),
    sleepEventId: eventId().optional(),
    cueFrom: time("Start watching for sleepy cues").optional(),
    idealDown: time("Start the wind-down").optional(),
    mustDownBy: time("Past this the baby is likely overtired").optional(),
    canWakeFrom: time("The sleep is long enough from here").optional(),
    shouldWakeBy: time("Wake by this time to protect the rest of the day").optional(),
    mustWakeBy: time("Past this the rest of the day changes a lot").optional(),
    stirPoints: z.array(time()).max(8).optional().describe("Expected ends of sleep cycles"),
    ladder: z
      .array(ladderStep)
      .max(6)
      .optional()
      .describe("What to do when the baby stirs, by minutes asleep"),
  }),

  show_decision: z.strictObject({
    text: z
      .string()
      .min(1)
      .max(200)
      .describe(
        "The sentence on the card, with the baby's name: a wake-by time and what it protects. " +
          'Clock times with AM/PM ("4:00 PM")',
      ),
    reason: z.string().min(1).max(200).optional(),
    recommended: z
      .enum(DECISION_CHOICES)
      .optional()
      .describe(
        `The choice you would take: one of the choices of your actions. ${PLAIN_VALUE}, for ` +
          "example feeding",
      ),
    deadline: time("When the card goes away").optional(),
    rowId: rowId()
      .optional()
      .describe(
        "The plan row this decision is about. Set it, with point, whenever the card states a " +
          "time of that row",
      ),
    point: z
      .enum(GRADIENT_POINTS)
      .optional()
      .describe(
        "The point of that row this decision is about: must_down_by (time to put the baby down), " +
          "should_wake_by or must_wake_by (time to wake the baby), dream_feed (the dream feed is due). " +
          `${PLAIN_VALUE}, for example dream_feed`,
      ),
    actions: z
      .array(
        z.strictObject({
          label: z
            .string()
            .min(1)
            .max(40)
            .describe(
              "Short button label (the server replaces it with the canonical label for the choice; never include the baby's name)",
            ),
          choice: z
            .enum(DECISION_CHOICES)
            .describe(`What the button means. ${PLAIN_VALUE}, for example let_sleep`),
        }),
      )
      .min(2)
      .max(3),
  }),

  ask_question: z.strictObject({
    questions: z
      .array(
        z.strictObject({
          text: z.string().min(1).max(200),
          options: z.array(z.string().min(1).max(60)).min(2).max(4),
          allowText: z.boolean().optional().describe("The parent may also type an answer"),
        }),
      )
      .min(1)
      .max(6)
      .describe(
        "One to three questions. Only the first questions of a new baby may be three to six.",
      ),
    expiresInMin: z
      .number()
      .int()
      .min(5)
      .max(15)
      .optional()
      .describe("5 to 15: how soon the answer matters. Default 15."),
  }),

  set_profile_fact: z.strictObject({
    key: z
      .string()
      .regex(/^[a-z][a-z0-9_]{0,39}$/)
      .describe(
        "A lower-case name such as target_bedtime, usual_wake_time, dream_feed, question_preference",
      ),
    value: z.union([
      z.string().max(500),
      z.number(),
      z.boolean(),
      z.array(z.string().max(200)).max(20),
    ]),
  }),

  reply: z.strictObject({
    text: z.string().min(1).max(1200).describe("Plain text for the parent. Short."),
  }),

  log_event: z.strictObject({
    type: loggableType(),
    startAt: time(),
    endAt: time("Leave out for a sleep or feed that is still going on").optional(),
    payload: payload().optional(),
  }),

  edit_event: z.strictObject({
    eventId: eventId(),
    type: eventType().optional(),
    startAt: time().optional(),
    endAt: time("null removes the end").nullable().optional(),
    payload: payload()
      .optional()
      .describe(
        "Replaces the whole payload. Same fields by type as log_event (including optional note, <=280 chars, on sleep, feed_breast, feed_bottle, diaper)",
      ),
  }),

  delete_event: z.strictObject({ eventId: eventId() }),

  get_events: z.strictObject({
    from: time(),
    to: time("At most 7 days after from"),
    types: z.array(eventType()).max(EVENT_TYPES.length).optional(),
  }),

  get_daily_summaries: z.strictObject({
    fromDate: z
      .string()
      .regex(/^\d{4}-\d{2}-\d{2}$/)
      .describe("First day, YYYY-MM-DD"),
    toDate: z
      .string()
      .regex(/^\d{4}-\d{2}-\d{2}$/)
      .describe("Last day, at most 14 days after the first"),
  }),

  get_profile: z.strictObject({}),

  get_age_reference: z.strictObject({
    ageDays: z.number().int().min(0).max(730).optional().describe("Default: the baby's age today"),
  }),
} as const;

export type ToolName = keyof typeof TOOL_ARGS;
export type ToolArgs<N extends ToolName> = z.output<(typeof TOOL_ARGS)[N]>;

export const TOOL_NAMES = Object.keys(TOOL_ARGS) as ToolName[];

/** What the model is told about each tool. Changing this text needs no app build. */
export const TOOL_DESCRIPTIONS: Record<ToolName, string> = {
  update_plan:
    "Replace the plan for the rest of the day and the night. The parent sees only now and next, " +
    "but plan every sleep and, whenever the baby has feeds in the last 24 h, every regular milk " +
    "feed (including night feeds) until tomorrow morning. Use ranges: earliest, likely and " +
    "latest say when a sleep or feed starts, never when it ends.",
  edit_plan_rows:
    "Change or remove only the named rows of the plan as it is now; every other row stays as it " +
    "is. Use it for small changes to the plan as it is now, or to fix the rows a server check " +
    "names. If the day has shifted, or there is no plan yet, send update_plan with the whole " +
    "plan. earliest, likely and latest say when a sleep or feed starts, never when it ends.",
  set_sleep_gradient:
    "Set the zones of one plan row: the put-down zone (cueFrom, idealDown, mustDownBy), the wake " +
    "zone (canWakeFrom, shouldWakeBy, mustWakeBy), the stir points and the stir ladder. Send it " +
    "for the next sleep, and again when a sleep starts.",
  show_decision:
    "Show one decision card with two or three buttons, when the parent has to act at a gradient " +
    `point. The choice of an action, and recommended, is one of: ${DECISION_CHOICES.join(", ")}. ` +
    `point is one of: ${GRADIENT_POINTS.join(", ")}. Button labels are set by the server from ` +
    "each choice; never include the baby's name in a button. Write clock times with AM/PM " +
    '("4:00 PM"), and set rowId and point when the card is about a time of a plan row.',
  ask_question:
    "Ask the parent one to three short questions with tap options, only when the answer changes the plan.",
  set_profile_fact:
    "Save a lasting fact or preference about this baby or family, so it never depends on chat history.",
  reply: "Say one short plain-text line to the parent on a re-plan or onboarding turn.",
  log_event:
    "Add an event to the log when the parent tells you about it. The parent sees a receipt with Undo.",
  edit_event: "Change a logged event. The parent sees a receipt with the old value and Undo.",
  delete_event:
    "Remove a logged event, for example a duplicate. The parent sees a receipt with Undo.",
  get_events: "Read raw events in a time range (at most 7 days), optionally of some types.",
  get_daily_summaries:
    "Read one row per day: day sleep, night sleep, longest stretch, naps, wake windows, feeds, diapers.",
  get_profile: "Read the baby's profile: facts, anchors, active statuses, feeding types.",
  get_age_reference:
    "Read the typical ranges for an age in days, and what usually changes in the next four weeks.",
};

/** Read tools have no side effects: the server runs them and returns the result in the same turn. */
export const READ_TOOLS: ToolName[] = [
  "get_events",
  "get_daily_summaries",
  "get_profile",
  "get_age_reference",
];
/** Write tools change the log. Each change shows a receipt with Undo. */
export const WRITE_TOOLS: ToolName[] = ["log_event", "edit_event", "delete_event"];

export const TOOL_VERSION = 1;

/** "update_plan@1": how a manifest names a tool. */
export function toolRef(name: ToolName): string {
  return `${name}@${TOOL_VERSION}`;
}

/** Every tool of this server version, as a manifest. The app sends the ones it supports. */
export const FULL_MANIFEST: string[] = TOOL_NAMES.map(toolRef);

/** The arguments of a tool as JSON Schema, the way it is sent to the model and written to shared/. */
export function jsonSchemaOf(name: ToolName): Record<string, unknown> {
  const { $schema: _draft, ...schema } = z.toJSONSchema(TOOL_ARGS[name]) as Record<string, unknown>;
  return schema;
}
