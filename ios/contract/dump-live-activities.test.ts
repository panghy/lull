// Writes real `projectLiveActivityState()` outputs across all 13 phases, overlap, and multi-baby
// states to a JSON fixture for the iOS decoder contract test (`ios/LullTests/Fixtures/live-activities.json`).
// Not part of the default server test run.
//
//   cp ios/contract/dump-live-activities.test.ts server/test/ios-la-dump.test.ts
//   cd server && LULL_LA_DUMP_FILE=../ios/LullTests/Fixtures/live-activities.json pnpm vitest run test/ios-la-dump.test.ts
import { writeFileSync } from "node:fs";

import { describe, expect, it } from "vitest";

import {
  projectLiveActivityState,
  type LiveActivityBabyInfo,
} from "@/lib/live-activities/project";
import type { LiveActivityContentState, LiveActivityPhase } from "@/lib/live-activities/types";
import type { PlanRow } from "@/lib/planner/types";
import type { EventRow } from "@/lib/serialize";

const out = process.env.LULL_LA_DUMP_FILE;
const BABY_ID = "00000000-0000-4000-8000-000000000001";
const TZ = "America/New_York";

function iso(localHHMM: string, day = "2026-12-08"): string {
  const [h, m] = localHHMM.split(":").map(Number);
  const d = new Date(`${day}T00:00:00.000Z`);
  d.setUTCHours(h! + 5, m!, 0, 0);
  return d.toISOString();
}

function dt(localHHMM: string, day = "2026-12-08"): Date {
  return new Date(iso(localHHMM, day));
}

let seq = 100;
function ev(
  type: EventRow["type"],
  startAt: Date,
  options: { id?: string; endAt?: Date | null; payload?: Record<string, unknown> } = {},
): EventRow {
  const rev = ++seq;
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
    deletedAt: null,
    plannedRow: null,
    rev,
  };
}

