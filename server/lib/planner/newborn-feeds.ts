/**
 * LUL-114: a baby of up to 8 weeks is fed day and night, and the plan says so from the first
 * plan on, before any feed is logged.
 *
 *   Age (corrected)   Feed spacing          Longest gap by day   Longest gap at night
 *   0-14 days         2 h to 3 h            3 h                  3 h
 *   15-28 days        2 h to 3 h            3 h                  3 h 30
 *   29-56 days        2 h 30 to 3 h 30      3 h 30               4 h
 *   57 days and up    as before: the model plans feeds once a feed is logged
 *
 * By day, breast milk (nursing or pumped) or mixed feeding plans at the lower end of the spacing
 * and formula only at the upper end. At night every baby is planned at the upper end: a sleeping
 * newborn is not woken
 * more often than the guidance needs, and the longest gap stays the cap. From three logged
 * feeds in the last 24 h the spacing is the baby's own median interval, held inside the band by
 * day and between the band's lower end and the night's longest gap at night. No gap is planned
 * longer than the band's longest gap.
 *
 * The model plans feeds only once a feed is logged (prompt.ts, "# Feeds"), and it may leave
 * feeds out. A newborn's context tells it the spacing and the rule (`newbornFeedsForModel`),
 * and the rest is plain code, run on the rows of a plan the model has made:
 *
 * - `carryNewbornFeeds` and `fillNewbornFeeds`: whatever is missing is planned by the server.
 *   This is the guarantee. A feed the model planned is never removed, and it is moved only
 *   when it is a little past the longest gap (see `fillNewbornFeeds`).
 * - `newbornFeedGaps`: the gaps of the model's plan that were too long, for the log
 *   (guards.ts, `newbornFeedGapProblems`). The model is not asked again and the plan is not
 *   flagged: no model call is added.
 *
 * The age is the one the reference ranges are read for: the corrected age for a baby born more
 * than 3 weeks early (age.ts), the age from birth otherwise.
 */
import type { FeedingType, VolumeUnit } from "../db/schema";
import { pronounForms, type Pronoun } from "../pronoun";
import type { EventRow } from "../serialize";
import { localParts } from "../time";
import { MAX_PLAN_ROWS, type FeedMethod } from "../tools/schemas";

import type { AgeReferenceRow } from "./age";
import type { PlanRow } from "./types";
import { BOTTLE_VOLUME_LOOKBACK_MS, estimateBottleVolumeMl } from "./volume";

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;

export interface NewbornFeedBand {
  fromDays: number;
  toDays: number;
  /** Minutes from the start of one feed to the start of the next: lower and upper end. */
  spacingMin: [number, number];
  /** The longest gap between two feeds, in minutes, by day and at night. */
  maxGapDayMin: number;
  maxGapNightMin: number;
}

export const NEWBORN_FEED_BANDS: NewbornFeedBand[] = [
  { fromDays: 0, toDays: 14, spacingMin: [120, 180], maxGapDayMin: 180, maxGapNightMin: 180 },
  { fromDays: 15, toDays: 28, spacingMin: [120, 180], maxGapDayMin: 180, maxGapNightMin: 210 },
  { fromDays: 29, toDays: 56, spacingMin: [150, 210], maxGapDayMin: 210, maxGapNightMin: 240 },
];
/** The last day of age (8 weeks) on which the plan always has feeds. */
export const NEWBORN_FEEDS_LAST_DAY = NEWBORN_FEED_BANDS.at(-1)!.toDays;

/** How far ahead the server plans the feeds. */
const HORIZON_MS = 24 * HOUR;
/** A server-made feed's window: this much before and after its likely time ("about 1:30"). */
const WINDOW_MS = 30 * MINUTE;
/** A feed that came due this long ago with no feed logged is no longer shown (LUL-64). */
const REMINDER_MS = HOUR;
/** A feed row this far in the past is not carried: it is out of the plan's range (guards.ts). */
const CARRY_BACK_MS = 3 * HOUR;
/** Feeds logged closer together than this are one feed (both sides, a top-up). */
const SAME_FEED_MS = 30 * MINUTE;
/** From this many logged feeds in 24 h the spacing follows the baby. */
const HANDOVER_FEEDS = 3;
/** A feed the model plans within this of now is the feed for a baby who is due. */
const SOON_MS = 15 * MINUTE;
/** A logged feed up to this long before a past feed row's window is that feed (plans.ts). */
const ANSWERED_SLACK_MS = 60 * MINUTE;
/** Two times this close are the same planned feed. */
const SAME_SLOT_MS = MINUTE;

export const NEWBORN_FEED_WHY = "Newborns feed often, day and night. The time is a guide.";
/** How the reason of a feed for a baby with no feed logged for too long begins (`overdueFeedWhy`). */
const OVERDUE_FEED_WHY_START = "No feed logged since ";

/** The band of an age, or null from 57 days (and when the age is not known). */
export function newbornFeedBand(referenceAgeDays: number | null | undefined): NewbornFeedBand | null {
  if (typeof referenceAgeDays !== "number") return null;
  const days = Math.max(0, Math.floor(referenceAgeDays));
  return NEWBORN_FEED_BANDS.find((band) => days >= band.fromDays && days <= band.toDays) ?? null;
}

/** What the server plans a newborn's feeds from. */
export interface NewbornFeedPlan {
  band: NewbornFeedBand;
  now: Date;
  /** Start to start by day, in ms. */
  spacingMs: number;
  /** Start to start for a feed in the night, in ms: never shorter than by day. */
  nightSpacingMs: number;
  /** Where the spacing is from: the feeding type, or the baby's own logged feeds. */
  basis: "feeding_type" | "logged_feeds";
  /** The start of the last logged milk feed of the last 24 h, or null when none is logged. */
  lastFedAt: Date | null;
  /** The reference row of the baby's age: the shortest nap and the length of the night. */
  reference: Pick<AgeReferenceRow, "napLengthMin" | "nightSleepHours">;
  /**
   * A plan is in force and no milk feed was logged since it was made: the feeds the server
   * planned in it keep their times (`fillNewbornFeeds`).
   */
  keepTimes: boolean;
  /** The baby's name, or null when none is given, and the family's time zone: for a reason a parent reads. */
  babyName: string | null;
  timeZone: string;
  /** Baby's feeding types (LUL-137: drives method and volume on server-synthesized rows). */
  feedingTypes: readonly FeedingType[];
  /** Family's volume display unit for rounding synthesized bottle volumes (LUL-137). */
  volumeUnit: VolumeUnit;
  /** Estimated bottle volume range from >= 3 bottles in the last 7 days, or undefined (LUL-137). */
  bottleVolumeMl?: { min: number; max: number };
  /** Non-deleted milk feeds logged in `[now - 7d, now]` for mixed-baby pattern inference (LUL-137). */
  recentMilkFeeds: readonly EventRow[];
}

