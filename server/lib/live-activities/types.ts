export type LiveActivityPhase =
  | "nap"
  | "nap_stirring"
  | "nap_wake_soon"
  | "nap_wake_open"
  | "nap_should_wake"
  | "nap_must_wake"
  | "night_wake_soon"
  | "put_down_soon"
  | "put_down_ideal"
  | "put_down_overdue"
  | "feed_upcoming"
  | "feed_due"
  | "feed_overdue"
  | "feed_breast";

export type LiveActivityTargetKind =
  | "wake_in"
  | "wake_open"
  | "wake_by"
  | "wake_now"
  | "ideal_down"
  | "down_by"
  | "nap_overdue"
  | "feed_at"
  | "feed_now"
  | "snoozed";

export interface LiveActivityAttributes {
  babyId: string;
}

export interface LiveActivityContentState {
  schemaVersion: 1;
  babyName: string;
  babyColorIndex: number;
  showBabyName: boolean;
  /** LUL-57: true when the family has two or more babies (the Island then shows the baby's dot / initial). Absent = false. */
  isMultiBaby?: boolean;
  phase: LiveActivityPhase;
  openEventId?: string;
  planRowId?: string;
  isNight?: boolean;
  isBedtime?: boolean;
  isDreamFeed?: boolean;
  /** `put_down_soon` only: true once `now >= cueFrom` ("Nap soon"); false/absent = pre-cue ("Next nap in"). */
  inCueZone?: boolean;
  feedMethod?: "bottle" | "breast";
  feedAmountMl?: number;
  /** LUL-34: "oz" for an ounce family; absent for millilitres (and for a v1.0 payload). The amount stays integer ml. */
  volumeUnit?: "oz";
  feedSide?: "left" | "right";
  startedAt?: number;
  windowStartAt?: number;
  windowEndAt?: number;
  targetKind?: LiveActivityTargetKind;
  targetTimeAt?: number;
  asleepSinceAt?: number;
  /** LUL-70: awake put-down and feed states: when the baby last woke (the last ended sleep, within 18 h). Absent while asleep. */
  awakeSinceAt?: number;
  /** LUL-194: feed_overdue only: start of the latest live bottle or breast feed at or before now, within 24 h (unix seconds). */
  lastFeedAt?: number;
  staleAt?: number;
}
