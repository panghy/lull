// LUL-64: the automatic "Feed now" promotion (syncOverdueFeeds: dueNow + likely = now) stops once a
// day feed's reminder hour is over (now >= feedEndOf(row) = likely + 60 min). A missed feed whose
// hour is over stays hidden; the next planned feed still shows at its own time.
import { describe, expect, it } from "vitest";

import { computeLiveActivityJobs, feedEndOf, projectLiveActivityState } from "../live-activities/project";
import type { EventRow } from "../serialize";
import { runTool, type TurnDraft } from "../tools/handlers";
import { TOOL_ARGS } from "../tools/schemas";

import { syncOverdueFeeds } from "./plans";
import type { PlanRow } from "./types";

const TZ = "UTC";
const t = (hhmm: string, day = 8) => `2026-12-${String(day).padStart(2, "0")}T${hhmm}:00.000Z`;
const at = (hhmm: string, day = 8) => new Date(t(hhmm, day));
const baby = { id: "b", name: "Theo", colorIndex: 2, dreamFeed: "open" as const };

function feed(id: string, kind: "feed" | "dream_feed", likely: string, extra: Partial<PlanRow> = {}): PlanRow {
  const ms = Date.parse(likely);
  return {
    id,
    kind,
    earliest: new Date(ms - 30 * 60_000).toISOString(),
    likely,
    latest: new Date(ms + 30 * 60_000).toISOString(),
    method: "bottle",
    volumeMl: { min: 110, max: 130 },
    ...extra,
  };
}

let rev = 0;
function ev(type: EventRow["type"], start: string, end: string | null = null, id = `e${++rev}`): EventRow {
  return {
    id,
    babyId: "b",
    type,
    startAt: new Date(start),
    endAt: end ? new Date(end) : null,
    payload: {},
    source: "tap",
    importJobId: null,
    memberId: null,
    createdAt: new Date(start),
    updatedAt: new Date(start),
    clientUpdatedAt: null,
    deletedAt: null,
    plannedRow: null,
    rev: ++rev,
  };
}

const inputAt = (now: Date, rows: PlanRow[], events: EventRow[]) => ({
  baby,
  familyBabyCount: 1,
  timeZone: TZ,
  plan: { rows, logRev: 1_000 },
  events,
  now,
});
const feedJobs = (now: Date, rows: PlanRow[], events: EventRow[]) =>
  computeLiveActivityJobs(inputAt(now, rows, events))
    .filter((j) => j.kind.startsWith("feed_"))
    .map((j) => `${j.kind}:${j.planRowId}@${j.fireAt.toISOString()}`);
const phaseAt = (now: Date, rows: PlanRow[], events: EventRow[]) =>
  projectLiveActivityState(inputAt(now, rows, events))?.phase ?? "none";