const isMilkFeed = (ev: EventRow) =>
  ev.deletedAt === null && (ev.type === "feed_bottle" || ev.type === "feed_breast");

/** The starts of the milk feeds logged in the 24 h before `now`, oldest first. */
function loggedFeedStarts(events: EventRow[], now: Date): number[] {
  const nowMs = now.getTime();
  return events
    .filter(isMilkFeed)
    .map((ev) => ev.startAt.getTime())
    .filter((at) => at <= nowMs && at >= nowMs - HORIZON_MS)
    .sort((a, b) => a - b);
}

/**
 * The baby's own interval: the median of the gaps between the feeds logged in the last 24 h.
 * Null with fewer than three feeds. Starts within 30 min of each other count as one feed.
 */
export function medianFeedIntervalMs(events: EventRow[], now: Date): number | null {
  const feeds: number[] = [];
  for (const at of loggedFeedStarts(events, now)) {
    if (feeds.length === 0 || at - feeds.at(-1)! >= SAME_FEED_MS) feeds.push(at);
  }
  if (feeds.length < HANDOVER_FEEDS) return null;
  const gaps = feeds.slice(1).map((at, i) => at - feeds[i]!).sort((a, b) => a - b);
  const mid = Math.floor(gaps.length / 2);
  return gaps.length % 2 === 1 ? gaps[mid]! : (gaps[mid - 1]! + gaps[mid]!) / 2;
}

/**
 * What a newborn's feeds are planned from, or null for a baby of 57 days and older.
 * Formula only: the upper end of the band's spacing. Breast milk (breast or pumped), mixed, or
 * not said: the lower end.
 */
export function newbornFeedPlan(input: {
  referenceAgeDays: number | null | undefined;
  reference: Pick<AgeReferenceRow, "napLengthMin" | "nightSleepHours"> | null | undefined;
  feedingTypes: readonly FeedingType[];
  events: EventRow[];
  /** Non-deleted milk feeds from `[now - 7d, now]`; defaults to `input.events`. */
  recentMilkFeeds?: readonly EventRow[];
  now: Date;
  /** When the plan in force was made. Null or left out: no plan is in force. */
  planMadeAt?: Date | null;
  babyName?: string | null;
  timeZone?: string;
  volumeUnit?: VolumeUnit;
}): NewbornFeedPlan | null {
  const band = newbornFeedBand(input.referenceAgeDays);
  if (!band || !input.reference) return null;
  const [low, high] = band.spacingMin;
  const hasBreastMilk =
    input.feedingTypes.includes("breast") || input.feedingTypes.includes("pumped");
  const formulaOnly = input.feedingTypes.includes("formula") && !hasBreastMilk;
  const own = medianFeedIntervalMs(input.events, input.now);
  const spacingMin =
    own === null
      ? formulaOnly
        ? high
        : low
      : Math.min(Math.max(Math.round(own / MINUTE), low), high);
  // The night: the upper end for every feeding type; the baby's own rhythm up to the night's
  // longest gap.
  const nightSpacingMin =
    own === null ? high : Math.min(Math.max(Math.round(own / MINUTE), low), band.maxGapNightMin);
  const last = loggedFeedStarts(input.events, input.now).at(-1);
  const madeMs = input.planMadeAt ? input.planMadeAt.getTime() : null;
  // A feed that started after the plan was made, or was entered after it (a late entry).
  const loggedAfter = (ev: EventRow, at: number) => {
    const entered = (ev as { createdAt?: unknown }).createdAt;
    return ev.startAt.getTime() > at || (entered instanceof Date && entered.getTime() > at);
  };
  const volumeUnit = input.volumeUnit ?? "ml";
  const nowMs = input.now.getTime();
  const since7d = nowMs - BOTTLE_VOLUME_LOOKBACK_MS;
  const recentMilkFeeds = (input.recentMilkFeeds ?? input.events).filter(
    (ev) => isMilkFeed(ev) && ev.startAt.getTime() >= since7d && ev.startAt.getTime() <= nowMs,
  );
  const bottleVolumeMl = estimateBottleVolumeMl(recentMilkFeeds, input.now, volumeUnit);
  return {
    band,
    now: input.now,
    spacingMs: spacingMin * MINUTE,
    nightSpacingMs: Math.max(nightSpacingMin, spacingMin) * MINUTE,
    basis: own === null ? "feeding_type" : "logged_feeds",
    lastFedAt: last === undefined ? null : new Date(last),
    reference: input.reference,
    keepTimes: madeMs !== null && !input.events.some((ev) => isMilkFeed(ev) && loggedAfter(ev, madeMs)),
    babyName: input.babyName?.trim() || null,
    timeZone: input.timeZone ?? "UTC",
    feedingTypes: [...input.feedingTypes],
    volumeUnit,
    ...(bottleVolumeMl ? { bottleVolumeMl } : {}),
    recentMilkFeeds,
  };
}

/**
 * What the model is told about a newborn's feeds. It stands in the context of a baby of up to
 * 8 weeks only (`newbornFeeds.rule`), like `dreamFeedNote`: the system prompt is the same for
 * every baby and stays as it is, so an older baby's request does not change by a byte.
 */
