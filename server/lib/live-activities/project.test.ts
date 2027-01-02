import { describe, expect, it } from "vitest";

import type { PlanRow } from "../planner/types";
import type { EventRow } from "../serialize";

import {
  computeLiveActivityJobs,
  feedAmountMlOf,
  FEED_REMINDER_WINDOW_MS,
  feedEndOf,
  feedOverdueAtOf,
  OVERDUE_WINDOW_MS,
  projectLiveActivityState,
  putDownEndOf,
  unixSec,
  type LiveActivityBabyInfo,
  type LiveActivityProjectionInput,
} from "./project";
import type { LiveActivityPhase } from "./types";

const BABY_ID = "00000000-0000-4000-8000-000000000001";
const TZ = "America/New_York"; // EST = UTC-5 in December

function iso(localHHMM: string, day = "2026-12-08"): string {
  // America/New_York in December is UTC-5.
  const [h, m] = localHHMM.split(":").map(Number);
  const d = new Date(`${day}T00:00:00.000Z`);
  d.setUTCHours(h! + 5, m!, 0, 0);
  return d.toISOString();
}

function dt(localHHMM: string, day = "2026-12-08"): Date {
  return new Date(iso(localHHMM, day));
}

let revCounter = 10;
function ev(
  type: EventRow["type"],
  startAt: Date,
  options: {
    id?: string;
    endAt?: Date | null;
    payload?: Record<string, unknown>;
    rev?: number;
    deletedAt?: Date | null;
  } = {},
): EventRow {
  const rev = options.rev ?? ++revCounter;
  return {
    id: options.id ?? `00000000-0000-4000-8000-${String(rev).padStart(12, "0")}`,
    babyId: BABY_ID,
    type,
    startAt,
    endAt: options.endAt ?? null,
    payload: options.payload ?? {},
    source: "tap",
    importJobId: null,
    memberId: null,
    createdAt: startAt,
    updatedAt: startAt,
    clientUpdatedAt: null,
    deletedAt: options.deletedAt ?? null,
    plannedRow: null,
    rev,
  };
}

const defaultBaby: LiveActivityBabyInfo = {
  id: BABY_ID,
  name: "Theo",
  colorIndex: 2,
  dreamFeed: "open",
};

function project(
  overrides: Partial<LiveActivityProjectionInput> & { now: Date },
) {
  return projectLiveActivityState({
    baby: defaultBaby,
    familyBabyCount: 1,
    timeZone: TZ,
    plan: null,
    events: [],
    ...overrides,
  });
}

function napRow(
  id: string,
  times: {
    cueFrom?: string;
    earliest?: string;
    likely: string;
    latest?: string;
    idealDown?: string;
    mustDownBy?: string;
    canWakeFrom?: string;
    shouldWakeBy?: string;
    mustWakeBy?: string;
    sleepEventId?: string;
  },
  day = "2026-12-08",
): PlanRow {
  return {
    id,
    kind: "nap",
    earliest: iso(times.earliest ?? times.likely, day),
    likely: iso(times.likely, day),
    latest: iso(times.latest ?? times.mustDownBy ?? times.likely, day),
    ...(times.sleepEventId ? { sleepEventId: times.sleepEventId } : {}),
    gradient: {
      ...(times.cueFrom ? { cueFrom: iso(times.cueFrom, day) } : {}),
      ...(times.idealDown ? { idealDown: iso(times.idealDown, day) } : {}),
      ...(times.mustDownBy ? { mustDownBy: iso(times.mustDownBy, day) } : {}),
      ...(times.canWakeFrom ? { canWakeFrom: iso(times.canWakeFrom, day) } : {}),
      ...(times.shouldWakeBy ? { shouldWakeBy: iso(times.shouldWakeBy, day) } : {}),
      ...(times.mustWakeBy ? { mustWakeBy: iso(times.mustWakeBy, day) } : {}),
      ladder: [],
    },
  };
}

function bedtimeRow(
  times: {
    cueFrom?: string;
    likely: string;
    idealDown?: string;
    mustDownBy?: string;
    canWakeFrom?: string;
    shouldWakeBy?: string;
    mustWakeBy?: string;
    sleepEventId?: string;
  },
  eveningDay = "2026-12-08",
  morningDay = "2026-12-09",
): PlanRow {
  return {
    id: "bedtime",
    kind: "bedtime",
    earliest: iso(times.likely, eveningDay),
    likely: iso(times.likely, eveningDay),
    latest: iso(times.mustDownBy ?? times.likely, eveningDay),
    ...(times.sleepEventId ? { sleepEventId: times.sleepEventId } : {}),
    gradient: {
      ...(times.cueFrom ? { cueFrom: iso(times.cueFrom, eveningDay) } : {}),
      ...(times.idealDown ? { idealDown: iso(times.idealDown, eveningDay) } : {}),
      ...(times.mustDownBy ? { mustDownBy: iso(times.mustDownBy, eveningDay) } : {}),
      ...(times.canWakeFrom ? { canWakeFrom: iso(times.canWakeFrom, morningDay) } : {}),
      ...(times.shouldWakeBy ? { shouldWakeBy: iso(times.shouldWakeBy, morningDay) } : {}),
      ...(times.mustWakeBy ? { mustWakeBy: iso(times.mustWakeBy, morningDay) } : {}),
      ladder: [],
    },
  };
}

function feedRow(
  id: string,
  kind: "feed" | "dream_feed",
  likelyHHMM: string,
  options: {
    earliestHHMM?: string;
    latestHHMM?: string;
    day?: string;
    method?: "bottle" | "breast";
    volumeMl?: { min: number; max: number };
    dueNow?: boolean;
    dueAtHHMM?: string;
  } = {},
): PlanRow {
  const day = options.day ?? "2026-12-08";
  return {
    id,
    kind,
    earliest: iso(options.earliestHHMM ?? likelyHHMM, day),
    likely: iso(likelyHHMM, day),
    latest: iso(options.latestHHMM ?? likelyHHMM, day),
    ...(options.method ? { method: options.method } : {}),
    ...(options.volumeMl ? { volumeMl: options.volumeMl } : {}),
    ...(options.dueNow ? { dueNow: true } : {}),
    ...(options.dueAtHHMM ? { dueAt: iso(options.dueAtHHMM, day) } : {}),
  };
}