describe("LUL-64: no automatic feed promotion after the reminder hour", () => {
  const missed = feed("feed-2", "feed", t("14:00"));
  const next = feed("feed-3", "feed", t("17:00"));
  const lastFeed = ev("feed_bottle", t("11:00"));

  it("(1) a missed 14:00 day feed, a diaper at 15:20: no dueNow, likely unchanged, no feed phase or feed jobs for it", () => {
    const diaper = ev("diaper", t("15:20"));
    const events = [lastFeed, diaper];
    const rows = syncOverdueFeeds([missed, next], events, null, at("15:20"));
    const row = rows.find((r) => r.id === "feed-2");
    expect(row?.dueNow).toBeUndefined();
    expect(row?.likely).toBe(t("14:00"));
    expect(phaseAt(at("15:20"), rows, events)).not.toMatch(/^feed_/);
    expect(feedJobs(at("15:20"), rows, events).filter((j) => j.includes("feed-2"))).toEqual([]);

    // A row already promoted inside the hour (likely re-pinned to 14:20) loses dueNow once its hour
    // is over, keeps its likely, and is not re-pinned.
    const promoted = syncOverdueFeeds([missed, next], [lastFeed], null, at("14:20"));
    expect(promoted.find((r) => r.id === "feed-2")).toMatchObject({ likely: t("14:20"), dueNow: true });
    const after = syncOverdueFeeds(promoted, events, null, at("15:25"));
    const stale = after.find((r) => r.id === "feed-2");
    expect(stale?.dueNow).toBeUndefined();
    expect(stale?.likely).toBe(t("14:20"));
    expect(phaseAt(at("15:25"), after, events)).not.toMatch(/^feed_/);
    // Unchanged turns after that don't churn.
    expect(syncOverdueFeeds(after, events, null, at("15:30"))).toBe(after);
  });

  it("(2) waking from a nap at 15:40 does not re-promote it", () => {
    const nap = ev("sleep", t("13:50"), t("15:40"));
    const events = [lastFeed, nap];
    const asleep = syncOverdueFeeds([missed, next], [lastFeed, { ...nap, endAt: null }], { ...nap, endAt: null }, at("14:30"));
    expect(asleep.find((r) => r.id === "feed-2")?.dueNow).toBeUndefined();
    const woke = syncOverdueFeeds(asleep, events, null, at("15:40"));
    const row = woke.find((r) => r.id === "feed-2");
    expect(row?.dueNow).toBeUndefined();
    expect(row?.likely).toBe(t("14:00"));
    expect(phaseAt(at("15:40"), woke, events)).not.toMatch(/^feed_/);
    expect(feedJobs(at("15:40"), woke, events).filter((j) => j.includes("feed-2"))).toEqual([]);
  });

  it("(3) the next planned feed still shows at its normal time: due 17:00, overdue 17:15, end 18:00", () => {
    const events = [lastFeed, ev("diaper", t("15:20"))];
    const rows = syncOverdueFeeds([missed, next], events, null, at("15:20"));
    expect(feedJobs(at("15:20"), rows, events)).toEqual([
      `feed_upcoming:feed-3@${t("16:30")}`,
      `feed_due:feed-3@${t("17:00")}`,
      `feed_overdue:feed-3@${t("17:15")}`,
      `feed_end:feed-3@${t("18:00")}`,
    ]);
    expect(phaseAt(at("16:30"), rows, events)).toBe("feed_upcoming");
    expect(phaseAt(at("17:00"), rows, events)).toBe("feed_due");
    expect(phaseAt(at("17:15"), rows, events)).toBe("feed_overdue");
  });

  it("(4) promotion still works inside the hour: missed 14:00, an event at 14:20 -> dueNow as today", () => {
    const events = [lastFeed, ev("diaper", t("14:20"))];
    const rows = syncOverdueFeeds([missed, next], events, null, at("14:20"));
    expect(rows.find((r) => r.id === "feed-2")).toMatchObject({ likely: t("14:20"), latest: t("14:30"), dueNow: true });
    // Due since 14:00 (dueAt), so already overdue at 14:20.
    expect(phaseAt(at("14:20"), rows, events)).toBe("feed_overdue");
  });

  it("a model re-plan with a genuinely new likely still starts a new hour", () => {
    const events = [lastFeed, ev("diaper", t("15:20"))];
    const replanned = feed("feed-2", "feed", t("15:45"));
    const rows = syncOverdueFeeds([replanned, next], events, null, at("15:20"));
    expect(rows.find((r) => r.id === "feed-2")?.likely).toBe(t("15:45"));
    // feed_upcoming (15:15) is already past at 15:20.
    expect(feedJobs(at("15:20"), rows, events).filter((j) => j.includes("feed-2"))).toEqual([
      `feed_due:feed-2@${t("15:45")}`,
      `feed_overdue:feed-2@${t("16:00")}`,
      `feed_end:feed-2@${t("16:45")}`,
    ]);
  });

  it("(5) dream feeds are unchanged: never promoted, stale dueNow stripped, inside or after the hour", () => {
    const df = feed("dream-feed", "dream_feed", t("22:30"));
    const rows = [df];
    expect(syncOverdueFeeds(rows, [], null, at("22:45"))).toBe(rows);
    expect(syncOverdueFeeds(rows, [], null, at("23:45"))).toBe(rows);
    const stale = syncOverdueFeeds([{ ...df, dueNow: true }], [], null, at("23:45"));
    expect(stale.find((r) => r.id === "dream-feed")?.dueNow).toBeUndefined();
    expect(stale.find((r) => r.id === "dream-feed")?.likely).toBe(t("22:30"));
  });
});

