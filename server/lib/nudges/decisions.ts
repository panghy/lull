/**
 * The parent's answers. The app writes each answer as a `decision` event; this runs right
 * after the events are stored, so it does not wait for the next plan.
 *
 * - `ten_more`: the prompt fires once more, 10 minutes after the answer. Once per sleep and
 *   kind (spec 8.1 rule 6: "10 min snoozes once").
 * - `let_sleep`: the pending should-wake prompts for that sleep are cancelled. One must-wake
 *   reminder stays (spec 5.6.2 item 4).
 * - Any answer: the pending nudges are checked against the rules again.
 */
import { and, desc, eq, gte, inArray, ne } from "drizzle-orm";

import { resolveEntitlement } from "../billing/entitlement";
import { baby, member, nudge } from "../db/schema";
import { getDeps } from "../deps";
import type { EventsWritten } from "../events/hooks";
import type { EventRow } from "../serialize";

import {
  feedPrepCopy,
  isFeedPrepDecisionPayload,
  KIND_RULES,
  nudgeCopy,
  NUDGE_KINDS,
  parsePromptId,
} from "./kinds";
import {
  coveredFeedRowIds,
  feedPrepCollapseId,
  feedPrepCollapseIdFromKey,
  feedPrepKey,
  findFeedPrepRowForNudge,
  isBottlePrepRow,
  isFeedPrepSkipped,
  isSameFeedPrepSlot,
  parseFeedPrepCollapseSec,
  planRows,
} from "./points";
import { mayFire } from "./policy";
import {
  feedPrepSubject,
  readFeedPrepHistory,
  readHasBottleVolumeHistory,
  readHistory,
  readRecentFeedPrepSkips,
  readRecentFeeds,
  readSleepState,
  subjectOf,
} from "./subject";
import {
  cancelNudges,
  familyOfBaby,
  isFeedPrepPushesDisabled,
  latestPlan,
  lockNudges,
  nudgeServices,
  publishNudges,
  syncNudges,
  type NudgeRecord,
  type NudgeServices,
} from "./sync";

export const SNOOZE_MS = 10 * 60_000;
/** An answer without a prompt id is matched to a prompt pushed at most this long before it. */
const RECENT_PROMPT_MS = 30 * 60_000;
/** Max lead time is 45 min, so a feed_prep alert may be answered up to 60 min after it fired. */
const RECENT_FEED_PREP_PROMPT_MS = 60 * 60_000;
const FEED_PREP_SHIFT_TOLERANCE_SEC = 30 * 60;

interface DecisionPayload {
  choice?: unknown;
  promptId?: unknown;
  sleepId?: unknown;
  category?: unknown;
  prediction?: unknown;
}

function isFeedPrepDecision(decision: EventRow): boolean {
  return isFeedPrepDecisionPayload(decision.payload);
}