describe("projectLiveActivityState", () => {
  it("tracks active daytime nap precedence, stirring expiry/clearing, and short-nap windowStartAt clamping", () => {
    const sleep = ev("sleep", dt("13:00"), { id: "00000000-0000-4000-8000-000000000101" });
    const row = napRow("nap-2", {
      likely: "13:00",
      shouldWakeBy: "14:30",
      mustWakeBy: "14:45",
      sleepEventId: sleep.id,
    });
    const plan = { rows: [row], logRev: 5 };

    // Calm nap at 13:20 (> 60m before shouldWakeBy 14:30; LUL-54 wake lead is 60 min)
    const calm = project({ now: dt("13:20"), plan, events: [sleep] });
    expect(calm).toMatchObject({
      phase: "nap",
      openEventId: sleep.id,
      planRowId: "nap-2",
      startedAt: unixSec(dt("13:00")),
      windowStartAt: unixSec(dt("13:00")),
      windowEndAt: unixSec(dt("14:30")),
      targetKind: "wake_by",
      targetTimeAt: unixSec(dt("14:30")),
      staleAt: unixSec(new Date(dt("13:00").getTime() + (7 * 60 + 45) * 60_000)),
    });

    // Wake soon at 14:00 (inside the 60m lead before idealWake 14:30). LUL-54: the window now
    // starts at idealWake - 60 = 13:30 (it was 14:00 with the old 30-min lead).
    const wakeSoon = project({ now: dt("14:00"), plan, events: [sleep] });
    expect(wakeSoon).toMatchObject({
      phase: "nap_wake_soon",
      windowStartAt: unixSec(dt("13:30")),
      windowEndAt: unixSec(dt("14:30")),
      targetKind: "wake_in",
      targetTimeAt: unixSec(dt("14:30")),
    });

    // Short catnap clamping: sleep started at 14:15, idealWake 14:30 -> windowStartAt clamped to 14:15 (not 14:00)
    const shortSleep = ev("sleep", dt("14:15"), { id: "00000000-0000-4000-8000-000000000102" });
    const shortRow = napRow("nap-2", {
      likely: "14:15",
      shouldWakeBy: "14:30",
      sleepEventId: shortSleep.id,
    });
    const clamped = project({ now: dt("14:20"), plan: { rows: [shortRow], logRev: 5 }, events: [shortSleep] });
    expect(clamped?.phase).toBe("nap_wake_soon");
    expect(clamped?.windowStartAt).toBe(unixSec(dt("14:15")));
    expect(clamped?.windowEndAt).toBe(unixSec(dt("14:30")));

    // nap_stirring beats nap_wake_soon when stir is within 60m
    const stir = ev("stir", dt("13:50"), { payload: { level: "stirring", sleepId: sleep.id } });
    const stirring = project({ now: dt("14:05"), plan, events: [sleep, stir] });
    expect(stirring?.phase).toBe("nap_stirring");

    // Stir cleared by settled -> falls back to nap_wake_soon
    const settled = ev("settled", dt("13:55"), { payload: { sleepId: sleep.id } });
    expect(project({ now: dt("14:05"), plan, events: [sleep, stir, settled] })?.phase).toBe("nap_wake_soon");

    // Stir cleared by diaper
    const diaper = ev("diaper", dt("13:55"), { payload: { kind: "wet" } });
    expect(project({ now: dt("14:05"), plan, events: [sleep, stir, diaper] })?.phase).toBe("nap_wake_soon");

    // Stir expires after 60m (13:10 stir at 14:11)
    const oldStir = ev("stir", dt("13:10"), { payload: { level: "stirring", sleepId: sleep.id } });
    expect(project({ now: dt("14:11"), plan, events: [sleep, oldStir] })?.phase).toBe("nap_wake_soon");

    // nap_should_wake beats nap_stirring
    const shouldWake = project({ now: dt("14:35"), plan, events: [sleep, stir] });
    expect(shouldWake).toMatchObject({
      phase: "nap_should_wake",
      targetKind: "wake_by",
      targetTimeAt: unixSec(dt("14:45")),
      windowStartAt: unixSec(dt("14:30")),
      windowEndAt: unixSec(dt("14:45")),
    });

    // nap_must_wake beats nap_should_wake and nap_stirring
    const mustWake = project({ now: dt("14:46"), plan, events: [sleep, stir] });
    expect(mustWake).toMatchObject({
      phase: "nap_must_wake",
      targetKind: "wake_now",
      targetTimeAt: unixSec(dt("14:45")),
    });
    expect(mustWake?.windowEndAt).toBeUndefined();
  });

  it("handles canWakeFrom-only naps with nap_wake_open without a frozen 0:00 countdown", () => {
    const sleep = ev("sleep", dt("13:00"), { id: "00000000-0000-4000-8000-000000000103" });
    const row = napRow("nap-2", { likely: "13:00", canWakeFrom: "13:45", sleepEventId: sleep.id });
    const plan = { rows: [row], logRev: 5 };

    expect(project({ now: dt("13:20"), plan, events: [sleep] })?.phase).toBe("nap_wake_soon");
    const open = project({ now: dt("13:50"), plan, events: [sleep] });
    expect(open).toMatchObject({
      phase: "nap_wake_open",
      targetKind: "wake_open",
      targetTimeAt: unixSec(dt("13:45")),
    });
    expect(open?.windowStartAt).toBeUndefined();
    expect(open?.windowEndAt).toBeUndefined();
  });

  it("always sets showBabyName: true, even for a single-baby family", () => {
    const nap = ev("sleep", dt("13:00"), { id: "00000000-0000-4000-8000-000000000301" });
    for (const familyBabyCount of [1, 2]) {
      expect(project({ now: dt("13:20"), events: [nap], familyBabyCount })).toMatchObject({ showBabyName: true, babyName: "Theo" });
    }
  });

  // LUL-57: the Dynamic Island draws the baby's dot / initial only for a family of two or more.
  // Missing means false, so a single-baby payload (and every v1.0 payload) stays as it was.
  it("sets isMultiBaby only for a family of two or more babies, on every phase", () => {
    const nap = ev("sleep", dt("13:00"), { id: "00000000-0000-4000-8000-000000000302" });
    const feed = ev("feed_breast", dt("13:10"), { id: "00000000-0000-4000-8000-000000000303" });
    const one = project({ now: dt("13:20"), events: [nap], familyBabyCount: 1 });
    expect(one).not.toBeNull();
    expect(one).not.toHaveProperty("isMultiBaby");
    for (const familyBabyCount of [2, 3]) {
      expect(project({ now: dt("13:20"), events: [nap], familyBabyCount })).toMatchObject({ phase: "nap", isMultiBaby: true });
      expect(project({ now: dt("13:20"), events: [nap, feed], familyBabyCount })).toMatchObject({ phase: "feed_breast", isMultiBaby: true });
    }
    const bottle = feedRow("feed-mb", "feed", "15:00", { earliestHHMM: "14:45", latestHHMM: "15:10", method: "bottle", volumeMl: { min: 110, max: 130 } });
    const upcoming = project({ now: dt("14:40"), plan: { rows: [bottle], logRev: 1 }, familyBabyCount: 2 });
    expect(upcoming).toMatchObject({ phase: "feed_upcoming", isMultiBaby: true });
    const single = project({ now: dt("14:40"), plan: { rows: [bottle], logRev: 1 }, familyBabyCount: 1 });
    expect(single).toMatchObject({ phase: "feed_upcoming" });
    expect(single).not.toHaveProperty("isMultiBaby");
  });

  it("tracks active breast feed day and night, overlapping open sleep with asleepSinceAt", () => {
    const nightSleep = ev("sleep", dt("20:00"), { id: "00000000-0000-4000-8000-000000000201" });
    const feed = ev("feed_breast", dt("22:30"), {
      id: "00000000-0000-4000-8000-000000000202",
      payload: { sides: ["left", "right"] },
    });
    const state = project({
      now: dt("22:35"),
      events: [nightSleep, feed],
      familyBabyCount: 2,
    });
    expect(state).toMatchObject({
      schemaVersion: 1,
      babyName: "Theo",
      babyColorIndex: 2,
      showBabyName: true,
      phase: "feed_breast",
      openEventId: feed.id,
      isNight: true,
      feedSide: "right",
      startedAt: unixSec(dt("22:30")),
      asleepSinceAt: unixSec(dt("20:00")),
      staleAt: unixSec(new Date(dt("22:30").getTime() + (7 * 60 + 45) * 60_000)),
    });
  });

  it("keeps overnight sleep dark all night except night/dream feeds and morning wake (with post-night-waking bedtime fallback)", () => {
    // Sleep 1 started 20:00, woke 01:00, Sleep 2 started 01:25 (post-night-waking open sleep).
    const s1 = ev("sleep", dt("20:00", "2026-12-08"), {
      id: "00000000-0000-4000-8000-000000000301",
      endAt: dt("01:00", "2026-12-09"),
    });
    const s2 = ev("sleep", dt("01:25", "2026-12-09"), {
      id: "00000000-0000-4000-8000-000000000302",
    });
    const bed = bedtimeRow({
      likely: "20:00",
      canWakeFrom: "06:30",
      shouldWakeBy: "07:00",
      mustWakeBy: "07:30",
      sleepEventId: s1.id,
    });
    const nightFeed = feedRow("feed-n1", "feed", "03:00", {
      earliestHHMM: "02:30",
      latestHHMM: "03:30",
      day: "2026-12-09",
      method: "bottle",
      volumeMl: { min: 110, max: 130 },
    });
    const plan = {
      rows: [bed, nightFeed],
      logRev: 5,
      night: { sleepEventId: s1.id, startedAt: s1.startAt.toISOString() },
    };

    // 02:00 AM: calm overnight -> null
    expect(project({ now: dt("02:00", "2026-12-09"), plan, events: [s1, s2] })).toBeNull();

    // 02:30 AM (30m before night feed): feed_upcoming with isNight + asleepSinceAt
    const nfUp = project({ now: dt("02:30", "2026-12-09"), plan, events: [s1, s2] });
    expect(nfUp).toMatchObject({
      phase: "feed_upcoming",
      planRowId: "feed-n1",
      isNight: true,
      feedMethod: "bottle",
      feedAmountMl: 120,
      asleepSinceAt: unixSec(s2.startAt),
      staleAt: unixSec(dt("04:00", "2026-12-09")), // LUL-64: likely 03:00 + 1 h
    });

    // 06:30 AM (inside the 60m lead before morning shouldWakeBy 07:00, falling back to bedtime row after night waking): night_wake_soon
    const morningSoon = project({ now: dt("06:30", "2026-12-09"), plan, events: [s1, s2] });
    expect(morningSoon).toMatchObject({
      phase: "night_wake_soon",
      openEventId: s2.id,
      planRowId: "bedtime",
      isNight: true,
      targetKind: "wake_in",
      targetTimeAt: unixSec(dt("07:00", "2026-12-09")),
    });

    // 07:05 AM: escalates to nap_should_wake while preserving isNight: true
    const morningShould = project({ now: dt("07:05", "2026-12-09"), plan, events: [s1, s2] });
    expect(morningShould).toMatchObject({
      phase: "nap_should_wake",
      isNight: true,
      openEventId: s2.id,
    });

    // Bedtime row with NO wake gradient must stay dark (never fall back to 5:00 AM nightCloseTime)
    const noWakeBed = bedtimeRow({ likely: "20:00", sleepEventId: s1.id });
    expect(
      project({
        now: dt("04:45", "2026-12-09"),
        plan: { rows: [noWakeBed], logRev: 5, night: { sleepEventId: s1.id, startedAt: s1.startAt.toISOString() } },
        events: [s1, s2],
      }),
    ).toBeNull();

    // canWakeFrom-only bedtime transitions to nap_wake_open (isNight: true) and ends at canWakeFrom + 2h
    const canWakeBed = bedtimeRow({ likely: "20:00", canWakeFrom: "06:30", sleepEventId: s1.id });
    const canWakePlan = { rows: [canWakeBed], logRev: 5, night: { sleepEventId: s1.id, startedAt: s1.startAt.toISOString() } };
    expect(project({ now: dt("06:35", "2026-12-09"), plan: canWakePlan, events: [s1, s2] })).toMatchObject({
      phase: "nap_wake_open",
      isNight: true,
      targetKind: "wake_open",
    });
    expect(project({ now: dt("08:31", "2026-12-09"), plan: canWakePlan, events: [s1, s2] })).toBeNull();
  });

  it("enforces overnight tie-break: due beats upcoming, morning wake beats feed on due-vs-due, earlier target wins upcoming-vs-upcoming", () => {
    const s1 = ev("sleep", dt("20:00", "2026-12-08"), { id: "00000000-0000-4000-8000-000000000401" });
    const bed = bedtimeRow({ likely: "20:00", shouldWakeBy: "07:00", mustWakeBy: "07:30", sleepEventId: s1.id });
    const feed = feedRow("feed-n2", "feed", "06:50", {
      earliestHHMM: "06:30",
      latestHHMM: "07:20",
      day: "2026-12-09",
      method: "breast",
    });
    const plan = { rows: [bed, feed], logRev: 5, night: { sleepEventId: s1.id, startedAt: s1.startAt.toISOString() } };

    // 06:35: both upcoming; feed (06:50) is earlier than morning wake (07:00) -> feed wins
    expect(project({ now: dt("06:35", "2026-12-09"), plan, events: [s1] })?.phase).toBe("feed_upcoming");

    // 06:55: feed is due (06:50), morning wake is upcoming (07:00) -> due feed wins
    expect(project({ now: dt("06:55", "2026-12-09"), plan, events: [s1] })?.phase).toBe("feed_due");

    // 07:05: both due (feed_due vs nap_should_wake) -> morning wake wins
    expect(project({ now: dt("07:05", "2026-12-09"), plan, events: [s1] })).toMatchObject({
      phase: "nap_should_wake",
      isNight: true,
    });
  });

  // LUL-70: the Lock Screen card says "Awake 2 hr, 5 min · Ideal 3:35" with a self-updating count-up,
  // so awake put-down and feed states carry when the baby last woke (the last ended sleep).
  it("sets awakeSinceAt on awake put-down and feed states from the last ended sleep, and never while asleep", () => {
    const nap1 = ev("sleep", dt("10:00"), { id: "00000000-0000-4000-8000-000000000311", endAt: dt("11:25") });
    const nap = napRow("nap-2", { earliest: "13:45", likely: "14:00", latest: "14:15", idealDown: "14:00", mustDownBy: "14:15", shouldWakeBy: "15:15" });
    const feed = feedRow("feed-2", "feed", "14:40", { earliestHHMM: "14:30", latestHHMM: "14:50", method: "bottle", volumeMl: { min: 110, max: 130 } });
    const plan = { rows: [nap, feed], logRev: 5 };

    for (const [at, phase] of [["13:30", "put_down_soon"], ["14:05", "put_down_ideal"], ["14:20", "put_down_overdue"]] as const) {
      expect(project({ now: dt(at), plan, events: [nap1] })).toMatchObject({ phase, awakeSinceAt: unixSec(dt("11:25")) });
    }
    const feedOnly = { rows: [feed], logRev: 5 };
    for (const [at, phase] of [["14:15", "feed_upcoming"], ["14:45", "feed_due"], ["15:00", "feed_overdue"]] as const) {
      expect(project({ now: dt(at), plan: feedOnly, events: [nap1] })).toMatchObject({ phase, awakeSinceAt: unixSec(dt("11:25")) });
    }

    // the latest ended sleep wins; a sleep still running is not a wake
    const nap2 = ev("sleep", dt("12:00"), { id: "00000000-0000-4000-8000-000000000312", endAt: dt("12:40") });
    expect(project({ now: dt("13:30"), plan, events: [nap1, nap2] })).toMatchObject({ awakeSinceAt: unixSec(dt("12:40")) });

    // nothing logged: no awakeSinceAt (the card keeps its target line)
    const none = project({ now: dt("13:30"), plan });
    expect(none?.phase).toBe("put_down_soon");
    expect(none).not.toHaveProperty("awakeSinceAt");

    // asleep phases (startedAt already says since when) and a breast feed never carry it
    const asleep = ev("sleep", dt("13:00"), { id: "00000000-0000-4000-8000-000000000313" });
    expect(project({ now: dt("13:20"), plan, events: [nap1, asleep] })).not.toHaveProperty("awakeSinceAt");
    const breast = ev("feed_breast", dt("13:10"), { id: "00000000-0000-4000-8000-000000000314" });
    expect(project({ now: dt("13:20"), plan, events: [nap1, breast] })).not.toHaveProperty("awakeSinceAt");

    // a wake more than 18 h ago is stale (the count-up's range would run out): left off
    const old = ev("sleep", dt("17:00", "2026-12-07"), { id: "00000000-0000-4000-8000-000000000315", endAt: dt("19:00", "2026-12-07") });
    expect(project({ now: dt("13:30"), plan, events: [old] })).not.toHaveProperty("awakeSinceAt");
  });

  it("does not set awakeSinceAt on a night feed while the night's sleep runs (asleepSinceAt says it)", () => {
    const night = ev("sleep", dt("19:00"), { id: "00000000-0000-4000-8000-000000000321" });
    const feed = feedRow("feed-n", "feed", "23:00", { method: "bottle", volumeMl: { min: 110, max: 130 } });
    const s = project({
      now: dt("22:40"),
      plan: { rows: [feed], logRev: 1, night: { sleepEventId: night.id, startedAt: night.startAt.toISOString() } },
      events: [ev("sleep", dt("15:00"), { id: "00000000-0000-4000-8000-000000000322", endAt: dt("16:00") }), night],
    });
    expect(s).toMatchObject({ phase: "feed_upcoming", asleepSinceAt: unixSec(dt("19:00")) });
    expect(s).not.toHaveProperty("awakeSinceAt");
  });

  it("handles awake put-down 60m lead, putDownEnd (not row.latest), bedtime cutoff, feed 30m lead, coverage, and tie-breaks", () => {
    const nap = napRow("nap-2", {
      earliest: "13:45",
      likely: "14:00",
      latest: "14:15", // start time <= mustDownBy; must NOT kill put_down_overdue!
      idealDown: "14:00",
      mustDownBy: "14:15",
      shouldWakeBy: "15:15",
    });
    const feed = feedRow("feed-2", "feed", "14:10", {
      earliestHHMM: "13:50",
      latestHHMM: "14:05", // tight latest <= likely: feedEnd is still likely + 1 h = 15:10 (LUL-64)
      method: "bottle",
      volumeMl: { min: 115, max: 130 }, // midpoint 122.5 -> rounds to 125
    });
    const plan = { rows: [nap, feed], logRev: 5 };

    expect(putDownEndOf(nap)).toEqual(dt("16:15"));
    expect(feedEndOf(feed)).toEqual(dt("15:10"));

    // 12:59 -> before 60m lead -> null
    expect(project({ now: dt("12:59"), plan })).toBeNull();

    // 13:00 -> put_down_soon (60m before 14:00)
    expect(project({ now: dt("13:00"), plan })).toMatchObject({
      phase: "put_down_soon",
      planRowId: "nap-2",
      windowStartAt: unixSec(dt("13:00")),
      windowEndAt: unixSec(dt("14:00")),
      targetKind: "ideal_down",
      targetTimeAt: unixSec(dt("14:00")),
      staleAt: unixSec(dt("16:15")),
    });

    // 13:45 -> both upcoming (nap 14:00 vs feed 14:10) -> earlier target (nap) wins
    expect(project({ now: dt("13:45"), plan })?.phase).toBe("put_down_soon");

    // 14:05 -> nap is due (put_down_ideal), feed is upcoming -> put_down_ideal wins
    expect(project({ now: dt("14:05"), plan })).toMatchObject({
      phase: "put_down_ideal",
      targetKind: "down_by",
      targetTimeAt: unixSec(dt("14:15")),
    });

    // 14:20 -> past row.latest (14:15) AND past mustDownBy (14:15), both due -> put_down_overdue wins!
    expect(project({ now: dt("14:20"), plan })).toMatchObject({
      phase: "put_down_overdue",
      targetKind: "nap_overdue",
      staleAt: unixSec(dt("16:15")),
    });

    // Nap without mustDownBy escalates from put_down_ideal -> put_down_overdue at idealDown + 15m
    const napNoMust = napRow("nap-no-must", { likely: "14:00", idealDown: "14:00", shouldWakeBy: "15:00" });
    expect(project({ now: dt("14:14"), plan: { rows: [napNoMust], logRev: 5 } })?.phase).toBe("put_down_ideal");
    expect(project({ now: dt("14:15"), plan: { rows: [napNoMust], logRev: 5 } })).toMatchObject({
      phase: "put_down_overdue",
      targetKind: "nap_overdue",
      staleAt: unixSec(dt("16:00")),
    });

    // Bedtime bounded cutoff: mustDownBy + 2h
    const bed = bedtimeRow({ likely: "19:30", idealDown: "19:30", mustDownBy: "20:00" });
    expect(putDownEndOf(bed)).toEqual(dt("22:00"));
    expect(project({ now: dt("21:55"), plan: { rows: [bed], logRev: 5 } })).toMatchObject({
      phase: "put_down_overdue",
      isBedtime: true,
    });
    expect(project({ now: dt("22:00"), plan: { rows: [bed], logRev: 5 } })).toBeNull();

    // Feed amber -> red escalation: feed_due for first 15m, feed_overdue at +15m, gone 1 h after due (LUL-64), suppressed by unseen bottle
    const feedOnlyPlan = { rows: [feed], logRev: 5 };
    expect(project({ now: dt("14:24"), plan: feedOnlyPlan })).toMatchObject({
      phase: "feed_due",
      feedAmountMl: 125,
      staleAt: unixSec(dt("15:10")),
    });
    expect(project({ now: dt("14:25"), plan: feedOnlyPlan })).toMatchObject({
      phase: "feed_overdue",
      targetKind: "feed_now",
      targetTimeAt: unixSec(dt("14:10")),
      feedAmountMl: 125,
      staleAt: unixSec(dt("15:10")),
    });
    expect(project({ now: dt("15:09"), plan: feedOnlyPlan })?.phase).toBe("feed_overdue");
    expect(project({ now: dt("15:10"), plan: feedOnlyPlan })).toBeNull();
    const loggedBottle = ev("feed_bottle", dt("13:55"), { rev: 20 });
    expect(project({ now: dt("14:25"), plan: feedOnlyPlan, events: [loggedBottle] })).toBeNull();
  });

  it("enforces dream_feed preference, Skip, awake night feeds, and 10-minute ten_more snooze suppression", () => {
    const df = feedRow("dream-feed", "dream_feed", "22:30", {
      earliestHHMM: "22:00",
      latestHHMM: "23:00",
      method: "bottle",
      volumeMl: { min: 100, max: 120 },
    });
    const plan = {
      rows: [df],
      logRev: 5,
      night: { sleepEventId: "00000000-0000-4000-8000-000000000501", startedAt: iso("20:00") },
    };
    // Awake during an open night (baby woke at 21:55): predicted feed STILL eligible!
    const nightSleepEnded = ev("sleep", dt("20:00"), {
      id: "00000000-0000-4000-8000-000000000501",
      endAt: dt("21:55"),
    });
    expect(project({ now: dt("22:05"), plan, events: [nightSleepEnded] })).toMatchObject({
      phase: "feed_upcoming",
      isDreamFeed: true,
      isNight: true,
    });

    // dreamFeed == "off" hides dream_feed
    expect(
      project({
        baby: { ...defaultBaby, dreamFeed: "off" },
        now: dt("22:05"),
        plan,
        events: [nightSleepEnded],
      }),
    ).toBeNull();

    // Skip decision hides dream_feed
    const skip = ev("decision", dt("22:02"), {
      payload: { choice: "skip", promptId: "dream-feed:dream_feed", category: "DREAM_FEED" },
    });
    expect(project({ now: dt("22:05"), plan, events: [nightSleepEnded, skip] })).toBeNull();

    // 10m ten_more snooze hides feed for 10m, resumes at +10m, and soft-delete restores immediately
    const snooze = ev("decision", dt("22:05"), {
      payload: { choice: "ten_more", promptId: "dream-feed:dream_feed" },
    });
    expect(project({ now: dt("22:14"), plan, events: [nightSleepEnded, snooze] })).toBeNull();
    expect(project({ now: dt("22:15"), plan, events: [nightSleepEnded, snooze] })?.phase).toBe("feed_upcoming");
    const deletedSnooze = { ...snooze, deletedAt: dt("22:06") };
    expect(project({ now: dt("22:07"), plan, events: [nightSleepEnded, deletedSnooze] })?.phase).toBe(
      "feed_upcoming",
    );

    // Wake-zone 10m snooze holds calm nap with targetKind: "snoozed"
    const napSleep = ev("sleep", dt("13:00"), { id: "00000000-0000-4000-8000-000000000502" });
    const nap = napRow("nap-2", { likely: "13:00", shouldWakeBy: "14:00", mustWakeBy: "14:15", sleepEventId: napSleep.id });
    const wakeSnooze = ev("decision", dt("14:02"), {
      payload: { choice: "ten_more", promptId: "nap-2:should_wake_by", sleepId: napSleep.id },
    });
    expect(
      project({ now: dt("14:05"), plan: { rows: [nap], logRev: 5 }, events: [napSleep, wakeSnooze] }),
    ).toMatchObject({
      phase: "nap",
      targetKind: "snoozed",
      targetTimeAt: unixSec(dt("14:12")),
    });
    // Snooze expires at 14:12 -> resumes nap_should_wake
    expect(
      project({ now: dt("14:12"), plan: { rows: [nap], logRev: 5 }, events: [napSleep, wakeSnooze] })?.phase,
    ).toBe("nap_should_wake");
  });

  it("computes all future QStash boundary jobs accurately", () => {
    const nap = napRow("nap-2", {
      likely: "14:00",
      idealDown: "14:00",
      mustDownBy: "14:15",
      shouldWakeBy: "15:15",
    });
    const feed = feedRow("feed-2", "feed", "15:30", {
      earliestHHMM: "15:00",
      latestHHMM: "16:00",
      method: "bottle",
    });
    const snooze = ev("decision", dt("12:00"), {
      payload: { choice: "ten_more", promptId: "nap-1:must_down_by" },
    });
    const jobs = computeLiveActivityJobs({
      baby: defaultBaby,
      familyBabyCount: 1,
      timeZone: TZ,
      plan: { rows: [nap, feed], logRev: 1 },
      events: [snooze],
      now: dt("12:02"),
    });
    const kinds = jobs.map((j) => `${j.kind}@${j.fireAt.toISOString()}`);
    expect(kinds).toEqual([
      `snooze_resume@${iso("12:10")}`,
      `put_down_soon@${iso("13:00")}`,
      `put_down_ideal@${iso("14:00")}`,
      `put_down_overdue@${iso("14:15")}`,
      `feed_upcoming@${iso("15:00")}`,
      `feed_due@${iso("15:30")}`,
      `feed_overdue@${iso("15:45")}`,
      `put_down_end@${iso("16:15")}`,
      `feed_end@${iso("16:30")}`, // LUL-64: likely 15:30 + 1 h (was max(latest, likely) + 2 h = 18:00)
    ]);
  });

  it("ignores feed_prep ten_more snoozes so they never hide Live Activity feeds or schedule snooze_resume jobs (MUST-2)", () => {
    const feed = feedRow("feed-1", "feed", "14:40", {
      earliestHHMM: "14:25",
      latestHHMM: "14:55",
      method: "bottle",
      volumeMl: { min: 110, max: 130 },
    });
    const prepSnooze = ev("decision", dt("14:26"), {
      payload: {
        choice: "ten_more",
        promptId: "feed-1:feed_prep",
        category: "PREPARE_BOTTLE",
        prediction: `feed-1@${unixSec(dt("14:25"))}`,
      },
    });
    const state = project({
      now: dt("14:28"),
      plan: { rows: [feed], logRev: 1 },
      events: [prepSnooze],
    });
    expect(state?.phase).toBe("feed_upcoming");

    const jobs = computeLiveActivityJobs({
      baby: defaultBaby,
      familyBabyCount: 1,
      timeZone: TZ,
      plan: { rows: [feed], logRev: 1 },
      events: [prepSnooze],
      now: dt("14:28"),
    });
    expect(jobs.filter((j) => j.kind === "snooze_resume")).toEqual([]);
  });

  it("keeps serialized APNs push-to-start payload well under 1.2 KB across all 14 phases", () => {
    const seen = new Set<LiveActivityPhase>();
    const samples: (ReturnType<typeof project>)[] = [];

    const napSleep = ev("sleep", dt("13:00"), { id: "00000000-0000-4000-8000-000000000601" });
    const napWithWake = napRow("nap-2", {
      likely: "13:00",
      idealDown: "13:00",
      mustDownBy: "13:15",
      shouldWakeBy: "14:30",
      mustWakeBy: "14:45",
      sleepEventId: napSleep.id,
    });
    const canWakeNap = napRow("nap-2", { likely: "13:00", canWakeFrom: "13:45", sleepEventId: napSleep.id });
    const stir = ev("stir", dt("13:50"), { payload: { level: "stirring", sleepId: napSleep.id } });
    const feed = ev("feed_breast", dt("13:30"), { payload: { sides: ["left"] } });
    const awakeNap = napRow("nap-3", { likely: "16:00", idealDown: "16:00", mustDownBy: "16:15", shouldWakeBy: "17:00" });
    const predFeed = feedRow("feed-2", "feed", "15:00", { earliestHHMM: "14:45", latestHHMM: "15:30", method: "bottle", volumeMl: { min: 110, max: 130 } });
    const nightSleep = ev("sleep", dt("20:00"), { id: "00000000-0000-4000-8000-000000000602" });
    const bed = bedtimeRow({ likely: "20:00", shouldWakeBy: "07:00", mustWakeBy: "07:30", sleepEventId: nightSleep.id });

    samples.push(
      project({ now: dt("13:20"), plan: { rows: [napWithWake], logRev: 1 }, events: [napSleep], familyBabyCount: 2 }), // nap
      project({ now: dt("13:55"), plan: { rows: [napWithWake], logRev: 1 }, events: [napSleep, stir], familyBabyCount: 2 }), // nap_stirring
      project({ now: dt("14:05"), plan: { rows: [napWithWake], logRev: 1 }, events: [napSleep], familyBabyCount: 2 }), // nap_wake_soon
      project({ now: dt("13:50"), plan: { rows: [canWakeNap], logRev: 1 }, events: [napSleep], familyBabyCount: 2 }), // nap_wake_open
      project({ now: dt("14:35"), plan: { rows: [napWithWake], logRev: 1 }, events: [napSleep], familyBabyCount: 2 }), // nap_should_wake
      project({ now: dt("14:46"), plan: { rows: [napWithWake], logRev: 1 }, events: [napSleep], familyBabyCount: 2 }), // nap_must_wake
      project({
        now: dt("06:40", "2026-12-09"),
        plan: { rows: [bed], logRev: 1, night: { sleepEventId: nightSleep.id, startedAt: nightSleep.startAt.toISOString() } },
        events: [nightSleep],
        familyBabyCount: 2,
      }), // night_wake_soon
      project({ now: dt("15:15"), plan: { rows: [awakeNap], logRev: 1 }, familyBabyCount: 2 }), // put_down_soon
      project({ now: dt("16:05"), plan: { rows: [awakeNap], logRev: 1 }, familyBabyCount: 2 }), // put_down_ideal
      project({ now: dt("16:20"), plan: { rows: [awakeNap], logRev: 1 }, familyBabyCount: 2 }), // put_down_overdue
      project({ now: dt("14:40"), plan: { rows: [predFeed], logRev: 1 }, familyBabyCount: 2 }), // feed_upcoming
      project({ now: dt("15:05"), plan: { rows: [predFeed], logRev: 1 }, familyBabyCount: 2 }), // feed_due
      project({ now: dt("15:20"), plan: { rows: [predFeed], logRev: 1 }, familyBabyCount: 2 }), // feed_overdue
      project({ now: dt("13:35"), events: [napSleep, feed], familyBabyCount: 2 }), // feed_breast
    );

    for (const s of samples) {
      expect(s).not.toBeNull();
      seen.add(s!.phase);
      const apnsPayload = JSON.stringify({
        aps: {
          timestamp: 1796731200,
          event: "start",
          "content-state": s,
          "attributes-type": "LullActivityAttributes",
          attributes: { babyId: BABY_ID },
          "stale-date": s!.staleAt,
          alert: { title: "Theo · Wake soon", body: "Open Lull for details." },
        },
      });
      expect(Buffer.byteLength(apnsPayload, "utf8"), s!.phase).toBeLessThan(1200);
    }
    expect(seen.size).toBe(14);
  });

  it("handles [canWakeFrom, mustWakeBy) without shouldWakeBy across daytime nap, stirring, overnight wake, and QStash jobs", () => {
    const daySleep = ev("sleep", dt("13:00"), { id: "00000000-0000-4000-8000-000000000701" });
    const nap = napRow("nap-2", {
      likely: "13:00",
      canWakeFrom: "13:45",
      mustWakeBy: "14:15",
      sleepEventId: daySleep.id,
    });

    // Daytime nap in [canWakeFrom, mustWakeBy) without shouldWakeBy -> nap_wake_open bounded to mustWakeBy
    expect(project({ now: dt("13:50"), plan: { rows: [nap], logRev: 1 }, events: [daySleep] })).toMatchObject({
      phase: "nap_wake_open",
      windowStartAt: unixSec(dt("13:45")),
      windowEndAt: unixSec(dt("14:15")),
      targetKind: "wake_by",
      targetTimeAt: unixSec(dt("14:15")),
    });

    // Active stirring in [canWakeFrom, mustWakeBy) without shouldWakeBy -> windowEndAt is mustWakeBy (not past canWakeFrom)
    const stir = ev("stir", dt("13:48"), { payload: { level: "stirring", sleepId: daySleep.id } });
    expect(
      project({ now: dt("13:50"), plan: { rows: [nap], logRev: 1 }, events: [daySleep, stir] }),
    ).toMatchObject({
      phase: "nap_stirring",
      windowStartAt: unixSec(dt("13:45")),
      windowEndAt: unixSec(dt("14:15")),
      targetKind: "wake_by",
      targetTimeAt: unixSec(dt("14:15")),
    });

    // computeLiveActivityJobs schedules wake_window_open at canWakeFrom and wake_must at mustWakeBy.
    // LUL-54: wake_soon would be canWakeFrom - 60 = 12:45, already past at 13:10, so it is not scheduled
    // (it was 13:15 with the old 30-min lead).
    const jobs = computeLiveActivityJobs({
      baby: defaultBaby,
      familyBabyCount: 1,
      timeZone: TZ,
      plan: { rows: [nap], logRev: 1 },
      events: [daySleep],
      now: dt("13:10"),
    });
    expect(jobs.map((j) => `${j.kind}@${j.fireAt.toISOString()}`)).toEqual([
      `wake_window_open@${iso("13:45")}`,
      `wake_must@${iso("14:15")}`,
    ]);

    // Overnight morning wake with canWakeFrom + mustWakeBy (no shouldWakeBy) stays live across [canWakeFrom, mustWakeBy)
    const nightSleep = ev("sleep", dt("20:00"), { id: "00000000-0000-4000-8000-000000000702" });
    const bed = bedtimeRow({
      likely: "20:00",
      canWakeFrom: "06:30",
      mustWakeBy: "07:00",
      sleepEventId: nightSleep.id,
    });
    const nightPlan = {
      rows: [bed],
      logRev: 1,
      night: { sleepEventId: nightSleep.id, startedAt: nightSleep.startAt.toISOString() },
    };
    expect(project({ now: dt("06:40", "2026-12-09"), plan: nightPlan, events: [nightSleep] })).toMatchObject({
      phase: "nap_wake_open",
      isNight: true,
      windowStartAt: unixSec(dt("06:30", "2026-12-09")),
      windowEndAt: unixSec(dt("07:00", "2026-12-09")),
      targetKind: "wake_by",
      targetTimeAt: unixSec(dt("07:00", "2026-12-09")),
    });
  });

  it("ignores a matched nap row when a late afternoon nap runs into the night and falls back to bedtime morning wake", () => {
    const lateNapSleep = ev("sleep", dt("17:45"), { id: "00000000-0000-4000-8000-000000000703" });
    const nap = napRow("nap-3", {
      likely: "17:45",
      shouldWakeBy: "18:30",
      mustWakeBy: "18:45",
      sleepEventId: lateNapSleep.id,
    });
    const bed = bedtimeRow({
      likely: "19:30",
      shouldWakeBy: "07:00",
      mustWakeBy: "07:30",
    });
    const plan = { rows: [nap, bed], logRev: 1 };

    // At 20:00 (past bedtime, runsIntoTheNight flips isNight=true): stays dark overnight instead of escalating nap-3's wake gradient
    expect(project({ now: dt("20:00"), plan, events: [lateNapSleep] })).toBeNull();

    // Next morning at 06:40: falls back to the bedtime row's morning wake window
    expect(project({ now: dt("06:40", "2026-12-09"), plan, events: [lateNapSleep] })).toMatchObject({
      phase: "night_wake_soon",
      isNight: true,
      planRowId: "bedtime",
      targetKind: "wake_in",
      targetTimeAt: unixSec(dt("07:00", "2026-12-09")),
    });
  });
});

