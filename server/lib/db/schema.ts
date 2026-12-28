/**
 * The data model (spec 5.5), without Invite and Attachment.
 *
 * Rules for this file:
 * 1. Every table that holds family data must reach `family` through ON DELETE CASCADE
 *    foreign keys, so deleting the family row deletes the account. `test/schema.test.ts`
 *    fails for a table that does not.
 * 2. Small closed sets (status, kind, source) are `text` columns typed with a union here and
 *    checked at the API boundary, so a new value needs no migration. One exception:
 *    `baby.pronoun` also has a CHECK in the database, because every text about the baby is
 *    written from it.
 * 3. After a change run `pnpm db:generate` and commit the new file in `drizzle/`.
 */
import { sql } from "drizzle-orm";
import {
  type AnyPgColumn,
  bigint,
  boolean,
  check,
  date,
  index,
  integer,
  jsonb,
  numeric,
  pgTable,
  primaryKey,
  text,
  timestamp,
  uniqueIndex,
  uuid,
} from "drizzle-orm/pg-core";

import type { PlanRow, UndoCheckpoint } from "../planner/types";
import type { Pronoun } from "../pronoun";

export type MemberRole = "owner" | "caregiver";
export type ReasoningLevel = "off" | "low" | "medium" | "high";
export type VolumeUnit = "ml" | "oz";
export type DevicePlatform = "iphone" | "watch";
/** How a device writes a clock (LUL-75): the same values as `HourCycle` in lib/hour-cycle.ts. */
export type DeviceHourCycle = "h12" | "h23";
export type ApnsEnvironment = "production" | "sandbox";
export type BillingMode = "managed" | "byok";
export type PaidTier = "byok" | "standard" | "pro";
export type SubscriptionStatus = "active" | "trial" | "grace_period" | "expired" | "revoked";
export type BillingEnvironment = "production" | "sandbox";
export type OverrideReason = "founder" | "friends_family" | "beta_tester" | "support";
export type FeedingType = "breast" | "pumped" | "formula" | "solids";
export type DreamFeedPreference = "open" | "off";
export type EventType =
  | "sleep"
  | "feed_breast"
  | "feed_bottle"
  | "diaper"
  | "cue"
  | "stir"
  | "settled"
  | "day_start"
  | "decision"
  | "note"
  | "status";
export type EventSource = "tap" | "chat" | "watch" | "siri" | "widget" | "import" | "model";

const timestamptz = (name: string) => timestamp(name, { withTimezone: true, mode: "date" });
const createdAt = () => timestamptz("created_at").notNull().defaultNow();

export const family = pgTable(
  "family",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    /** AES-256-GCM ciphertext of the family's OpenRouter key. Never sent to the app. */
    openrouterKeyEncrypted: text("openrouter_key_encrypted"),
    model: text("model"),
    reasoningLevel: text("reasoning_level").$type<ReasoningLevel>().notNull().default("medium"),
    /** IANA name, for example "Europe/Amsterdam". */
    timeZone: text("time_zone").notNull().default("UTC"),
    /** Family-level bottle/feed display unit ("ml" or "oz"). Canonical storage stays integer ml. */
    volumeUnit: text("volume_unit").$type<VolumeUnit>().notNull().default("ml"),
    /**
     * Counts event writes in this family. Each event write takes the next value under a lock on
     * this row and stores it in `event.rev`; `/api/sync` uses it as the cursor.
     */
    rev: bigint("rev", { mode: "number" }).notNull().default(0),
    /** 7-day grace window granted to remaining family members after a paying member exits. */
    transitionGraceUntil: timestamptz("transition_grace_until"),
    /**
     * Owner opt-in (Standard / Pro only): run AI on the family's own OpenRouter key instead of
     * Lull's included AI. Never inferred from a stored key: a key pre-saved for a pending BYOK
     * downgrade stays unused until renewal.
     */
    preferByok: boolean("prefer_byok").notNull().default(false),
    createdAt: createdAt(),
  },
  (t) => [check("family_volume_unit_check", sql`${t.volumeUnit} IN ('ml', 'oz')`)],
);