export async function handleDecisions(written: EventsWritten): Promise<void> {
  const decisions = written.events
    .filter((row) => row.type === "decision")
    .sort((a, b) => a.startAt.getTime() - b.startAt.getTime());
  const feedBabies = written.events
    .filter((row) => row.type === "feed_bottle" || row.type === "feed_breast")
    .map((row) => row.babyId);
  if (decisions.length === 0 && feedBabies.length === 0) return;
  const services = nudgeServices(getDeps());
  if (!services) return;

  const { db, now } = getDeps();
  const entitlement = await resolveEntitlement(db, written.familyId, now());
  if (!entitlement.isActive) {
    // Still allow Undo/Let-sleep/Skip cancellations and syncNudges cleanup, but never schedule a snooze.
    for (const decision of decisions) {
      const { choice } = decision.payload as DecisionPayload;
      if (decision.deletedAt) {
        if (choice === "ten_more") await cancelSnoozeOf(services, decision);
      } else if (choice === "let_sleep") {
        await cancelWakeSnoozes(services, decision);
      } else if (choice === "skip" && isFeedPrepDecision(decision)) {
        await cancelFeedPrepSlot(services, decision);
      }
    }
    const affectedBabies = new Set([
      ...decisions.map((row) => row.babyId),
      ...feedBabies,
    ]);
    for (const babyId of affectedBabies) await syncNudges(babyId);
    return;
  }

  for (const decision of decisions) {
    const { choice } = decision.payload as DecisionPayload;
    if (decision.deletedAt) {
      // Undo of "10 more min": the re-fire it asked for does not come.
      if (choice === "ten_more") await cancelSnoozeOf(services, decision);
      continue;
    }
    if (choice === "ten_more") {
      if (isFeedPrepDecision(decision)) await snoozeFeedPrep(services, decision);
      else await snooze(services, decision);
    }
    if (choice === "let_sleep") await cancelWakeSnoozes(services, decision);
    if (choice === "skip" && isFeedPrepDecision(decision)) {
      await cancelFeedPrepSlot(services, decision);
    }
  }
  // Re-sync nudges for babies with decisions, and for babies with milk-feed writes/deletes
  // whenever dreamFeed is "open", any family member has feedPrepEnabled, or any pending
  // feed_prep nudge exists for that baby.
  const decisionBabies = new Set(decisions.map((row) => row.babyId));
  const feedOnlyBabies = [...new Set(feedBabies)].filter((id) => !decisionBabies.has(id));
  if (feedOnlyBabies.length > 0) {
    const [optedInMember] = await db
      .select({ id: member.id })
      .from(member)
      .where(and(eq(member.familyId, written.familyId), eq(member.feedPrepEnabled, true)))
      .limit(1);
    if (optedInMember) {
      for (const id of feedOnlyBabies) decisionBabies.add(id);
    } else {
      const openFeedBabies = await db
        .select({ id: baby.id })
        .from(baby)
        .where(and(inArray(baby.id, feedOnlyBabies), eq(baby.dreamFeed, "open")));
      for (const row of openFeedBabies) decisionBabies.add(row.id);

      const remaining = feedOnlyBabies.filter((id) => !decisionBabies.has(id));
      if (remaining.length > 0) {
        const pendingPrepBabies = await db
          .select({ babyId: nudge.babyId })
          .from(nudge)
          .where(
            and(
              inArray(nudge.babyId, remaining),
              eq(nudge.kind, "feed_prep"),
              eq(nudge.status, "pending"),
            ),
          );
        for (const row of pendingPrepBabies) decisionBabies.add(row.babyId);
      }
    }
  }
  for (const babyId of decisionBabies) await syncNudges(babyId);
}

/**
 * The pushed prompt an answer belongs to: the latest push before the answer with the answer's
 * prompt id (`<row id>:<point>`), or else, for an answer without one, of its category.
 */
async function promptOf(decision: EventRow): Promise<NudgeRecord | undefined> {
  const { db } = getDeps();
  const { promptId, sleepId, category } = decision.payload as DecisionPayload;
  const named = parsePromptId(promptId);
  const kinds = named
    ? [named.kind]
    : NUDGE_KINDS.filter((kind) => KIND_RULES[kind].category === category);
  if (kinds.length === 0) return undefined;

  const recent = await db
    .select()
    .from(nudge)
    .where(
      and(
        eq(nudge.babyId, decision.babyId),
        eq(nudge.status, "sent"),
        inArray(nudge.kind, kinds),
        gte(nudge.sentAt, new Date(decision.startAt.getTime() - RECENT_PROMPT_MS)),
      ),
    )
    .orderBy(desc(nudge.sentAt));
  return recent.find(
    (row) =>
      // A minute of slack for a phone clock that runs behind the server's.
      row.sentAt!.getTime() <= decision.startAt.getTime() + 60_000 &&
      (!named || row.rowId === named.rowId) &&
      (typeof sleepId !== "string" ||
        row.sleepId === null ||
        row.sleepId === sleepId.toLowerCase()),
  );
}