export const NEWBORN_FEEDS_RULE =
  'A baby of up to 8 weeks: always plan milk feeds (kind "feed"), from the first plan and ' +
  "with no feed logged yet. This comes before the rule that feed predictions are optional " +
  "without feed history. Plan one every spacingMin minutes by day and every nightSpacingMin " +
  "minutes in the night, from the last logged feed until tomorrow morning. When no feed has " +
  "been logged since the plan in force was made, keep its feed times: do not plan them again " +
  "from now. Only with no plan in force and no logged feed, plan from now. Never leave more " +
  "than maxGapDayMin minutes between two feeds by day, or maxGapNightMin at night. These night " +
  'feeds are regular feeds: baby.dreamFeed "off" does not remove them. Feeding comes before ' +
  "sleep: where a nap or the night would push a feed past the longest gap, move the nap or " +
  "plan the feed during it. For this baby a feed may be planned inside a planned nap (wake to " +
  "feed): this overrides the general rule that a feed is never inside a planned nap. The " +
  "times are a guide: the baby is fed on hunger cues. The server adds any feed that is missing.";

/** For the model's context: the spacing and the longest gaps of this baby, in minutes. */
export function newbornFeedsForModel(plan: NewbornFeedPlan): Record<string, unknown> {
  return {
    spacingMin: Math.round(plan.spacingMs / MINUTE),
    nightSpacingMin: Math.round(plan.nightSpacingMs / MINUTE),
    spacingFrom:
      plan.basis === "logged_feeds" ? "the feeds logged in the last 24 h" : "age and feeding type",
    maxGapDayMin: plan.band.maxGapDayMin,
    maxGapNightMin: plan.band.maxGapNightMin,
    rule: NEWBORN_FEEDS_RULE,
  };
}

/**
 * "Feed whenever he shows hunger cues; these times are a guide.": said once, on the status
 * line of a newborn's first plan. A pronoun that is not chosen reads as "they".
 */
export function hungerCueLine(pronoun: Pronoun | null | undefined): string {
  const p = pronounForms(pronoun);
  return `Feed whenever ${p.subject} ${p.verb("show")} hunger cues; these times are a guide.`;
}

/** The first plan's status line: the model's line and the hunger-cue line, in 160 characters. */
export function withHungerCueLine(line: string | undefined, pronoun: Pronoun | null | undefined): string {
  const cue = hungerCueLine(pronoun);
  if (!line || line.includes(cue)) return cue;
  const both = `${line} ${cue}`;
  return both.length <= 160 ? both : cue;
}

const isFeed = (row: PlanRow) => row.kind === "feed";
/** The feed for a baby with no feed logged for too long (`overdueFeedWhy`). */
const isOverdueFeed = (row: PlanRow) => isFeed(row) && row.why?.startsWith(OVERDUE_FEED_WHY_START) === true;
/** A feed the server planned, by its reason. */
const isServerFeed = (row: PlanRow) => isFeed(row) && (row.why === NEWBORN_FEED_WHY || isOverdueFeed(row));
const isAnyFeed = (row: PlanRow) => row.kind === "feed" || row.kind === "dream_feed";
/** When a feed row is (or was first) due. */
const dueMs = (row: PlanRow) => Date.parse(row.dueAt ?? row.likely);
/** A plan's rows are kept in the order of their likely times (handlers.ts). */
const byLikely = (rows: PlanRow[]) =>
  rows.sort((a, b) => Date.parse(a.likely) - Date.parse(b.likely));

/** The night of a plan: from bedtime to the morning. Null without a bedtime row. */
function nightOf(rows: PlanRow[], plan: NewbornFeedPlan): { from: number; to: number } | null {
  const bedtime = rows.find((row) => row.kind === "bedtime");
  if (!bedtime) return null;
  const from = Date.parse(bedtime.likely);
  const morning = bedtime.gradient?.canWakeFrom ?? bedtime.gradient?.shouldWakeBy;
  const to = morning ? Date.parse(morning) : from + plan.reference.nightSleepHours[0] * HOUR;
  return Number.isFinite(from) && Number.isFinite(to) && to > from ? { from, to } : null;
}

/** The longest gap allowed before a feed at `at`: the night's when that feed is in the night. */
function maxGapBefore(at: number, night: { from: number; to: number } | null, band: NewbornFeedBand): number {
  const inNight = night !== null && at > night.from && at <= night.to;
  return (inNight ? band.maxGapNightMin : band.maxGapDayMin) * MINUTE;
}

/**
 * The feeds a plan has, as times: a feed that is due counts from when it came due. A feed
 * that came due more than an hour ago and is not marked due is over.
 */
function plannedFeedTimes(rows: PlanRow[], nowMs: number): number[] {
  return rows
    .filter(isAnyFeed)
    .filter((row) => row.dueNow === true || Date.parse(row.likely) >= nowMs - REMINDER_MS)
    .map((row) => (row.dueNow ? Math.min(dueMs(row), nowMs) : Date.parse(row.likely)))
    .filter((at) => Number.isFinite(at))
    .sort((a, b) => a - b);
}

/** A stretch of a plan with no feed that is longer than the band allows. */
export interface NewbornFeedGap {
  from: Date;
  to: Date;
  /** True when `to` is the end of what the plan covers and not a feed. */
  toEnd: boolean;
  night: boolean;
  gapMin: number;
  maxMin: number;
}

/**
 * The gaps of a plan that are longer than the band's longest gap, from the last logged feed
 * of the last 24 h, however long ago it was (from now when none is logged), to the morning
 * the plan ends with. What comes after that morning is not the model's to plan: the server
 * fills it. A baby last fed longer ago than the longest gap always has one: no plan can make
 * that good, and it is said, not left out.
 */
export function newbornFeedGaps(rows: PlanRow[], plan: NewbornFeedPlan): NewbornFeedGap[] {
  const nowMs = plan.now.getTime();
  const night = nightOf(rows, plan);
  const sleeps = rows.filter((row) => row.kind === "nap" || row.kind === "bedtime");
  if (sleeps.length === 0 && !rows.some(isAnyFeed)) return [];
  const until = night
    ? night.to
    : Math.max(nowMs, ...sleeps.map((row) => Date.parse(row.likely)).filter(Number.isFinite));
  let last = plan.lastFedAt?.getTime() ?? nowMs;
  const gaps: NewbornFeedGap[] = [];
  const check = (to: number, toEnd: boolean) => {
    const max = maxGapBefore(to, night, plan.band);
    if (to - last <= max) return;
    gaps.push({
      from: new Date(last),
      to: new Date(to),
      toEnd,
      night: night !== null && to > night.from && to <= night.to,
      gapMin: Math.round((to - last) / MINUTE),
      maxMin: Math.round(max / MINUTE),
    });
  };
  for (const at of plannedFeedTimes(rows, nowMs)) {
    if (at <= last) continue;
    if (at > until) break;
    check(at, false);
    last = at;
  }
  if (until > last) check(until, true);
  return gaps;
}

