/**
 * What a nudge is about, read from the event log when its time comes.
 *
 * - A wake nudge is about the sleep in progress.
 * - "Put him down" is about the wake window since the last sleep ended.
 * - The dream feed is about the night: the sleep in progress, or else the same wake window.
 *
 * The subject gives the `apns-collapse-id` (a newer prompt about the same thing replaces the
 * older one on the phone) and is the key the no-nag rules count by.
 */
import { and, asc, desc, eq, gt, gte, inArray, isNull, lte } from "drizzle-orm";

import type { Db, Tx } from "../db/client";
import { event, nudge, type NudgeKind } from "../db/schema";
import { BOTTLE_VOLUME_LOOKBACK_MS, hasBottleVolumeHistory } from "../planner/volume";

import { isFeedPrepDecisionPayload, KIND_RULES, parsePromptId } from "./kinds";
import {
  feedPrepCollapseId,
  isSameFeedPrepSlot,
  type FeedPrepDecision,
  type LoggedSleepSpan,
  type PlanRowTimes,
} from "./points";
import type { SubjectHistory } from "./policy";

const HOUR_MS = 3_600_000;

export interface SleepState {
  /** The sleep in progress: the latest sleep event, when it has no end. */
  open?: { id: string; startAt: Date };
  /** The latest sleep that has ended. */
  lastEnded?: { id: string; startAt: Date; endAt: Date };
  /** Recent non-deleted sleeps started at or before `now` (latest first, `endAt` null while open). */
  recentSleeps: LoggedSleepSpan[];
}

export interface Subject {
  /** Also the collapse id. At most 64 bytes. */
  key: string;
  /** Set for a wake nudge: the sleep event the push is about. */
  sleepId?: string;
  /** Answers of the parent from this time on belong to the subject. */
  since: Date;
}

/** Asleep or awake at `now`, by the log. */
export async function readSleepState(db: Db | Tx, babyId: string, now: Date): Promise<SleepState> {
  const sleeps = await db
    .select({ id: event.id, startAt: event.startAt, endAt: event.endAt })
    .from(event)
    .where(
      and(
        eq(event.babyId, babyId),
        eq(event.type, "sleep"),
        isNull(event.deletedAt),
        lte(event.startAt, now),
      ),
    )
    .orderBy(desc(event.startAt))
    .limit(20);

  const recentSleeps: LoggedSleepSpan[] = sleeps.map((sleep) => ({
    id: sleep.id,
    startAt: sleep.startAt,
    endAt: sleep.endAt && sleep.endAt.getTime() <= now.getTime() ? sleep.endAt : null,
  }));
  const latest = recentSleeps[0];
  const open = latest && latest.endAt === null ? { id: latest.id, startAt: latest.startAt } : undefined;
  let lastEnded: SleepState["lastEnded"];
  for (const sleep of recentSleeps) {
    if (sleep.endAt === null) continue;
    if (!lastEnded || sleep.endAt.getTime() > lastEnded.endAt.getTime()) {
      lastEnded = { id: sleep.id, startAt: sleep.startAt, endAt: sleep.endAt };
    }
  }
  return { open, lastEnded, recentSleeps };
}

/**
 * Non-deleted milk feeds (`feed_bottle` / `feed_breast`) logged in the last 24 h up to `now`.
 * When `afterRev` is passed (a plan's `logRev`), only feeds the plan did not see
 * (`event.rev > afterRev`) are returned, matching iOS `FeedKnowledge.planSaw`.
 */
export async function readRecentFeeds(
  db: Db | Tx,
  babyId: string,
  now: Date,
  afterRev?: number,
): Promise<{ startAt: Date }[]> {
  return db
    .select({ startAt: event.startAt })
    .from(event)
    .where(
      and(
        eq(event.babyId, babyId),
        inArray(event.type, ["feed_bottle", "feed_breast"]),
        isNull(event.deletedAt),
        gte(event.startAt, new Date(now.getTime() - 24 * 3_600_000)),
        lte(event.startAt, now),
        ...(afterRev !== undefined ? [gt(event.rev, afterRev)] : []),
      ),
    )
    .orderBy(asc(event.startAt));
}

/**
 * The subject of a nudge of this kind right now, or why there is none: a wake nudge while he
 * is awake, or "put him down" while he sleeps, has nothing to say.
 */
export function subjectOf(
  kind: NudgeKind,
  state: SleepState,
  babyId: string,
): { subject: Subject } | { none: string } {
  const { group, asleep } = KIND_RULES[kind];
  if (asleep === true && !state.open) return { none: "he is awake" };
  if (asleep === false && state.open) return { none: "he is asleep" };

  if (group === "feed_prep") {
    return { none: "feed prep uses its feed row" };
  }
  if (group === "wake") {
    const sleep = state.open!;
    return { subject: { key: `wake.${sleep.id}`, sleepId: sleep.id, since: sleep.startAt } };
  }
  if (group === "dream" && state.open) {
    return { subject: { key: `dream.${state.open.id}`, since: state.open.startAt } };
  }
  const anchor = state.lastEnded;
  return {
    subject: {
      key: `${group}.${anchor?.id ?? babyId}`,
      since: anchor?.endAt ?? new Date(0),
    },
  };
}