export const member = pgTable(
  "member",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    familyId: uuid("family_id")
      .notNull()
      .references(() => family.id, { onDelete: "cascade" }),
    displayName: text("display_name"),
    /** The `sub` of the Apple identity token. Null for a member who joins another way later. */
    appleSub: text("apple_sub"),
    /**
     * The member's Sign in with Apple refresh token and its client id, sealed by lib/crypto.ts.
     * Kept only to revoke the authorization when the account is deleted. Never sent to the app.
     */
    appleRefreshTokenEncrypted: text("apple_refresh_token_encrypted"),
    role: text("role").$type<MemberRole>().notNull().default("owner"),
    /** Per-caregiver opt-in for server-synced feed prep reminders (null = unset / unmigrated, treated as OFF). */
    feedPrepEnabled: boolean("feed_prep_enabled"),
    /** Minutes before a predicted bottle feed to alert this caregiver (5, 10, 15, 20, 30 or 45). */
    feedPrepLeadMin: integer("feed_prep_lead_min").notNull().default(15),
    createdAt: createdAt(),
  },
  (t) => [
    uniqueIndex("member_apple_sub_key").on(t.appleSub),
    index("member_family_idx").on(t.familyId),
    check(
      "member_feed_prep_lead_min_check",
      sql`${t.feedPrepLeadMin} IN (5, 10, 15, 20, 30, 45)`,
    ),
  ],
);

/** One signed-in app install. The row is the session: deleting it signs the device out. */
export const device = pgTable(
  "device",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    memberId: uuid("member_id")
      .notNull()
      .references(() => member.id, { onDelete: "cascade" }),
    /** SHA-256 hex of the device token. The token itself is never stored. */
    tokenHash: text("token_hash").notNull(),
    apnsToken: text("apns_token"),
    apnsEnvironment: text("apns_environment")
      .$type<ApnsEnvironment>()
      .notNull()
      .default("production"),
    liveActivityStartToken: text("live_activity_start_token"),
    lastLiveActivityStartTs: bigint("last_live_activity_start_ts", { mode: "number" })
      .notNull()
      .default(0),
    platform: text("platform").$type<DevicePlatform>().notNull().default("iphone"),
    /**
     * For a Watch device: the iPhone device that minted it. Deleting the iPhone row (sign-out)
     * deletes its Watch row too, so the Watch token dies with the phone that paired it.
     */
    parentDeviceId: uuid("parent_device_id").references((): AnyPgColumn => device.id, {
      onDelete: "cascade",
    }),
    /**
     * For a Watch device: a random per-Watch UUID the Watch generated and keeps in its own
     * Keychain, so one iPhone can pair several Watches. Null for legacy Watch clients.
     */
    watchKey: text("watch_key"),
    /**
     * LUL-93: the last `X-Lull-Hour-Cycle` this device sent ("h12" | "h23"), so a push to it
     * writes its times the way the device does. Null: it never sent one (older apps, the
     * Watch), and its pushes are 12-hour.
     */
    hourCycle: text("hour_cycle").$type<DeviceHourCycle>(),
    appBuild: text("app_build"),
    /** Tools this build supports, for example ["update_plan@1"] (spec 5.3). */
    toolManifest: jsonb("tool_manifest").$type<string[]>().notNull().default([]),
    createdAt: createdAt(),
    lastSeenAt: timestamptz("last_seen_at").notNull().defaultNow(),
  },
  (t) => [
    uniqueIndex("device_token_hash_key").on(t.tokenHash),
    uniqueIndex("device_apns_token_key").on(t.apnsToken),
    uniqueIndex("device_live_activity_start_token_key").on(t.liveActivityStartToken),
    index("device_member_idx").on(t.memberId),
    index("device_parent_idx").on(t.parentDeviceId),
    uniqueIndex("device_parent_watch_key_uidx")
      .on(t.parentDeviceId, t.watchKey)
      .where(sql`${t.platform} = 'watch' AND ${t.watchKey} IS NOT NULL`),
  ],
);