describe("LUL-20 cue-zone copy (inCueZone + put_down_cue job)", () => {
  const nap = napRow("nap-2", {
    cueFrom: "13:30",
    likely: "14:00",
    idealDown: "14:00",
    mustDownBy: "14:15",
    shouldWakeBy: "15:15",
  });
  const plan = { rows: [nap], logRev: 1 };

  it("pre-cue: put_down_soon with inCueZone false", () => {
    expect(project({ now: dt("13:10"), plan })).toMatchObject({ phase: "put_down_soon", inCueZone: false });
  });

  it("inside cue zone: put_down_soon with inCueZone true (cueFrom inclusive)", () => {
    expect(project({ now: dt("13:30"), plan })).toMatchObject({ phase: "put_down_soon", inCueZone: true });
    expect(project({ now: dt("13:59"), plan })).toMatchObject({ phase: "put_down_soon", inCueZone: true });
  });

  it("falls back to earliest when gradient has no cueFrom", () => {
    const row = napRow("nap-2", { earliest: "13:45", likely: "14:00", idealDown: "14:00", mustDownBy: "14:15" });
    const p = { rows: [row], logRev: 1 };
    expect(project({ now: dt("13:20"), plan: p })).toMatchObject({ inCueZone: false });
    expect(project({ now: dt("13:50"), plan: p })).toMatchObject({ inCueZone: true });
  });

  it("clamps cueFrom after ideal to ideal (never in cue zone before ideal wrongly)", () => {
    const row = napRow("nap-2", { cueFrom: "14:30", likely: "14:00", idealDown: "14:00", mustDownBy: "14:15" });
    expect(project({ now: dt("13:50"), plan: { rows: [row], logRev: 1 } })).toMatchObject({ inCueZone: false });
  });

  it("schedules put_down_cue at cueFrom when ideal-60m < cueFrom < ideal", () => {
    const jobs = computeLiveActivityJobs({
      baby: defaultBaby,
      familyBabyCount: 1,
      timeZone: TZ,
      plan,
      events: [],
      now: dt("12:02"),
    });
    const kinds = jobs.map((j) => `${j.kind}@${j.fireAt.toISOString()}`);
    expect(kinds).toContain(`put_down_soon@${iso("13:00")}`);
    expect(kinds).toContain(`put_down_cue@${iso("13:30")}`);
  });

  it("does not schedule put_down_cue when cueFrom is at/before the lead start or at/after ideal", () => {
    for (const cueFrom of ["12:30", "13:00", "14:00", "14:20"]) {
      const row = napRow("nap-2", { cueFrom, likely: "14:00", idealDown: "14:00", mustDownBy: "14:15" });
      const jobs = computeLiveActivityJobs({
        baby: defaultBaby,
        familyBabyCount: 1,
        timeZone: TZ,
        plan: { rows: [row], logRev: 1 },
        events: [],
        now: dt("12:02"),
      });
      expect(jobs.some((j) => j.kind === "put_down_cue")).toBe(false);
    }
  });

  it("bedtime mirrors: inCueZone false then true, isBedtime set", () => {
    const bed = bedtimeRow({ cueFrom: "19:15", likely: "20:00", idealDown: "20:00", mustDownBy: "20:20" });
    const p = { rows: [bed], logRev: 1 };
    expect(project({ now: dt("19:05"), plan: p })).toMatchObject({
      phase: "put_down_soon",
      isBedtime: true,
      inCueZone: false,
    });
    expect(project({ now: dt("19:20"), plan: p })).toMatchObject({
      phase: "put_down_soon",
      isBedtime: true,
      inCueZone: true,
    });
  });
});

