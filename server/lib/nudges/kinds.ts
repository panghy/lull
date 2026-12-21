/**
 * The four nudges of the MVP (spec 8.1), each with its level, its notification category and
 * its words. The words are the ones the app uses for its local backup notifications, apart
 * from AM/PM on a 12-hour phone, until the app matches (LUL-100).
 */
import type { NudgeKind } from "../db/schema";
import type { HourCycle } from "../hour-cycle";
import type { GradientPoint } from "../planner";
import { babyWords, capitalize, type BabyNaming } from "../pronoun";
import { localParts } from "../time";

export const NUDGE_KINDS = [
  "must_put_down",
  "should_wake",
  "must_wake",
  "dream_feed",
] as const satisfies readonly NudgeKind[];

/** Spec 8.1: three levels only. */
export type NudgeLevel = "info" | "attention" | "act";
/** The categories the app registers. Each has its own buttons (ios/API.md). */
export type NudgeCategory = "PUT_DOWN" | "WAKE" | "DREAM_FEED";

interface KindRules {
  /** The planner's name for the point of the plan this kind fires at. */
  point: GradientPoint;
  level: NudgeLevel;
  category: NudgeCategory;
  /** The first part of the collapse id: nudges that share it replace each other on the phone. */
  group: "down" | "wake" | "dream";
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

/**
 * The time in an alert, in the family's zone, in the hour cycle of the device it goes to
 * (LUL-93): "4:00 PM", "12:05 AM" (h12, the default: a device that never sent its setting), or
 * "16:00", "07:05" (h23, two digits for the hour, as the app writes it).
 */
export function clock(at: Date, timeZone: string, hourCycle: HourCycle = "h12"): string {
  const { hour, minute } = localParts(at, timeZone);
  const mm = String(minute).padStart(2, "0");
  if (hourCycle === "h23") return `${String(hour).padStart(2, "0")}:${mm}`;
  return `${hour % 12 === 0 ? 12 : hour % 12}:${mm} ${hour < 12 ? "AM" : "PM"}`;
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
  }
}