/** Single-use caregiver invite (QR / universal link). Only the SHA-256 hash of the token is stored. */
export const invite = pgTable(
  "invite",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    familyId: uuid("family_id")
      .notNull()
      .references(() => family.id, { onDelete: "cascade" }),
    /** SHA-256 hex of the invite token. The raw token is returned once and never stored. */
    tokenHash: text("token_hash").notNull(),
    createdBy: uuid("created_by").references(() => member.id, { onDelete: "set null" }),
    createdAt: createdAt(),
    expiresAt: timestamptz("expires_at").notNull(),
    usedAt: timestamptz("used_at"),
    usedBy: uuid("used_by").references(() => member.id, { onDelete: "set null" }),
  },
  (t) => [
    uniqueIndex("invite_token_hash_key").on(t.tokenHash),
    index("invite_family_idx").on(t.familyId),
  ],
);

export const baby = pgTable(
  "baby",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    familyId: uuid("family_id")
      .notNull()
      .references(() => family.id, { onDelete: "cascade" }),
    /** Null until onboarding fills the profile in. */
    name: text("name"),
    /** "he", "she" or "they". Null: the parent has not chosen yet, and texts say "they". */
    pronoun: text("pronoun").$type<Pronoun>(),
    birthDate: date("birth_date", { mode: "string" }),
    dueDate: date("due_date", { mode: "string" }),
    feedingTypes: jsonb("feeding_types").$type<FeedingType[]>().notNull().default([]),
    /** Parent's dream-feed preference: "open" (willing if helpful), "off" (never plan), or null (unset). */
    dreamFeed: text("dream_feed").$type<DreamFeedPreference>(),
    /** Stable palette slot (0–7), assigned at creation as the lowest unused index in the family. */
    colorIndex: integer("color_index").notNull().default(0),
    createdAt: createdAt(),
  },
  (t) => [
    index("baby_family_idx").on(t.familyId),
    uniqueIndex("baby_family_color_index_key").on(t.familyId, t.colorIndex),
    check("baby_pronoun_check", sql`${t.pronoun} IN ('he', 'she', 'they')`),
    check("baby_dream_feed_check", sql`${t.dreamFeed} IN ('open', 'off')`),
    check("baby_color_index_check", sql`${t.colorIndex} >= 0 AND ${t.colorIndex} <= 7`),
  ],
);

export const importJob = pgTable(
  "import_job",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    familyId: uuid("family_id")
      .notNull()
      .references(() => family.id, { onDelete: "cascade" }),
    sourceGuess: text("source_guess").$type<"napper" | "huckleberry" | "other">(),
    fileHash: text("file_hash").notNull(),
    rowCount: integer("row_count"),
    mapping: jsonb("mapping"),
    estimateUsd: numeric("estimate_usd", { precision: 12, scale: 6 }),
    actualUsd: numeric("actual_usd", { precision: 12, scale: 6 }),
    status: text("status")
      .$type<"estimating" | "awaiting_confirm" | "running" | "review" | "committed" | "undone">()
      .notNull(),
    stats: jsonb("stats"),
    createdAt: createdAt(),
  },
  (t) => [index("import_job_family_idx").on(t.familyId)],
);

export const event = pgTable(
  "event",
  {
    /** Made by the client, so a repeated push is the same row. */
    id: uuid("id").primaryKey(),
    babyId: uuid("baby_id")
      .notNull()
      .references(() => baby.id, { onDelete: "cascade" }),
    type: text("type").$type<EventType>().notNull(),
    startAt: timestamptz("start_at").notNull(),
    endAt: timestamptz("end_at"),
    payload: jsonb("payload").$type<Record<string, unknown>>().notNull().default({}),
    source: text("source").$type<EventSource>().notNull().default("tap"),
    importJobId: uuid("import_job_id").references(() => importJob.id, { onDelete: "set null" }),
    memberId: uuid("member_id").references(() => member.id, { onDelete: "set null" }),
    /** When the server first stored the event. */
    createdAt: createdAt(),
    /** The writer's clock, never later than the server's. The last write wins on this. */
    updatedAt: timestamptz("updated_at").notNull(),
    /**
     * The app's own clock at the last write, as it was sent, even when it is ahead of the
     * server's. Null when the server stamped the write. Only lib/events/store.ts reads it, to
     * order two writes from a phone whose clock runs ahead. Never sent to the app.
     */
    clientUpdatedAt: timestamptz("client_updated_at"),
    /** Set on delete. The row stays so sync can tell the app. */
    deletedAt: timestamptz("deleted_at"),
    /**
     * Snapshot of the plan row (with its gradient and why) in force when a sleep started.
     * Preserved after the sleep ends and future plans drop its row. Null for non-sleep events
     * or sleeps logged without a matching plan row.
     */
    plannedRow: jsonb("planned_row").$type<PlanRow>(),
    /**
     * The family's `rev` at the last write to this row. No default on purpose: code that
     * inserts an event without going through lib/events/store.ts does not compile.
     */
    rev: bigint("rev", { mode: "number" }).notNull(),
  },
  (t) => [
    index("event_baby_rev_idx").on(t.babyId, t.rev),
    index("event_baby_start_idx").on(t.babyId, t.startAt),
  ],
);