/**
 * The model sent a plan without any feed and no feed is logged: the feeds of the plan before
 * are kept, so the first feed does not slide later with every re-plan. With a logged feed
 * nothing is carried: `fillNewbornFeeds` plans the feeds from it, at the same times each time.
 *
 * Returns `rows` itself when nothing is carried.
 */
export function carryNewbornFeeds(
  rows: PlanRow[],
  previous: PlanRow[] | null,
  plan: Pick<NewbornFeedPlan, "now" | "lastFedAt">,
): PlanRow[] {
  if (!previous || plan.lastFedAt !== null || rows.some(isFeed)) return rows;
  const nowMs = plan.now.getTime();
  const taken = new Set(rows.map((row) => row.id));
  const kept = previous.filter(
    (row) =>
      isFeed(row) &&
      !taken.has(row.id) &&
      Number.isFinite(Date.parse(row.likely)) &&
      (row.dueNow === true || Date.parse(row.likely) >= nowMs - CARRY_BACK_MS),
  );
  if (kept.length === 0) return rows;
  // A plan has at most 24 rows. The model's rows all stay; of the carried feeds the farthest
  // go first, the server's own before a feed the model once planned.
  byLikely(kept);
  while (kept.length > 0 && rows.length + kept.length > MAX_PLAN_ROWS) {
    const server = kept.findLastIndex(isServerFeed);
    kept.splice(server >= 0 ? server : kept.length - 1, 1);
  }
  return kept.length === 0 ? rows : byLikely([...rows, ...kept]);
}

interface Span {
  start: number;
  end: number;
}

/** When the planned naps are, read as the bounds check reads them (guards.ts, `napSpans`). */
function napSpans(rows: PlanRow[], plan: NewbornFeedPlan): Span[] {
  const nowMs = plan.now.getTime();
  return rows
    .filter((row) => row.kind === "nap")
    .map((nap): Span => {
      const rawStart = Date.parse(nap.gradient?.idealDown ?? nap.likely);
      const start = nap.sleepEventId ? rawStart : Math.max(nowMs, rawStart);
      const g = nap.gradient;
      const endIso = g?.canWakeFrom ?? g?.shouldWakeBy ?? g?.mustWakeBy;
      const end = endIso ? Date.parse(endIso) : rawStart + plan.reference.napLengthMin[0] * MINUTE;
      return { start, end };
    })
    .filter((span) => Number.isFinite(span.start) && Number.isFinite(span.end) && span.end > span.start);
}

const clamp = (value: number, low: number, high: number) => Math.min(Math.max(value, low), high);

/** Local minute-of-day (0..1439) for an instant in `timeZone`. */
function localMinuteOfDay(ms: number, timeZone: string): number {
  const parts = localParts(new Date(ms), timeZone);
  return parts.hour * 60 + parts.minute;
}

/**
 * Determines the `method` (`"breast"` | `"bottle"` | undefined) for a server-synthesized newborn
 * feed at `at` (LUL-137):
 * - Nursing-only (`breast` without `pumped` or `formula`): `"breast"` (always time-only).
 * - Bottle-only (`pumped` / `formula` without `breast`): `"bottle"`.
 * - Mixed (`breast` plus `pumped` / `formula`): infers from logged milk feeds in the same
 *   day/night bucket, falling back to unanimous history when the target bucket has no logs.
 */
function methodForNewbornFeed(
  plan: NewbornFeedPlan,
  at: number,
  night: { from: number; to: number } | null,
): FeedMethod | undefined {
  const hasBreast = plan.feedingTypes.includes("breast");
  const hasBottle = plan.feedingTypes.includes("pumped") || plan.feedingTypes.includes("formula");
  if (hasBreast && !hasBottle) return "breast";
  if (hasBottle && !hasBreast) return "bottle";
  if (!hasBreast || !hasBottle || plan.recentMilkFeeds.length === 0) return undefined;

  const targetInNight =
    night !== null
      ? at > night.from && at <= night.to
      : (() => {
          const hour = localParts(new Date(at), plan.timeZone).hour;
          return hour >= 20 || hour < 6;
        })();

  const evInNight = (ev: EventRow): boolean => {
    if (night !== null) {
      const fromMin = localMinuteOfDay(night.from, plan.timeZone);
      const toMin = localMinuteOfDay(night.to, plan.timeZone);
      const evMin = localMinuteOfDay(ev.startAt.getTime(), plan.timeZone);
      return fromMin > toMin ? evMin >= fromMin || evMin <= toMin : evMin >= fromMin && evMin <= toMin;
    }
    const hour = localParts(ev.startAt, plan.timeZone).hour;
    return hour >= 20 || hour < 6;
  };

  let bucketBreast = 0;
  let bucketBottle = 0;
  let totalBreast = 0;
  let totalBottle = 0;
  for (const ev of plan.recentMilkFeeds) {
    const isBottle = ev.type === "feed_bottle";
    if (isBottle) totalBottle += 1;
    else totalBreast += 1;
    if (evInNight(ev) === targetInNight) {
      if (isBottle) bucketBottle += 1;
      else bucketBreast += 1;
    }
  }
  if (bucketBreast > bucketBottle) return "breast";
  if (bucketBottle > bucketBreast) return "bottle";
  if (bucketBreast === 0 && bucketBottle === 0) {
    if (totalBreast > 0 && totalBottle === 0) return "breast";
    if (totalBottle > 0 && totalBreast === 0) return "bottle";
  }
  return undefined;
}

