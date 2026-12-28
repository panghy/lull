/**
 * What happens when a nudge's time comes (QStash calls `POST /api/jobs/nudge`).
 *
 * 1. Claim the row, so two deliveries of one message cannot both send. A claim left by a job
 *    that died is taken over after two minutes; until then the answer asks QStash to call again.
 * 2. A point of the sleep gradient: re-make the plan first (spec 4.0, decision 2). If the new
 *    plan moved the point later, do not send now: the nudge at the new time does, without
 *    another re-plan. If the point is gone, do not send.
 * 3. Read the log: a wake alert needs a sleep in progress, "put him down" needs none.
 * 4. Apply the no-nag rules (policy.ts).
 * 5. Push to every device of the family, each in its own 12/24-hour setting (LUL-93).
 */
import { and, eq, isNotNull, lt, or } from "drizzle-orm";

import { resolveEntitlement } from "../billing/entitlement";
import type { Db } from "../db/client";
import { device, liveActivityToken, member, nudge, type NudgeKind } from "../db/schema";
import { getDeps } from "../deps";
import type { HourCycle } from "../hour-cycle";
import { replan, ROUTE_MAX_DURATION_MS, runPendingReplan } from "../planner";
import type { ApnsResult } from "../push/apns";

import {
  FEED_PREP_PUSH_CAPABILITY,
  feedPrepCopy,
  INTERRUPTION_LEVEL,
  KIND_RULES,
  nudgeCopy,
  promptIdOf,
} from "./kinds";
import {
  coveredFeedRowIds,
  feedPrepKey,
  findFeedPrepRowForNudge,
  hasFeedFromWindowLead,
  isBottlePrepRow,
  matchingPoint,
  planPoints,
  planRows,
  rowForSleep,
  sleepSatisfiesPutDown,
} from "./points";
import { mayFire } from "./policy";
import {
  feedPrepSubject,
  readFeedPrepHistory,
  readHasBottleVolumeHistory,
  readHistory,
  readRecentFeeds,
  readSleepState,
  subjectOf,
  type SleepState,
  type Subject,
} from "./subject";
import {
  familyOfBaby,
  isFeedPrepPushesDisabled,
  CLAIM_MS,
  latestPlan,
  MOVED_AFTER_MS,
  nudgeServices,
  syncNudges,
  TOO_LATE_MS,
  type NudgeRecord,
  type NudgeServices,
  type PlanRecord,
} from "./sync";

/** APNs stops trying to deliver a nudge after this long. */
const PUSH_EXPIRES_MS = 30 * 60_000;

export type FireResult =
  /** No pending nudge with this id: cancelled, already handled, or unknown. */
  | { outcome: "ignored" }
  /**
   * Another delivery claimed the nudge less than two minutes ago and has not finished. It may
   * still be at work, or it died. QStash should call again: a later call takes the claim over.
   */
  | { outcome: "busy" }
  | { outcome: "sent"; devices: number; collapseId: string }
  | { outcome: "skipped"; reason: string }
  /** The re-plan moved the point; the alert goes at `to`. */
  | { outcome: "moved"; to: string }
  | { outcome: "failed"; reason: string }
  /** APNs could not be reached. The nudge is pending again and QStash should call once more. */
  | { outcome: "retry"; reason: string };

export async function fireNudge(nudgeId: string, babyId?: string): Promise<FireResult> {
  const deps = getDeps();
  const services = nudgeServices(deps);
  if (!services) return { outcome: "ignored" };
  const { db } = deps;
  const now = deps.now();

  const matches = babyId
    ? and(eq(nudge.id, nudgeId), eq(nudge.babyId, babyId))
    : eq(nudge.id, nudgeId);
  const [claimed] = await db
    .update(nudge)
    .set({ status: "firing", claimedAt: now })
    .where(
      and(
        matches,
        or(
          eq(nudge.status, "pending"),
          and(eq(nudge.status, "firing"), lt(nudge.claimedAt, new Date(now.getTime() - CLAIM_MS))),
        ),
      ),
    )
    .returning();
  if (!claimed) {
    const [other] = await db
      .select({ status: nudge.status })
      .from(nudge)
      .where(matches)
      .limit(1);
    return { outcome: other?.status === "firing" ? "busy" : "ignored" };
  }

  // The time of this job's claim. Only the job that holds the claim may change the row.
  const claim = { at: now };
  try {
    return await fire(db, services, claimed, claim);
  } catch (error) {
    // Give the claim back, so QStash's next try is not locked out for two minutes.
    await db
      .update(nudge)
      .set({ status: "pending", claimedAt: null })
      .where(
        and(eq(nudge.id, claimed.id), eq(nudge.status, "firing"), eq(nudge.claimedAt, claim.at)),
      );
    throw error;
  }
}