export const profileFact = pgTable(
  "profile_fact",
  {
    babyId: uuid("baby_id")
      .notNull()
      .references(() => baby.id, { onDelete: "cascade" }),
    key: text("key").notNull(),
    value: jsonb("value").notNull(),
    source: text("source").$type<"onboarding" | "model" | "user">().notNull(),
    updatedAt: timestamptz("updated_at").notNull().defaultNow(),
  },
  (t) => [primaryKey({ columns: [t.babyId, t.key] })],
);

export const plan = pgTable(
  "plan",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    babyId: uuid("baby_id")
      .notNull()
      .references(() => baby.id, { onDelete: "cascade" }),
    /** Plan rows. Sleep rows carry the gradient (spec 5.6). */
    rows: jsonb("rows").notNull(),
    trigger: text("trigger").notNull(),
    model: text("model"),
    reasoning: text("reasoning").$type<ReasoningLevel>(),
    status: text("status").$type<"fresh" | "shifted" | "flagged">().notNull(),
    /**
     * Why a flagged plan is out of bounds: the bounds check's own words. Server only since
     * LUL-110: the app gets `FLAGGED_PLAN_NOTE` in its place (lib/planner/update.ts).
     */
    note: text("note"),
    /** This morning's wake-up, when the log has one. */
    dayStart: timestamptz("day_start"),
    /**
     * The night: `{ sleepEventId, startedAt, endedAt?, closedBy? }`, open while it has no `endedAt`.
     * `closedBy` is internal and stripped by `publicNight` before sending over the API.
     * Null: no night has begun. See lib/planner/night.ts.
     */
    night: jsonb("night").$type<{
      sleepEventId: string;
      startedAt: string;
      endedAt?: string;
      closedBy?: "day_start" | "clock" | "wake";
    }>(),
    /** The sleeps the model called a nap, so the clock rule does not make them the night. */
    nightRuledOut: jsonb("night_ruled_out").$type<string[]>(),
    /** Highest event `rev` of this baby that the planner turn saw when it prepared (0 for old rows). */
    logRev: bigint("log_rev", { mode: "number" }).notNull().default(0),
    createdAt: createdAt(),
    /** The order plans were saved in. The newest plan of a baby is the one in force. */
    seq: bigint("seq", { mode: "number" }).notNull().generatedAlwaysAsIdentity(),
  },
  (t) => [index("plan_baby_created_idx").on(t.babyId, t.createdAt)],
);

export const question = pgTable(
  "question",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    babyId: uuid("baby_id")
      .notNull()
      .references(() => baby.id, { onDelete: "cascade" }),
    /** The items: id, text, options, allowText. One to three; three to six in onboarding. */
    questions: jsonb("questions").notNull(),
    /** An onboarding set may hold up to six items and stays open for a day. */
    purpose: text("purpose").$type<"plan" | "onboarding">().notNull().default("plan"),
    askedAt: timestamptz("asked_at").notNull(),
    expiresAt: timestamptz("expires_at").notNull(),
    status: text("status").$type<"open" | "done" | "expired" | "replaced">().notNull(),
    /** Per item id: option, text or skipped. */
    answers: jsonb("answers"),
    answeredBy: uuid("answered_by").references(() => member.id, { onDelete: "set null" }),
  },
  (t) => [index("question_baby_status_idx").on(t.babyId, t.status)],
);