/**
 * Plans the feeds a newborn's plan is missing for the 24 h from now: one every `spacingMs`
 * by day and every `nightSpacingMs` in the night, from the last logged feed (from now when none
 * is logged), wherever the plan has a gap longer
 * than the band's longest gap. The rows already in the plan stay as they are, with one
 * exception: a feed of the model that is past the longest gap, but so little that no feed
 * fits before it at the band's shortest spacing, is planned earlier, at the longest gap.
 *
 * - A feed is planned at the end of a planned nap, or at its start, in place of inside it, as
 *   long as that keeps the band's gaps. If it does not, the feed wins: it is planned inside
 *   the nap (wake to feed). The night never moves a feed.
 * - A feed that came due in the last hour with none logged is planned at its time, so it is
 *   shown as due (`syncOverdueFeeds`); one that came due before that is over.
 * - A row of `previous` (the plan before) at the same time is kept as it is, with its id.
 * - A baby last fed longer ago than the longest gap, with no feed shown as due any more, has
 *   a feed now, shown as due once (`overdueFeedWhy`): the plan never counts from a time that
 *   had no feed.
 * - While no feed is logged since the plan in force was made (`keepTimes`), the feeds the
 *   server planned in it keep their times: still to come, and for the hour they are due.
 * - No server feed is planned under the band's shortest spacing from a feed of the model,
 *   with one exception: a feed that is due for a baby who would otherwise go more than
 *   15 min past the longest gap. And none is planned past the 24 h.
 *
 * Returns `rows` itself when no feed is missing.
 */
