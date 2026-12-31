/**
 * The context of a planner call (spec 5.4). Small on purpose: age first, the baby, the last
 * 24 hours in full, yesterday's summary and the current plan. The model pulls older data
 * with the read tools.
 */
import { and, asc, desc, eq, gt, gte, inArray, isNull, lte, or } from "drizzle-orm";

import { babyNotFound, findBabyById, findFamily } from "../account";
import type { Db } from "../db/client";
import {
  baby,
  event,
  family,
  profileFact,
  type DreamFeedPreference,
  type VolumeUnit,
} from "../db/schema";
import { isFeedPrepDecisionPayload } from "../nudges/feed-prep-decision";
import { openQuestion, questionJson, type QuestionRow } from "../questions";
import type { EventRow } from "../serialize";
import { pronounForms } from "../pronoun";
import { addDays, localDate, localParts, minutesBetween, toLocalIso } from "../time";
import type { TurnPurpose } from "../tools/registry";

import { ageReference, babyAge, type AgeReferenceRow, type BabyAge } from "./age";
import { liveDecision } from "./decision-card";
import { decisionPhrase, stirDetails } from "./guards";
import { decideNight, publicNight, storedNightState, type Night } from "./night";
import { newbornFeedPlan, newbornFeedsForModel, type NewbornFeedPlan } from "./newborn-feeds";
import { latestPlanRow } from "./plans";
import { readState, type PlannerStateRow } from "./state";
import { dailySummary, dayState, type DailySummary, type DayState } from "./summaries";
import type { DecisionRecord, PlanRow } from "./types";
import {
  BOTTLE_VOLUME_LOOKBACK_MS,
  countRecentBottles,
  estimateBottleVolumeMl,
  formatVolume,
  formatVolumeRange,
} from "./volume";

/** Events are loaded this far back: enough for yesterday's summary and its night before. */
const LOAD_HOURS = 66;

export interface PlanningContext {
  family: typeof family.$inferSelect;
  baby: typeof baby.$inferSelect;
  timeZone: string;
  volumeUnit: VolumeUnit;
  now: Date;
  /** Null until the birth date is known. */
  age: BabyAge | null;
  reference: { row: AgeReferenceRow; next4Weeks: AgeReferenceRow[] } | null;
  /** Events of the last days, deleted ones left out, oldest first. */
  events: EventRow[];
  /** Non-deleted milk feeds (`feed_bottle` / `feed_breast`) in `[now - 7d, now]`, oldest first (LUL-137). */
  recentMilkFeeds?: EventRow[];
  /** Highest event `rev` of this baby (including edits and deletions) when this context was read. */
  logRev: number;
  /**
   * The night as the log and the clock have it now, with no word of the model. With a plan in
   * force it is that plan's night brought up to date; without one (LUL-121: a first plan made
   * in the night) it is what the clock rule says of the logged sleeps.
   */
  night: Night | null;
  day: DayState;
  facts: Record<string, unknown>;
  activeStatuses: EventRow[];
  yesterday: DailySummary;
  today: DailySummary;
  plan: Awaited<ReturnType<typeof latestPlanRow>>;
  state: PlannerStateRow | undefined;
  question: QuestionRow | undefined;
}