/** What a nudge is about. Each kind has one level and one notification category (lib/nudges/kinds.ts). */
export type NudgeKind = "must_put_down" | "should_wake" | "must_wake" | "dream_feed" | "feed_prep";
/**
 * - `pending`: waiting for its time (a QStash message will call the job).
 * - `firing`: the job has claimed it and is working on it.
 * - `sent`: pushed to at least one device.
 * - `skipped`: its time came and the rules said no (see `detail`).
 * - `moved`: a re-plan at its time moved the point later; another nudge carries the new time.
 * - `cancelled`: a newer plan or an answer of the parent removed it before its time.
 * - `failed`: APNs refused it for every device.
 */
export type NudgeStatus =
  "pending" | "firing" | "sent" | "skipped" | "moved" | "cancelled" | "failed";

/** One scheduled push (lib/nudges). Rows are kept after their time: they are the no-nag memory. */
export const nudge = pgTable(
  "nudge",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    babyId: uuid("baby_id")
      .notNull()
      .references(() => baby.id, { onDelete: "cascade" }),
    /** Non-null for per-caregiver `feed_prep` nudges; null for family-wide sleep/dream_feed nudges. */
    memberId: uuid("member_id").references(() => member.id, { onDelete: "cascade" }),
    /** The plan the nudge was last taken from. Null once that plan row is gone. */
    planId: uuid("plan_id").references(() => plan.id, { onDelete: "set null" }),
    /** The id of the plan row, in the plan of `planId`. */
    rowId: text("row_id"),
    fireAt: timestamptz("fire_at").notNull(),
    kind: text("kind").$type<NudgeKind>().notNull(),
    /** `plan`: a gradient point of the plan. `snooze`: the re-fire after "10 more min". */
    origin: text("origin").$type<"plan" | "snooze">().notNull().default("plan"),
    title: text("title").notNull().default(""),
    /** The body of the alert. */
    text: text("text").notNull(),
    qstashId: text("qstash_id"),
    status: text("status").$type<NudgeStatus>().notNull(),
    /** True when the plan was already re-made for this point, so its job sends without another re-plan. */
    replanned: boolean("replanned").notNull().default(false),
    /**
     * Which sleep (or wake window, or night) the nudge is about, set when its time comes. It is
     * also the `apns-collapse-id`, and the key the no-nag rules count by.
     */
    collapseId: text("collapse_id"),
    /** The open sleep event a wake nudge is about. No foreign key: events are never removed. */
    sleepId: uuid("sleep_id"),
    claimedAt: timestamptz("claimed_at"),
    sentAt: timestamptz("sent_at"),
    /** Why it was skipped, moved or cancelled, or what APNs answered. */
    detail: text("detail"),
    createdAt: createdAt(),
  },
  (t) => [
    index("nudge_plan_idx").on(t.planId),
    index("nudge_baby_status_idx").on(t.babyId, t.status),
    index("nudge_baby_member_status_idx").on(t.babyId, t.memberId, t.status),
    index("nudge_baby_collapse_idx").on(t.babyId, t.collapseId),
  ],
);

export const chatMessage = pgTable(
  "chat_message",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    babyId: uuid("baby_id")
      .notNull()
      .references(() => baby.id, { onDelete: "cascade" }),
    /** Null for server turns. */
    memberId: uuid("member_id").references(() => member.id, { onDelete: "set null" }),
    kind: text("kind")
      .$type<
        | "parent"
        | "model_text"
        | "trigger"
        | "tool_call"
        | "tool_result"
        | "work"
        | "receipt"
        | "question"
        | "summary"
      >()
      .notNull(),
    visible: boolean("visible").notNull(),
    content: jsonb("content").notNull(),
    createdAt: createdAt(),
    /** The order of the thread. Rows of one turn are written together, so they stay together. */
    seq: bigint("seq", { mode: "number" }).notNull().generatedAlwaysAsIdentity(),
  },
  (t) => [
    index("chat_message_baby_created_idx").on(t.babyId, t.createdAt),
    index("chat_message_baby_seq_idx").on(t.babyId, t.seq),
  ],
);

/** Why a planner turn asked the model once more (LUL-68). */
export type LlmRetryReason = "bounds" | "repair" | "leak" | "read" | "unknown_tool";