async function fire(
  db: Db,
  services: NudgeServices,
  row: NudgeRecord,
  claim: { at: Date },
): Promise<FireResult> {
  let now = claim.at;
  const routeDeadlineMs = performance.now() + ROUTE_MAX_DURATION_MS;
  const finish = async (status: "skipped" | "moved" | "failed", detail: string): Promise<void> => {
    await db.update(nudge).set({ status, detail }).where(eq(nudge.id, row.id));
  };

  const home = await familyOfBaby(db, row.babyId);
  if (!home) {
    await finish("skipped", "the account is gone");
    return { outcome: "skipped", reason: "the account is gone" };
  }

  // Defense-in-depth entitlement gate before re-plan, sleepSatisfiesPutDown, or APNs push.
  const entitlement = await resolveEntitlement(db, home.familyId, now);
  if (!entitlement.isActive) {
    await finish("skipped", "subscription lapsed");
    return { outcome: "skipped", reason: "subscription lapsed" };
  }

  if (row.kind === "feed_prep") {
    return fireFeedPrep(db, services, row, home, now, finish);
  }

  // LUL-109: skip before any model call (replan or pending catch-up) when no device of the
  // family can receive an alert push or Live Activity update for this baby.
  if (!(await hasPushOrLiveActivityTarget(db, home.familyId, row.babyId))) {
    await finish("skipped", "no device is registered for pushes");
    return { outcome: "skipped", reason: "no device is registered for pushes" };
  }

  let checkedPendingReplan = false;
  const catchUpPendingReplan = async (): Promise<boolean> => {
    if (checkedPendingReplan) return false;
    checkedPendingReplan = true;
    try {
      return await runPendingReplan(home.familyId, row.babyId, { routeDeadlineMs });
    } catch (error) {
      console.error(`nudge ${row.id}: the pending re-plan failed`, error);
      return false;
    }
  };
  const skip = async (reason: string): Promise<FireResult> => {
    await catchUpPendingReplan();
    await finish("skipped", reason);
    return { outcome: "skipped", reason };
  };

  if (now.getTime() - row.fireAt.getTime() > TOO_LATE_MS) return skip("too late");
  if (row.kind === "dream_feed" && home.dreamFeed !== "open") return skip("dream feed is off");

  /** Steps 3 and 4: what the log and the no-nag rules say at this moment. */
  const check = async (): Promise<{ subject: Subject; state: SleepState } | { skip: string }> => {
    const state = await readSleepState(db, row.babyId, now);
    const found = subjectOf(row.kind, state, row.babyId);
    if ("none" in found) return { skip: found.none };
    if (row.origin === "snooze" && row.collapseId !== found.subject.key) {
      return { skip: state.open ? "he is asleep" : "that sleep is over" };
    }
    const verdict = mayFire(row, await readHistory(db, row.babyId, found.subject), now);
    return verdict.send ? { subject: found.subject, state } : { skip: verdict.reason };
  };

  // Before the re-plan: an alert that will not go must not cost a model call.
  let checked = await check();
  if ("skip" in checked) return skip(checked.skip);

  if (row.origin === "plan" && row.kind === "must_put_down") {
    const existing = await latestPlan(db, row.babyId);
    if (existing) {
      const existingRows = planRows(existing.rows);
      const existingPoint = matchingPoint(planPoints(existingRows), row);
      const existingRow = existingPoint
        ? existingRows.find((candidate) => candidate.id === existingPoint.rowId)
        : undefined;
      if (existingRow && sleepSatisfiesPutDown(existingRows, existingRow, checked.state.recentSleeps)) {
        return skip("this row's sleep already happened");
      }
    }
  }

  // The time the alert speaks of. A re-plan may change it.
  let at = row.fireAt;
  let planId = row.planId;
  let rowId = row.rowId;

  if (row.origin === "plan") {
    let current: PlanRecord | undefined;
    const rulePoint = KIND_RULES[row.kind].point;
    if (KIND_RULES[row.kind].replanFirst && !row.replanned && rulePoint !== "feed_prep") {
      checkedPendingReplan = true;
      // Stored before the re-plan: a second delivery of this message must not pay for another.
      await db.update(nudge).set({ replanned: true }).where(eq(nudge.id, row.id));
      try {
        const result = await replan(
          home.familyId,
          {
            kind: "hard_limit",
            rowId: row.rowId ?? "",
            point: rulePoint,
            at: row.fireAt.toISOString(),
          },
          row.babyId,
          { routeDeadlineMs },
        );
        current = result.plan ?? undefined;
      } catch (error) {
        // The alert matters more than the fresh plan: it goes with the stored times.
        console.error(`nudge ${row.id}: the re-plan failed`, error);
      }
      // The model took its time. "Now" is when the plan came back, as it was for the sync
      // that ran when the plan was saved: both must agree on whether the point has moved.
      now = getDeps().now();
      // A re-plan that took longer than a claim lasts: another delivery, or the sync of the
      // new plan, may have taken the nudge. Then that one sends, and this job stops here.
      const [mine] = await db
        .update(nudge)
        .set({ claimedAt: now })
        .where(and(eq(nudge.id, row.id), eq(nudge.status, "firing"), eq(nudge.claimedAt, claim.at)))
        .returning({ id: nudge.id });
      if (!mine) return { outcome: "ignored" };
      claim.at = now;
      checked = await check();
      if ("skip" in checked) return skip(checked.skip);
    }
    current ??= await latestPlan(db, row.babyId);
    if (current) {
      const rows = planRows(current.rows);
      const dreamFeedOpen = home.dreamFeed === "open";
      const feeds =
        row.kind === "dream_feed" && dreamFeedOpen
          ? await readRecentFeeds(db, row.babyId, now, current.logRev)
          : [];
      const point = matchingPoint(planPoints(rows, { dreamFeedOpen, feeds }), row);
      if (!point) {
        if (
          row.kind === "dream_feed" &&
          dreamFeedOpen &&
          matchingPoint(planPoints(rows, { dreamFeedOpen: true }), row)
        ) {
          return skip("a feed was already logged");
        }
        return skip("the plan no longer has this point");
      }
      if (row.kind === "dream_feed") {
        // Match iOS FeedPredictions.list's overdue rule: once likely <= now, any unseen feed
        // starting at or after earliest - 1 h suppresses the dream feed.
        const matchedRow = rows.find((candidate) => candidate.id === point.rowId);
        if (
          matchedRow?.likely &&
          matchedRow.likely.getTime() <= now.getTime() &&
          hasFeedFromWindowLead(matchedRow, feeds)
        ) {
          return skip("a feed was already logged");
        }
      }
      if (row.kind === "must_put_down") {
        const matchedRow = rows.find((candidate) => candidate.id === point.rowId);
        if (matchedRow && sleepSatisfiesPutDown(rows, matchedRow, checked.state.recentSleeps)) {
          return skip("this row's sleep already happened");
        }
      }
      if (point.at.getTime() - now.getTime() > MOVED_AFTER_MS) {
        await finish("moved", `moved to ${point.at.toISOString()}`);
        // The plan's own sync has scheduled the new time. Once more, in case it could not.
        await syncNudges(row.babyId);
        await catchUpPendingReplan();
        return { outcome: "moved", to: point.at.toISOString() };
      }
      if (point.at.getTime() > at.getTime()) at = point.at;
      planId = current.id;
      rowId = point.rowId;

      // A wake alert of the plan row of another sleep says nothing about this one.
      const { open } = checked.state;
      const sleepRow = open && checked.subject.sleepId ? rowForSleep(rows, open) : undefined;
      if (sleepRow && sleepRow.id !== rowId) return skip("the alert is for another sleep");
    }
  }
  const { subject } = checked;

  const devices = await db
    .select({
      id: device.id,
      apnsToken: device.apnsToken,
      environment: device.apnsEnvironment,
      hourCycle: device.hourCycle,
    })
    .from(device)
    .innerJoin(member, eq(member.id, device.memberId))
    .where(and(eq(member.familyId, home.familyId), isNotNull(device.apnsToken)));
  if (devices.length === 0) return skip("no device is registered for pushes");

  // LUL-93: each device reads the time the way it shows a clock: "16:00" on one that last
  // said h23, "4:00 PM" on one that said h12 or never said (null: older apps, and every row
  // from before the column). One payload per cycle in use. The row keeps the 12-hour words.
  const decisionId = rowId ? promptIdOf(rowId, row.kind) : row.id;
  const payloads = new Map<HourCycle, Record<string, unknown>>();
  const payloadFor = (hourCycle: HourCycle): Record<string, unknown> => {
    let payload = payloads.get(hourCycle);
    if (!payload) {
      const words = nudgeCopy(row.kind, at, home.timeZone, home, {
        alertPrefix: home.alertPrefix,
        hourCycle,
      });
      payload = nudgePayload(decisionId, row.kind, words, subject, row.babyId);
      payloads.set(hourCycle, payload);
    }
    return payload;
  };
  const copy = nudgeCopy(row.kind, at, home.timeZone, home, { alertPrefix: home.alertPrefix });
  const results = await Promise.all(
    devices.map((target) =>
      services.apns.send({
        deviceToken: target.apnsToken!,
        environment: target.environment,
        payload: payloadFor(target.hourCycle === "h23" ? "h23" : "h12"),
        collapseId: subject.key,
        expiresAt: new Date(now.getTime() + PUSH_EXPIRES_MS),
      }),
    ),
  );

  // A token Apple no longer knows is dropped, unless the app has registered a new one since.
  await Promise.all(
    devices.map(async (target, index) => {
      const result = results[index]!;
      if (result.ok || !result.unregistered) return;
      await db
        .update(device)
        .set({ apnsToken: null })
        .where(and(eq(device.id, target.id), eq(device.apnsToken, target.apnsToken!)));
    }),
  );

  const delivered = results.filter((result) => result.ok).length;
  if (delivered === 0) {
    const reason = describeFailures(results);
    if (results.some((result) => !result.ok && result.retryable)) {
      await db
        .update(nudge)
        .set({ status: "pending", claimedAt: null, detail: reason })
        .where(eq(nudge.id, row.id));
      return { outcome: "retry", reason };
    }
    await finish("failed", reason);
    await catchUpPendingReplan();
    return { outcome: "failed", reason };
  }

  await db
    .update(nudge)
    .set({
      status: "sent",
      sentAt: now,
      planId,
      rowId,
      title: copy.title,
      text: copy.body,
      collapseId: subject.key,
      sleepId: subject.sleepId ?? null,
      detail: delivered < results.length ? describeFailures(results) : null,
    })
    .where(eq(nudge.id, row.id));
  // Run any due pending plan retry strictly AFTER the time-critical push is sent and recorded.
  await catchUpPendingReplan();
  return { outcome: "sent", devices: delivered, collapseId: subject.key };
}

