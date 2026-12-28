/**
 * The no-nag rules (spec 8.1 rule 6 and spec 5.6.2 item 4). Pure: the callers read the
 * history from the database and ask here.
 *
 * The rules count per subject. A subject is one sleep for the wake nudges, one wake window
 * for "put him down", one night for the dream feed (see subject.ts).
 *
 * | Kind          | Sends                                                                    |
 * |---------------|--------------------------------------------------------------------------|
 * | must_put_down | At most 2. After "He's not tired": one more only. None after "Skip".     |
 * | should_wake   | 1, plus the re-fire of "10 more min". None after "Let him sleep", none   |
 * |               | once must_wake was sent.                                                 |
 * | must_wake     | At most 2. After "Let him sleep": one reminder only.                     |
 * | dream_feed    | 1. None after "Feeding" or "Skip".                                       |
 *
 * Two sends of one kind are at least 5 minutes apart.
 */
import type { NudgeKind } from "../db/schema";

import { KIND_RULES } from "./kinds";
import { FEED_PREP_SHIFT_TOLERANCE_SEC, parseFeedPrepKey } from "./points";

export interface SentNudge {
  kind: NudgeKind;
  origin: "plan" | "snooze";
  sentAt: Date;
}

export interface AnsweredDecision {
  /** One of the app's choices: `let_sleep`, `not_tired`, `ten_more`, `feeding`, `skip`, … */
  choice: string;
  at: Date;
  /** Set when the decision carried a `<rowId>:<point>` prompt id. */
  rowId?: string;
  /** Set when the decision carried a `<rowId>:<point>` prompt id. */
  kind?: NudgeKind;
  /** Set on `feed_prep` decisions: `<rowId>@<earliestSec>`. */
  prediction?: string;
}

export interface SubjectHistory {
  /** The nudges already pushed for this subject. */
  sent: SentNudge[];
  /** The parent's answers that belong to this subject. */
  decisions: AnsweredDecision[];
}

export type Verdict = { send: true } | { send: false; reason: string };

/** An "act" nudge may go twice for one subject (spec 8.1: "repeats once"). */
export const MAX_ACT_SENDS = 2;
export const MIN_GAP_MS = 5 * 60_000;

const no = (reason: string): Verdict => ({ send: false, reason });

/** The choice after which an act nudge may go only once more. */
const STOP_CHOICE: Partial<Record<NudgeKind, string>> = {
  must_wake: "let_sleep",
  must_put_down: "not_tired",
};

export function mayFire(
  nudge: {
    kind: NudgeKind;
    origin: "plan" | "snooze";
    rowId?: string | null;
    /** Feed slot key (`<rowId>@<earliestSec>`) for `feed_prep` nudges. */
    prediction?: string;
    /** Earliest - 1 h cutoff for `promptId`-matched skips on `feed_prep` nudges. */
    windowLeadAt?: Date;
  },
  history: SubjectHistory,
  now: Date,
): Verdict {
  const sameKind = history.sent.filter((sent) => sent.kind === nudge.kind);
  const group = KIND_RULES[nudge.kind].group;
  const decisionApplies = (decision: AnsweredDecision): boolean => {
    if (decision.kind !== undefined && KIND_RULES[decision.kind].group !== group) return false;
    if (
      nudge.kind === "must_put_down" &&
      decision.rowId !== undefined &&
      nudge.rowId &&
      decision.rowId !== nudge.rowId
    ) {
      return false;
    }
    return true;
  };
  const chose = (choice: string) =>
    history.decisions
      .filter((decision) => decision.choice === choice && decisionApplies(decision))
      .sort((a, b) => a.at.getTime() - b.at.getTime())[0];

  const last = Math.max(...sameKind.map((sent) => sent.sentAt.getTime()));
  if (now.getTime() - last < MIN_GAP_MS) return no("the same alert went a moment ago");

  switch (nudge.kind) {
    case "should_wake": {
      if (chose("let_sleep")) return no("the parent chose to let him sleep");
      if (history.sent.some((sent) => sent.kind === "must_wake")) {
        return no("the must-wake alert already went");
      }
      if (nudge.origin === "snooze") {
        return sameKind.some((sent) => sent.origin === "snooze")
          ? no("10 more min snoozes once")
          : { send: true };
      }
      return sameKind.some((sent) => sent.origin === "plan")
        ? no("already sent for this sleep")
        : { send: true };
    }
    case "must_wake":
    case "must_put_down": {
      if (
        nudge.kind === "must_put_down" &&
        nudge.rowId &&
        history.decisions.some(
          (decision) =>
            decision.choice === "skip" &&
            decision.kind === "must_put_down" &&
            decision.rowId === nudge.rowId,
        )
      ) {
        return no("the parent skipped this nap");
      }
      if (sameKind.length >= MAX_ACT_SENDS) return no("already sent twice");
      const stop = chose(STOP_CHOICE[nudge.kind]!);
      if (stop && sameKind.some((sent) => sent.sentAt.getTime() > stop.at.getTime())) {
        return no(
          nudge.kind === "must_wake"
            ? "the one reminder after let him sleep already went"
            : "the one reminder after not tired already went",
        );
      }
      return { send: true };
    }
    case "dream_feed": {
      if (chose("feeding") || chose("skip")) return no("the parent answered the dream feed");
      return sameKind.length > 0 ? no("already sent for this night") : { send: true };
    }
    case "feed_prep": {
      const targetKey = parseFeedPrepKey(nudge.prediction);
      const targetRowId = targetKey?.rowId ?? nudge.rowId ?? undefined;
      const targetSec = targetKey?.sec;
      const skipped = history.decisions.some((decision) => {
        if (decision.choice !== "skip") return false;
        const parsed = parseFeedPrepKey(decision.prediction);
        if (parsed !== undefined) {
          if (targetRowId !== undefined && targetSec !== undefined) {
            return (
              parsed.rowId === targetRowId &&
              Math.abs(parsed.sec - targetSec) <= FEED_PREP_SHIFT_TOLERANCE_SEC
            );
          }
          return nudge.prediction !== undefined && decision.prediction === nudge.prediction;
        }
        return (
          Boolean(nudge.rowId) &&
          decision.kind === "feed_prep" &&
          decision.rowId === nudge.rowId &&
          (nudge.windowLeadAt === undefined ||
            decision.at.getTime() >= nudge.windowLeadAt.getTime())
        );
      });
      if (skipped) return no("the parent skipped this feed");
      if (nudge.origin === "snooze") {
        return sameKind.some((sent) => sent.origin === "snooze")
          ? no("10 more min snoozes once")
          : { send: true };
      }
      return sameKind.some((sent) => sent.origin === "plan")
        ? no("already sent for this feed")
        : { send: true };
    }
  }
}
