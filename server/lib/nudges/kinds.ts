/**
 * The four nudges of the MVP (spec 8.1), each with its level, its notification category and
 * its words. The words are the ones the app uses for its local backup notifications, apart
 * from AM/PM on a 12-hour phone, until the app matches (LUL-100).
 */
import type { NudgeKind, VolumeUnit } from "../db/schema";
import type { HourCycle } from "../hour-cycle";
import { feedAmountMlOf } from "../live-activities/project";
import type { GradientPoint } from "../planner";
import { formatVolume } from "../planner/volume";
import { babyWords, capitalize, type BabyNaming } from "../pronoun";
import { localParts } from "../time";

export { isFeedPrepDecisionPayload } from "./feed-prep-decision";

/** Capability token advertised in `device.toolManifest` by v1.1.4+ builds supporting server feed prep pushes. */
export const FEED_PREP_PUSH_CAPABILITY = "feed_prep_push@1";

export type NudgePoint = GradientPoint | "feed_prep";

export const NUDGE_KINDS = [
  "must_put_down",
  "should_wake",
  "must_wake",
  "dream_feed",
  "feed_prep",
] as const satisfies readonly NudgeKind[];

/** Spec 8.1: three levels only. */
export type NudgeLevel = "info" | "attention" | "act";
/** The categories the app registers. Each has its own buttons (ios/API.md). */
export type NudgeCategory = "PUT_DOWN" | "WAKE" | "DREAM_FEED" | "PREPARE_BOTTLE";

interface KindRules {
  /** The planner's name for the point of the plan this kind fires at. */
  point: NudgePoint;
  level: NudgeLevel;
  category: NudgeCategory;
  /** The first part of the collapse id: nudges that share it replace each other on the phone. */
  group: "down" | "wake" | "dream" | "feed_prep";
  /**
   * A point of the sleep gradient. Its job re-makes the plan first and then sends (spec 4.0,
   * decision 2), so the alert is right when the app has been closed for hours.
   */
  replanFirst: boolean;
  /** Needs a sleep in progress (true), needs none (false), or does not care (undefined). */
  asleep: boolean | undefined;
}

export const KIND_RULES: Record<NudgeKind, KindRules> = {
  must_put_down: {
    point: "must_down_by",
    level: "act",
    category: "PUT_DOWN",
    group: "down",
    replanFirst: true,
    asleep: false,
  },
  should_wake: {
    point: "should_wake_by",
    level: "attention",
    category: "WAKE",
    group: "wake",
    replanFirst: true,
    asleep: true,
  },
  must_wake: {
    point: "must_wake_by",
    level: "act",
    category: "WAKE",
    group: "wake",
    replanFirst: true,
    asleep: true,
  },
  dream_feed: {
    point: "dream_feed",
    level: "attention",
    category: "DREAM_FEED",
    group: "dream",
    replanFirst: false,
    asleep: undefined,
  },
  feed_prep: {
    point: "feed_prep",
    level: "attention",
    category: "PREPARE_BOTTLE",
    group: "feed_prep",
    replanFirst: false,
    asleep: undefined,
  },
};

export function isNudgeKind(value: unknown): value is NudgeKind {
  return (NUDGE_KINDS as readonly unknown[]).includes(value);
}

/**
 * The id of a prompt, the same for the push and for the planner's decision card:
 * `<row id>:<point>`, for example `nap-2:should_wake_by`. The push carries it as `decisionId`,
 * and the app writes it back as `promptId` on the `decision` event.
 */
export function promptIdOf(rowId: string, kind: NudgeKind): string {
  return `${rowId}:${KIND_RULES[kind].point}`;
}

/** The row and the kind a prompt id names. Undefined for an id that is not of this form. */
export function parsePromptId(promptId: unknown): { rowId: string; kind: NudgeKind } | undefined {
  if (typeof promptId !== "string") return undefined;
  const split = promptId.lastIndexOf(":");
  if (split <= 0) return undefined;
  const point = promptId.slice(split + 1);
  const kind = NUDGE_KINDS.find((candidate) => KIND_RULES[candidate].point === point);
  return kind ? { rowId: promptId.slice(0, split), kind } : undefined;
}

/**
 * The `interruption-level` of the push. `act` nudges (`must_put_down`, `must_wake`) are
 * `time-sensitive`; `should_wake` and `dream_feed` (`attention`) stay `active`.
 */
export const INTERRUPTION_LEVEL: Record<NudgeLevel, "passive" | "active" | "time-sensitive"> = {
  info: "passive",
  attention: "active",
  act: "time-sensitive",
};

function zoneClock(
  at: Date,
  timeZone: string,
  hourCycle: HourCycle = "h12",
): { main: string; suffix?: "AM" | "PM"; text: string } {
  const { hour, minute } = localParts(at, timeZone);
  const mm = String(minute).padStart(2, "0");
  if (hourCycle === "h23") {
    const main = `${String(hour).padStart(2, "0")}:${mm}`;
    return { main, text: main };
  }
  const main = `${hour % 12 === 0 ? 12 : hour % 12}:${mm}`;
  const suffix: "AM" | "PM" = hour < 12 ? "AM" : "PM";
  return { main, suffix, text: `${main} ${suffix}` };
}