export function fillNewbornFeeds(
  rows: PlanRow[],
  plan: NewbornFeedPlan,
  previous: PlanRow[] | null = null,
): PlanRow[] {
  const nowMs = plan.now.getTime();
  const end = nowMs + HORIZON_MS;
  const { band } = plan;
  const minGap = band.spacingMin[0] * MINUTE;
  const dayMax = band.maxGapDayMin * MINUTE;
  const night = nightOf(rows, plan);
  const spans = napSpans(rows, plan);
  const loggedMs = plan.lastFedAt ? plan.lastFedAt.getTime() : null;
  // A feed row that is past and that the last logged feed answers (it is within an hour of
  // the row's window, plans.ts `syncOverdueFeeds`) is taken out of the plan there: it is the
  // logged feed, and no feed is counted from its time.
  const answered = (row: PlanRow) =>
    isFeed(row) &&
    loggedMs !== null &&
    (row.dueNow === true || Date.parse(row.likely) <= nowMs) &&
    loggedMs >= Date.parse(row.earliest) - ANSWERED_SLACK_MS;
  const planned = plannedFeedTimes(rows.filter((row) => !answered(row)), nowMs);
  /**
   * When the feed after a feed at `base` is planned: one day spacing later, or, when that is
   * in the night, one night spacing later (and then not past the day's longest gap, should
   * that be after the morning).
   */
  const nextAfter = (base: number): number => {
    const byDay = base + plan.spacingMs;
    if (night === null || !(byDay > night.from && byDay <= night.to)) return byDay;
    const byNight = base + plan.nightSpacingMs;
    return byNight > night.to ? Math.min(byNight, base + dayMax) : byNight;
  };
  const inNight = (at: number) => night !== null && at > night.from && at <= night.to;
  /**
   * The model's feeds that are not due yet, by time: one of them may have to come earlier. A
   * dream feed too, as long as it stays after bedtime.
   */
  const movable = new Map(
    rows
      .filter((row) => isAnyFeed(row) && !row.dueNow && Date.parse(row.likely) > nowMs)
      .map((row) => [Date.parse(row.likely), row] as const),
  );
  const canMoveTo = (row: PlanRow, to: number) =>
    to > nowMs && (row.kind !== "dream_feed" || inNight(to) || !inNight(Date.parse(row.likely)));
  /** `row`, a feed of the model, planned earlier: at `to`, with its window, method and amount. */
  const moveEarlier = (row: PlanRow, to: number): void => {
    const current = moved.get(row.id) ?? row;
    const delta = to - Date.parse(current.likely);
    const { dueAt: _dueAt, ...rest } = current;
    moved.set(row.id, {
      ...rest,
      earliest: new Date(Math.max(nowMs, Date.parse(current.earliest) + delta)).toISOString(),
      likely: new Date(to).toISOString(),
      latest: new Date(Date.parse(current.latest) + delta).toISOString(),
      why: movedFeedWhy(band, inNight(to)),
    });
  };
  const moved = new Map<string, PlanRow>();
  // LUL-137: nursing rows (method === "breast") are always time-only; strip any volumeMl defensively.
  for (const row of rows) {
    if (isAnyFeed(row) && row.method === "breast" && row.volumeMl !== undefined) {
      const { volumeMl: _stripped, ...clean } = row;
      moved.set(row.id, clean);
    }
  }
  const feedFieldsAt = (at: number): Pick<PlanRow, "method" | "volumeMl"> => {
    const method = methodForNewbornFeed(plan, at, night);
    if (method === "breast") return { method: "breast" };
    if (method === "bottle") {
      return {
        method: "bottle",
        ...(plan.bottleVolumeMl ? { volumeMl: plan.bottleVolumeMl } : {}),
      };
    }
    return {};
  };

  const ids = new Set(rows.map((row) => row.id));
  /**
   * The times of the feeds the server planned in the plan before, for a plan whose feeds keep
   * their times: the ones still to come and the ones that came due in the last hour.
   */
  const keptTimes = plan.keepTimes
    ? (previous ?? [])
        .filter((row) => isServerFeed(row) && !ids.has(row.id))
        .map(dueMs)
        .filter((at) => Number.isFinite(at) && at > nowMs - REMINDER_MS && at <= end)
        .sort((a, b) => a - b)
    : [];
  const nextId = (at: number): string => {
    const prefix = night !== null && at > night.from && at <= night.to ? "feed-n" : "feed-";
    for (let n = 1; ; n += 1) {
      const id = `${prefix}${n}`;
      if (!ids.has(id)) {
        ids.add(id);
        return id;
      }
    }
  };
  const before = (previous ?? []).filter(isFeed);
  /** The feed row for a time: the one the plan before had there, or a new one. */
  const rowAt = (at: number): PlanRow => {
    const was = before.find((row) => !ids.has(row.id) && Math.abs(dueMs(row) - at) < SAME_SLOT_MS);
    if (was) {
      ids.add(was.id);
      if (isServerFeed(was)) {
        const { method: _oldMethod, volumeMl: _oldVolume, ...rest } = was;
        const nextFields = feedFieldsAt(at);
        const sameMethod = was.method === nextFields.method;
        const sameVolume =
          was.volumeMl === nextFields.volumeMl ||
          (was.volumeMl !== undefined &&
            nextFields.volumeMl !== undefined &&
            was.volumeMl.min === nextFields.volumeMl.min &&
            was.volumeMl.max === nextFields.volumeMl.max);
        if (sameMethod && sameVolume) return was;
        return { ...rest, ...nextFields };
      }
      if ((was.method === "breast" || !plan.bottleVolumeMl) && was.volumeMl !== undefined) {
        const { volumeMl: _stripped, ...clean } = was;
        return clean;
      }
      return was;
    }
    return {
      id: nextId(at),
      kind: "feed",
      earliest: new Date(at > nowMs ? Math.max(nowMs, at - WINDOW_MS) : at - WINDOW_MS).toISOString(),
      likely: new Date(at).toISOString(),
      latest: new Date(at + WINDOW_MS).toISOString(),
      ...feedFieldsAt(at),
      why: NEWBORN_FEED_WHY,
      confidence: plan.basis === "logged_feeds" ? "medium" : "low",
    };
  };

  /**
   * Out of a planned nap when the gaps allow it: to its end, or else to its start. Never to
   * less than the shortest spacing before the feed after it (`next`).
   */
  const outsideNaps = (at: number, base: number, next: number | null): number => {
    const span = spans.find((s) => at > s.start && at < s.end);
    if (!span) return at;
    if (
      span.end - base <= maxGapBefore(span.end, night, band) &&
      span.end <= end &&
      (next === null || next - span.end >= minGap)
    ) {
      return span.end;
    }
    if (span.start - base >= minGap && span.start > nowMs) return span.start;
    return at;
  };

  const added: PlanRow[] = [];
  // The feeds that were shown as due now for a baby with no feed logged for too long, in the
  // plan in force, with still no feed logged.
  const saidTimes =
    plan.keepTimes && loggedMs !== null
      ? (previous ?? [])
          .filter(isOverdueFeed)
          .map(dueMs)
          .filter((at) => at > loggedMs)
          .sort((a, b) => a - b)
      : [];
  // The last of them, or of the server's feeds after the first of them, whose hour is over:
  // the reminder was said and is not said anew. It stays in the plan as a missed feed
  // (hidden, LUL-64) until the feed after it has had its hour, and the feeds after it are
  // counted from it.
  const heldFor = Math.max(CARRY_BACK_MS, band.maxGapNightMin * MINUTE + REMINDER_MS);
  const said =
    saidTimes.length === 0
      ? undefined
      : [...(previous ?? []), ...rows]
          .filter((row) => isFeed(row) && !answered(row) && dueMs(row) >= saidTimes[0]! - SAME_SLOT_MS)
          .map(dueMs)
          .filter((at) => at <= nowMs - REMINDER_MS && at >= nowMs - heldFor)
          .sort((a, b) => a - b)
          .at(-1);
  const sameSlot = (row: PlanRow, at: number) => isFeed(row) && Math.abs(dueMs(row) - at) < SAME_SLOT_MS;
  if (said !== undefined && !rows.some((row) => sameSlot(row, said))) {
    const row = rowAt(said);
    added.push(isOverdueFeed(row) ? row : { ...row, why: overdueFeedWhy(plan, inNight(said)) });
  }
  // A feed of the model that has come due after one of them, with still no feed logged, says
  // the same and is counted from in the same way: the reminder is not said anew after it.
  if (saidTimes.length > 0) {
    for (const row of rows) {
      const at = dueMs(row);
      if (!isFeed(row) || isOverdueFeed(row) || answered(row)) continue;
      if (!(row.dueNow === true || at <= nowMs) || at < saidTimes[0]! - SAME_SLOT_MS) continue;
      moved.set(row.id, { ...(moved.get(row.id) ?? row), why: overdueFeedWhy(plan, inNight(at)) });
    }
  }
  /** What the feeds are counted from: the last logged feed, or the feed said once since. */
  const fedMs = said ?? loggedMs;
  /**
   * When the feed after it came due, or null when it has not yet. One feed only: the times a
   * spacing and more after it never had a feed and are not counted from.
   */
  const dueAfter = (from: number): number | null => (nextAfter(from) <= nowMs ? nextAfter(from) : null);
  // After a feed that was said, the next feed is the one the plan in force has after it.
  const nextInForce =
    said === undefined
      ? undefined
      : (previous ?? [])
          .filter(isAnyFeed)
          .map(dueMs)
          .filter((at) => at > said + SAME_SLOT_MS)
          .sort((a, b) => a - b)[0];
  const cameDue =
    fedMs === null ? null : nextInForce !== undefined ? (nextInForce <= nowMs ? nextInForce : null) : dueAfter(fedMs);
  // The baby was last fed longer ago than the longest gap, and the feed that came due since
  // is no longer shown (its hour is over): nothing in the plan says to feed. The next feed is
  // now, shown as due, and no time that never had a feed is counted from.
  const staleFed = cameDue !== null && nowMs - cameDue >= REMINDER_MS;
  const soon = nowMs + SOON_MS;
  /** That feed: at now, so it is shown as due (`syncOverdueFeeds`), with its own reason. */
  const overdueFeedRow = (): PlanRow => ({
    id: nextId(nowMs),
    kind: "feed",
    earliest: new Date(nowMs).toISOString(),
    likely: new Date(nowMs).toISOString(),
    latest: new Date(nowMs + WINDOW_MS).toISOString(),
    ...feedFieldsAt(nowMs),
    why: overdueFeedWhy(plan, inNight(nowMs)),
    confidence: "medium",
  });

  /**
   * The row of a planned feed that has come due. After a feed for a baby with no feed logged
   * for too long, with still none logged, it says the same: one reminder a spacing, as LUL-64
   * has it, each at its planned time.
   */
  const dueRowAt = (at: number): PlanRow => {
    const row = rowAt(at);
    return saidTimes.length === 0 || isOverdueFeed(row) ? row : { ...row, why: overdueFeedWhy(plan, inNight(at)) };
  };

  // `last`: the feed before the gap looked at. Null: no feed is known, the gap starts now.
  let last: number | null = fedMs;
  // `last` is a feed that is due and not given yet (a planned time in the past, not a feed):
  // it will be given now at the earliest, so the gap to a feed of the model after it is
  // counted from now. No feed of the model is moved because of a time in the past.
  let lastIsDue = false;
  let index = 0;
  while (rows.length + added.length < MAX_PLAN_ROWS) {
    while (index < planned.length && last !== null && planned[index]! <= last) index += 1;
    const next = index < planned.length ? planned[index]! : null;
    const base: number = last ?? nowMs;
    const from = lastIsDue ? Math.max(base, nowMs) : base;
    // Counted from the last logged feed, and a feed has come due since.
    const overdue = last !== null && last === fedMs && cameDue !== null;
    // The same for a baby who is past the longest gap with nothing shown as due: see `staleFed`.
    const stale = staleFed && overdue;
    // A feed the server planned in the plan in force keeps its time while no feed is logged:
    // while it is still to come, and for the hour it is shown as due.
    const floor: number = last ?? -Infinity;
    const keep = keptTimes.find((at) => at > floor + SAME_SLOT_MS);
    if (keep !== undefined && (next === null || keep < next)) {
      const inReach = keep <= nowMs || keep - base <= maxGapBefore(keep, night, band);
      // A feed that is already due stays whatever the model plans after it.
      const clear =
        (last === null || keep - last >= minGap) && (keep <= nowMs || next === null || next - keep >= minGap);
      if (inReach && clear) {
        added.push(keep <= nowMs ? dueRowAt(keep) : rowAt(keep));
        last = keep;
        lastIsDue = keep <= nowMs;
        continue;
      }
    }
    // A feed of the model stands when it is within the longest gap, and when it is the feed
    // for a baby who is due: one planned for now, give or take.
    if (next !== null && (next - from <= maxGapBefore(next, night, band) || (overdue && next <= soon))) {
      last = next;
      lastIsDue = next <= nowMs;
      index += 1;
      continue;
    }
    if (stale) {
      added.push(overdueFeedRow());
      last = nowMs;
      lastIsDue = false;
      continue;
    }
    if (overdue && cameDue !== null && fedMs !== null) {
      // The feed after the last logged feed came due in the last hour and is not logged: it
      // is planned at its time, so it is shown as due. Not when the model's own feed follows
      // within the shortest spacing and is itself no more than 15 min past the longest gap
      // from the last logged feed: that one stays, and it is the next feed. A baby who would
      // go longer than that is shown the feed that is due, whatever the model planned.
      const ownSoon =
        next !== null &&
        next - cameDue < minGap &&
        next - fedMs <= maxGapBefore(next, night, band) + SOON_MS;
      if (!ownSoon) added.push(dueRowAt(cameDue));
      last = cameDue;
      lastIsDue = true;
      continue;
    }
    if (base + dayMax >= end) break;
    const late = next !== null ? movable.get(next) : undefined;
    if (next !== null && late && next - from < 2 * minGap) {
      // The model's feed is past the longest gap by so little that no feed fits before it
      // (it would be less than the shortest spacing from one of the two): two feeds a few
      // minutes apart help nobody. Its own feed comes earlier, and only as far as it has to:
      // to the longest gap of the night when that is in the night, of the day otherwise.
      const byNight = from + band.maxGapNightMin * MINUTE;
      let to = inNight(byNight) && byNight < next ? byNight : from + dayMax;
      // With nothing logged the gap is counted from now, which moves on: the time this feed
      // was brought to in the plan in force is kept, so it does not slide later.
      const was = plan.keepTimes ? (previous ?? []).find((row) => row.id === late.id && isAnyFeed(row)) : undefined;
      const wasAt = was ? Date.parse(was.likely) : NaN;
      if (wasAt > nowMs && wasAt < to && (last === null || wasAt - last >= minGap)) to = wasAt;
      if (to < next && canMoveTo(late, to)) {
        moveEarlier(late, to);
        last = to;
        lastIsDue = false;
        index += 1;
        continue;
      }
    }
    let at = nextAfter(base);
    if (next !== null) {
      // Where it can be, the feed is also a band's gap before the feed after it.
      const low = Math.max(base + minGap, next - maxGapBefore(next, night, band));
      const high = Math.min(base + dayMax, next - minGap);
      if (low <= high) at = clamp(at, low, high);
      // No time is the shortest spacing from both (a feed that cannot be moved follows): the
      // longest gap is kept on both sides, the shortest spacing after the feed before.
      else if (next - base < 2 * minGap) at = Math.min(low, base + dayMax);
    }
    // No feed is planned past the 24 h: the one after them comes with a later plan.
    if (at > end) break;
    at = outsideNaps(at, base, next);
    added.push(rowAt(at));
    last = at;
    lastIsDue = false;
  }
  if (added.length === 0 && moved.size === 0) return rows;
  return byLikely([...rows.map((row) => moved.get(row.id) ?? row), ...added]);
}