describe("LUL-34 volume unit on the Live Activity state", () => {
  const plan = {
    rows: [
      feedRow("feed-oz", "feed", "14:40", {
        earliestHHMM: "14:25",
        latestHHMM: "14:55",
        method: "bottle",
        volumeMl: { min: 110, max: 126 },
      }),
    ],
    logRev: 1,
  };
  const now = dt("14:20");

  it("snaps an ounce family's amount to a half ounce (118 ml reads 4 oz) and says so", () => {
    const state = project({ now, plan, volumeUnit: "oz" });
    expect(state).toMatchObject({ phase: "feed_upcoming", feedAmountMl: 118, volumeUnit: "oz" });
  });

  it("keeps the 5 ml rounding and no unit key for a millilitre family", () => {
    const state = project({ now, plan, volumeUnit: "ml" });
    expect(state).toMatchObject({ feedAmountMl: 120 });
    expect(state).not.toHaveProperty("volumeUnit");
    expect(project({ now, plan })).not.toHaveProperty("volumeUnit");
  });

  it("feedAmountMlOf: ml mode is unchanged, oz mode is the nearest 0.5 oz in integer ml", () => {
    const row = plan.rows[0] as PlanRow;
    expect(feedAmountMlOf(row)).toBe(120);
    expect(feedAmountMlOf(row, "ml")).toBe(120);
    expect(feedAmountMlOf(row, "oz")).toBe(118);
    expect(feedAmountMlOf({ ...row, volumeMl: { min: 125, max: 145 } }, "oz")).toBe(133);
  });

  it("feedAmountMlOf: a tiny oz plan that snaps to 0 has no amount (never '~0 oz')", () => {
    const row = plan.rows[0] as PlanRow;
    expect(feedAmountMlOf({ ...row, volumeMl: { min: 4, max: 6 } }, "oz")).toBeUndefined();
    expect(feedAmountMlOf({ ...row, volumeMl: { min: 4, max: 6 } }, "ml")).toBe(5);
  });
});