/**
 * Fires a per-caregiver `feed_prep` reminder. Never calls the LLM planner; re-verifies the
 * kill switch, caregiver opt-in & family membership, latest plan, unseen milk feeds, 7-day
 * bottle history, family-wide skip decisions, no-nag rules, and capable-device targeting.
 */
async function fireFeedPrep(
  db: Db,
  services: NudgeServices,
  row: NudgeRecord,
  home: NonNullable<Awaited<ReturnType<typeof familyOfBaby>>>,
  now: Date,
  finish: (status: "skipped" | "moved" | "failed", detail: string) => Promise<void>,
): Promise<FireResult> {
  const skip = async (reason: string): Promise<FireResult> => {
    await finish("skipped", reason);
    return { outcome: "skipped", reason };
  };

  if (isFeedPrepPushesDisabled(getDeps())) return skip("feed prep pushes disabled");
  if (now.getTime() - row.fireAt.getTime() > TOO_LATE_MS) return skip("too late");
  if (!row.memberId) return skip("feed prep nudge has no member");

  const [targetMember] = await db
    .select({
      id: member.id,
      feedPrepEnabled: member.feedPrepEnabled,
      feedPrepLeadMin: member.feedPrepLeadMin,
    })
    .from(member)
    .where(and(eq(member.id, row.memberId), eq(member.familyId, home.familyId)))
    .limit(1);
  if (!targetMember || targetMember.feedPrepEnabled !== true) {
    return skip("feed prep is off for this caregiver");
  }

  const current = await latestPlan(db, row.babyId);
  if (!current) return skip("the plan no longer has this feed");
  const rows = planRows(current.rows);
  const matchedRow = findFeedPrepRowForNudge(rows, row.babyId, row);
  if (!matchedRow) return skip("the plan no longer has this feed");

  const hasBottleHistory = await readHasBottleVolumeHistory(db, row.babyId, now);
  if (matchedRow.dueNow || !matchedRow.likely || matchedRow.likely.getTime() <= now.getTime()) {
    return skip("feed is already due");
  }
  if (!isBottlePrepRow(matchedRow, hasBottleHistory, home.volumeUnit)) {
    return skip("this feed is no longer a bottle prep row");
  }

  const feeds = await readRecentFeeds(db, row.babyId, now, current.logRev);
  const covered = coveredFeedRowIds(rows, feeds, home.dreamFeed === "open");
  if (covered.has(matchedRow.id)) return skip("a feed was already logged");

  const subject = feedPrepSubject(row.babyId, matchedRow);
  const key = feedPrepKey(matchedRow);
  const collapseId = row.origin === "snooze" && row.collapseId ? row.collapseId : subject.key;
  const history = await readFeedPrepHistory(
    db,
    row.babyId,
    row.memberId,
    { rowId: matchedRow.id, collapseId },
    now,
  );
  const verdict = mayFire(
    {
      kind: "feed_prep",
      origin: row.origin,
      rowId: matchedRow.id,
      prediction: key,
      windowLeadAt: subject.since,
    },
    history,
    now,
  );
  if (!verdict.send) return skip(verdict.reason);

  if (row.origin === "plan") {
    const expectedFireAt = new Date(
      matchedRow.likely.getTime() - targetMember.feedPrepLeadMin * 60_000,
    );
    if (expectedFireAt.getTime() - now.getTime() > MOVED_AFTER_MS) {
      await finish("moved", `moved to ${expectedFireAt.toISOString()}`);
      await syncNudges(row.babyId);
      return { outcome: "moved", to: expectedFireAt.toISOString() };
    }
  }

  const memberDevices = await db
    .select({
      id: device.id,
      apnsToken: device.apnsToken,
      environment: device.apnsEnvironment,
      hourCycle: device.hourCycle,
      toolManifest: device.toolManifest,
    })
    .from(device)
    .innerJoin(member, eq(member.id, device.memberId))
    .where(
      and(
        eq(device.memberId, row.memberId),
        eq(member.familyId, home.familyId),
        isNotNull(device.apnsToken),
      ),
    );
  const devices = memberDevices.filter((target) =>
    target.toolManifest.includes(FEED_PREP_PUSH_CAPABILITY),
  );
  if (devices.length === 0) {
    return skip("no capable device is registered for feed prep pushes");
  }

  const decisionId = promptIdOf(matchedRow.id, "feed_prep");
  const payloads = new Map<HourCycle, Record<string, unknown>>();
  const payloadFor = (hourCycle: HourCycle): Record<string, unknown> => {
    let payload = payloads.get(hourCycle);
    if (!payload) {
      const words = feedPrepCopy(matchedRow, home.timeZone, home.volumeUnit, home, {
        alertPrefix: home.alertPrefix,
        hourCycle,
        hasBottleHistory,
      });
      payload = nudgePayload(decisionId, "feed_prep", words, {}, row.babyId, { prediction: key });
      payloads.set(hourCycle, payload);
    }
    return payload;
  };
  const copy = feedPrepCopy(matchedRow, home.timeZone, home.volumeUnit, home, {
    alertPrefix: home.alertPrefix,
    hasBottleHistory,
  });

  const results = await Promise.all(
    devices.map((target) =>
      services.apns.send({
        deviceToken: target.apnsToken!,
        environment: target.environment,
        payload: payloadFor(target.hourCycle === "h23" ? "h23" : "h12"),
        collapseId,
        expiresAt: new Date(now.getTime() + PUSH_EXPIRES_MS),
      }),
    ),
  );

  await Promise.all(
    devices.map(async (target, index) => {
      const result = results[index]!;
      if (result.ok || !result.unregistered) return;
      await db
        .update(device)
        .set({ apnsToken: null })
        .where(and(eq(device.id, target.id), eq(device.apnsToken, target.apnsToken!)));
    }),
  );

  const delivered = results.filter((result) => result.ok).length;
  if (delivered === 0) {
    const reason = describeFailures(results);
    if (results.some((result) => !result.ok && result.retryable)) {
      await db
        .update(nudge)
        .set({ status: "pending", claimedAt: null, detail: reason })
        .where(eq(nudge.id, row.id));
      return { outcome: "retry", reason };
    }
    await finish("failed", reason);
    return { outcome: "failed", reason };
  }

  await db
    .update(nudge)
    .set({
      status: "sent",
      sentAt: now,
      planId: current.id,
      rowId: matchedRow.id,
      title: copy.title,
      text: copy.body,
      collapseId,
      detail: delivered < results.length ? describeFailures(results) : null,
    })
    .where(eq(nudge.id, row.id));
  return { outcome: "sent", devices: delivered, collapseId };
}