export const llmCall = pgTable(
  "llm_call",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    familyId: uuid("family_id")
      .notNull()
      .references(() => family.id, { onDelete: "cascade" }),
    memberId: uuid("member_id").references(() => member.id, { onDelete: "set null" }),
    purpose: text("purpose")
      .$type<"plan" | "chat" | "onboarding" | "import_map" | "import_rows" | "compact" | "upload">()
      .notNull(),
    model: text("model").notNull(),
    reasoning: text("reasoning").$type<ReasoningLevel>(),
    promptTokens: integer("prompt_tokens"),
    completionTokens: integer("completion_tokens"),
    reasoningTokens: integer("reasoning_tokens"),
    cachedTokens: integer("cached_tokens"),
    cacheWriteTokens: integer("cache_write_tokens"),
    /** From OpenRouter, or an estimate when `estimated` is true. */
    costUsd: numeric("cost_usd", { precision: 12, scale: 6 }),
    estimated: boolean("estimated").notNull().default(false),
    latencyMs: integer("latency_ms"),
    outcome: text("outcome"),
    generationId: text("generation_id"),
    /** Names of the tools the model called, in order. Never their arguments. */
    toolCalls: jsonb("tool_calls").$type<string[]>().notNull().default([]),
    /** "ok", or what the checks refused, for example "update_plan: repair; show_decision: dropped". */
    validation: text("validation"),
    /** Isolates managed-tier spend from BYOK spend in fair-use and sandbox queries. */
    billingMode: text("billing_mode").$type<BillingMode>().notNull().default("byok"),
    /**
     * The planner turn this call belongs to: every model call of one turn shares it (LUL-68).
     * Null for calls outside a turn (summaries, imports) and for rows older than the column.
     */
    turnId: uuid("turn_id"),
    /** 1 for the first call of a turn, 2 for the next, and so on. */
    step: integer("step"),
    /** Why this call was made after the first: bounds, repair, leak, read or unknown_tool. */
    retryReason: text("retry_reason").$type<LlmRetryReason>(),
    /** When the call started (for a turn's later steps, after the turn's first call). */
    createdAt: createdAt(),
  },
  (t) => [index("llm_call_family_created_idx").on(t.familyId, t.createdAt)],
);

/** Cache of OpenRouter `/models` prices. Holds no family data. */
export const modelPrice = pgTable("model_price", {
  modelId: text("model_id").primaryKey(),
  /** OpenRouter's name, "Anthropic: Claude Sonnet 5.5". Null in rows older than this column. */
  name: text("name"),
  /** The context window in tokens. Null when OpenRouter gives none. */
  contextLength: integer("context_length"),
  promptPrice: numeric("prompt_price", { precision: 18, scale: 12 }),
  completionPrice: numeric("completion_price", { precision: 18, scale: 12 }),
  reasoningPrice: numeric("reasoning_price", { precision: 18, scale: 12 }),
  /** From `supported_parameters`: the model can call tools. Null in rows older than this column. */
  supportsTools: boolean("supports_tools"),
  /** The model cannot run with reasoning off, so "off" sends no reasoning setting. */
  reasoningMandatory: boolean("reasoning_mandatory"),
  fetchedAt: timestamptz("fetched_at").notNull(),
});

/**
 * What the planner keeps per baby between calls: the debounce window, the one-line status,
 * the open decision card and the rolling summary of old chat turns.
 */