export async function loadContext(
  db: Db,
  familyId: string,
  now: Date,
  babyId: string,
): Promise<PlanningContext> {
  const familyRow = await findFamily(db, familyId);
  const babyRow = await findBabyById(db, familyId, babyId);
  if (!babyRow) throw babyNotFound();
  const timeZone = familyRow.timeZone;
  const volumeUnit = familyRow.volumeUnit;
  const since = new Date(now.getTime() - LOAD_HOURS * 3_600_000);

  // Read max(rev) BEFORE reading events so `logRev` can never overclaim a concurrent write
  // that committed after the events query ran (at worst it errs on the safe side, never higher).
  const [latestRev] = await db
    .select({ rev: event.rev })
    .from(event)
    .where(eq(event.babyId, babyRow.id))
    .orderBy(desc(event.rev))
    .limit(1);
  const events = await db
    .select()
    .from(event)
    .where(
      and(
        eq(event.babyId, babyRow.id),
        isNull(event.deletedAt),
        lte(event.startAt, new Date(now.getTime() + 60_000)),
        or(gte(event.startAt, since), and(eq(event.type, "sleep"), isNull(event.endAt))),
      ),
    )
    .orderBy(asc(event.startAt));
  const sevenDaysAgo = new Date(now.getTime() - BOTTLE_VOLUME_LOOKBACK_MS);
  const recentMilkFeeds = await db
    .select()
    .from(event)
    .where(
      and(
        eq(event.babyId, babyRow.id),
        inArray(event.type, ["feed_bottle", "feed_breast"]),
        isNull(event.deletedAt),
        gte(event.startAt, sevenDaysAgo),
        lte(event.startAt, now),
      ),
    )
    .orderBy(asc(event.startAt));
  const activeStatuses = await db
    .select()
    .from(event)
    .where(
      and(
        eq(event.babyId, babyRow.id),
        eq(event.type, "status"),
        isNull(event.deletedAt),
        lte(event.startAt, now),
        or(isNull(event.endAt), gt(event.endAt, now)),
      ),
    )
    .orderBy(asc(event.startAt));
  const factRows = await db.select().from(profileFact).where(eq(profileFact.babyId, babyRow.id));

  const today = localDate(now, timeZone);
  const age = babyRow.birthDate ? babyAge(babyRow.birthDate, babyRow.dueDate, today) : null;
  const plan = await latestPlanRow(db, babyRow.id);
  const planRows = plan ? (plan.rows as PlanRow[]) : null;
  const effectiveNight = decideNight({
    before: storedNightState(plan?.night, plan?.nightRuledOut),
    sleeps: events.filter((row) => row.type === "sleep"),
    dayStarts: events.filter((row) => row.type === "day_start"),
    rowsBefore: planRows,
    rows: planRows,
    modelTies: new Map(),
    now,
    timeZone,
  }).night;

  return {
    family: familyRow,
    baby: babyRow,
    timeZone,
    volumeUnit,
    now,
    age,
    reference: age ? ageReference(age.referenceAgeDays) : null,
    events,
    recentMilkFeeds,
    logRev: latestRev?.rev ?? 0,
    night: effectiveNight,
    day: dayState(events, now, timeZone, effectiveNight),
    facts: Object.fromEntries(factRows.map((fact) => [fact.key, fact.value])),
    activeStatuses,
    yesterday: dailySummary(events, addDays(today, -1), timeZone, volumeUnit),
    today: dailySummary(events, today, timeZone, volumeUnit),
    plan,
    state: await readState(db, babyRow.id),
    question: await openQuestion(db, babyRow.id, now),
  };
}

/** The kinds of the statuses that are active now, for the app ("teething", "sick"). */
export function activeStatusKinds(context: PlanningContext): string[] {
  return [...new Set(context.activeStatuses.map((status) => String(status.payload.kind)))];
}

/**
 * The open decision card as the app may show it, or undefined once its deadline has passed,
 * or once the plan in force has moved the times of the row it is about (LUL-74).
 */
export function openDecision(context: PlanningContext): DecisionRecord | undefined {
  const decision = context.state?.decision as DecisionRecord | null | undefined;
  if (!decision) return undefined;
  return liveDecision(decision, {
    now: context.now,
    timeZone: context.timeZone,
    rows: context.plan?.rows as PlanRow[] | undefined,
  });
}

/** Excludes per-caregiver `feed_prep` reminder decisions from model context and `get_events`. */
export function isPlannerVisibleEvent(row: Pick<EventRow, "type" | "payload">): boolean {
  return !(row.type === "decision" && isFeedPrepDecisionPayload(row.payload));
}