/**
 * The push the app gets (ios/API.md, "Push"). `decisionId` comes back as `promptId` on the
 * `decision` event the parent's answer makes; `sleepId` is there when the push is about a
 * sleep. `content-available` lets the app pull state when the push arrives.
 */
export function nudgePayload(
  decisionId: string,
  kind: NudgeKind,
  copy: { title: string; subtitle?: string; body: string },
  subject: Pick<Subject, "sleepId">,
  babyId?: string,
  extra: { prediction?: string } = {},
): Record<string, unknown> {
  const rules = KIND_RULES[kind];
  return {
    aps: {
      alert: {
        title: copy.title,
        ...(copy.subtitle !== undefined ? { subtitle: copy.subtitle } : {}),
        body: copy.body,
      },
      category: rules.category,
      sound: "default",
      "interruption-level": INTERRUPTION_LEVEL[rules.level],
      "thread-id": "lull",
      "content-available": 1,
    },
    ...(babyId ? { babyId } : {}),
    decisionId,
    ...(extra.prediction ? { prediction: extra.prediction } : {}),
    ...(subject.sleepId ? { sleepId: subject.sleepId } : {}),
    kind,
  };
}

/**
 * LUL-109: true when the family has any device with an alert push token (`apnsToken`), a Live
 * Activity start token (`liveActivityStartToken`), or an active `liveActivityToken` for `babyId`.
 */
async function hasPushOrLiveActivityTarget(
  db: Db,
  familyId: string,
  babyId: string,
): Promise<boolean> {
  const [familyDevices, activeLiveActivities] = await Promise.all([
    db
      .select({ id: device.id })
      .from(device)
      .innerJoin(member, eq(member.id, device.memberId))
      .where(
        and(
          eq(member.familyId, familyId),
          or(isNotNull(device.apnsToken), isNotNull(device.liveActivityStartToken)),
        ),
      )
      .limit(1),
    db
      .select({ id: liveActivityToken.id })
      .from(liveActivityToken)
      .where(eq(liveActivityToken.babyId, babyId))
      .limit(1),
  ]);
  return familyDevices.length > 0 || activeLiveActivities.length > 0;
}

function describeFailures(results: ApnsResult[]): string {
  const reasons = results.flatMap((result) =>
    result.ok ? [] : [`${result.status} ${result.reason}`],
  );
  return `APNs: ${[...new Set(reasons)].join(", ")}`;
}
