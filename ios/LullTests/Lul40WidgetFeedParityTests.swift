import XCTest
import SwiftUI
@testable import Lull

/// LUL-40: the widgets show the upcoming feed and dream feed as Home's ring centre does, offline, with zero new PII.
@MainActor final class Lul40WidgetFeedParityTests: XCTestCase {
    let w = WidgetSnapshotTests()
    var cal: Calendar { w.cal }
    func t(_ h: Int, _ m: Int = 0, day: Int = 11) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }
    override func setUp() async throws { Fmt.use24hOverride = false }
    override func tearDown() async throws { Fmt.use24hOverride = nil }

    let theo = "9b1d2c3e-0000-4000-8000-0000000000b1"
    var info: BabyDTO { BabyDTO(id: theo, name: "Theo", birthDate: nil, dueDate: nil, feedingTypes: [], dreamFeed: .open) }

    // MARK: fixtures

    /// Asleep at night from 19:30, a dream feed predicted for 22:30 (its reminder ends an hour after, at 23:30), wake by 06:45 next day.
    func asleepDream(feedAt: Date? = nil) -> WidgetBabySnapshot {
        let f = feedAt ?? t(22, 30)
        return WidgetBabySnapshot(id: theo, name: "Theo", colorIndex: 2, phase: "asleep", isNight: true, startedAt: sec(t(19, 30)), idealAt: sec(t(6, 30, day: 12)),
                                  wakeByAt: sec(t(6, 45, day: 12)), nextFeedLabel: "Dream feed ~10:30p", nextFeedAt: sec(f),
                                  nextFeedWindowEndAt: sec(t(23, 30)), nextFeedIsDream: true)
    }
    /// Awake with a nap ideal at 15:35 and a regular feed at `feedAt`.
    func awakeFeed(feedAt: Date, ideal: Date? = nil, night: Bool = false) -> WidgetBabySnapshot {
        WidgetBabySnapshot(id: theo, name: "Theo", colorIndex: 2, phase: "awake", isNight: night, startedAt: sec(t(13, 30)),
                           cueFromAt: ideal.map { sec($0.addingTimeInterval(-900)) }, idealAt: ideal.map(sec), downByAt: ideal.map { sec($0.addingTimeInterval(1500)) },
                           nextFeedLabel: "Next ~4:30p", nextFeedAt: sec(feedAt), nextFeedWindowEndAt: sec(feedAt.addingTimeInterval(3600)))
    }
    func disp(_ b: WidgetBabySnapshot, _ now: Date, updated: Date? = nil) -> WidgetDisplay {
        WidgetDisplay(baby: b, updatedAt: updated ?? t(14, 0), now: now, calendar: cal)
    }

    // MARK: 1. schema

    func testNewKeysAreAllowedAndRoundTrip() throws {
        for k in ["nextFeedAt", "nextFeedWindowEndAt", "nextFeedIsDream", "nextFeedDueAt"] { XCTAssertTrue(WidgetBabySnapshot.allowedKeys.contains(k)) }
        let snap = WidgetSnapshot(updatedAt: sec(t(20)), activeBabyId: theo, babies: [asleepDream()], volumeUnit: "oz")
        let data = try XCTUnwrap(WidgetSnapshotStore.encode(snap))
        XCTAssertEqual(WidgetSnapshotStore.decode(data), snap)
        XCTAssertEqual(WidgetSnapshot.allowedTopKeys, ["schemaVersion", "updatedAt", "activeBabyId", "babies", "volumeUnit"], "LUL-34 stays intact")
    }

    func testUnknownKeyStillRefused() throws {
        let data = try XCTUnwrap(WidgetSnapshotStore.encode(WidgetSnapshot(updatedAt: 1, activeBabyId: theo, babies: [asleepDream()])))
        var top = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var babies = try XCTUnwrap(top["babies"] as? [[String: Any]])
        babies[0]["nextFeedNote"] = "x"; top["babies"] = babies
        XCTAssertNil(WidgetSnapshotStore.decode(try JSONSerialization.data(withJSONObject: top)))
    }

    func testOlderFileWithoutTheKeysDecodesWithNil() throws {
        var base = asleepDream(); base.nextFeedAt = nil; base.nextFeedWindowEndAt = nil; base.nextFeedIsDream = nil; base.nextFeedDueAt = nil
        let data = try XCTUnwrap(WidgetSnapshotStore.encode(WidgetSnapshot(updatedAt: 1, activeBabyId: theo, babies: [base])))
        let top = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let baby = try XCTUnwrap((top["babies"] as? [[String: Any]])?.first)
        for k in ["nextFeedAt", "nextFeedWindowEndAt", "nextFeedIsDream", "nextFeedDueAt"] { XCTAssertNil(baby[k], "an older file has no \(k)") }
        let s = try XCTUnwrap(WidgetSnapshotStore.decode(data))
        XCTAssertNil(s.babies[0].nextFeedAt); XCTAssertNil(s.babies[0].nextFeedWindowEndAt); XCTAssertNil(s.babies[0].nextFeedIsDream)
    }

    func testClearingPlanDerivedStripsEveryFeedField() {
        var full = asleepDream(); full.nextFeedDueAt = sec(t(22, 10))
        let b = full.clearingPlanDerived()
        XCTAssertNil(b.nextFeedAt); XCTAssertNil(b.nextFeedWindowEndAt); XCTAssertNil(b.nextFeedIsDream); XCTAssertNil(b.nextFeedLabel)
        XCTAssertNil(b.nextFeedDueAt)
    }

    // MARK: 2. builder

    func dreamPlan(likely: Date = Date(timeIntervalSince1970: 0)) -> PlanDTO {
        let l = likely.timeIntervalSince1970 == 0 ? t(22, 30) : likely
        let row = PlanRow(id: "d1", kind: PlanKind.dreamFeed, earliest: l.addingTimeInterval(-900), likely: l, latest: l.addingTimeInterval(1200))
        return PlanDTO(rows: [row], dayStart: t(7), createdAt: t(13))
    }
    func build(_ info: BabyDTO? = nil, events: [EventDTO] = [], plan: PlanDTO?, now: Date, free: Bool = false) -> WidgetBabySnapshot {
        WidgetSnapshotBuilder.baby(info: info ?? self.info, colorIndex: 2, events: events, plan: plan, now: now, calendar: cal, isFree: free)
    }

    func testBuilderIncludesAnOpenDreamFeed() {
        // asleep for the night since 7:30 PM (LUL-49: a dream feed shows only by night)
        let night = EventDTO(id: "n1", type: EventKind.sleep, start: t(19, 30), updatedAt: t(19, 30))
        let b = build(events: [night], plan: dreamPlan(), now: t(21))
        XCTAssertTrue(b.isNight)
        XCTAssertEqual(b.nextFeedLabel, "Dream feed ~10:30p")
        XCTAssertEqual(b.nextFeedAt, sec(t(22, 30)))
        XCTAssertEqual(b.nextFeedIsDream, true)
        XCTAssertEqual(b.nextFeedWindowEndAt, sec(t(23, 30)), "an hour after its time (LUL-64)")
        XCTAssertNil(b.nextFeedDueAt, "no dueAt: nothing more written")
    }

    /// Asleep for the night since 7:30 PM: the omission paths below are tested by night (LUL-49 drops every dream feed by day).
    var nightSleep: EventDTO { EventDTO(id: "n1", type: EventKind.sleep, start: t(19, 30), updatedAt: t(19, 30)) }

    func testBuilderOmitsDreamFeedWhenNotOpen() {
        XCTAssertTrue(build(events: [nightSleep], plan: dreamPlan(), now: t(21)).isNight)
        XCTAssertNotNil(build(events: [nightSleep], plan: dreamPlan(), now: t(21)).nextFeedAt, "control: open, by night")
        var off = info; off.dreamFeed = .off
        XCTAssertNil(build(off, events: [nightSleep], plan: dreamPlan(), now: t(21)).nextFeedAt)
        off.dreamFeed = nil
        XCTAssertNil(build(off, events: [nightSleep], plan: dreamPlan(), now: t(21)).nextFeedLabel)
    }

    func testBuilderOmitsSkippedLoggedPastWindowAndFree() {
        let skip = EventDTO(id: "s", type: EventKind.decision, start: t(21, 40), payload: ["choice": .string("skip"), "promptId": .string("d1:dream_feed"), "category": .string("DREAM_FEED")], updatedAt: t(21, 40))
        for now in [t(22, 0), t(22, 45), t(23, 30), t(21)] {
            XCTAssertTrue(build(events: [nightSleep], plan: dreamPlan(), now: now).isNight, "by night at \(now)")
        }
        XCTAssertNotNil(build(events: [nightSleep], plan: dreamPlan(), now: t(22, 0)).nextFeedAt, "control: not skipped")
        XCTAssertNil(build(events: [nightSleep, skip], plan: dreamPlan(), now: t(22, 0)).nextFeedAt, "skipped")
        let fed = EventDTO(id: "f", type: EventKind.bottle, start: t(22, 20), updatedAt: t(22, 20))
        XCTAssertNotNil(build(events: [nightSleep], plan: dreamPlan(), now: t(22, 45)).nextFeedAt, "control: not logged")
        XCTAssertNil(build(events: [nightSleep, fed], plan: dreamPlan(), now: t(22, 45)).nextFeedAt, "already logged")
        XCTAssertNotNil(build(events: [nightSleep], plan: dreamPlan(), now: t(23, 29)).nextFeedAt, "control: inside the hour")
        XCTAssertNil(build(events: [nightSleep], plan: dreamPlan(), now: t(23, 30)).nextFeedAt, "past its window: an hour after its time")
        XCTAssertNil(build(events: [nightSleep], plan: dreamPlan(), now: t(21), free: true).nextFeedAt, "free")
        XCTAssertNil(build(events: [nightSleep], plan: dreamPlan(), now: t(21), free: true).nextFeedLabel)
    }

    func testBuilderPicksTheDueFeedElseTheSoonest() {
        let a = PlanRow(id: "a", kind: PlanKind.feed, earliest: t(15), likely: t(16), latest: t(16, 30))
        let b = PlanRow(id: "b", kind: PlanKind.feed, earliest: t(18), likely: t(19), latest: t(19, 30))
        let plan = PlanDTO(rows: [b, a], dayStart: t(7), createdAt: t(13))
        XCTAssertEqual(build(plan: plan, now: t(14)).nextFeedLabel, "Next ~4:00p")
        let due = build(plan: plan, now: t(16, 10))
        XCTAssertEqual(due.nextFeedAt, sec(t(16))); XCTAssertNil(due.nextFeedIsDream)
    }

    /// LUL-64: the widget's feed ends an hour after it was due (`LiveActivityProjection.feedEnd`), at `dueAt` when the server promoted it.
    func testTheFeedEndsAnHourAfterItWasDueAndTheTimelineFlipsThere() throws {
        let row = PlanRow(id: "a", kind: PlanKind.feed, earliest: t(15, 30), likely: t(16), latest: t(16, 30))
        let b = build(plan: PlanDTO(rows: [row], dayStart: t(7), createdAt: t(13)), now: t(16, 10))
        XCTAssertEqual(b.nextFeedAt, sec(t(16)))
        XCTAssertEqual(b.nextFeedWindowEndAt, sec(t(17)), "likely + 3600 (it was latest + 2 h)")
        XCTAssertNil(b.nextFeedDueAt)
        XCTAssertTrue(WidgetDisplay.boundaries(b, updatedAt: t(16, 10), now: t(16, 10)).contains(t(17)))
        XCTAssertNotNil(WidgetDisplay.activeFeed(b, now: t(16, 59)))
        XCTAssertNil(WidgetDisplay.activeFeed(b, now: t(17)), "the end of its window")
        // a file without the end (an older build's) falls back to an hour after its time too
        var old = b; old.nextFeedWindowEndAt = nil
        XCTAssertNil(WidgetDisplay.activeFeed(old, now: t(17)))
        XCTAssertTrue(WidgetDisplay.boundaries(old, updatedAt: t(16, 10), now: t(16, 10)).contains(t(17)))

        // promoted to "Feed now": the end and the overdue state are anchored at its first due time
        var promoted = row; promoted.likely = t(16); promoted.dueNow = true; promoted.dueAt = t(15, 40)
        let p = build(plan: PlanDTO(rows: [promoted], dayStart: t(7), createdAt: t(16)), now: t(16))
        XCTAssertEqual(p.nextFeedAt, sec(t(16)))
        XCTAssertEqual(p.nextFeedDueAt, sec(t(15, 40)))
        XCTAssertEqual(p.nextFeedWindowEndAt, sec(t(16, 40)), "dueAt + 3600")
        XCTAssertEqual(WidgetDisplay.activeFeed(p, now: t(16, 5))?.isOverdue, true, "dueAt + 15 has passed and it is due")
        XCTAssertEqual(WidgetDisplay.activeFeed(b, now: t(16, 5))?.isOverdue, false, "without dueAt: likely + 15")
        XCTAssertNil(WidgetDisplay.activeFeed(p, now: t(16, 40)))
        XCTAssertTrue(WidgetDisplay.boundaries(p, updatedAt: t(16), now: t(15, 50)).contains(t(16, 40)))
    }

    // MARK: 3. display parity (awake)

    func testAwakeFeedWithinTheHourWinsOverALaterNap() {
        let b = awakeFeed(feedAt: t(15, 0), ideal: t(15, 35))
        let d = disp(b, t(14, 30))
        XCTAssertEqual(d.phaseLabel, "Feed in"); XCTAssertEqual(d.symbol, "drop.fill"); XCTAssertEqual(d.clock, .countDown(to: t(15, 0)))
        XCTAssertEqual(d.targetLabel, "Feed 3:00p"); XCTAssertEqual(d.tint, .mint)
    }
    func testAwakeTieGoesToSleep() {
        XCTAssertEqual(disp(awakeFeed(feedAt: t(15, 35), ideal: t(15, 35)), t(14, 45)).phaseLabel, "Nap in")
        XCTAssertEqual(disp(awakeFeed(feedAt: t(15, 40), ideal: t(15, 35)), t(14, 45)).phaseLabel, "Nap in")
    }
    func testAwakeFeedBeyondAnHourStaysAwake() {
        XCTAssertEqual(disp(awakeFeed(feedAt: t(17, 0)), t(14, 30)).phaseLabel, "Awake")
    }
    func testAwakeOverdueSleepWinsOverDueFeed() {
        let b = awakeFeed(feedAt: t(15, 0), ideal: t(15, 35))
        let d = disp(b, t(15, 40))
        XCTAssertEqual(d.phaseLabel, "Nap now")
    }
    func testAwakeDueAndOverdueFeed() {
        let b = awakeFeed(feedAt: t(15, 0), ideal: t(17, 0))
        let due = disp(b, t(15, 5))
        XCTAssertEqual(due.phaseLabel, "Feed now"); XCTAssertEqual(due.tint, .sand); XCTAssertEqual(due.targetLabel, "Due 3:00p"); XCTAssertEqual(due.track, .solid)
        XCTAssertEqual(due.clock, .countUp(from: t(13, 30)))
        let late = disp(b, t(15, 20))
        XCTAssertEqual(late.phaseLabel, "Feed overdue"); XCTAssertEqual(late.tint, .overdue)
        XCTAssertEqual(late.clock, .countUp(from: t(15, 0))); XCTAssertEqual(late.targetLabel, "Was due 3:00p")
    }
    func testAwakeNightFeedHasNoSleepRival() {
        XCTAssertEqual(disp(awakeFeed(feedAt: t(15, 30), night: true), t(15, 0)).phaseLabel, "Feed in")
    }

    // MARK: asleep

    func testAsleepDreamFeedCountdownKeepsIsAsleep() {
        let d = disp(asleepDream(), t(22, 5), updated: t(20))
        XCTAssertEqual(d.phaseLabel, "Dream feed in"); XCTAssertEqual(d.kind, .asleep); XCTAssertTrue(d.isAsleep)
        XCTAssertEqual(d.targetLabel, "Dream feed 10:30p"); XCTAssertEqual(d.clock, .countDown(to: t(22, 30)))
        XCTAssertEqual(d.nextFeedLine, "Dream feed ~10:30p")
    }
    func testAsleepDreamFeedNowAndOverdueKeepIsAsleep() {
        let now = disp(asleepDream(), t(22, 35), updated: t(20))
        XCTAssertEqual(now.phaseLabel, "Dream feed now"); XCTAssertTrue(now.isAsleep); XCTAssertEqual(now.targetLabel, "Due 10:30p")
        XCTAssertEqual(now.clock, .countUp(from: t(19, 30)))
        let late = disp(asleepDream(), t(22, 50), updated: t(20))
        XCTAssertEqual(late.phaseLabel, "Dream feed overdue"); XCTAssertTrue(late.isAsleep); XCTAssertEqual(late.tint, .overdue)
    }
    func testAsleepFarFeedStaysAsleep() {
        let d = disp(asleepDream(), t(21), updated: t(20))
        XCTAssertEqual(d.phaseLabel, "Asleep"); XCTAssertTrue(d.isAsleep)
    }
    func testAsleepWakeDueWinsOverFeed() {
        var b = asleepDream(feedAt: t(6, 0, day: 12)); b.nextFeedWindowEndAt = sec(t(9, 0, day: 12))
        let d = disp(b, t(6, 50, day: 12), updated: t(20))
        XCTAssertEqual(d.phaseLabel, "Wake now")
    }
    func testAsleepWakeTieGoesToWake() {
        var b = asleepDream(feedAt: t(6, 45, day: 12)); b.nextFeedWindowEndAt = sec(t(9, 0, day: 12))
        XCTAssertEqual(disp(b, t(6, 10, day: 12), updated: t(20)).phaseLabel, "Wake in")
        var c = b; c.nextFeedAt = sec(t(6, 30, day: 12))
        XCTAssertEqual(disp(c, t(6, 10, day: 12), updated: t(20)).phaseLabel, "Dream feed in")
    }
    func testDaytimeNapWithWakeWithinAnHourSuppressesRegularFeed() {
        var b = WidgetBabySnapshot(id: theo, name: "Theo", colorIndex: 1, phase: "asleep", startedAt: sec(t(14, 10)), idealAt: sec(t(15, 30)), wakeByAt: sec(t(15, 40)),
                                   nextFeedAt: sec(t(15, 10)), nextFeedWindowEndAt: sec(t(18)), nextFeedIsDream: nil)
        XCTAssertEqual(disp(b, t(14, 50)).phaseLabel, "Wake in", "a regular feed waits for the wake")
        XCTAssertEqual(disp(b, t(15, 15)).phaseLabel, "Wake in", "also when due")
        b.nextFeedIsDream = true
        XCTAssertEqual(disp(b, t(14, 50)).phaseLabel, "Wake in", "LUL-49: a dream feed by day (an older file's) never counts during a nap")
        XCTAssertNil(disp(b, t(14, 50)).nextFeedLine)
        // wake further than an hour: the regular feed shows
        var far = b; far.nextFeedIsDream = nil; far.wakeByAt = sec(t(17)); far.idealAt = sec(t(17))
        XCTAssertEqual(disp(far, t(14, 50)).phaseLabel, "Feed in")
    }

    // MARK: 4. timeline

    func testTimelineEmitsAllFourFeedBoundariesAndFlipsOffline() {
        let b = asleepDream()
        let updated = t(20)
        let marks = WidgetDisplay.boundaries(b, updatedAt: updated, now: t(20, 5))
        for m in [t(21, 30), t(22, 30), t(22, 45), t(23, 30)] { XCTAssertTrue(marks.contains(m), "\(m)") }
        let tl = WidgetDisplay.timeline(baby: b, updatedAt: updated, now: t(20, 5), calendar: cal)
        XCTAssertEqual(tl.policy, .never)
        func word(_ d: Date) -> String { tl.entries.last(where: { $0.date <= d })!.display.phaseLabel }
        XCTAssertEqual(word(t(20, 10)), "Asleep")
        XCTAssertEqual(word(t(21, 31)), "Dream feed in")
        XCTAssertEqual(word(t(22, 31)), "Dream feed now")
        XCTAssertEqual(word(t(22, 46)), "Dream feed overdue")
        let after = t(23, 31)
        XCTAssertEqual(word(after), "Asleep")
        XCTAssertNil(tl.entries.last(where: { $0.date <= after })!.display.nextFeedLine, "an expired line never lingers")
        XCTAssertNotNil(tl.entries.last(where: { $0.date <= t(22, 46) })!.display.nextFeedLine)
    }

    func testBoundariesAreFilteredToBetweenNowAndStale() {
        let b = asleepDream()
        let marks = WidgetDisplay.boundaries(b, updatedAt: t(20), now: t(22, 40))
        XCTAssertFalse(marks.contains(t(21, 30))); XCTAssertFalse(marks.contains(t(22, 30)))
        let stale = WidgetDisplay.staleDate(b, updatedAt: t(20))
        XCTAssertTrue(marks.allSatisfy { $0 <= stale })
    }

    func testNoFeedAsleepBabyStillFlipsOfflineAroundTheWake() {
        var b = asleepDream(); b.nextFeedAt = nil; b.nextFeedWindowEndAt = nil; b.nextFeedIsDream = nil; b.nextFeedLabel = nil
        let wake = t(6, 45, day: 12), updated = t(20)
        let marks = WidgetDisplay.boundaries(b, updatedAt: updated, now: t(20, 5))
        for m in [wake.addingTimeInterval(-3600), wake, wake.addingTimeInterval(7200)] { XCTAssertTrue(marks.contains(m), "\(m)") }
        let tl = WidgetDisplay.timeline(baby: b, updatedAt: updated, now: t(20, 5), calendar: cal)
        func word(_ d: Date) -> String { tl.entries.last(where: { $0.date <= d })!.display.phaseLabel }
        XCTAssertEqual(word(t(22)), "Asleep")
        XCTAssertEqual(word(t(5, 50, day: 12)), "Wake in")
        XCTAssertEqual(word(t(6, 50, day: 12)), "Wake now")
        XCTAssertEqual(word(t(8, 50, day: 12)), "Asleep")
    }

    func testAnOverdueWakeExpiresAfterTwoHoursAndLetsADueFeedShow() {
        var b = asleepDream(feedAt: t(7, 30, day: 12)); b.nextFeedIsDream = nil; b.nextFeedWindowEndAt = sec(t(12, 0, day: 12))
        XCTAssertEqual(disp(b, t(7, 40, day: 12), updated: t(20)).phaseLabel, "Wake now", "the wake still wins inside its 2 h")
        let d = disp(b, t(9, 0, day: 12), updated: t(20))
        XCTAssertEqual(d.phaseLabel, "Feed overdue"); XCTAssertEqual(d.targetLabel, "Was due 7:30a")
    }

    func testAFeedingBabysExpiredNextFeedLineClearsOffline() {
        var b = asleepDream(); b.phase = "feeding"; b.startedAt = sec(t(22, 10)); b.nextFeedLabel = "Next ~10:30p"
        let end = t(23, 30)
        XCTAssertTrue(WidgetDisplay.boundaries(b, updatedAt: t(22, 10), now: t(22, 20)).contains(end))
        XCTAssertEqual(disp(b, end.addingTimeInterval(-60), updated: t(22, 10)).nextFeedLine, "Next ~10:30p")
        XCTAssertNil(disp(b, end.addingTimeInterval(60), updated: t(22, 10)).nextFeedLine)
    }

    func testBuilderBorrowsTheBedtimeRowsWakeAtNightAndNeverLeaksPutDownLatest() {
        let bed = PlanRow(id: "b", kind: PlanKind.bedtime, earliest: t(19), likely: t(19, 30), latest: t(20, 15),
                          gradient: Gradient(cueFrom: t(19), idealDown: t(19, 30), mustDownBy: t(20, 10), shouldWakeBy: t(6, 30, day: 12), mustWakeBy: t(6, 50, day: 12)))
        let plan = PlanDTO(rows: [bed], dayStart: t(7), createdAt: t(13))
        let open = EventDTO(id: "o", type: EventKind.sleep, start: t(19, 40), end: nil, updatedAt: t(19, 40))
        let b = build(events: [open], plan: plan, now: t(21))
        XCTAssertEqual(b.phaseKind, .asleep)
        XCTAssertEqual(b.wakeByAt, sec(t(6, 30, day: 12)), "shouldWakeBy first, as Home's ring centre")
        XCTAssertEqual(b.idealAt, sec(t(6, 30, day: 12)))
        XCTAssertNotEqual(b.wakeByAt, sec(t(20, 15)), "never the put-down latest")
        XCTAssertNotEqual(b.idealAt, sec(t(20, 15)))
        // the same sleep with only a must-wake falls back to it
        var g = Gradient(idealDown: t(19, 30), mustWakeBy: t(6, 50, day: 12)); g.shouldWakeBy = nil
        var bed2 = bed; bed2.gradient = g
        XCTAssertEqual(build(events: [open], plan: PlanDTO(rows: [bed2], dayStart: t(7), createdAt: t(13)), now: t(21)).wakeByAt, sec(t(6, 50, day: 12)))
    }

    // MARK: 5. CISO redaction

    func testRedactedVoiceOverOmitsNameAndTargetOnCircularAndInline() {
        let d = disp(asleepDream(), t(22, 5), updated: t(20))
        let redacted = d.spoken(includingName: false, includingTarget: false)
        XCTAssertEqual(redacted, "Dream feed soon", "LUL-79: the redacted line reads no number, so \"soon\", not \"in\"")
        XCTAssertFalse(redacted.contains("Theo")); XCTAssertFalse(redacted.contains("10:30"))
        XCTAssertTrue(d.spoken(includingName: false, includingTarget: true).contains("10:30p"))
    }

    func testCircularAndInlineReadRedactionAndTheTimerIsPrivacySensitive() throws {
        let root = #filePath.replacingOccurrences(of: "LullTests/Lul40WidgetFeedParityTests.swift", with: "")
        let s = try String(contentsOfFile: root + "LullWidgetShared/LullWidgetViews.swift", encoding: .utf8)
        let circ = String(s[try XCTUnwrap(s.range(of: "struct LullLockCircularView")).lowerBound..<(try XCTUnwrap(s.range(of: "struct LullLockRectangularView")).lowerBound)])
        let inline = String(s[try XCTUnwrap(s.range(of: "struct LullLockInlineView")).lowerBound...])
        for v in [circ, inline] {
            XCTAssertTrue(v.contains("@Environment(\\.redactionReasons) private var redaction"))
            XCTAssertTrue(v.contains("display.spoken(includingName: false, includingTarget: !redaction.contains(.privacy))"))
            XCTAssertFalse(v.contains("babyName"))
        }
        XCTAssertTrue(circ.contains(".privacySensitive()"))
    }
}
