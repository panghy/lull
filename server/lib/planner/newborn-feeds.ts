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
 * By day, breast or mixed feeding plans at the lower end of the spacing and formula only at the
 * upper end. At night every baby is planned at the upper end: a sleeping newborn is not woken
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
import type { FeedingType } from "../db/schema";
import { pronounForms, type Pronoun } from "../pronoun";
import type { EventRow } from "../serialize";
import { localParts } from "../time";
import { MAX_PLAN_ROWS } from "../tools/schemas";

import type { AgeReferenceRow } from "./age";
import type { PlanRow } from "./types";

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
/** Two times this close are the same planned feed. */
const SAME_SLOT_MS = MINUTE;

export const NEWBORN_FEED_WHY = "Newborns feed often, day and night. The time is a guide.";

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
}

/** The starts of the milk feeds logged in the 24 h before `now`, oldest first. */
function loggedFeedStarts(events: EventRow[], now: Date): number[] {
  const nowMs = now.getTime();
  return events
    .filter(
      (ev) => ev.deletedAt === null && (ev.type === "feed_bottle" || ev.type === "feed_breast"),
    )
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
 * Formula only: the upper end of the band's spacing. Breast, mixed or not said: the lower end.
 */
export function newbornFeedPlan(input: {
  referenceAgeDays: number | null | undefined;
  reference: Pick<AgeReferenceRow, "napLengthMin" | "nightSleepHours"> | null | undefined;
  feedingTypes: readonly FeedingType[];
  events: EventRow[];
  now: Date;
}): NewbornFeedPlan | null {
  const band = newbornFeedBand(input.referenceAgeDays);
  if (!band || !input.reference) return null;
  const [low, high] = band.spacingMin;
  const formulaOnly = input.feedingTypes.includes("formula") && !input.feedingTypes.includes("breast");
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
  return {
    band,
    now: input.now,
    spacingMs: spacingMin * MINUTE,
    nightSpacingMs: Math.max(nightSpacingMin, spacingMin) * MINUTE,
    basis: own === null ? "feeding_type" : "logged_feeds",
    lastFedAt: last === undefined ? null : new Date(last),
    reference: input.reference,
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
  "minutes in the night, from the last logged feed (from now when none is logged) until " +
  "tomorrow morning. Never leave more than " +
  "maxGapDayMin minutes between two feeds by day, or maxGapNightMin at night. These night " +
  'feeds are regular feeds: baby.dreamFeed "off" does not remove them. Feeding comes before ' +
  "sleep: where a nap or the night would push a feed past the longest gap, move the nap or " +
  "plan the feed during it. The times are a guide: the baby is fed on hunger cues. The server " +
  "adds any feed that is missing.";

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
 * (or from now) to the morning the plan ends with. What comes after that morning is not the
 * model's to plan: the server fills it.
 */
export function newbornFeedGaps(rows: PlanRow[], plan: NewbornFeedPlan): NewbornFeedGap[] {
  const nowMs = plan.now.getTime();
  const night = nightOf(rows, plan);
  const sleeps = rows.filter((row) => row.kind === "nap" || row.kind === "bedtime");
  if (sleeps.length === 0 && !rows.some(isAnyFeed)) return [];
  const until = night
    ? night.to
    : Math.max(nowMs, ...sleeps.map((row) => Date.parse(row.likely)).filter(Number.isFinite));
  const fed = plan.lastFedAt?.getTime();
  // A feed logged longer ago than the longest gap cannot be made good by a plan: from now.
  let last = fed !== undefined && nowMs - fed <= plan.band.maxGapDayMin * MINUTE ? fed : nowMs;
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
  const planned = plannedFeedTimes(rows, nowMs);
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
  /** The model's feeds that are not due yet, by time: one of them may have to come earlier. */
  const movable = new Map(
    rows
      .filter((row) => isFeed(row) && !row.dueNow && Date.parse(row.likely) > nowMs)
      .map((row) => [Date.parse(row.likely), row] as const),
  );
  const moved = new Map<string, PlanRow>();

  const ids = new Set(rows.map((row) => row.id));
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
      return was;
    }
    return {
      id: nextId(at),
      kind: "feed",
      earliest: new Date(at > nowMs ? Math.max(nowMs, at - WINDOW_MS) : at - WINDOW_MS).toISOString(),
      likely: new Date(at).toISOString(),
      latest: new Date(at + WINDOW_MS).toISOString(),
      why: NEWBORN_FEED_WHY,
      confidence: plan.basis === "logged_feeds" ? "medium" : "low",
    };
  };

  /** Out of a planned nap when the gaps allow it: to its end, or else to its start. */
  const outsideNaps = (at: number, base: number): number => {
    const span = spans.find((s) => at > s.start && at < s.end);
    if (!span) return at;
    if (span.end - base <= maxGapBefore(span.end, night, band) && span.end <= end) return span.end;
    if (span.start - base >= minGap && span.start > nowMs) return span.start;
    return at;
  };

  const added: PlanRow[] = [];
  // `last`: the feed before the gap looked at. Null: no feed is known, the gap starts now.
  let last: number | null = plan.lastFedAt ? plan.lastFedAt.getTime() : null;
  let index = 0;
  while (rows.length + added.length < MAX_PLAN_ROWS) {
    while (index < planned.length && last !== null && planned[index]! <= last) index += 1;
    const next = index < planned.length ? planned[index]! : null;
    const base: number = last ?? nowMs;
    if (next !== null && next - base <= maxGapBefore(next, night, band)) {
      last = next;
      index += 1;
      continue;
    }
    if (nextAfter(base) <= nowMs) {
      // The feed after a logged feed came due and is not logged: the latest such time.
      let slot = nextAfter(base);
      while (nextAfter(slot) <= nowMs) slot = nextAfter(slot);
      if (nowMs - slot < REMINDER_MS) added.push(rowAt(slot));
      last = slot;
      continue;
    }
    if (base + dayMax >= end) break;
    const late = next !== null ? movable.get(next) : undefined;
    if (next !== null && late && next - base < 2 * minGap && base + dayMax > nowMs) {
      // The model's feed is past the longest gap by so little that no feed fits before it
      // (it would be less than the shortest spacing from one of the two): two feeds a few
      // minutes apart help nobody. Its own feed comes earlier, to the longest
      // gap, with its window, its method and its amount.
      const to = base + dayMax;
      const delta = to - next;
      const { dueAt: _dueAt, ...kept } = late;
      moved.set(late.id, {
        ...kept,
        earliest: new Date(Math.max(nowMs, Date.parse(late.earliest) + delta)).toISOString(),
        likely: new Date(to).toISOString(),
        latest: new Date(Date.parse(late.latest) + delta).toISOString(),
        why: movedFeedWhy(band),
      });
      last = to;
      index += 1;
      continue;
    }
    let at = nextAfter(base);
    if (next !== null) {
      // Where it can be, the feed is also a band's gap before the feed after it.
      const low = Math.max(base + minGap, next - maxGapBefore(next, night, band));
      const high = Math.min(base + dayMax, next - minGap);
      if (low <= high) at = clamp(at, low, high);
    }
    at = outsideNaps(at, base);
    added.push(rowAt(at));
    last = at;
  }
  if (added.length === 0 && moved.size === 0) return rows;
  return byLikely([...rows.map((row) => moved.get(row.id) ?? row), ...added]);
}

/** "3 hours", "3½ hours", "4 hours": a number of minutes as the app's lines write it. */
function hoursInWords(minutes: number): string {
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  if (rest === 0) return hours === 1 ? "1 hour" : `${hours} hours`;
  if (rest === 30) return `${hours}½ hours`;
  return `${hours} h ${rest} min`;
}

/** The reason on a feed of the model that the server planned earlier, with the band's longest gap by day. */
export function movedFeedWhy(band: NewbornFeedBand): string {
  return `A little earlier: at this age feeds are no more than ${hoursInWords(band.maxGapDayMin)} apart.`;
}

/** A feed row that has another time after the fill than before it. */
export interface MovedFeed {
  from: Date;
  to: Date;
}

/** The feeds of `before` that `after` has at another time: the ones the server brought earlier. */
export function movedFeeds(before: PlanRow[], after: PlanRow[]): MovedFeed[] {
  const was = new Map(before.filter(isFeed).map((row) => [row.id, Date.parse(row.likely)]));
  return after
    .filter((row) => isFeed(row) && was.has(row.id) && was.get(row.id) !== Date.parse(row.likely))
    .map((row) => ({ from: new Date(was.get(row.id)!), to: new Date(row.likely) }));
}

const two = (value: number) => String(value).padStart(2, "0");

/**
 * The status line with the new time of each feed the server moved, where the line holds the
 * old time as it was written: with AM/PM ("7:45 PM", "7:45pm") or on the 24-hour clock
 * ("19:45"). A line that does not hold it verbatim stays as it is: a time of another row, or a
 * time with no AM/PM that could be either half of the day, is never touched.
 */
export function statusLineWithMovedFeeds(line: string, moves: MovedFeed[], timeZone: string): string {
  let out = line;
  for (const move of moves) {
    const from = localParts(move.from, timeZone);
    const to = localParts(move.to, timeZone);
    const hour12 = (hour: number) => (hour % 12 === 0 ? 12 : hour % 12);
    const half = (hour: number) => (hour < 12 ? "a" : "p");
    const written12 = new RegExp(
      `(?<![\\d:])${hour12(from.hour)}:${two(from.minute)}(\\s?)(${half(from.hour)})(\\.?m\\.?)`,
      "i",
    );
    if (written12.test(out)) {
      out = out.replace(written12, (_all, space: string, letter: string, rest: string) => {
        const upper = letter === letter.toUpperCase();
        const newLetter = upper ? half(to.hour).toUpperCase() : half(to.hour);
        return `${hour12(to.hour)}:${two(to.minute)}${space}${newLetter}${rest}`;
      });
      continue;
    }
    const written24 = new RegExp(
      `(?<![\\d:])(0?)${from.hour}:${two(from.minute)}(?![\\d:])(?!\\s?[ap]\\.?m)`,
      "i",
    );
    out = out.replace(written24, (_all, zero: string) =>
      `${zero !== "" || from.hour >= 10 ? two(to.hour) : to.hour}:${two(to.minute)}`,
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