export interface EventForModelOptions {
  /** On plan turns, omit UUIDs from non-sleep events (keep full sleep IDs and all IDs on chat turns). */
  omitNonSleepId?: boolean;
}

function eventForModel(
  row: EventRow,
  timeZone: string,
  volumeUnit: VolumeUnit = "ml",
  options: EventForModelOptions = {},
) {
  let payload: Record<string, unknown> = row.payload;
  if (row.type === "decision" && typeof row.payload.choice === "string") {
    payload = { decided: decisionPhrase(row.payload.choice) };
  } else if (row.type === "stir" && Array.isArray(row.payload.details)) {
    const details = stirDetails(row.payload);
    const { details: _raw, ...rest } = row.payload;
    payload = details.length > 0 ? { ...rest, details } : rest;
  } else if (row.type === "feed_bottle" && volumeUnit === "oz") {
    payload = {
      ...row.payload,
      ...(typeof row.payload.takenMl === "number"
        ? { taken: formatVolume(row.payload.takenMl, "oz") }
        : {}),
      ...(typeof row.payload.offeredMl === "number"
        ? { offered: formatVolume(row.payload.offeredMl, "oz") }
        : {}),
    };
  }
  // LUL-112: the server closed this sleep when a new one started. Its end is a guess, and the
  // model reads that in words of its own, not as the stored key.
  const endAtApproximate = row.type === "sleep" && row.endAt !== null && payload.endedBy === "auto";
  if (endAtApproximate) {
    const { endedBy: _mark, endedByAt: _at, ...rest } = payload;
    payload = rest;
  }
  const includeId = !(options.omitNonSleepId && row.type !== "sleep");
  return {
    ...(includeId ? { id: row.id } : {}),
    type: row.type,
    startAt: toLocalIso(row.startAt, timeZone),
    ...(row.endAt ? { endAt: toLocalIso(row.endAt, timeZone) } : {}),
    ...(endAtApproximate
      ? {
          endAtApproximate: true,
          endNote:
            "The wake-up was not logged. The server closed this sleep when the next one started; its end is a guess.",
        }
      : {}),
    ...(Object.keys(payload).length > 0 ? { payload } : {}),
    ...(row.source === "tap" ? {} : { source: row.source }),
  };
}

export interface RowsForModelOptions {
  /** On plan turns, omit `gradient.ladder` on non-open sleep rows while keeping full ladder on open/stirring sleeps. */
  compactNonOpenLadders?: boolean;
  /** Currently open sleep event id, if any. */
  openSleepId?: string | null;
  /** Start instant of the currently open sleep (fallback match before `sleepEventId` is linked). */
  openSleepStartAt?: Date | null;
  /** True when the night is open (bedtime row retains its full ladder). */
  openNight?: boolean;
}