/** "10 more min": the same prompt once more, 10 minutes after the answer. */
async function snooze(services: NudgeServices, decision: EventRow): Promise<void> {
  const deps = getDeps();
  const { db } = deps;
  const now = deps.now();
  const prompt = await promptOf(decision);
  // Not an answer to one of our pushes (for example a card in the app): the plan decides.
  if (!prompt?.collapseId || prompt.kind === "dream_feed" || prompt.kind === "feed_prep") return;
  const fireAt = new Date(decision.startAt.getTime() + SNOOZE_MS);
  if (fireAt.getTime() <= now.getTime()) return;
  const home = await familyOfBaby(db, decision.babyId);
  if (!home) return;

  const created = await db.transaction(async (tx) => {
    await lockNudges(tx, decision.babyId);
    const [earlier] = await tx
      .select({ id: nudge.id })
      .from(nudge)
      .where(
        and(
          eq(nudge.babyId, decision.babyId),
          eq(nudge.collapseId, prompt.collapseId!),
          eq(nudge.kind, prompt.kind),
          eq(nudge.origin, "snooze"),
          // A re-fire that was cancelled (Undo, or "Let him sleep") never happened.
          ne(nudge.status, "cancelled"),
        ),
      )
      .limit(1);
    if (earlier) return undefined;

    // The prompt must still be about what is going on: he has not woken or fallen asleep since.
    const found = subjectOf(
      prompt.kind,
      await readSleepState(tx, decision.babyId, now),
      decision.babyId,
    );
    if ("none" in found || found.subject.key !== prompt.collapseId) return undefined;
    const history = await readHistory(tx, decision.babyId, found.subject);
    if (!mayFire({ kind: prompt.kind, origin: "snooze", rowId: prompt.rowId }, history, fireAt).send)
      return undefined;

    const copy = nudgeCopy(prompt.kind, fireAt, home.timeZone, home, {
      alertPrefix: home.alertPrefix,
    });
    const [row] = await tx
      .insert(nudge)
      .values({
        babyId: decision.babyId,
        planId: prompt.planId,
        rowId: prompt.rowId,
        fireAt,
        kind: prompt.kind,
        origin: "snooze",
        title: copy.title,
        text: copy.body,
        status: "pending",
        // The answer already led to a new plan. The re-fire does not pay for another.
        replanned: true,
        collapseId: prompt.collapseId,
        sleepId: prompt.sleepId,
        createdAt: now,
      })
      .returning();
    return row;
  });
  if (created) await publishNudges(db, services, [created]);
}

/** The pending re-fire a "10 more min" answer made: the one set for 10 minutes after it. */
async function cancelSnoozeOf(services: NudgeServices, decision: EventRow): Promise<void> {
  const { db } = getDeps();
  const isPrep = isFeedPrepDecision(decision);
  if (isPrep && !decision.memberId) return;
  const snoozed = await db
    .select()
    .from(nudge)
    .where(
      and(
        eq(nudge.babyId, decision.babyId),
        eq(nudge.status, "pending"),
        eq(nudge.origin, "snooze"),
        eq(nudge.fireAt, new Date(decision.startAt.getTime() + SNOOZE_MS)),
        ...(isPrep
          ? [eq(nudge.kind, "feed_prep"), eq(nudge.memberId, decision.memberId!)]
          : [ne(nudge.kind, "feed_prep")]),
      ),
    );
  await cancelNudges(db, services, snoozed, "the parent took the answer back");
}

/**
 * D2 ("Skip this feed"): cancels ALL pending `plan` and `snooze` `feed_prep` nudges for this
 * feed slot across ALL caregivers in the family.
 */
