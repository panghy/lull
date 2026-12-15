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
import { baby, nudge } from "../db/schema";
import { getDeps } from "../deps";
import type { EventsWritten } from "../events/hooks";
import type { EventRow } from "../serialize";

import { KIND_RULES, nudgeCopy, NUDGE_KINDS, parsePromptId } from "./kinds";
import { mayFire } from "./policy";
import { readHistory, readSleepState, subjectOf } from "./subject";
import {
  cancelNudges,
  familyOfBaby,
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

interface DecisionPayload {
  choice?: unknown;
  promptId?: unknown;
  sleepId?: unknown;
  category?: unknown;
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
    // Still allow Undo/Let-sleep cancellations and syncNudges cleanup, but never schedule a snooze.
    for (const decision of decisions) {
      const { choice } = decision.payload as DecisionPayload;
      if (decision.deletedAt) {
        if (choice === "ten_more") await cancelSnoozeOf(services, decision);
      } else if (choice === "let_sleep") {
        await cancelWakeSnoozes(services, decision);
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
    if (choice === "ten_more") await snooze(services, decision);
    if (choice === "let_sleep") await cancelWakeSnoozes(services, decision);
  }
  // Re-sync nudges for babies with decisions, and for babies with milk-feed writes/deletes
  // when dreamFeed is "open" (so a feed within 1 h before a dream-feed window cancels its
  // pending nudge at once, and Undo restores it, without extra work when dreamFeed is off).
  const decisionBabies = new Set(decisions.map((row) => row.babyId));
  const feedOnlyBabies = [...new Set(feedBabies)].filter((id) => !decisionBabies.has(id));
  if (feedOnlyBabies.length > 0) {
    const openFeedBabies = await getDeps()
      .db.select({ id: baby.id })
      .from(baby)
      .where(and(inArray(baby.id, feedOnlyBabies), eq(baby.dreamFeed, "open")));
    for (const row of openFeedBabies) decisionBabies.add(row.id);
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
  if (!prompt?.collapseId || prompt.kind === "dream_feed") return;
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
  const snoozed = await db
    .select()
    .from(nudge)
    .where(
      and(
        eq(nudge.babyId, decision.babyId),
        eq(nudge.status, "pending"),
        eq(nudge.origin, "snooze"),
        eq(nudge.fireAt, new Date(decision.startAt.getTime() + SNOOZE_MS)),
      ),
    );
  await cancelNudges(db, services, snoozed, "the parent took the answer back");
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