describe("LUL-64: the hour is anchored at the original due time (dueAt)", () => {
  const missed = feed("feed-2", "feed", t("14:00"));
  const next = feed("feed-3", "feed", t("17:00"));
  const lastFeed = ev("feed_bottle", t("11:00"));

  it("a 14:00 feed promoted at 14:20 ends at 15:00, not 15:20", () => {
    const rows = syncOverdueFeeds([missed, next], [lastFeed], null, at("14:20"));
    const row = rows.find((r) => r.id === "feed-2")!;
    expect(row).toMatchObject({ likely: t("14:20"), dueNow: true, dueAt: t("14:00") });
    expect(feedEndOf(row)).toEqual(at("15:00"));
    expect(feedJobs(at("14:20"), rows, [lastFeed])).toContain(`feed_end:feed-2@${t("15:00")}`);
    expect(phaseAt(at("14:59"), rows, [lastFeed])).toBe("feed_overdue");
    expect(phaseAt(at("15:00"), rows, [lastFeed])).not.toMatch(/^feed_/);
    // An unchanged turn a minute later doesn't churn.
    expect(syncOverdueFeeds(rows, [lastFeed], null, at("14:21"))).toBe(rows);
  });

  it("a nap-wake re-promotion at 14:50 keeps dueAt, so the end is still 15:00", () => {
    const promoted = syncOverdueFeeds([missed, next], [lastFeed], null, at("14:20"));
    const nap = ev("sleep", t("14:25"));
    const asleep = syncOverdueFeeds(promoted, [lastFeed, nap], nap, at("14:30"));
    expect(asleep.find((r) => r.id === "feed-2")).toMatchObject({ dueAt: t("14:00") });
    expect(asleep.find((r) => r.id === "feed-2")?.dueNow).toBeUndefined();
    const woke = [lastFeed, { ...nap, endAt: at("14:50") }];
    const again = syncOverdueFeeds(asleep, woke, null, at("14:50"));
    const row = again.find((r) => r.id === "feed-2")!;
    expect(row).toMatchObject({ likely: t("14:50"), dueNow: true, dueAt: t("14:00") });
    expect(feedEndOf(row)).toEqual(at("15:00"));
    const over = syncOverdueFeeds(again, woke, null, at("15:00"));
    expect(over.find((r) => r.id === "feed-2")?.dueNow).toBeUndefined();
    expect(over.find((r) => r.id === "feed-2")?.dueAt).toBe(t("14:00"));
  });

  it("old rows without dueAt behave as today: the hour runs from likely", () => {
    const old: PlanRow = { ...missed, likely: t("14:20"), latest: t("14:30"), dueNow: true };
    expect(feedEndOf(old)).toEqual(at("15:20"));
    expect(syncOverdueFeeds([old, next], [lastFeed], null, at("15:10"))).toEqual([old, next]);
    expect(phaseAt(at("15:19"), [old, next], [lastFeed])).toBe("feed_overdue");
    expect(phaseAt(at("15:20"), [old, next], [lastFeed])).not.toMatch(/^feed_/);
  });

  describe("model re-plans", () => {
    const promoted: PlanRow = { ...missed, likely: t("14:20"), latest: t("14:30"), dueNow: true, dueAt: t("14:00") };
    const draftAt = (now: string, rows: PlanRow[]) =>
      ({
        context: {
          now: at(now),
          timeZone: TZ,
          baby: { id: "b", pronoun: "she" },
          events: [lastFeed],
          day: { openSleep: null, lastWakeAt: null, dayStart: at("06:30"), napsToday: [] },
          plan: null,
        },
        purpose: "chat",
        rows,
        events: new Map(),
        modelTies: new Map(),
        modelCanWake: [],
        planChanged: false,
        planAttempted: false,
        receipts: [],
        factsSaved: [],
        planMayChange: false,
      }) as unknown as TurnDraft;
    const sent = (likely: string, extra: Record<string, unknown> = {}) => ({
      id: "feed-2",
      kind: "feed",
      earliest: t("13:30"),
      likely,
      latest: Date.parse(likely) > Date.parse(t("14:30")) ? likely : t("14:30"),
      method: "bottle",
      why: "Afternoon bottle.",
      ...extra,
    });
    const feed2 = (d: TurnDraft) => d.rows!.find((r) => r.id === "feed-2")!;

    it("update_plan re-sending the same likely keeps dueAt", async () => {
      const d = draftAt("14:40", [promoted, next]);
      const out = await runTool(d, "update_plan", { rows: [sent(t("14:20"), { dueNow: true })] });
      expect(out.ok).toBe(true);
      expect(feed2(d).dueAt).toBe(t("14:00"));
    });

    it("update_plan keeping it dueNow at likely = now keeps dueAt (same missed feed)", async () => {
      const d = draftAt("14:40", [promoted, next]);
      await runTool(d, "update_plan", { rows: [sent(t("14:40"), { dueNow: true })] });
      expect(feed2(d)).toMatchObject({ likely: t("14:40"), dueAt: t("14:00") });
      expect(feedEndOf(feed2(d))).toEqual(at("15:00"));
    });

    it("update_plan marking a never-promoted past feed dueNow anchors at its old likely", async () => {
      const d = draftAt("15:20", [missed, next]);
      await runTool(d, "update_plan", { rows: [sent(t("15:20"), { dueNow: true })] });
      expect(feed2(d)).toMatchObject({ likely: t("15:20"), dueAt: t("14:00") });
      // The hour ended at 15:00, so syncOverdueFeeds drops dueNow: no revival.
      const synced = syncOverdueFeeds(d.rows!, [lastFeed], null, at("15:20"));
      expect(synced.find((r) => r.id === "feed-2")?.dueNow).toBeUndefined();
    });

    it("update_plan with a genuinely new likely clears dueAt (a new hour)", async () => {
      const d = draftAt("14:40", [promoted, next]);
      await runTool(d, "update_plan", { rows: [sent(t("15:45"))] });
      expect(feed2(d).likely).toBe(t("15:45"));
      expect(feed2(d).dueAt).toBeUndefined();
      expect(feedEndOf(feed2(d))).toEqual(at("16:45"));
    });

    it("update_plan re-sending it at likely = now WITHOUT dueNow after the hour keeps dueAt: no revival", async () => {
      // Promoted at 14:20 (dueAt 14:00); at 15:10 the hour is over and dueNow was stripped.
      const stripped = syncOverdueFeeds([promoted, next], [lastFeed], null, at("15:10"));
      expect(stripped.find((r) => r.id === "feed-2")?.dueNow).toBeUndefined();
      const d = draftAt("15:10", stripped);
      await runTool(d, "update_plan", { rows: [sent(t("15:10"))] });
      expect(feed2(d)).toMatchObject({ likely: t("15:10"), dueAt: t("14:00") });
      const synced = syncOverdueFeeds(d.rows!, [lastFeed], null, at("15:10"));
      expect(synced.find((r) => r.id === "feed-2")?.dueNow).toBeUndefined();
      expect(phaseAt(at("15:10"), synced, [lastFeed])).not.toMatch(/^feed_/);
    });

    it("a never-promoted past feed moved to within 30 min of now keeps its first due time", async () => {
      const d = draftAt("15:10", [missed, next]);
      await runTool(d, "update_plan", { rows: [sent(t("15:30"))] });
      expect(feed2(d)).toMatchObject({ likely: t("15:30"), dueAt: t("14:00") });
      expect(phaseAt(at("15:30"), d.rows!, [lastFeed])).not.toMatch(/^feed_/);
    });

    it("a missed feed moved up to 30 min ahead is never overdue before its new due time (review)", async () => {
      const early = feed("feed-2", "feed", t("11:50"));
      const morningFeed = ev("feed_bottle", t("08:30"));
      const promotedEarly = syncOverdueFeeds([early, next], [morningFeed], null, at("11:55"));
      expect(promotedEarly.find((r) => r.id === "feed-2")).toMatchObject({ dueAt: t("11:50"), dueNow: true });
      const d = draftAt("12:00", promotedEarly);
      (d.context as { events: EventRow[] }).events = [morningFeed];
      await runTool(d, "update_plan", {
        rows: [{ ...sent(t("12:20")), earliest: t("11:20"), latest: t("12:30") }],
      });
      expect(feed2(d)).toMatchObject({ likely: t("12:20"), dueAt: t("11:50") });
      expect(feed2(d).dueNow).toBeUndefined();
      // 12:06: not due yet, so not overdue either (it was feed_overdue with a 12:20 "feed at" target).
      expect(phaseAt(at("12:06"), d.rows!, [morningFeed])).toBe("feed_upcoming");
      // The feed_overdue job never fires before feed_due.
      const jobs = feedJobs(at("12:00"), d.rows!, [morningFeed]).filter((j) => j.includes("feed-2"));
      const fireAt = (kind: string) => jobs.find((j) => j.startsWith(`${kind}:`))?.split("@")[1];
      expect(fireAt("feed_due")).toBe(t("12:20"));
      expect(Date.parse(fireAt("feed_overdue")!)).toBeGreaterThanOrEqual(Date.parse(t("12:20")));
      // Once due at 12:20 it is overdue at once (first due 11:50), and gone at 12:50.
      expect(phaseAt(at("12:20"), d.rows!, [morningFeed])).toBe("feed_overdue");
      expect(phaseAt(at("12:50"), d.rows!, [morningFeed])).not.toMatch(/^feed_/);
    });

    it("a move more than 30 min ahead starts a new hour", async () => {
      const d = draftAt("15:10", [promoted, next]);
      await runTool(d, "update_plan", { rows: [sent(t("15:45"))] });
      expect(feed2(d).dueAt).toBeUndefined();
      expect(feedEndOf(feed2(d))).toEqual(at("16:45"));
    });

    it("the update_plan schema accepts a dueAt copied from currentPlan (no repair round)", () => {
      const parsed = TOOL_ARGS.update_plan.safeParse({
        rows: [sent(t("14:20"), { dueNow: true, dueAt: "2026-12-08T09:00:00-05:00" })],
      });
      expect(parsed.success).toBe(true);
    });

    it("update_plan with a dueAt copied from the plan is accepted, and the server's dueAt wins", async () => {
      const d = draftAt("14:40", [promoted, next]);
      const out = await runTool(d, "update_plan", {
        rows: [sent(t("14:20"), { dueNow: true, dueAt: "2026-12-08T09:00:00.000Z" })],
      });
      expect(out.ok).toBe(true);
      expect(feed2(d).dueAt).toBe(t("14:00"));
      // With no earlier row, a model-sent dueAt is dropped.
      const fresh = draftAt("12:00", [next]);
      const ok = await runTool(fresh, "update_plan", {
        rows: [sent(t("14:00"), { dueAt: t("13:00") })],
      });
      expect(ok.ok).toBe(true);
      expect(feed2(fresh).dueAt).toBeUndefined();
    });

    it("edit_plan_rows: a new likely clears dueAt; editing only why keeps it", async () => {
      const moved = draftAt("14:40", [promoted, next]);
      const out = await runTool(moved, "edit_plan_rows", {
        edits: [{ rowId: "feed-2", earliest: t("15:30"), likely: t("15:45"), latest: t("16:00"), dueNow: false }],
      });
      expect(out.ok).toBe(true);
      expect(feed2(moved).dueAt).toBeUndefined();
      const why = draftAt("14:40", [promoted, next]);
      await runTool(why, "edit_plan_rows", { edits: [{ rowId: "feed-2", why: "Still due." }] });
      expect(feed2(why).dueAt).toBe(t("14:00"));
    });
  });
});

describe("LUL-64: the model sees dueAt in local time", () => {
  it("rowsForModel localizes dueAt and leaves rows without it alone", async () => {
    const { rowsForModel } = await import("./context");
    const promoted: PlanRow = { ...feed("feed-2", "feed", t("19:20")), dueNow: true, dueAt: t("19:00") };
    const [row] = rowsForModel([promoted], "America/New_York");
    expect(row).toMatchObject({ likely: "2026-12-08T14:20:00-05:00", dueAt: "2026-12-08T14:00:00-05:00" });
    const [plain] = rowsForModel([feed("feed-3", "feed", t("19:20"))], "America/New_York");
    expect(plain).not.toHaveProperty("dueAt");
  });
});