// LUL-64: a feeding reminder (regular or dream feed) is due at `likely`, overdue 15 min later, and
// hides at `likely + 60 min` (FEED_REMINDER_WINDOW_MS). Put-down keeps the 2 h OVERDUE_WINDOW.
describe("LUL-64 feed reminder window", () => {
  const NIGHT = "2026-12-09";
  const nightSleepId = "00000000-0000-4000-8000-000000000901";
  // The mock night: dream feed due 3:30 with latest 4:00. Old end: 4:00 + 2 h = 6:00. New end: 4:30.
  const dreamFeed = feedRow("dream-feed", "dream_feed", "03:30", {
    earliestHHMM: "03:00",
    latestHHMM: "04:00",
    day: NIGHT,
    method: "bottle",
  });
  const bed = bedtimeRow({ likely: "20:00", shouldWakeBy: "07:00", mustWakeBy: "07:30", sleepEventId: nightSleepId });
  const nightPlan = (rows: PlanRow[]) => ({
    rows,
    logRev: 5,
    night: { sleepEventId: nightSleepId, startedAt: iso("20:00") },
  });
  const asleep = () => ev("sleep", dt("20:00"), { id: nightSleepId });
  const awakeSince405 = () => ev("sleep", dt("20:00"), { id: nightSleepId, endAt: dt("04:05", NIGHT) });
  const jobsAt = (now: Date, rows: PlanRow[], events: EventRow[]) =>
    computeLiveActivityJobs({
      baby: defaultBaby,
      familyBabyCount: 1,
      timeZone: TZ,
      plan: nightPlan(rows),
      events,
      now,
    });
  const phaseOf = (state: ReturnType<typeof project>) => state?.phase ?? "none";
  const feedJobs = (jobs: ReturnType<typeof computeLiveActivityJobs>) =>
    jobs.filter((j) => j.kind.startsWith("feed_")).map((j) => `${j.kind}@${j.fireAt.toISOString()}`);

  it("11. feedEndOf(row) = likely + 60 min, not max(latest, likely) + 2 h", () => {
    expect(FEED_REMINDER_WINDOW_MS).toBe(60 * 60_000);
    expect(feedEndOf(dreamFeed)).toEqual(dt("04:30", NIGHT));
    // A day feed with latest after likely: still anchored at likely.
    expect(feedEndOf(feedRow("feed-3", "feed", "14:00", { earliestHHMM: "13:30", latestHHMM: "14:30" }))).toEqual(
      dt("15:00"),
    );
    // latest before likely: anchored at likely.
    expect(feedEndOf(feedRow("feed-4", "feed", "14:10", { latestHHMM: "14:05" }))).toEqual(dt("15:10"));
  });

  it("13. the schedule emits feed_due at likely, feed_overdue at +15 min, feed_end at +60 min", () => {
    expect(feedJobs(jobsAt(dt("01:00", NIGHT), [bed, dreamFeed], [asleep()]))).toEqual([
      `feed_upcoming@${iso("03:00", NIGHT)}`,
      `feed_due@${iso("03:30", NIGHT)}`,
      `feed_overdue@${iso("03:45", NIGHT)}`,
      `feed_end@${iso("04:30", NIGHT)}`,
    ]);
    // A day feed: due 14:00, overdue 14:15, gone at 15:00.
    const day = feedRow("feed-2", "feed", "14:00", { earliestHHMM: "13:30", latestHHMM: "14:30", method: "bottle" });
    const dayJobs = computeLiveActivityJobs({
      baby: defaultBaby,
      familyBabyCount: 1,
      timeZone: TZ,
      plan: { rows: [day], logRev: 1 },
      events: [],
      now: dt("12:00"),
    });
    expect(feedJobs(dayJobs)).toEqual([
      `feed_upcoming@${iso("13:30")}`,
      `feed_due@${iso("14:00")}`,
      `feed_overdue@${iso("14:15")}`,
      `feed_end@${iso("15:00")}`,
    ]);
  });

  it("13. the projection shows the reminder until likely + 60 min, then the sleep or awake state", () => {
    const plan = nightPlan([bed, dreamFeed]);
    // Asleep through it: feed_due 3:30, feed_overdue 3:45 .. 4:29 (stale at 4:30), the night sleep at 4:30.
    expect(project({ now: dt("03:30", NIGHT), plan, events: [asleep()] })).toMatchObject({
      phase: "feed_due",
      isDreamFeed: true,
      staleAt: unixSec(dt("04:30", NIGHT)),
    });
    expect(project({ now: dt("03:45", NIGHT), plan, events: [asleep()] })?.phase).toBe("feed_overdue");
    expect(project({ now: dt("04:29", NIGHT), plan, events: [asleep()] })).toMatchObject({
      phase: "feed_overdue",
      staleAt: unixSec(dt("04:30", NIGHT)),
    });
    // Asleep overnight the Live Activity is dark (null), so the feed_end job's sync ends it, as the old 6:00 end did.
    expect(project({ now: dt("04:30", NIGHT), plan, events: [asleep()] })).toBeNull();
    // Awake since 4:05: the reminder is gone at 4:30, no feed phase.
    expect(project({ now: dt("04:29", NIGHT), plan, events: [awakeSince405()] })?.phase).toBe("feed_overdue");
    expect(phaseOf(project({ now: dt("04:30", NIGHT), plan, events: [awakeSince405()] }))).not.toMatch(/^feed_/);
    // A day feed: "Feed now" 14:00, "Feed overdue" 14:15, gone at 15:00.
    const day = { rows: [feedRow("feed-2", "feed", "14:00", { latestHHMM: "14:30", method: "bottle" })], logRev: 1 };
    expect(project({ now: dt("14:00"), plan: day })?.phase).toBe("feed_due");
    expect(project({ now: dt("14:15"), plan: day })?.phase).toBe("feed_overdue");
    expect(project({ now: dt("14:59"), plan: day })?.phase).toBe("feed_overdue");
    expect(project({ now: dt("15:00"), plan: day })).toBeNull();
  });

  it("no revival: a re-plan keeping the same id and likely after the hour emits nothing for it", () => {
    const plan = nightPlan([bed, dreamFeed]);
    expect(feedJobs(jobsAt(dt("04:40", NIGHT), [bed, dreamFeed], [awakeSince405()]))).toEqual([]);
    expect(phaseOf(project({ now: dt("04:40", NIGHT), plan, events: [awakeSince405()] }))).not.toMatch(/^feed_/);
  });

  it("a re-plan with a new likely restarts the hour", () => {
    const moved = feedRow("dream-feed", "dream_feed", "04:50", {
      earliestHHMM: "04:30",
      latestHHMM: "05:15",
      day: NIGHT,
      method: "bottle",
    });
    expect(feedJobs(jobsAt(dt("04:40", NIGHT), [bed, moved], [awakeSince405()]))).toEqual([
      `feed_due@${iso("04:50", NIGHT)}`,
      `feed_overdue@${iso("05:05", NIGHT)}`,
      `feed_end@${iso("05:50", NIGHT)}`,
    ]);
    const plan = nightPlan([bed, moved]);
    expect(project({ now: dt("04:50", NIGHT), plan, events: [awakeSince405()] })?.phase).toBe("feed_due");
    expect(project({ now: dt("05:49", NIGHT), plan, events: [awakeSince405()] })).toMatchObject({
      phase: "feed_overdue",
      staleAt: unixSec(dt("05:50", NIGHT)),
    });
    expect(phaseOf(project({ now: dt("05:50", NIGHT), plan, events: [awakeSince405()] }))).not.toMatch(/^feed_/);
  });

  it("a feed promoted early (dueAt before likely) is due, not overdue, until max(likely, dueAt + 15 min)", () => {
    // dueAt 23:10, likely 23:40: dueAt + 15 = 23:25 is before likely, so overdue waits for 23:40.
    const moved = feedRow("feed-late", "feed", "23:40", { dueNow: true, dueAtHHMM: "23:10", method: "bottle" });
    const plan = { rows: [moved], logRev: 1 };
    expect(project({ now: dt("23:10"), plan })?.phase).toBe("feed_due");
    expect(project({ now: dt("23:30"), plan })?.phase).toBe("feed_due");
    expect(project({ now: dt("23:39"), plan })?.phase).toBe("feed_due");
    expect(project({ now: dt("23:40"), plan })?.phase).toBe("feed_overdue");
    // The projection and the feed_overdue job agree.
    const jobs = computeLiveActivityJobs({
      baby: defaultBaby,
      familyBabyCount: 1,
      timeZone: TZ,
      plan,
      events: [],
      now: dt("23:00"),
    });
    expect(jobs.find((j) => j.kind === "feed_overdue")?.fireAt).toEqual(dt("23:40"));
    expect(feedOverdueAtOf(moved)).toEqual(dt("23:40"));
    // dueAt + 15 after likely: overdue at dueAt + 15.
    const late = feedRow("feed-x", "feed", "14:00", { dueNow: true, dueAtHHMM: "13:55", method: "bottle" });
    expect(feedOverdueAtOf(late)).toEqual(dt("14:10"));
    expect(project({ now: dt("14:09"), plan: { rows: [late], logRev: 1 } })?.phase).toBe("feed_due");
    expect(project({ now: dt("14:10"), plan: { rows: [late], logRev: 1 } })?.phase).toBe("feed_overdue");
  });

  it("a feed with dueAt after likely is overdue at dueAt + 15 min", () => {
    const later = feedRow("feed-after", "feed", "14:00", { dueNow: true, dueAtHHMM: "14:05", method: "bottle" });
    const plan = { rows: [later], logRev: 1 };
    expect(feedOverdueAtOf(later)).toEqual(dt("14:20"));
    expect(project({ now: dt("14:19"), plan })?.phase).toBe("feed_due");
    expect(project({ now: dt("14:20"), plan })?.phase).toBe("feed_overdue");
    const jobs = computeLiveActivityJobs({
      baby: defaultBaby,
      familyBabyCount: 1,
      timeZone: TZ,
      plan,
      events: [],
      now: dt("12:00"),
    });
    expect(jobs.find((j) => j.kind === "feed_overdue")?.fireAt).toEqual(dt("14:20"));
  });

  it("a feed with no dueAt is overdue at likely + 15 min", () => {
    const plain = feedRow("feed-plain", "feed", "23:40", { method: "bottle" });
    const plan = { rows: [plain], logRev: 1 };
    expect(feedOverdueAtOf(plain)).toEqual(dt("23:55"));
    expect(project({ now: dt("23:40"), plan })?.phase).toBe("feed_due");
    expect(project({ now: dt("23:54"), plan })?.phase).toBe("feed_due");
    expect(project({ now: dt("23:55"), plan })?.phase).toBe("feed_overdue");
  });

  it("put-down keeps the 2 h OVERDUE_WINDOW", () => {
    expect(OVERDUE_WINDOW_MS).toBe(2 * 60 * 60_000);
    const nap = napRow("nap-2", { likely: "14:00", idealDown: "14:00", mustDownBy: "14:15", shouldWakeBy: "15:15" });
    expect(putDownEndOf(nap)).toEqual(dt("16:15"));
    const bedtime = bedtimeRow({ likely: "19:30", idealDown: "19:30", mustDownBy: "20:00" });
    expect(putDownEndOf(bedtime)).toEqual(dt("22:00"));
    const jobs = computeLiveActivityJobs({
      baby: defaultBaby,
      familyBabyCount: 1,
      timeZone: TZ,
      plan: { rows: [nap], logRev: 1 },
      events: [],
      now: dt("12:00"),
    });
    expect(jobs.find((j) => j.kind === "put_down_end")?.fireAt).toEqual(dt("16:15"));
    expect(project({ now: dt("16:14"), plan: { rows: [nap], logRev: 1 } })?.phase).toBe("put_down_overdue");
  });
});