/**
 * The reason on the feed for a baby with no feed logged for longer than the longest gap:
 * "No feed logged since 2:10 PM. If Milo hasn't fed, offer a feed now; newborns need a feed at
 * least every 3 hours." The time is the last logged feed's, written as a stored line writes a
 * time (12-hour with AM/PM). The hours are the longest gap the baby is past: the night's when
 * it is night and the baby is past that one, the day's otherwise.
 */
export function overdueFeedWhy(plan: NewbornFeedPlan, night: boolean): string {
  const fed = plan.lastFedAt ?? plan.now;
  const sinceMin = (plan.now.getTime() - fed.getTime()) / MINUTE;
  const max =
    night && sinceMin > plan.band.maxGapNightMin ? plan.band.maxGapNightMin : plan.band.maxGapDayMin;
  const parts = localParts(fed, plan.timeZone);
  const time = `${parts.hour % 12 === 0 ? 12 : parts.hour % 12}:${String(parts.minute).padStart(2, "0")} ${parts.hour < 12 ? "AM" : "PM"}`;
  return (
    `${OVERDUE_FEED_WHY_START}${time}. If ${plan.babyName ?? "your baby"} hasn't fed, offer a feed now; ` +
    `newborns need a feed at least every ${hoursInWords(max)}.`
  );
}