/** Plan rows with local times, the way the model writes them. */
export function rowsForModel(
  rows: PlanRow[],
  timeZone: string,
  volumeUnit: VolumeUnit = "ml",
  options: RowsForModelOptions = {},
) {
  const local = (iso: string | undefined) =>
    iso ? toLocalIso(new Date(iso), timeZone) : undefined;
  const openSleepId = options.openSleepId ?? null;
  // If an open sleep exists but has not been linked onto a row yet, also preserve the nearest sleep row's ladder.
  let fallbackOpenRowId: string | null = null;
  if (
    options.compactNonOpenLadders &&
    openSleepId &&
    options.openSleepStartAt &&
    !rows.some((r) => r.sleepEventId === openSleepId)
  ) {
    const startMs = options.openSleepStartAt.getTime();
    const nearest = rows
      .filter((r) => (r.kind === "nap" || r.kind === "bedtime") && !r.sleepEventId)
      .sort(
        (a, b) =>
          Math.abs(Date.parse(a.gradient?.idealDown ?? a.likely) - startMs) -
          Math.abs(Date.parse(b.gradient?.idealDown ?? b.likely) - startMs),
      )[0];
    if (
      nearest &&
      Math.abs(Date.parse(nearest.gradient?.idealDown ?? nearest.likely) - startMs) <= 90 * 60_000
    ) {
      fallbackOpenRowId = nearest.id;
    }
  }
  const keepLadder = (row: PlanRow): boolean => {
    if (!options.compactNonOpenLadders) return true;
    if (openSleepId !== null && row.sleepEventId === openSleepId) return true;
    if (fallbackOpenRowId !== null && row.id === fallbackOpenRowId) return true;
    if (options.openNight && row.kind === "bedtime") return true;
    return false;
  };
  return rows.map((row) => ({
    ...row,
    earliest: local(row.earliest),
    likely: local(row.likely),
    latest: local(row.latest),
    ...(row.hardLimit ? { hardLimit: local(row.hardLimit) } : {}),
    ...(row.dueAt ? { dueAt: local(row.dueAt) } : {}),
    ...(volumeUnit === "oz" && row.volumeMl
      ? { volume: formatVolumeRange(row.volumeMl.min, row.volumeMl.max, "oz") }
      : {}),
    ...(row.gradient
      ? {
          gradient: (() => {
            const { ladder, ...restGradient } = row.gradient!;
            return {
              ...restGradient,
              ...Object.fromEntries(
                (
                  [
                    "cueFrom",
                    "idealDown",
                    "mustDownBy",
                    "canWakeFrom",
                    "shouldWakeBy",
                    "mustWakeBy",
                  ] as const
                )
                  .filter((key) => row.gradient![key] !== undefined)
                  .map((key) => [key, local(row.gradient![key])]),
              ),
              ...(row.gradient!.stirPoints
                ? { stirPoints: row.gradient!.stirPoints.map((point) => local(point)) }
                : {}),
              ...(keepLadder(row) && ladder !== undefined ? { ladder } : {}),
            };
          })(),
        }
      : {}),
  }));
}

function nightForModel(night: Night | null, timeZone: string) {
  if (!night) return null;
  return {
    open: night.endedAt === undefined,
    sleepEventId: night.sleepEventId,
    startedAt: toLocalIso(new Date(night.startedAt), timeZone),
    ...(night.endedAt ? { endedAt: toLocalIso(new Date(night.endedAt), timeZone) } : {}),
  };
}

/** The latest stir during `openSleep` that has not been closed by a later `settled` event. */
function unsettledStirFor(events: EventRow[], openSleep: EventRow, now: Date): EventRow | undefined {
  const belongsToSleep = (row: EventRow) =>
    row.deletedAt === null &&
    row.startAt.getTime() >= openSleep.startAt.getTime() &&
    row.startAt.getTime() <= now.getTime() &&
    (typeof row.payload.sleepId !== "string" || row.payload.sleepId === openSleep.id);
  const lastStir = events
    .filter((row) => row.type === "stir" && belongsToSleep(row))
    .at(-1);
  if (!lastStir) return undefined;
  const closedBySettled = events.some(
    (row) =>
      row.type === "settled" &&
      belongsToSleep(row) &&
      row.startAt.getTime() >= lastStir.startAt.getTime(),
  );
  return closedBySettled ? undefined : lastStir;
}

/** Plain-English guidance sent to the model for `baby.dreamFeed`. Unset (`null`) behaves like `"off"`. */
export function dreamFeedContextLine(preference: DreamFeedPreference | null): string {
  if (preference === "open") {
    return "Parent is open to a dream feed if it helps (optional, not required); explain why in the row's why.";
  }
  return "Do not include a dream_feed row; regular night feeds are still allowed if the baby wakes.";
}

/**
 * Merges 7-day milk feed history from `context.recentMilkFeeds` (falling back to `context.events`
 * for unit tests without `recentMilkFeeds`) with any live events written/deleted during a turn.
 */