describe("LUL-54 wake lead is 60 min (matches iOS Home, Watch and widgets)", () => {
  const jobsAt = (now: Date, plan: LiveActivityProjectionInput["plan"], events: EventRow[]) =>
    computeLiveActivityJobs({ baby: defaultBaby, familyBabyCount: 1, timeZone: TZ, plan, events, now }).map(
      (j) => `${j.kind}@${j.fireAt.toISOString()}`,
    );

  const napSleep = ev("sleep", dt("13:00"), { id: "00000000-0000-4000-8000-000000005401" });
  const ninetyMinNap = napRow("nap-2", {
    likely: "13:00",
    shouldWakeBy: "14:30",
    mustWakeBy: "14:45",
    sleepEventId: napSleep.id,
  });
  const napPlan = { rows: [ninetyMinNap], logRev: 5 };

  it("90-min nap: asleep at 13:20, wake_soon from 13:30 (was 14:00), and the wake_soon job fires at 13:30", () => {
    expect(project({ now: dt("13:20"), plan: napPlan, events: [napSleep] })?.phase).toBe("nap");
    expect(project({ now: dt("13:29"), plan: napPlan, events: [napSleep] })?.phase).toBe("nap");
    expect(project({ now: dt("13:30"), plan: napPlan, events: [napSleep] })).toMatchObject({
      phase: "nap_wake_soon",
      windowStartAt: unixSec(dt("13:30")),
      windowEndAt: unixSec(dt("14:30")),
      targetKind: "wake_in",
      targetTimeAt: unixSec(dt("14:30")),
    });
    expect(jobsAt(dt("13:05"), napPlan, [napSleep])).toEqual([
      `wake_soon@${iso("13:30")}`,
      `wake_should@${iso("14:30")}`,
      `wake_must@${iso("14:45")}`,
    ]);
  });

  it("45-min nap: wake_soon right after put-down, with no wake_soon job scheduled in the past", () => {
    const sleep = ev("sleep", dt("13:00"), { id: "00000000-0000-4000-8000-000000005402" });
    const row = napRow("nap-2", { likely: "13:00", shouldWakeBy: "13:45", mustWakeBy: "14:00", sleepEventId: sleep.id });
    const plan = { rows: [row], logRev: 5 };

    expect(project({ now: dt("13:01"), plan, events: [sleep] })).toMatchObject({
      phase: "nap_wake_soon",
      windowStartAt: unixSec(dt("13:00")), // clamped to put-down, not idealWake - 60 (12:45)
      windowEndAt: unixSec(dt("13:45")),
      targetKind: "wake_in",
      targetTimeAt: unixSec(dt("13:45")),
    });
    const jobs = jobsAt(dt("13:00"), plan, [sleep]);
    expect(jobs).toEqual([`wake_should@${iso("13:45")}`, `wake_must@${iso("14:00")}`]);
    expect(jobs.some((j) => j.startsWith("wake_soon@"))).toBe(false);
  });

  it("night: the morning wake_soon starts at idealWake - 60 and its job fires then", () => {
    const nightSleep = ev("sleep", dt("20:00"), { id: "00000000-0000-4000-8000-000000005403" });
    const bed = bedtimeRow({ likely: "20:00", shouldWakeBy: "07:00", mustWakeBy: "07:30", sleepEventId: nightSleep.id });
    const plan = {
      rows: [bed],
      logRev: 5,
      night: { sleepEventId: nightSleep.id, startedAt: nightSleep.startAt.toISOString() },
    };
    expect(project({ now: dt("05:59", "2026-12-09"), plan, events: [nightSleep] })).toBeNull();
    expect(project({ now: dt("06:00", "2026-12-09"), plan, events: [nightSleep] })).toMatchObject({
      phase: "night_wake_soon",
      isNight: true,
      planRowId: "bedtime",
      windowStartAt: unixSec(dt("06:00", "2026-12-09")),
      windowEndAt: unixSec(dt("07:00", "2026-12-09")),
      targetKind: "wake_in",
      targetTimeAt: unixSec(dt("07:00", "2026-12-09")),
    });
    expect(jobsAt(dt("02:00", "2026-12-09"), plan, [nightSleep])).toContain(`wake_soon@${iso("06:00", "2026-12-09")}`);
  });

  it("re-plan with unchanged times produces identical jobs (no churn), ordered wake_soon <= should <= must", () => {
    const first = computeLiveActivityJobs({
      baby: defaultBaby,
      familyBabyCount: 1,
      timeZone: TZ,
      plan: napPlan,
      events: [napSleep],
      now: dt("13:05"),
    });
    const replanned = computeLiveActivityJobs({
      baby: defaultBaby,
      familyBabyCount: 1,
      timeZone: TZ,
      plan: { rows: [{ ...ninetyMinNap, gradient: { ...ninetyMinNap.gradient! } }], logRev: 6 },
      events: [napSleep],
      now: dt("13:12"),
    });
    expect(replanned).toEqual(first);
    const keys = first.map((j) => `${j.kind}:${j.planRowId}:${j.fireAt.getTime()}`);
    expect(new Set(keys).size).toBe(keys.length);
    const at = (kind: string) => first.find((j) => j.kind === kind)!.fireAt.getTime();
    expect(at("wake_soon")).toBeGreaterThanOrEqual(napSleep.startAt.getTime());
    expect(at("wake_soon")).toBeLessThanOrEqual(at("wake_should"));
    expect(at("wake_should")).toBeLessThanOrEqual(at("wake_must"));
  });

  it("should_wake and must_wake phases are unchanged", () => {
    expect(project({ now: dt("14:29"), plan: napPlan, events: [napSleep] })?.phase).toBe("nap_wake_soon");
    expect(project({ now: dt("14:30"), plan: napPlan, events: [napSleep] })).toMatchObject({
      phase: "nap_should_wake",
      targetKind: "wake_by",
      targetTimeAt: unixSec(dt("14:45")),
      windowStartAt: unixSec(dt("14:30")),
      windowEndAt: unixSec(dt("14:45")),
    });
    expect(project({ now: dt("14:45"), plan: napPlan, events: [napSleep] })).toMatchObject({
      phase: "nap_must_wake",
      targetKind: "wake_now",
      targetTimeAt: unixSec(dt("14:45")),
    });

    const nightSleep = ev("sleep", dt("20:00"), { id: "00000000-0000-4000-8000-000000005404" });
    const bed = bedtimeRow({ likely: "20:00", shouldWakeBy: "07:00", mustWakeBy: "07:30", sleepEventId: nightSleep.id });
    const plan = {
      rows: [bed],
      logRev: 5,
      night: { sleepEventId: nightSleep.id, startedAt: nightSleep.startAt.toISOString() },
    };
    expect(project({ now: dt("07:05", "2026-12-09"), plan, events: [nightSleep] })).toMatchObject({
      phase: "nap_should_wake",
      isNight: true,
    });
    expect(project({ now: dt("07:31", "2026-12-09"), plan, events: [nightSleep] })).toMatchObject({
      phase: "nap_must_wake",
      isNight: true,
    });
  });
});