export const plannerState = pgTable("planner_state", {
  babyId: uuid("baby_id")
    .primaryKey()
    .references(() => baby.id, { onDelete: "cascade" }),
  /** When the last debounced planner call started. */
  lastCallAt: timestamptz("last_call_at"),
  /** A planner call is running until this time. Guards against two calls at once. */
  leaseUntil: timestamptz("lease_until"),
  /** Set when events or profile changes arrived that no call has seen yet. */
  pendingSince: timestamptz("pending_since"),
  pendingEventIds: jsonb("pending_event_ids").$type<string[]>().notNull().default([]),
  /** Optional trigger note for a pending non-event re-plan (e.g. "profile: dream feed on"). */
  pendingReason: text("pending_reason"),
  /** Consecutive post-claim prepare failures for the current pending batch; reset on success. */
  pendingFailures: integer("pending_failures").notNull().default(0),
  /** Consecutive transient plan-turn failures for the current pending batch; reset on success or new event. */
  planRetryCount: integer("plan_retry_count").notNull().default(0),
  /** Earliest time an automatic plan retry may run (exponential backoff); null for normal debounce. */
  retryAfter: timestamptz("retry_after"),
  statusLine: text("status_line"),
  /** The open decision card: id, text, actions, deadline, shownAt. */
  decision: jsonb("decision"),
  /** Summary of the chat turns up to and including `summaryThroughSeq`. */
  summary: text("summary"),
  summaryThroughSeq: bigint("summary_through_seq", { mode: "number" }).notNull().default(0),
  /** Monotonic per-baby generation incremented on every committed plan/chat mutation and Undo cancel/tip-snap. */
  turnGeneration: bigint("turn_generation", { mode: "number" }).notNull().default(0),
  /** Sole trigger event id of the currently leased single-event turn (null otherwise). */
  activeTriggerEventId: uuid("active_trigger_event_id"),
  /** Trigger mode ("created" | "updated") of the currently leased single-event turn (null otherwise). */
  activeTriggerMode: text("active_trigger_mode").$type<"created" | "updated">(),
  /** Canonical JSON fingerprint of (type, startAt, endAt, payload) before an "updated" write (null for "created"). */
  activePreEventFingerprint: text("active_pre_event_fingerprint"),
  /** Pre-turn snapshot for zero-token tip-snap Undo when the latest committed turn is a single eligible event. */
  undoCheckpoint: jsonb("undo_checkpoint").$type<UndoCheckpoint | null>(),
});

/**
 * StoreKit 2 / App Store subscription linked to at most one family at a time.
 * Decoupled from family/member cascades (ON DELETE SET NULL + subscriber_apple_sub) so
 * ownership proof survives leaveFamily/deleteAccount and Restore Purchases can re-attach.
 */
export const familySubscription = pgTable(
  "family_subscription",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    originalTransactionId: text("original_transaction_id").notNull(),
    familyId: uuid("family_id").references(() => family.id, { onDelete: "set null" }),
    subscriberMemberId: uuid("subscriber_member_id").references(() => member.id, {
      onDelete: "set null",
    }),
    subscriberAppleSub: text("subscriber_apple_sub"),
    appAccountToken: uuid("app_account_token"),
    productId: text("product_id").notNull(),
    tier: text("tier").$type<PaidTier>().notNull(),
    status: text("status").$type<SubscriptionStatus>().notNull(),
    environment: text("environment").$type<BillingEnvironment>().notNull(),
    currentPeriodEnd: timestamptz("current_period_end"),
    autoRenewProductId: text("auto_renew_product_id"),
    graceExpiresAt: timestamptz("grace_expires_at"),
    /** Latest Apple JWSTransaction `signedDate` applied; gates tx-derived fields against stale replays. */
    lastTxSignedAt: timestamptz("last_tx_signed_at"),
    /** Latest Apple JWSRenewalInfo `signedDate` applied; gates renewal-derived fields independently. */
    lastRenewalSignedAt: timestamptz("last_renewal_signed_at"),
    createdAt: createdAt(),
    updatedAt: timestamptz("updated_at").notNull().defaultNow(),
  },
  (t) => [
    uniqueIndex("family_subscription_original_tx_key").on(t.originalTransactionId),
    index("family_subscription_family_idx").on(t.familyId),
    index("family_subscription_apple_sub_idx").on(t.subscriberAppleSub),
    index("family_subscription_app_account_token_idx").on(t.appAccountToken),
  ],
);

/** Server-side complimentary/TestFlight entitlement overrides (keyed by family_id and/or apple_sub). */
export const entitlementOverride = pgTable(
  "entitlement_override",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    familyId: uuid("family_id").references(() => family.id, { onDelete: "set null" }),
    appleSub: text("apple_sub"),
    tier: text("tier").$type<PaidTier>().notNull(),
    reason: text("reason").$type<OverrideReason>().notNull(),
    expiresAt: timestamptz("expires_at"),
    note: text("note"),
    createdAt: createdAt(),
    updatedAt: timestamptz("updated_at").notNull().defaultNow(),
  },
  (t) => [
    index("entitlement_override_family_idx").on(t.familyId),
    index("entitlement_override_apple_sub_idx").on(t.appleSub),
  ],
);