export function mergeRecentMilkFeeds(
  context: Pick<PlanningContext, "events" | "recentMilkFeeds">,
  liveEvents?: readonly EventRow[],
): EventRow[] {
  const base = context.recentMilkFeeds ?? context.events;
  if (!liveEvents || liveEvents === context.events) {
    return base.filter(
      (ev) => ev.deletedAt === null && (ev.type === "feed_bottle" || ev.type === "feed_breast"),
    );
  }
  const byId = new Map<string, EventRow>();
  for (const ev of base) {
    if (ev.type === "feed_bottle" || ev.type === "feed_breast") byId.set(ev.id, ev);
  }
  for (const ev of liveEvents) {
    if (ev.type === "feed_bottle" || ev.type === "feed_breast" || byId.has(ev.id)) {
      byId.set(ev.id, ev);
    }
  }
  return [...byId.values()]
    .filter((ev) => ev.deletedAt === null && (ev.type === "feed_bottle" || ev.type === "feed_breast"))
    .sort((a, b) => a.startAt.getTime() - b.startAt.getTime());
}

/**
 * What the model reads about this baby and this moment, as one JSON document. Age comes
 * first on purpose: the prompt tells the model to plan for the baby of today.
 */
/** LUL-114: what a newborn's feeds are planned from, or null from 57 days. */
export function newbornFeedPlanOf(
  context: PlanningContext,
  events: EventRow[],
  now: Date,
): NewbornFeedPlan | null {
  return newbornFeedPlan({
    referenceAgeDays: context.age?.referenceAgeDays,
    reference: context.reference?.row,
    feedingTypes: context.baby.feedingTypes,
    events,
    recentMilkFeeds: mergeRecentMilkFeeds(context, events),
    now,
    planMadeAt: context.plan?.createdAt ?? null,
    babyName: context.baby.name,
    timeZone: context.timeZone,
    volumeUnit: context.volumeUnit ?? context.family?.volumeUnit ?? "ml",
  });
}

export interface ContextForModelOptions {
  /** Turn purpose: `"plan"` compacts non-sleep event IDs and non-open sleep ladders; `"chat"` keeps full IDs and ladders. */
  purpose?: TurnPurpose;
}