/** "3 hours", "3½ hours", "4 hours": a number of minutes as the app's lines write it. */
function hoursInWords(minutes: number): string {
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  if (rest === 0) return hours === 1 ? "1 hour" : `${hours} hours`;
  if (rest === 30) return `${hours}½ hours`;
  return `${hours} h ${rest} min`;
}

/**
 * The reason on a feed of the model that the server planned earlier, with the longest gap it
 * was held to: the band's by day, or the night's for a feed in the night.
 */
export function movedFeedWhy(band: NewbornFeedBand, night = false): string {
  const max = night ? band.maxGapNightMin : band.maxGapDayMin;
  return `A little earlier: at this age feeds are no more than ${hoursInWords(max)} apart.`;
}

/** A feed row that has another time after the fill than before it. */
export interface MovedFeed {
  from: Date;
  to: Date;
}

/** The feeds of `before` that `after` has at another time: the ones the server brought earlier. */
export function movedFeeds(before: PlanRow[], after: PlanRow[]): MovedFeed[] {
  const was = new Map(before.filter(isAnyFeed).map((row) => [row.id, Date.parse(row.likely)]));
  return after
    .filter((row) => isAnyFeed(row) && was.has(row.id) && was.get(row.id) !== Date.parse(row.likely))
    .map((row) => ({ from: new Date(was.get(row.id)!), to: new Date(row.likely) }));
}

const two = (value: number) => String(value).padStart(2, "0");

/** The words a status line names a milk feed with. */
const FEED_WORD = /\b(?:feed(?:s|ing)?|bottles?|nurs(?:e|es|ing)|breastfeed(?:s|ing)?|top[- ]ups?)\b/i;
/** Where one clause of a status line ends and the next begins. */
const CLAUSE_BREAK = /[,;]|\.(?=\s|$)|\s[–—-]\s|\b(?:then|and|before|after)\b/gi;

/** The clause of `line` around the text from `start` to `end`. */
function clauseAround(line: string, start: number, end: number): string {
  let from = 0;
  let to = line.length;
  for (const found of line.matchAll(CLAUSE_BREAK)) {
    const at = found.index;
    // A break inside the time itself ("7:45 p.m.") is not one.
    if (at >= start && at < end) continue;
    if (at < start) from = at + found[0].length;
    else {
      to = at;
      break;
    }
  }
  return line.slice(from, to);
}

/**
 * The status line with the new time of each feed the server moved, where the line names that
 * feed's old time as it was written: with AM/PM ("7:45 PM", "7:45pm") or on the 24-hour clock
 * ("19:45"). A time is rewritten only when it stands in a clause that names a feed (feed,
 * bottle, nurse, nursing, breastfeed, top-up), and only when no nap or bedtime of the plan
 * (`rows`) is at that same local time: the line may mean that one. Everything else stays as it
 * is: a line that does not hold the old time verbatim, a time with no AM/PM that could be
 * either half of the day, and the time of a nap, of bedtime or of a wake.
 */
export function statusLineWithMovedFeeds(
  line: string,
  moves: MovedFeed[],
  timeZone: string,
  rows: PlanRow[] = [],
): string {
  const sleepTimes = new Set(
    rows
      .filter((row) => row.kind === "nap" || row.kind === "bedtime")
      .map((row) => new Date(row.likely))
      .filter((at) => Number.isFinite(at.getTime()))
      .map((at) => {
        const parts = localParts(at, timeZone);
        return `${parts.hour}:${parts.minute}`;
      }),
  );
  const hour12 = (hour: number) => (hour % 12 === 0 ? 12 : hour % 12);
  const half = (hour: number) => (hour < 12 ? "a" : "p");
  let out = line;
  for (const move of moves) {
    const from = localParts(move.from, timeZone);
    const to = localParts(move.to, timeZone);
    if (sleepTimes.has(`${from.hour}:${from.minute}`)) continue;
    /** The first time `written` finds in a clause that names a feed, replaced by `with_`. */
    const rewrite = (written: RegExp, with_: (found: RegExpMatchArray) => string): boolean => {
      for (const found of out.matchAll(written)) {
        const start = found.index;
        const end = start + found[0].length;
        if (!FEED_WORD.test(clauseAround(out, start, end))) continue;
        out = out.slice(0, start) + with_(found) + out.slice(end);
        return true;
      }
      return false;
    };
    const written12 = new RegExp(
      `(?<![\\d:])${hour12(from.hour)}:${two(from.minute)}(\\s?)(${half(from.hour)})(\\.?m\\.?)`,
      "gi",
    );
    const done = rewrite(written12, (found) => {
      const [, space, letter, rest] = found as unknown as [string, string, string, string];
      const upper = letter === letter.toUpperCase();
      const newLetter = upper ? half(to.hour).toUpperCase() : half(to.hour);
      return `${hour12(to.hour)}:${two(to.minute)}${space}${newLetter}${rest}`;
    });
    if (done || new RegExp(written12.source, "i").test(out)) continue;
    const written24 = new RegExp(
      `(?<![\\d:])(0?)${from.hour}:${two(from.minute)}(?![\\d:])(?!\\s?[ap]\\.?m)`,
      "gi",
    );
    rewrite(written24, (found) =>
      `${found[1] !== "" || from.hour >= 10 ? two(to.hour) : to.hour}:${two(to.minute)}`,
    );
  }
  return out;
}

/**
 * A plan without the feeds the server added at its end since the plan before: the 24 h move
 * on with the clock, and that alone is not a change of the plan for the parent's status line.
 */
export function withoutNewTailFeeds(rows: PlanRow[], previous: PlanRow[] | null): PlanRow[] {
  if (!previous) return rows;
  const known = new Set(previous.map((row) => row.id));
  const lastBefore = Math.max(...previous.filter(isFeed).map((row) => Date.parse(row.likely)), -Infinity);
  return rows.filter(
    (row) => !(isFeed(row) && !known.has(row.id) && Date.parse(row.likely) > lastBefore),
  );
}