/** Idempotency log for verified App Store Server Notifications v2. */
export const appleNotificationLog = pgTable(
  "apple_notification_log",
  {
    notificationUuid: text("notification_uuid").primaryKey(),
    notificationType: text("notification_type").notNull(),
    subtype: text("subtype"),
    originalTransactionId: text("original_transaction_id"),
    environment: text("environment").$type<BillingEnvironment>().notNull(),
    productId: text("product_id"),
    /** Apple ASSN v2 OfferType (1=introductory/trial, 2=promotional, 3=offer code, 4=win-back). */
    offerType: integer("offer_type"),
    receivedAt: timestamptz("received_at").notNull().defaultNow(),
  },
  (t) => [index("apple_notification_log_original_tx_idx").on(t.originalTransactionId)],
);

/** Active per-activity APNs Live Activity update/end token registered by a device for one baby. */
export const liveActivityToken = pgTable(
  "live_activity_token",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    deviceId: uuid("device_id")
      .notNull()
      .references(() => device.id, { onDelete: "cascade" }),
    babyId: uuid("baby_id")
      .notNull()
      .references(() => baby.id, { onDelete: "cascade" }),
    activityId: text("activity_id").notNull(),
    pushToken: text("push_token").notNull(),
    apnsEnvironment: text("apns_environment")
      .$type<ApnsEnvironment>()
      .notNull()
      .default("production"),
    lastPushTimestamp: bigint("last_push_timestamp", { mode: "number" }).notNull().default(0),
    suppressUpdatesUntil: timestamptz("suppress_updates_until"),
    updatedAt: timestamptz("updated_at").notNull().defaultNow(),
  },
  (t) => [
    uniqueIndex("live_activity_token_device_activity_key").on(t.deviceId, t.activityId),
    index("live_activity_token_baby_idx").on(t.babyId),
  ],
);

export type LiveActivityJobKind =
  | "put_down_soon"
  | "put_down_cue"
  | "put_down_ideal"
  | "put_down_overdue"
  | "put_down_end"
  | "feed_upcoming"
  | "feed_due"
  | "feed_overdue"
  | "feed_end"
  | "wake_soon"
  | "wake_window_open"
  | "wake_open_end"
  | "wake_should"
  | "wake_must"
  | "snooze_resume";

export type LiveActivityJobStatus = "pending" | "firing" | "fired" | "skipped" | "cancelled";

/** Scheduled Live Activity lead-time and boundary transitions backed by QStash. */
export const liveActivityJob = pgTable(
  "live_activity_job",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    babyId: uuid("baby_id")
      .notNull()
      .references(() => baby.id, { onDelete: "cascade" }),
    kind: text("kind").$type<LiveActivityJobKind>().notNull(),
    planRowId: text("plan_row_id"),
    fireAt: timestamptz("fire_at").notNull(),
    qstashId: text("qstash_id"),
    status: text("status").$type<LiveActivityJobStatus>().notNull(),
    claimedAt: timestamptz("claimed_at"),
    createdAt: createdAt(),
  },
  (t) => [index("live_activity_job_baby_status_idx").on(t.babyId, t.status)],
);

export type ProductEventName =
  | "sign_in_completed"
  | "onboarding_started"
  | "baby_added"
  | "paywall_viewed"
  | "paywall_plan_tapped"
  | "purchase_started"
  | "purchase_completed"
  | "purchase_cancelled"
  | "first_event_logged"
  | "qr_invite_shared"
  | "rating_prompt_shown";

/**
 * First-party funnel events. `anon_id` is a random id the app rotates on sign-out; it is never
 * linked to a family, member, device or Apple account, so the table has no foreign keys.
 */
export const productEvent = pgTable(
  "product_event",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    anonId: uuid("anon_id").notNull(),
    eventName: text("event_name").$type<ProductEventName>().notNull(),
    properties: jsonb("properties").$type<Record<string, string | boolean>>().notNull().default({}),
    appVersion: text("app_version"),
    osVersion: text("os_version"),
    createdAt: createdAt(),
  },
  (t) => [
    index("product_event_created_at_idx").on(t.createdAt),
    index("product_event_event_name_created_at_idx").on(t.eventName, t.createdAt),
    index("product_event_anon_id_created_at_idx").on(t.anonId, t.createdAt),
  ],
);