export function contextForModel(
  context: PlanningContext,
  options: ContextForModelOptions = {},
): Record<string, unknown> {
  const { timeZone, now, day } = context;
  const isPlanTurn = options.purpose === "plan";
  const volumeUnit = context.volumeUnit ?? context.family?.volumeUnit ?? "ml";
  const local = localParts(now, timeZone);
  const dayAgo = now.getTime() - 24 * 3_600_000;
  const newborn = newbornFeedPlanOf(context, context.events, now);
  const recentMilk = mergeRecentMilkFeeds(context);
  const recentBottleCount = countRecentBottles(recentMilk, now);
  const estimatedBottleVolume = estimateBottleVolumeMl(recentMilk, now, volumeUnit);
  const recent = context.events.filter(
    (row) => row.startAt.getTime() >= dayAgo || row.endAt === null || row.endAt.getTime() >= dayAgo,
  );
  const decision = openDecision(context);
  const question = context.question ? questionJson(context.question, now) : undefined;
  const openStir = day.openSleep ? unsettledStirFor(context.events, day.openSleep, now) : undefined;
  const effectiveNight = context.plan ? publicNight(context.plan.night) : context.night;
  const openNight = effectiveNight !== null && effectiveNight.endedAt === undefined;

  return {
    now: toLocalIso(now, timeZone),
    weekday: local.weekday,
    timeZone,
    baby: {
      name: context.baby.name,
      // Not chosen yet reads as "they", as in the system prompt.
      pronoun: pronounForms(context.baby.pronoun).subject,
      birthDate: context.baby.birthDate,
      ...(context.baby.dueDate ? { dueDate: context.baby.dueDate } : {}),
      ...(context.age
        ? {
            ageDays: context.age.ageDays,
            ageWeeks: context.age.ageWeeks,
            ...(context.age.correctedAgeDays === undefined
              ? {}
              : {
                  correctedAgeDays: context.age.correctedAgeDays,
                  correctedAgeWeeks: Math.floor(context.age.correctedAgeDays / 7),
                  note: "Born more than 3 weeks early: plan by the corrected age.",
                }),
          }
        : {}),
      feedingTypes: context.baby.feedingTypes,
      dreamFeed: context.baby.dreamFeed,
      dreamFeedNote: dreamFeedContextLine(context.baby.dreamFeed),
    },
    ageReference: context.reference
      ? { today: context.reference.row, startsInTheNext4Weeks: context.reference.next4Weeks }
      : null,
    // LUL-114: only for a baby of up to 8 weeks. Older babies' context is as it was.
    ...(newborn ? { newbornFeeds: newbornFeedsForModel(newborn) } : {}),
    volumeUnit,
    bottleHistoryLast7d: {
      count: recentBottleCount,
      ...(estimatedBottleVolume
        ? {
            estimatedVolumeMl: estimatedBottleVolume,
            ...(volumeUnit === "oz"
              ? {
                  estimatedVolume: formatVolumeRange(
                    estimatedBottleVolume.min,
                    estimatedBottleVolume.max,
                    "oz",
                  ),
                }
              : {}),
          }
        : {}),
    },
    profile: {
      facts: context.facts,
      activeStatuses: context.activeStatuses.map((status) => ({
        ...(isPlanTurn ? {} : { eventId: status.id }),
        kind: status.payload.kind,
        since: toLocalIso(status.startAt, timeZone),
        ...(status.payload.details ? { details: status.payload.details } : {}),
      })),
    },
    state: day.openSleep
      ? {
          asleep: true,
          sleepEventId: day.openSleep.id,
          since: toLocalIso(day.openSleep.startAt, timeZone),
          asleepMin: minutesBetween(day.openSleep.startAt, now),
          ...(openStir
            ? {
                openStir: {
                  at: toLocalIso(openStir.startAt, timeZone),
                  minutesAgo: minutesBetween(openStir.startAt, now),
                },
              }
            : {}),
        }
      : {
          asleep: false,
          ...(day.lastWakeAt
            ? {
                awakeSince: toLocalIso(day.lastWakeAt, timeZone),
                awakeMin: minutesBetween(day.lastWakeAt, now),
              }
            : {}),
        },
    // What the app shows as the night: see "The night" in the prompt. Before the first plan
    // (LUL-121) there is no plan to say it, so it is the night by the clock rule.
    night: nightForModel(effectiveNight, timeZone),
    today: {
      ...(day.dayStart ? { morningWake: toLocalIso(day.dayStart, timeZone) } : {}),
      napsSoFar: day.napsToday.length,
      summarySoFar: context.today,
    },
    yesterday: context.yesterday,
    eventsLast24h: recent
      .filter(isPlannerVisibleEvent)
      .map((row) => eventForModel(row, timeZone, volumeUnit, { omitNonSleepId: isPlanTurn })),
    currentPlan: context.plan
      ? {
          status: context.plan.status,
          madeAt: toLocalIso(context.plan.createdAt, timeZone),
          rows: rowsForModel(context.plan.rows as PlanRow[], timeZone, volumeUnit, {
            compactNonOpenLadders: isPlanTurn,
            openSleepId: day.openSleep?.id ?? null,
            openSleepStartAt: day.openSleep?.startAt ?? null,
            openNight,
          }),
        }
      : null,
    ...(decision ? { openDecision: { id: decision.id, text: decision.text } } : {}),
    ...(question ? { openQuestion: question } : {}),
  };
}

export { eventForModel };