async function cancelFeedPrepSlot(services: NudgeServices, decision: EventRow): Promise<void> {
  const { db } = getDeps();
  const { promptId, prediction } = decision.payload as DecisionPayload;
  const named = parsePromptId(promptId);
  const targetRowId = named?.kind === "feed_prep" ? named.rowId : undefined;
  const targetCollapseId =
    typeof prediction === "string"
      ? feedPrepCollapseIdFromKey(decision.babyId, prediction)
      : undefined;
  const targetSec = parseFeedPrepCollapseSec(targetCollapseId);

  const pending = await db
    .select()
    .from(nudge)
    .where(
      and(
        eq(nudge.babyId, decision.babyId),
        eq(nudge.kind, "feed_prep"),
        eq(nudge.status, "pending"),
      ),
    );
  const matching = pending.filter((row) => {
    if (targetCollapseId && row.collapseId === targetCollapseId) return true;
    if (targetRowId && row.rowId === targetRowId) {
      if (targetSec === undefined) return true;
      const rowSec = parseFeedPrepCollapseSec(row.collapseId);
      if (rowSec === undefined) return true;
      return Math.abs(rowSec - targetSec) <= FEED_PREP_SHIFT_TOLERANCE_SEC;
    }
    return false;
  });
  await cancelNudges(db, services, matching, "the parent skipped this feed");
}

/**
 * D3 ("Remind me in 10 min" on a feed prep push): schedules at most one snooze per
 * `(memberId, collapseId)` at `decision.startAt + 10 min`, ONLY for the tapping caregiver.
 */