describe("LUL-194 overdue feed lastFeedAt", () => {
  const overdueFeed = feedRow("feed-1", "feed", "11:05", {
    earliestHHMM: "10:50",
    latestHHMM: "11:20",
    method: "bottle",
    volumeMl: { min: 110, max: 130 },
  });
  const feedPlan = { rows: [overdueFeed], logRev: 5 };

  it("sets lastFeedAt to the unix seconds of the latest live bottle or breast feed start within 24h on feed_overdue, keeping awakeSinceAt unchanged", () => {
    const wake = ev("sleep", dt("09:30"), { id: "00000000-0000-4000-8000-000000009401", endAt: dt("10:45") });
    const earlierBottle = ev("feed_bottle", dt("06:30"), { id: "00000000-0000-4000-8000-000000009402", rev: 1 });
    const latestBreast = ev("feed_breast", dt("08:01"), {
      id: "00000000-0000-4000-8000-000000009403",
      endAt: dt("08:25"),
      payload: { sides: ["left"] },
      rev: 2,
    });
    const deletedFeed = ev("feed_bottle", dt("09:15"), {
      id: "00000000-0000-4000-8000-000000009404",
      deletedAt: dt("09:20"),
      rev: 3,
    });

    const state = project({
      now: dt("11:41"),
      plan: feedPlan,
      events: [wake, earlierBottle, latestBreast, deletedFeed],
    });

    expect(state).toMatchObject({
      phase: "feed_overdue",
      awakeSinceAt: unixSec(dt("10:45")),
      lastFeedAt: unixSec(dt("08:01")),
    });
  });

  it("includes a feed with endAt === null (still running / chat-logged bottle) and ignores future feeds", () => {
    const runningBottle = ev("feed_bottle", dt("08:01"), {
      id: "00000000-0000-4000-8000-000000009405",
      endAt: null,
      rev: 2,
    });
    const futureBottle = ev("feed_bottle", dt("12:00"), {
      id: "00000000-0000-4000-8000-000000009406",
      rev: 3,
    });
    const state = project({
      now: dt("11:41"),
      plan: feedPlan,
      events: [runningBottle, futureBottle],
    });
    expect(state).toMatchObject({
      phase: "feed_overdue",
      lastFeedAt: unixSec(dt("08:01")),
    });
  });

  it("omits lastFeedAt when there is no feed or the latest feed is older than 24h, and includes an exact 24h boundary", () => {
    const noFeed = project({ now: dt("11:41"), plan: feedPlan, events: [] });
    expect(noFeed?.phase).toBe("feed_overdue");
    expect(noFeed).not.toHaveProperty("lastFeedAt");

    const oldFeed = ev("feed_bottle", new Date(dt("11:41").getTime() - (24 * 60 * 60 + 1) * 1000), {
      id: "00000000-0000-4000-8000-000000009407",
      rev: 1,
    });
    const stale = project({ now: dt("11:41"), plan: feedPlan, events: [oldFeed] });
    expect(stale?.phase).toBe("feed_overdue");
    expect(stale).not.toHaveProperty("lastFeedAt");

    const exact24h = ev("feed_bottle", new Date(dt("11:41").getTime() - 24 * 60 * 60 * 1000), {
      id: "00000000-0000-4000-8000-000000009408",
      rev: 2,
    });
    const atBoundary = project({ now: dt("11:41"), plan: feedPlan, events: [exact24h] });
    expect(atBoundary).toMatchObject({
      phase: "feed_overdue",
      lastFeedAt: unixSec(exact24h.startAt),
    });
  });

  it("omits lastFeedAt on feed_due, feed_upcoming, put_down, and sleep phases", () => {
    const bottle = ev("feed_bottle", dt("08:01"), { id: "00000000-0000-4000-8000-000000009409", rev: 1 });
    const upcoming = project({ now: dt("10:45"), plan: feedPlan, events: [bottle] });
    expect(upcoming?.phase).toBe("feed_upcoming");
    expect(upcoming).not.toHaveProperty("lastFeedAt");

    const due = project({ now: dt("11:10"), plan: feedPlan, events: [bottle] });
    expect(due?.phase).toBe("feed_due");
    expect(due).not.toHaveProperty("lastFeedAt");

    const nap = napRow("nap-2", { likely: "13:00", idealDown: "13:00", mustDownBy: "13:15", shouldWakeBy: "14:30" });
    const putDown = project({ now: dt("13:20"), plan: { rows: [nap], logRev: 5 }, events: [bottle] });
    expect(putDown?.phase).toBe("put_down_overdue");
    expect(putDown).not.toHaveProperty("lastFeedAt");

    const sleep = ev("sleep", dt("13:00"), { id: "00000000-0000-4000-8000-000000009410", rev: 2 });
    const napping = project({ now: dt("13:20"), plan: { rows: [nap], logRev: 5 }, events: [bottle, sleep] });
    expect(napping?.phase).toBe("nap");
    expect(napping).not.toHaveProperty("lastFeedAt");
  });
});
