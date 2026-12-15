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

import { KIND_RULES } from "./kinds";
import type { SubjectHistory } from "./policy";

/** Ended sleeps shorter than this are false starts and do not satisfy a planned put-down row. */
const MIN_REAL_SLEEP_MS = 20 * 60_000;

export interface SleepState {
  /** The sleep in progress: the latest sleep event, when it has no end. */
  open?: { id: string; startAt: Date };
  /** The latest sleep that has ended. */
  lastEnded?: { id: string; startAt: Date; endAt: Date };
  /** Start time of the most recent open sleep or ended real sleep (>= 20 min; ignores false starts). */
  latestSleepStartAt?: Date;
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

  const latest = sleeps[0];
  const open =
    latest && (latest.endAt === null || latest.endAt.getTime() > now.getTime())
      ? { id: latest.id, startAt: latest.startAt }
      : undefined;
  let lastEnded: SleepState["lastEnded"];
  let latestSleepStartAt: Date | undefined = open?.startAt;
  for (const sleep of sleeps) {
    if (sleep.endAt === null || sleep.endAt.getTime() > now.getTime()) continue;
    if (!lastEnded || sleep.endAt.getTime() > lastEnded.endAt.getTime()) {
      lastEnded = { id: sleep.id, startAt: sleep.startAt, endAt: sleep.endAt };
    }
    if (
      !latestSleepStartAt &&
      sleep.endAt.getTime() - sleep.startAt.getTime() >= MIN_REAL_SLEEP_MS
    ) {
      latestSleepStartAt = sleep.startAt;
    }
  }
  return { open, lastEnded, latestSleepStartAt };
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
      const { choice, sleepId } = row.payload as { choice?: unknown; sleepId?: unknown };
      if (typeof choice !== "string") return [];
      // An answer that names another sleep is not about this one.
      if (subject.sleepId && typeof sleepId === "string" && sleepId !== subject.sleepId) return [];
      return [{ choice, at: row.startAt }];
    }),
  };
}