/**
 * The time in an alert, in the family's zone, in the hour cycle of the device it goes to
 * (LUL-93): "4:00 PM", "12:05 AM" (h12, the default: a device that never sent its setting), or
 * "16:00", "07:05" (h23, two digits for the hour, as the app writes it).
 */
export function clock(at: Date, timeZone: string, hourCycle: HourCycle = "h12"): string {
  return zoneClock(at, timeZone, hourCycle).text;
}

/**
 * Matches iOS `RingText.spacedRange`: "2:25 – 2:55 PM", "11:00 AM – 12:30 PM", or "14:25 – 14:55"
 * on a 24-hour device, with an en-dash and shared AM/PM collapsed onto the end.
 */
export function spacedRange(
  a: Date,
  b: Date,
  timeZone: string,
  hourCycle: HourCycle = "h12",
): string {
  const za = zoneClock(a, timeZone, hourCycle);
  const zb = zoneClock(b, timeZone, hourCycle);
  return `${za.suffix === zb.suffix ? za.main : za.text} – ${zb.text}`;
}

/** A longer name would push the time out of an alert's title: the pronoun stands in. */
export const MAX_NAME_IN_ALERT = 20;

/**
 * The alert of a nudge that fires at `at`. For a single-baby family it leads with the baby's
 * name ("Put Milo down now", "Wake Milo by 4:00 PM"), or the pronoun when there is no name. When
 * `alertPrefix` is supplied (2+ babies), the title leads with `"<prefix>: "` so the parent sees
 * which baby the alert is about at a glance ("Mia: Wake her by 4:00 PM", "Mia: Dream feed").
 * `hourCycle` is the receiving device's (LUL-93): "h23" writes "Wake Milo by 16:00". Only the
 * should-wake title has a time.
 */
export function nudgeCopy(
  kind: NudgeKind,
  at: Date,
  timeZone: string,
  who: BabyNaming,
  options: { alertPrefix?: string; hourCycle?: HourCycle } = {},
): { title: string; body: string } {
  const baby = babyWords(who, { maxNameLength: MAX_NAME_IN_ALERT });
  const prefix = options.alertPrefix;
  const by = () => clock(at, timeZone, options.hourCycle);
  switch (kind) {
    case "must_put_down":
      return {
        title: prefix
          ? `${prefix}: Put ${baby.object} down now`
          : `Put ${baby.nameOrObject} down now`,
        body: `${capitalize(baby.nameOrSubject)} ${baby.nameIs} past the ideal window.`,
      };
    case "should_wake":
      return {
        title: prefix
          ? `${prefix}: Wake ${baby.object} by ${by()}`
          : `Wake ${baby.nameOrObject} by ${by()}`,
        body: "This protects the next nap and bedtime.",
      };
    case "must_wake":
      return {
        title: prefix ? `${prefix}: Wake ${baby.object} now` : `Wake ${baby.nameOrObject} now`,
        body: "Lights up, sleep sack off, diaper, talk.",
      };
    case "dream_feed":
      return {
        title: prefix ? `${prefix}: Dream feed` : "Dream feed window",
        body: "Time for the dream feed?",
      };
    case "feed_prep": {
      const whose = baby.name ? `${baby.name}'s` : capitalize(baby.possessive);
      return {
        title: prefix ? `${prefix}: Prepare a bottle` : "Prepare a bottle",
        body: `${whose} feed at ${by()}`,
      };
    }
  }
}

/**
 * Copy for a `feed_prep` push, matching iOS `PrepareReminders.swift` and `RingText.spacedRange`
 * across family volume unit, per-device hour cycle, multi-baby prefix, and bottle history gate.
 */
export function feedPrepCopy(
  row: {
    earliest?: Date;
    likely?: Date;
    latest?: Date;
    method?: "bottle" | "breast";
    volumeMl?: { min: number; max: number };
  },
  timeZone: string,
  volumeUnit: VolumeUnit,
  who: BabyNaming,
  options: { alertPrefix?: string; hourCycle?: HourCycle; hasBottleHistory: boolean },
): { title: string; subtitle: string; body: string } {
  const baby = babyWords(who, { maxNameLength: MAX_NAME_IN_ALERT });
  const whose = baby.name ? `${baby.name}'s` : capitalize(baby.possessive);
  const amountMl =
    options.hasBottleHistory && row.method !== "breast"
      ? feedAmountMlOf(row, volumeUnit)
      : undefined;
  const what =
    amountMl !== undefined ? `Prepare about ${formatVolume(amountMl, volumeUnit)}` : "Prepare a bottle";
  const title = options.alertPrefix ? `${options.alertPrefix}: ${what}` : what;
  const start = row.earliest ?? row.likely;
  const end = row.latest ?? row.likely;
  const subtitle =
    start && end
      ? `Lull · window ${spacedRange(start, end, timeZone, options.hourCycle)}`
      : "Lull";
  const likely = row.likely ?? row.earliest;
  const body = likely
    ? `${whose} feed at ${clock(likely, timeZone, options.hourCycle)}`
    : `${whose} feed`;
  return { title, subtitle, body };
}