describe.skipIf(!out)("dump live activity contract fixtures", () => {
  it("writes all 13 phases, overlap, and multi-baby states under 1.2 KB APNs payload", () => {
    const baby: LiveActivityBabyInfo = { id: BABY_ID, name: "Theo", colorIndex: 2, dreamFeed: "open" };
    const napSleep = ev("sleep", dt("13:00"), { id: "00000000-0000-4000-8000-000000000101" });
    const napRow: PlanRow = {
      id: "nap-2",
      kind: "nap",
      earliest: iso("12:45"),
      likely: iso("13:00"),
      latest: iso("13:15"),
      sleepEventId: napSleep.id,
      gradient: {
        idealDown: iso("13:00"),
        mustDownBy: iso("13:15"),
        shouldWakeBy: iso("14:30"),
        mustWakeBy: iso("14:45"),
        ladder: [],
      },
    };
    const canWakeRow: PlanRow = {
      id: "nap-2",
      kind: "nap",
      earliest: iso("12:45"),
      likely: iso("13:00"),
      latest: iso("13:15"),
      sleepEventId: napSleep.id,
      gradient: { canWakeFrom: iso("13:45"), ladder: [] },
    };
    const awakeNap: PlanRow = {
      id: "nap-3",
      kind: "nap",
      earliest: iso("15:45"),
      likely: iso("16:00"),
      latest: iso("16:15"),
      gradient: {
        idealDown: iso("16:00"),
        mustDownBy: iso("16:15"),
        shouldWakeBy: iso("17:00"),
        ladder: [],
      },
    };
    const predBottle: PlanRow = {
      id: "feed-2",
      kind: "feed",
      earliest: iso("14:45"),
      likely: iso("15:00"),
      latest: iso("15:30"),
      method: "bottle",
      volumeMl: { min: 110, max: 130 },
    };
    const nightSleep = ev("sleep", dt("20:00"), { id: "00000000-0000-4000-8000-000000000102" });
    const bedtimeRow: PlanRow = {
      id: "bedtime",
      kind: "bedtime",
      earliest: iso("19:45"),
      likely: iso("20:00"),
      latest: iso("20:15"),
      sleepEventId: nightSleep.id,
      gradient: {
        idealDown: iso("20:00"),
        mustDownBy: iso("20:15"),
        shouldWakeBy: iso("07:00", "2026-12-09"),
        mustWakeBy: iso("07:30", "2026-12-09"),
        ladder: [],
      },
    };
    const dreamFeedRow: PlanRow = {
      id: "dream-feed",
      kind: "dream_feed",
      earliest: iso("22:00"),
      likely: iso("22:30"),
      latest: iso("23:00"),
      method: "bottle",
      volumeMl: { min: 100, max: 120 },
    };
    const stir = ev("stir", dt("13:50"), { payload: { level: "stirring", sleepId: napSleep.id } });
    const breastFeed = ev("feed_breast", dt("22:30"), {
      id: "00000000-0000-4000-8000-000000000103",
      payload: { sides: ["left"] },
    });

    const cases: Record<string, LiveActivityContentState> = {
      nap: projectLiveActivityState({ baby, familyBabyCount: 1, timeZone: TZ, plan: { rows: [napRow], logRev: 1 }, events: [napSleep], now: dt("13:20") })!,
      nap_stirring: projectLiveActivityState({ baby, familyBabyCount: 2, timeZone: TZ, plan: { rows: [napRow], logRev: 1 }, events: [napSleep, stir], now: dt("13:55") })!,
      nap_wake_soon: projectLiveActivityState({ baby, familyBabyCount: 1, timeZone: TZ, plan: { rows: [napRow], logRev: 1 }, events: [napSleep], now: dt("14:05") })!,
      nap_wake_open: projectLiveActivityState({ baby, familyBabyCount: 1, timeZone: TZ, plan: { rows: [canWakeRow], logRev: 1 }, events: [napSleep], now: dt("13:50") })!,
      nap_should_wake: projectLiveActivityState({ baby, familyBabyCount: 1, timeZone: TZ, plan: { rows: [napRow], logRev: 1 }, events: [napSleep], now: dt("14:35") })!,
      nap_must_wake: projectLiveActivityState({ baby, familyBabyCount: 1, timeZone: TZ, plan: { rows: [napRow], logRev: 1 }, events: [napSleep], now: dt("14:46") })!,
      night_wake_soon: projectLiveActivityState({
        baby,
        familyBabyCount: 2,
        timeZone: TZ,
        plan: { rows: [bedtimeRow], logRev: 1, night: { sleepEventId: nightSleep.id, startedAt: nightSleep.startAt.toISOString() } },
        events: [nightSleep],
        now: dt("06:40", "2026-12-09"),
      })!,
      put_down_soon: projectLiveActivityState({ baby, familyBabyCount: 1, timeZone: TZ, plan: { rows: [awakeNap], logRev: 1 }, events: [], now: dt("15:15") })!,
      // LUL-70: awake after a nap that ended at 13:25: the card's "Awake 2 hr, 5 min" count-up starts at awakeSinceAt
      put_down_soon_awake_since: projectLiveActivityState({
        baby,
        familyBabyCount: 1,
        timeZone: TZ,
        plan: { rows: [awakeNap], logRev: 1 },
        events: [ev("sleep", dt("12:05"), { endAt: dt("13:25") })],
        now: dt("15:30"),
      })!,
      put_down_ideal: projectLiveActivityState({ baby, familyBabyCount: 1, timeZone: TZ, plan: { rows: [awakeNap], logRev: 1 }, events: [], now: dt("16:05") })!,
      put_down_overdue: projectLiveActivityState({ baby, familyBabyCount: 1, timeZone: TZ, plan: { rows: [awakeNap], logRev: 1 }, events: [], now: dt("16:20") })!,
      feed_upcoming: projectLiveActivityState({ baby, familyBabyCount: 1, timeZone: TZ, plan: { rows: [predBottle], logRev: 1 }, events: [], now: dt("14:40") })!,
      feed_due: projectLiveActivityState({ baby, familyBabyCount: 1, timeZone: TZ, plan: { rows: [predBottle], logRev: 1 }, events: [], now: dt("15:05") })!,
      feed_overdue: projectLiveActivityState({ baby, familyBabyCount: 1, timeZone: TZ, plan: { rows: [predBottle], logRev: 1 }, events: [], now: dt("15:20") })!,
      feed_breast_overlap_night: projectLiveActivityState({
        baby,
        familyBabyCount: 2,
        timeZone: TZ,
        plan: { rows: [bedtimeRow, dreamFeedRow], logRev: 1, night: { sleepEventId: nightSleep.id, startedAt: nightSleep.startAt.toISOString() } },
        events: [nightSleep, breastFeed],
        now: dt("22:35"),
      })!,
      dream_feed_night_upcoming: projectLiveActivityState({
        baby,
        familyBabyCount: 2,
        timeZone: TZ,
        plan: { rows: [bedtimeRow, dreamFeedRow], logRev: 1, night: { sleepEventId: nightSleep.id, startedAt: nightSleep.startAt.toISOString() } },
        events: [nightSleep],
        now: dt("22:10"),
      })!,
    };

    const phases = new Set<LiveActivityPhase>(Object.values(cases).map((c) => c.phase));
    expect(phases.size).toBe(14);

    for (const [name, state] of Object.entries(cases)) {
      const payload = JSON.stringify({
        aps: {
          timestamp: 1796731200,
          event: "start",
          "content-state": state,
          "attributes-type": "LullActivityAttributes",
          attributes: { babyId: BABY_ID },
          "stale-date": state.staleAt,
          alert: { title: "Theo · Wake soon", body: "Open Lull for details." },
        },
      });
      expect(Buffer.byteLength(payload, "utf8"), name).toBeLessThan(1200);
    }

    writeFileSync(out!, JSON.stringify({ babyId: BABY_ID, states: cases }, null, 2));
  });
});