async function snoozeFeedPrep(services: NudgeServices, decision: EventRow): Promise<void> {
  const deps = getDeps();
  if (isFeedPrepPushesDisabled(deps)) return;
  const memberId = decision.memberId;
  if (!memberId) return;
  const { db } = deps;
  const now = deps.now();
  const fireAt = new Date(decision.startAt.getTime() + SNOOZE_MS);
  if (fireAt.getTime() <= now.getTime()) return;

  const { promptId, prediction } = decision.payload as DecisionPayload;
  const named = parsePromptId(promptId);
  const targetRowId = named?.kind === "feed_prep" ? named.rowId : undefined;
  const predictionCollapseId =
    typeof prediction === "string"
      ? feedPrepCollapseIdFromKey(decision.babyId, prediction)
      : undefined;

  // Match the tapper's own recently sent `feed_prep` alert.
  const recent = await db
    .select()
    .from(nudge)
    .where(
      and(
        eq(nudge.babyId, decision.babyId),
        eq(nudge.memberId, memberId),
        eq(nudge.kind, "feed_prep"),
        eq(nudge.status, "sent"),
        gte(nudge.sentAt, new Date(decision.startAt.getTime() - RECENT_FEED_PREP_PROMPT_MS)),
      ),
    )
    .orderBy(desc(nudge.sentAt));
  const prompt = recent.find(
    (row) =>
      row.sentAt!.getTime() <= decision.startAt.getTime() + 60_000 &&
      (predictionCollapseId
        ? row.collapseId === predictionCollapseId ||
          (targetRowId !== undefined && row.rowId === targetRowId)
        : !targetRowId || row.rowId === targetRowId),
  );
  if (!prompt?.collapseId) return;

  const home = await familyOfBaby(db, decision.babyId);
  if (!home) return;

  const created = await db.transaction(async (tx) => {
    await lockNudges(tx, decision.babyId);
    const [tapper] = await tx
      .select({ id: member.id, feedPrepEnabled: member.feedPrepEnabled })
      .from(member)
      .where(and(eq(member.id, memberId), eq(member.familyId, home.familyId)))
      .limit(1);
    if (!tapper || tapper.feedPrepEnabled !== true) return undefined;

    const priorSnoozes = await tx
      .select({ id: nudge.id, rowId: nudge.rowId, collapseId: nudge.collapseId })
      .from(nudge)
      .where(
        and(
          eq(nudge.babyId, decision.babyId),
          eq(nudge.memberId, memberId),
          eq(nudge.kind, "feed_prep"),
          eq(nudge.origin, "snooze"),
          ne(nudge.status, "cancelled"),
          gte(nudge.fireAt, new Date(now.getTime() - 24 * 3_600_000)),
        ),
      );
    const current = await latestPlan(tx, decision.babyId);
    if (!current) return undefined;
    const rows = planRows(current.rows);
    const matchedRow = findFeedPrepRowForNudge(rows, decision.babyId, {
      rowId: targetRowId ?? prompt.rowId,
      collapseId: predictionCollapseId ?? prompt.collapseId,
    });
    if (!matchedRow) return undefined;

    const matchedCollapseId = feedPrepCollapseId(decision.babyId, matchedRow);
    const earlier = priorSnoozes.some(
      (prior) =>
        isSameFeedPrepSlot(prior, { rowId: prompt.rowId, collapseId: prompt.collapseId }) ||
        isSameFeedPrepSlot(prior, { rowId: matchedRow.id, collapseId: matchedCollapseId }),
    );
    if (earlier) return undefined;

    const hasBottleHistory = await readHasBottleVolumeHistory(tx, decision.babyId, now);
    if (!isBottlePrepRow(matchedRow, hasBottleHistory, home.volumeUnit)) return undefined;
    if (!matchedRow.likely || matchedRow.likely.getTime() <= now.getTime()) return undefined;

    const feeds = await readRecentFeeds(tx, decision.babyId, now, current.logRev);
    const covered = coveredFeedRowIds(rows, feeds, home.dreamFeed === "open");
    if (covered.has(matchedRow.id)) return undefined;

    const skips = await readRecentFeedPrepSkips(tx, decision.babyId, now);
    if (isFeedPrepSkipped(matchedRow, skips)) return undefined;

    const subject = feedPrepSubject(decision.babyId, matchedRow);
    const history = await readFeedPrepHistory(
      tx,
      decision.babyId,
      memberId,
      { rowId: matchedRow.id, collapseId: prompt.collapseId! },
      now,
    );
    if (
      !mayFire(
        {
          kind: "feed_prep",
          origin: "snooze",
          rowId: matchedRow.id,
          prediction: feedPrepKey(matchedRow),
          windowLeadAt: subject.since,
        },
        history,
        fireAt,
      ).send
    ) {
      return undefined;
    }

    const copy = feedPrepCopy(matchedRow, home.timeZone, home.volumeUnit, home, {
      alertPrefix: home.alertPrefix,
      hasBottleHistory,
    });
    const [row] = await tx
      .insert(nudge)
      .values({
        babyId: decision.babyId,
        memberId,
        planId: current.id,
        rowId: matchedRow.id,
        fireAt,
        kind: "feed_prep",
        origin: "snooze",
        title: copy.title,
        text: copy.body,
        status: "pending",
        replanned: true,
        collapseId: prompt.collapseId ?? feedPrepCollapseId(decision.babyId, matchedRow),
        createdAt: now,
      })
      .returning();
    return row;
  });
  if (created) await publishNudges(db, services, [created]);
}

/** "Let him sleep": a snoozed should-wake prompt for that sleep must not come back. */
async function cancelWakeSnoozes(services: NudgeServices, decision: EventRow): Promise<void> {
  const deps = getDeps();
  const { db } = deps;
  const { sleepId } = decision.payload as DecisionPayload;
  const state = await readSleepState(db, decision.babyId, deps.now());
  const sleep = typeof sleepId === "string" ? sleepId.toLowerCase() : state.open?.id;
  if (!sleep) return;
  const snoozed = await db
    .select()
    .from(nudge)
    .where(
      and(
        eq(nudge.babyId, decision.babyId),
        eq(nudge.status, "pending"),
        eq(nudge.origin, "snooze"),
        eq(nudge.kind, "should_wake"),
        eq(nudge.collapseId, `wake.${sleep}`),
      ),
    );
  await cancelNudges(db, services, snoozed, "the parent chose to let him sleep");
}