/** What was already pushed for the subject, and what the parent answered. */
export async function readHistory(
  db: Db | Tx,
  babyId: string,
  subject: Subject,
): Promise<SubjectHistory> {
  const sent = await db
    .select({ kind: nudge.kind, origin: nudge.origin, sentAt: nudge.sentAt })
    .from(nudge)
    .where(
      and(eq(nudge.babyId, babyId), eq(nudge.collapseId, subject.key), eq(nudge.status, "sent")),
    );
  const decisions = await db
    .select({ startAt: event.startAt, payload: event.payload })
    .from(event)
    .where(
      and(
        eq(event.babyId, babyId),
        eq(event.type, "decision"),
        isNull(event.deletedAt),
        gte(event.startAt, subject.since),
      ),
    );

  return {
    sent: sent.flatMap((row) =>
      row.sentAt ? [{ kind: row.kind, origin: row.origin, sentAt: row.sentAt }] : [],
    ),
    decisions: decisions.flatMap((row) => {
      if (isFeedPrepDecisionPayload(row.payload)) return [];
      const { choice, sleepId, promptId } = row.payload as {
        choice?: unknown;
        sleepId?: unknown;
        promptId?: unknown;
      };
      if (typeof choice !== "string") return [];
      // An answer that names another sleep is not about this one.
      if (subject.sleepId && typeof sleepId === "string" && sleepId !== subject.sleepId) return [];
      const named = parsePromptId(promptId);
      return [
        {
          choice,
          at: row.startAt,
          ...(named ? { rowId: named.rowId, kind: named.kind } : {}),
        },
      ];
    }),
  };
}

/** Subject for a `feed_prep` nudge, keyed by `feedPrepCollapseId` so feeds never collide. */
export function feedPrepSubject(
  babyId: string,
  row: Pick<PlanRowTimes, "id" | "earliest" | "likely">,
): Subject {
  const anchor = row.earliest ?? row.likely;
  return {
    key: feedPrepCollapseId(babyId, row),
    since: anchor ? new Date(anchor.getTime() - HOUR_MS) : new Date(0),
  };
}

/** Recent family-wide `skip` decisions (last 24 h) for `feed_prep` filtering. */
export async function readRecentFeedPrepSkips(
  db: Db | Tx,
  babyId: string,
  now: Date,
): Promise<FeedPrepDecision[]> {
  const decisions = await db
    .select({ startAt: event.startAt, payload: event.payload })
    .from(event)
    .where(
      and(
        eq(event.babyId, babyId),
        eq(event.type, "decision"),
        isNull(event.deletedAt),
        gte(event.startAt, new Date(now.getTime() - 24 * HOUR_MS)),
      ),
    );
  return decisions.flatMap((row) => {
    const { choice, promptId, prediction, category } = row.payload as {
      choice?: unknown;
      promptId?: unknown;
      prediction?: unknown;
      category?: unknown;
    };
    if (choice !== "skip") return [];
    return [
      {
        choice,
        at: row.startAt,
        ...(typeof promptId === "string" ? { promptId } : {}),
        ...(typeof prediction === "string" ? { prediction } : {}),
        ...(typeof category === "string" ? { category } : {}),
      },
    ];
  });
}

/**
 * Per-member sent history (matched via ±30 min slot equivalence) + family-wide decisions
 * (last 24 h) for one `feed_prep` feed slot.
 */
export async function readFeedPrepHistory(
  db: Db | Tx,
  babyId: string,
  memberId: string,
  target: { rowId?: string | null; collapseId: string },
  now: Date,
): Promise<SubjectHistory> {
  const sent = await db
    .select({
      kind: nudge.kind,
      origin: nudge.origin,
      sentAt: nudge.sentAt,
      rowId: nudge.rowId,
      collapseId: nudge.collapseId,
    })
    .from(nudge)
    .where(
      and(
        eq(nudge.babyId, babyId),
        eq(nudge.memberId, memberId),
        eq(nudge.kind, "feed_prep"),
        eq(nudge.status, "sent"),
        gte(nudge.sentAt, new Date(now.getTime() - 24 * HOUR_MS)),
      ),
    );
  const decisions = await db
    .select({ startAt: event.startAt, payload: event.payload })
    .from(event)
    .where(
      and(
        eq(event.babyId, babyId),
        eq(event.type, "decision"),
        isNull(event.deletedAt),
        gte(event.startAt, new Date(now.getTime() - 24 * HOUR_MS)),
      ),
    );

  return {
    sent: sent.flatMap((row) =>
      row.sentAt && isSameFeedPrepSlot(row, target)
        ? [{ kind: row.kind, origin: row.origin, sentAt: row.sentAt }]
        : [],
    ),
    decisions: decisions.flatMap((row) => {
      const { choice, promptId, prediction } = row.payload as {
        choice?: unknown;
        promptId?: unknown;
        prediction?: unknown;
      };
      if (typeof choice !== "string") return [];
      const named = parsePromptId(promptId);
      return [
        {
          choice,
          at: row.startAt,
          ...(named ? { rowId: named.rowId, kind: named.kind } : {}),
          ...(typeof prediction === "string" ? { prediction } : {}),
        },
      ];
    }),
  };
}

/** True when at least 3 positive-volume bottles have been logged for this baby in the last 7 days. */
export async function readHasBottleVolumeHistory(
  db: Db | Tx,
  babyId: string,
  now: Date,
): Promise<boolean> {
  const bottles = await db
    .select()
    .from(event)
    .where(
      and(
        eq(event.babyId, babyId),
        eq(event.type, "feed_bottle"),
        isNull(event.deletedAt),
        gte(event.startAt, new Date(now.getTime() - BOTTLE_VOLUME_LOOKBACK_MS)),
        lte(event.startAt, now),
      ),
    );
  return hasBottleVolumeHistory(bottles, now);
}
