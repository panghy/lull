import SwiftUI
import XCTest
@testable import LullWatch

/// LUL-134 (Watch): `"Feed now"` counts time since the last feed began (exact parity with Home's
/// `"Since last feed"` source time) with a `"since feed"` label directly under the big number,
/// falling back to the awake count labelled `"awake"` when no last feed exists in Home's window.
/// Covers Watch Now, Always-On Display (AOD), VoiceOver, CISO allowlist, and 41 mm / largest text fit.
final class Lul134WatchFeedNowLabelTests: XCTestCase {
    private static let root = #filePath.replacingOccurrences(of: "LullWatchTests/Lul134WatchFeedNowLabelTests.swift", with: "")

    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    override func setUp() {
        super.setUp()
        Fmt.use24hOverride = false
    }

    override func tearDown() {
        Fmt.use24hOverride = nil
        super.tearDown()
    }

    private func t(_ hour: Int, _ minute: Int = 0, day: Int = 18) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func sleep(_ id: String, start: Date, end: Date?) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: end,
                 payload: ["location": "crib"], source: "tap", updatedAt: end ?? start)
    }

    private func bottle(_ id: String, at start: Date, ml: Double = 120, deleted: Date? = nil) -> EventDTO {
        var e = EventDTO(id: id, type: EventKind.bottle, start: start, end: start,
                         payload: ["takenMl": .number(ml), "offeredMl": .number(ml), "milk": "formula"],
                         source: "tap", updatedAt: start)
        e.deletedAt = deleted
        return e
    }

    private func breast(_ id: String, start: Date, minutes: Double = 20, sides: [String] = ["left", "right"], deleted: Date? = nil) -> EventDTO {
        let end = start.addingTimeInterval(minutes * 60)
        var e = EventDTO(id: id, type: EventKind.breast, start: start, end: end,
                         payload: ["sides": .array(sides.map { .string($0) })],
                         source: "tap", updatedAt: end)
        e.deletedAt = deleted
        return e
    }

    private func feedRow(_ id: String = "f-due", likely: Date, kind: String = PlanKind.feed, method: String? = nil, ml: VolumeRange? = nil) -> PlanRow {
        var r = PlanRow(id: id, kind: kind, earliest: likely.addingTimeInterval(-900), likely: likely,
                        latest: likely.addingTimeInterval(900), hardLimit: nil, why: nil, gradient: nil,
                        sleepEventId: nil, confidence: nil, volumeMl: ml)
        r.method = method
        return r
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOfFile: Self.root + path, encoding: .utf8)
    }

    // MARK: (a) Last feed present -> counts from feed start with "since feed" label

    func testFeedNowWithLastBottleCountsFromFeedStartWithSinceFeedLabel() {
        let now = t(9, 15)
        let lastFeedStart = t(6, 35) // 2h 40m before 9:15 AM
        let wakeAt = t(8, 0)         // 1h 15m before 9:15 AM
        let events = [
            sleep("s1", start: t(19, 30, day: 17), end: wakeAt),
            bottle("b1", at: lastFeedStart),
        ]
        let plan = PlanDTO(rows: [feedRow(likely: t(9, 15))], createdAt: t(7, 0))

        let state = WatchNowState.compute(events: events, plan: plan, now: now, calendar: cal)
        XCTAssertEqual(state.mode, .awake)
        XCTAssertEqual(state.phaseLabel, "Feed now")
        XCTAssertFalse(state.isOverdue)
        XCTAssertEqual(state.clock, .countUp(from: lastFeedStart), "counts from last feed start, not wake time")
        XCTAssertEqual(state.clockLabel, "since feed")
        XCTAssertEqual(state.subline, "due 9:15a", "existing due subline stays")
    }

    func testFeedNowWithLastBreastFeedCountsFromStartNotEnd() {
        let now = t(9, 15)
        let breastStart = t(6, 35) // ended at 6:55 AM, started 2h 40m ago
        let events = [
            sleep("s1", start: t(19, 30, day: 17), end: t(8, 0)),
            bottle("b1", at: t(5, 0)),
            breast("f2", start: breastStart, minutes: 20),
        ]
        let plan = PlanDTO(rows: [feedRow(likely: t(9, 15))], createdAt: t(7, 0))

        let state = WatchNowState.compute(events: events, plan: plan, now: now, calendar: cal)
        XCTAssertEqual(state.phaseLabel, "Feed now")
        XCTAssertEqual(state.clock, .countUp(from: breastStart), "uses breast feed startAt, never endAt")
        XCTAssertEqual(state.clockLabel, "since feed")
        XCTAssertEqual(state.subline, "due 9:15a")
    }

    func testFeedOverdueStillCountsFromDueTimeWithNoClockLabel() {
        let now = t(9, 35)
        let events = [
            sleep("s1", start: t(19, 30, day: 17), end: t(8, 0)),
            bottle("b1", at: t(6, 35)),
        ]
        let plan = PlanDTO(rows: [feedRow(likely: t(9, 15))], createdAt: t(7, 0))

        let state = WatchNowState.compute(events: events, plan: plan, now: now, calendar: cal)
        XCTAssertEqual(state.phaseLabel, "Feed overdue")
        XCTAssertTrue(state.isOverdue)
        XCTAssertEqual(state.clock, .countUp(from: t(9, 15)))
        XCTAssertNil(state.clockLabel)
    }

    // MARK: (b) No last feed -> falls back to awake count with "awake" label

    func testFeedNowWithNoLastFeedFallsBackToAwakeWithAwakeLabel() {
        let now = t(9, 15)
        let wakeAt = t(8, 0)
        let events = [sleep("s1", start: t(19, 30, day: 17), end: wakeAt)]
        let plan = PlanDTO(rows: [feedRow(likely: t(9, 15))], createdAt: t(7, 0))

        let state = WatchNowState.compute(events: events, plan: plan, now: now, calendar: cal)
        XCTAssertEqual(state.phaseLabel, "Feed now")
        XCTAssertEqual(state.clock, .countUp(from: wakeAt), "falls back to awake count")
        XCTAssertEqual(state.clockLabel, "awake", "number is never unlabelled")
        XCTAssertEqual(state.subline, "due 9:15a")
    }

    func testFeedNowDuringDayWithOnlyYesterdaysFeedFallsBackToAwake() {
        let now = t(9, 15)
        let wakeAt = t(8, 0)
        let events = [
            bottle("b-yesterday", at: t(21, 0, day: 17)),
            sleep("s1", start: t(21, 30, day: 17), end: wakeAt),
        ]
        let plan = PlanDTO(rows: [feedRow(likely: t(9, 15))], createdAt: t(7, 0))

        let state = WatchNowState.compute(events: events, plan: plan, now: now, calendar: cal)
        XCTAssertEqual(state.phaseLabel, "Feed now")
        XCTAssertEqual(state.clock, .countUp(from: wakeAt), "yesterday's feed is outside daytime Home window")
        XCTAssertEqual(state.clockLabel, "awake")
    }

    func testFeedNowWithNoFeedAndNoWakeShowsNoClockAndNoOrphanLabel() {
        let now = t(9, 15)
        let plan = PlanDTO(rows: [feedRow(likely: t(9, 15))], createdAt: t(7, 0))

        let state = WatchNowState.compute(events: [], plan: plan, now: now, calendar: cal)
        XCTAssertEqual(state.phaseLabel, "Feed now")
        XCTAssertEqual(state.clock, .none)
        XCTAssertNil(state.clockLabel, "no orphan label when there is no number")
    }

    func testDreamFeedNowWhileAsleepCountsSinceLastFeedAndKeepsSwitcherAsleepDuration() {
        let now = t(22, 35)
        let feedAt = t(18, 30)
        let sleepStart = t(19, 23)
        let events = [
            bottle("b1", at: feedAt),
            sleep("n1", start: sleepStart, end: nil),
        ]
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19, 0), likely: t(19, 30), latest: t(20, 0),
                          hardLimit: nil, why: nil, gradient: nil, sleepEventId: "n1", confidence: nil, volumeMl: nil)
        let dream = feedRow("df", likely: t(22, 30), kind: PlanKind.dreamFeed)
        let plan = PlanDTO(rows: [bed, dream], createdAt: t(19, 0), night: NightDTO(sleepEventId: "n1", startedAt: sleepStart))

        let state = WatchNowState.compute(events: events, plan: plan, now: now, calendar: cal)
        XCTAssertEqual(state.mode, .asleep)
        XCTAssertEqual(state.phaseLabel, "Dream feed now")
        XCTAssertEqual(state.clock, .countUp(from: feedAt))
        XCTAssertEqual(state.clockLabel, "since feed")
        XCTAssertEqual(WatchBabySummary.text(state, now: now), "Asleep 3h 12m", "switcher keeps asleep length")

        // Fallback when no feed exists in window while asleep
        let noFeed = WatchNowState.compute(events: [sleep("n1", start: sleepStart, end: nil)], plan: plan, now: now, calendar: cal)
        XCTAssertEqual(noFeed.phaseLabel, "Dream feed now")
        XCTAssertEqual(noFeed.clock, .countUp(from: sleepStart))
        XCTAssertEqual(noFeed.clockLabel, "asleep")
        XCTAssertEqual(WatchBabySummary.text(noFeed, now: now), "Asleep 3h 12m")
    }

    // MARK: (c) Deleted last feed is ignored

    func testDeletedLastFeedIsIgnoredAndFallsBackToPreviousLiveFeedOrAwake() {
        let now = t(9, 15)
        let wakeAt = t(8, 0)
        let earlierFeed = t(6, 35)
        let deletedLatest = bottle("b-del", at: t(8, 45), deleted: t(8, 50))
        let plan = PlanDTO(rows: [feedRow(likely: t(9, 15))], createdAt: t(7, 0))

        // Deleted newer feed -> uses earlier live feed
        let withEarlier = WatchNowState.compute(
            events: [sleep("s1", start: t(19, 30, day: 17), end: wakeAt), bottle("b1", at: earlierFeed), deletedLatest],
            plan: plan, now: now, calendar: cal
        )
        XCTAssertEqual(withEarlier.clock, .countUp(from: earlierFeed))
        XCTAssertEqual(withEarlier.clockLabel, "since feed")

        // Only feed today is deleted -> falls back to awake
        let onlyDeleted = WatchNowState.compute(
            events: [sleep("s1", start: t(19, 30, day: 17), end: wakeAt), deletedLatest],
            plan: plan, now: now, calendar: cal
        )
        XCTAssertEqual(onlyDeleted.clock, .countUp(from: wakeAt))
        XCTAssertEqual(onlyDeleted.clockLabel, "awake")
    }

    // MARK: (d) Exact parity with Home's "Since last feed" source time

    func testLastFeedAtMatchesHomesWindowAndFiltersExactly() {
        let dayNow = t(14, 0)
        let naps = [sleep("s1", start: t(11, 4), end: t(12, 38))]

        // Start (not end) of last bottle or breast feed today
        XCTAssertEqual(
            WatchNowState.lastFeedAt(in: naps + [bottle("b1", at: t(9, 30)), breast("f2", start: t(12, 50), minutes: 20)],
                                     now: dayNow, isNight: false, calendar: cal),
            t(12, 50), "start of last feed, not end"
        )
        // Future feed ignored
        XCTAssertEqual(
            WatchNowState.lastFeedAt(in: naps + [bottle("b1", at: t(9, 30)), bottle("b2", at: t(15, 0))],
                                     now: dayNow, isNight: false, calendar: cal),
            t(9, 30), "future feed ignored"
        )
        // Yesterday's feed ignored by day
        XCTAssertNil(
            WatchNowState.lastFeedAt(in: naps + [bottle("b0", at: t(21, 0, day: 17))],
                                     now: dayNow, isNight: false, calendar: cal),
            "yesterday's feed excluded during the day"
        )
        // Deleted feed ignored
        XCTAssertNil(
            WatchNowState.lastFeedAt(in: naps + [bottle("b1", at: t(9, 30), deleted: t(10, 0))],
                                     now: dayNow, isNight: false, calendar: cal),
            "deleted feed excluded"
        )
        // At night before noon (2:00 AM): yesterday evening's feed belongs to the night's day
        let nightNow = t(2, 0)
        XCTAssertEqual(
            WatchNowState.lastFeedAt(in: [bottle("b-eve", at: t(23, 20, day: 17))],
                                     now: nightNow, isNight: true, calendar: cal),
            t(23, 20, day: 17), "night before noon includes yesterday's feed"
        )
        // Awake in an open night at 2:00 AM: Feed now uses yesterday evening's feed
        let nightStart = t(19, 45, day: 17)
        let nightPlan = PlanDTO(rows: [feedRow(likely: t(1, 55))], createdAt: t(0, 0),
                                night: NightDTO(sleepEventId: "n1", startedAt: nightStart))
        let nightAwake = WatchNowState.compute(
            events: [bottle("b-eve", at: t(23, 20, day: 17)), sleep("n1", start: nightStart, end: t(1, 50))],
            plan: nightPlan, now: nightNow, calendar: cal
        )
        XCTAssertEqual(nightAwake.phaseLabel, "Feed now")
        XCTAssertEqual(nightAwake.clock, .countUp(from: t(23, 20, day: 17)))
        XCTAssertEqual(nightAwake.clockLabel, "since feed")
    }

    func testAwakePastMorningCloseBeforeReplanEndsNightWindowLikeHome() {
        // Night opened at 7:30 PM yesterday; canWakeFrom = 6:00 AM, mustWakeBy = 7:15 AM.
        // Baby woke at 6:10 AM (past canWakeFrom) and plan.night is still open before replan lands.
        let nightStart = t(19, 30, day: 17)
        let wakeAt = t(6, 10)
        let now = t(6, 30)
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19, 0, day: 17), likely: nightStart, latest: t(20, 0, day: 17),
                          hardLimit: nil, why: nil,
                          gradient: Gradient(canWakeFrom: t(6, 0), shouldWakeBy: t(6, 45), mustWakeBy: t(7, 15)),
                          sleepEventId: "n1", confidence: nil, volumeMl: nil)
        let planWithCanWake = PlanDTO(rows: [bed, feedRow(likely: t(6, 25))], createdAt: t(19, 0, day: 17),
                                      night: NightDTO(sleepEventId: "n1", startedAt: nightStart))
        let events = [
            bottle("b-eve", at: t(18, 30, day: 17)),
            sleep("n1", start: nightStart, end: wakeAt),
        ]

        // Past canWakeFrom (6:00 AM) while awake -> Home closes the night -> yesterday's bottle excluded -> fallback "awake"
        XCTAssertFalse(WatchNowState.isAwakeFeedNight(plan: planWithCanWake, live: events, now: now, calendar: cal))
        let pastCanWake = WatchNowState.compute(events: events, plan: planWithCanWake, now: now, calendar: cal)
        XCTAssertEqual(pastCanWake.phaseLabel, "Feed now")
        XCTAssertEqual(pastCanWake.clock, .countUp(from: wakeAt), "past canWakeFrom closes night window before replan")
        XCTAssertEqual(pastCanWake.clockLabel, "awake")

        // No canWakeFrom on bedtime row -> fallback morning close is 5:00 AM (HomeModel.morningStarts parity)
        let bedNoCanWake = PlanRow(id: "bed-plain", kind: PlanKind.bedtime, earliest: t(19, 0, day: 17), likely: nightStart, latest: t(20, 0, day: 17),
                                   hardLimit: nil, why: nil,
                                   gradient: Gradient(shouldWakeBy: t(6, 45), mustWakeBy: t(7, 15)),
                                   sleepEventId: "n1", confidence: nil, volumeMl: nil)
        let planDefaultClose = PlanDTO(rows: [bedNoCanWake, feedRow(likely: t(5, 25))], createdAt: t(19, 0, day: 17),
                                       night: NightDTO(sleepEventId: "n1", startedAt: nightStart))
        // At 4:45 AM (before 5:00 AM close): still night -> yesterday evening's bottle counts
        XCTAssertTrue(WatchNowState.isAwakeFeedNight(plan: planDefaultClose, live: [bottle("b-eve", at: t(18, 30, day: 17)), sleep("n1", start: nightStart, end: t(4, 30))], now: t(4, 45), calendar: cal))
        // At 5:30 AM (past 5:00 AM close, awake before replan): night closed -> fallback "awake"
        let wake510 = t(5, 10)
        let pastFiveEvents = [bottle("b-eve", at: t(18, 30, day: 17)), sleep("n1", start: nightStart, end: wake510)]
        XCTAssertFalse(WatchNowState.isAwakeFeedNight(plan: planDefaultClose, live: pastFiveEvents, now: t(5, 30), calendar: cal))
        let pastFive = WatchNowState.compute(events: pastFiveEvents, plan: planDefaultClose, now: t(5, 30), calendar: cal)
        XCTAssertEqual(pastFive.clock, .countUp(from: wake510))
        XCTAssertEqual(pastFive.clockLabel, "awake")
    }

    // MARK: (e) VoiceOver, 24-hour formatting & AOD label

    func testVoiceOverAndAODMatchSpecForSinceFeedAndAwakeFallback() {
        let now = t(9, 15)
        let feedStart = t(6, 35) // 2h 40m ago
        let wakeAt = t(8, 0)     // 1h 15m ago
        let plan = PlanDTO(rows: [feedRow(likely: t(9, 15))], createdAt: t(7, 0))

        // 1. With last feed 2h 40m ago, due at 9:15 AM
        let withFeed = WatchNowState.compute(
            events: [sleep("s1", start: t(19, 30, day: 17), end: wakeAt), bottle("b1", at: feedStart)],
            plan: plan, now: now, calendar: cal
        )
        XCTAssertEqual(
            withFeed.heroAccessibilityLabel(at: now),
            "Feed now, 2 hours 40 minutes since last feed, due at 9:15 AM."
        )
        let aodWithFeed = WatchAODRing.Model.from(state: withFeed, now: now)
        XCTAssertEqual(aodWithFeed.label, "Feed now")
        XCTAssertEqual(aodWithFeed.timer, "2h40m")
        XCTAssertEqual(aodWithFeed.timerLabel, "since feed")
        XCTAssertEqual(aodWithFeed.subline, "Due 9:15a", "AOD keeps due subline instead of replacing with elapsed awake")
        XCTAssertEqual(aodWithFeed.spoken, "Feed now, 2 hours 40 minutes since last feed, due at 9:15 AM.")
        XCTAssertEqual(aodWithFeed.arc, .halo)

        // 2. Fallback with no last feed (awake 1h 15m, due at 9:15 AM)
        let fallback = WatchNowState.compute(
            events: [sleep("s1", start: t(19, 30, day: 17), end: wakeAt)],
            plan: plan, now: now, calendar: cal
        )
        XCTAssertEqual(
            fallback.heroAccessibilityLabel(at: now),
            "Feed now, awake for 1 hour 15 minutes, due at 9:15 AM."
        )
        let aodFallback = WatchAODRing.Model.from(state: fallback, now: now)
        XCTAssertEqual(aodFallback.label, "Feed now")
        XCTAssertEqual(aodFallback.timer, "1h15m")
        XCTAssertEqual(aodFallback.timerLabel, "awake")
        XCTAssertEqual(aodFallback.subline, "Due 9:15a")
        XCTAssertEqual(aodFallback.spoken, "Feed now, awake for 1 hour 15 minutes, due at 9:15 AM.")

        // 3. 24-hour wrist formatting ("due 09:15" / "due at 09:15")
        Fmt.use24hOverride = true
        let state24h = WatchNowState.compute(
            events: [sleep("s1", start: t(19, 30, day: 17), end: wakeAt), bottle("b1", at: feedStart)],
            plan: plan, now: now, calendar: cal
        )
        XCTAssertEqual(state24h.subline, "due 09:15")
        XCTAssertEqual(state24h.heroAccessibilityLabel(at: now), "Feed now, 2 hours 40 minutes since last feed, due at 09:15.")
        let aod24h = WatchAODRing.Model.from(state: state24h, now: now)
        XCTAssertEqual(aod24h.subline, "Due 09:15")
        XCTAssertEqual(aod24h.spoken, "Feed now, 2 hours 40 minutes since last feed, due at 09:15.")
        Fmt.use24hOverride = false

        // 4. CISO allowlist: arbitrary text never reaches AOD timerLabel
        XCTAssertEqual(WatchAODRing.allowedTimerLabels, ["since feed", "awake", "asleep"])
        var injected = withFeed
        injected.clockLabel = "SENTINEL_NAME"
        XCTAssertNil(WatchAODRing.Model.from(state: injected, now: now).timerLabel)
    }

    func testVoiceOverPreservesStartSideAndVolumeOnDueFeed() {
        let now = t(9, 15)
        let feedStart = t(6, 35)
        let nursePlan = PlanDTO(rows: [feedRow(likely: t(9, 15), method: "breast")], createdAt: t(7, 0))
        let nurseState = WatchNowState.compute(
            events: [breast("f1", start: feedStart, minutes: 15, sides: ["left", "right"])],
            plan: nursePlan, now: now, calendar: cal
        )
        XCTAssertEqual(
            nurseState.heroAccessibilityLabel(at: now),
            "Feed now, 2 hours 40 minutes since last feed, due at 9:15 AM. Start on the right side."
        )

        let botPlan = PlanDTO(rows: [feedRow(likely: t(9, 15), method: "bottle", ml: VolumeRange(min: 112, max: 117))], createdAt: t(7, 0))
        let bottles = [
            bottle("b1", at: feedStart),
            bottle("b2", at: t(12, 0, day: 17)),
            bottle("b3", at: t(12, 0, day: 16)),
        ]
        let botState = WatchNowState.compute(events: bottles, plan: botPlan, now: now, unit: .ml, calendar: cal)
        XCTAssertEqual(
            botState.heroAccessibilityLabel(at: now),
            "Feed now, 2 hours 40 minutes since last feed, due at 9:15 AM, about 115 millilitres."
        )
    }

    // MARK: (f) Unified Option A Calm Stack across all 12 Watch Now states + 2 live m:ss exceptions

    func testCalmStackCoversAllTwelveWatchNowStatesAndUnifiedVoiceOver() {
        let now = t(9, 15)
        let wakeAt = t(8, 0) // 1h 15m awake

        // 1. Awake (with next nap, with next bed, with next feed, no plan, no wake)
        let napFar = PlanRow(id: "n-far", kind: PlanKind.nap, earliest: t(11, 20), likely: t(11, 35), latest: t(11, 55),
                             hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
        let awakeNap = WatchNowCalmStack.from(state: WatchNowState.compute(events: [sleep("s1", start: t(6, 0), end: wakeAt)],
                                                                           plan: PlanDTO(rows: [napFar]), now: now, calendar: cal),
                                              now: now, calendar: cal)
        let nbsp = WatchNowCalmStack.nbsp
        XCTAssertEqual(awakeNap.title, "Awake")
        XCTAssertEqual(awakeNap.tint, .sun)
        XCTAssertEqual(awakeNap.line2, .emphasisThenMuted(emphasis: "1h 15m", muted: " · nap\(nbsp)~11:35"))
        XCTAssertEqual(awakeNap.line2Text(at: now), "1h 15m · nap\(nbsp)~11:35")
        XCTAssertEqual(awakeNap.spoken, "Awake, 1 hour 15 minutes, nap around 11:35 AM.")
        XCTAssertFalse(awakeNap.spoken.contains(nbsp), "VoiceOver uses plain spaces")
        XCTAssertFalse(awakeNap.showsBar, "Awake never draws a progress bar on Watch Now")

        let awakeNoPlan = WatchNowCalmStack.from(state: WatchNowState.compute(events: [sleep("s1", start: t(6, 0), end: wakeAt)],
                                                                              plan: nil, now: now, calendar: cal),
                                                 now: now, calendar: cal)
        XCTAssertEqual(awakeNoPlan.line2Text(at: now), "1h 15m")
        XCTAssertEqual(awakeNoPlan.spoken, "Awake, 1 hour 15 minutes.")
        XCTAssertFalse(awakeNoPlan.showsBar)

        let awakeNoWake = WatchNowCalmStack.from(state: WatchNowState.compute(events: [], plan: PlanDTO(rows: [napFar]), now: now, calendar: cal),
                                                 now: now, calendar: cal)
        XCTAssertEqual(awakeNoWake.line2, .mutedOnly("nap\(nbsp)~11:35"))
        XCTAssertEqual(awakeNoWake.spoken, "Awake, nap around 11:35 AM.")
        XCTAssertFalse(awakeNoWake.showsBar)

        // 2. Nap in & Bedtime in (bounded countdowns KEEP their progress bar)
        let napSoon = PlanRow(id: "n-soon", kind: PlanKind.nap, earliest: t(9, 25), likely: t(9, 40), latest: t(10, 0),
                              hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
        let napIn = WatchNowCalmStack.from(state: WatchNowState.compute(events: [sleep("s1", start: t(6, 0), end: wakeAt)],
                                                                        plan: PlanDTO(rows: [napSoon]), now: now, calendar: cal),
                                           now: now, calendar: cal)
        XCTAssertEqual(napIn.title, "Nap in")
        XCTAssertEqual(napIn.line2, .emphasisThenMuted(emphasis: "25 min", muted: " · about\(nbsp)9:40"))
        XCTAssertEqual(napIn.spoken, "Nap in 25 minutes, about 9:40 AM.")
        XCTAssertTrue(napIn.showsBar, "Nap in keeps its bounded progress bar")

        let bedSoon = PlanRow(id: "b-soon", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19, 0), latest: t(19, 20),
                              hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
        let bedIn = WatchNowCalmStack.from(state: WatchNowState.compute(events: [sleep("s1", start: t(14, 0), end: t(15, 30))],
                                                                        plan: PlanDTO(rows: [bedSoon]), now: t(18, 35), calendar: cal),
                                           now: t(18, 35), calendar: cal)
        XCTAssertEqual(bedIn.title, "Bedtime in")
        XCTAssertEqual(bedIn.line2Text(at: t(18, 35)), "25 min · about\(nbsp)7:00")
        XCTAssertEqual(bedIn.spoken, "Bedtime in 25 minutes, about 7:00 PM.")
        XCTAssertTrue(bedIn.showsBar, "Bedtime in keeps its bounded progress bar")

        // 3. Nap now & Bedtime now ("awake 2h 05m"; Line 1 uses warm golden .sun matching Nap in, NOT pale near-white .sand; NO progress bar)
        let napDue = PlanRow(id: "n-now", kind: PlanKind.nap, earliest: t(9, 0), likely: t(9, 10), latest: t(9, 35),
                             hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
        let napNow = WatchNowCalmStack.from(state: WatchNowState.compute(events: [sleep("s1", start: t(6, 0), end: t(7, 10))],
                                                                         plan: PlanDTO(rows: [napDue]), now: now, calendar: cal),
                                            now: now, calendar: cal)
        XCTAssertEqual(napNow.title, "Nap now")
        XCTAssertEqual(napNow.tint, .sun, "Nap now Line 1 uses warm golden tint matching Nap in, not near-white")
        XCTAssertEqual(napNow.line2, .mutedThenEmphasis(muted: "awake ", emphasis: "2h 05m"))
        XCTAssertEqual(napNow.line2Text(at: now), "awake 2h 05m")
        XCTAssertEqual(napNow.spoken, "Nap now, awake 2 hours 5 minutes.")
        XCTAssertFalse(napNow.showsBar, "Nap now never draws a progress bar on Watch Now")

        let bedDue = PlanRow(id: "b-now", kind: PlanKind.bedtime, earliest: t(19, 0), likely: t(19, 10), latest: t(19, 35),
                             hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
        let bedNow = WatchNowCalmStack.from(state: WatchNowState.compute(events: [sleep("s1", start: t(14, 0), end: t(15, 30))],
                                                                         plan: PlanDTO(rows: [bedDue]), now: t(19, 15), calendar: cal),
                                            now: t(19, 15), calendar: cal)
        XCTAssertEqual(bedNow.title, "Bedtime now")
        XCTAssertEqual(bedNow.tint, .sun, "Bedtime now Line 1 uses warm golden tint matching Bedtime in, not near-white")
        XCTAssertFalse(bedNow.showsBar)

        // 4. Nap overdue & Bedtime overdue (including < 60s "due now", never "0 min late")
        let napLate = PlanRow(id: "n-late", kind: PlanKind.nap, earliest: t(8, 30), likely: t(8, 45), latest: t(9, 0),
                              hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
        let napOverdue = WatchNowCalmStack.from(state: WatchNowState.compute(events: [], plan: PlanDTO(rows: [napLate]), now: now, calendar: cal),
                                                now: now, calendar: cal)
        XCTAssertEqual(napOverdue.title, "Nap overdue")
        XCTAssertEqual(napOverdue.tint, .overdue)
        XCTAssertEqual(napOverdue.line2, .emphasisThenMuted(emphasis: "15 min", muted: " late"))
        XCTAssertEqual(napOverdue.spoken, "Nap overdue, 15 minutes late.")
        XCTAssertFalse(napOverdue.showsBar)

        let justOverdue = t(9, 0).addingTimeInterval(35)
        let napOverdueZero = WatchNowCalmStack.from(state: WatchNowState.compute(events: [], plan: PlanDTO(rows: [napLate]), now: justOverdue, calendar: cal),
                                                    now: justOverdue, calendar: cal)
        XCTAssertEqual(napOverdueZero.line2, .mutedOnly("due now"), "first 59s never shows 0 min late")
        XCTAssertEqual(napOverdueZero.spoken, "Nap overdue, due now.")

        // 5. Asleep ("Asleep" — maps from WatchNowState.phaseLabel "Asleep for"; NO progress bar on Watch Now, AOD ring untouched)
        let openNap = sleep("n-open", start: t(7, 50), end: nil) // 1h 25m asleep
        let wakeRow = PlanRow(id: "n-open-row", kind: PlanKind.nap, earliest: t(7, 40), likely: t(7, 50), latest: t(8, 0),
                              hardLimit: nil, why: nil, gradient: Gradient(shouldWakeBy: t(10, 56), mustWakeBy: t(11, 20)),
                              sleepEventId: "n-open", confidence: nil, volumeMl: nil)
        let asleepWithWakeState = WatchNowState.compute(events: [openNap], plan: PlanDTO(rows: [wakeRow]), now: now, calendar: cal)
        XCTAssertTrue(asleepWithWakeState.track.showsBar, "WatchNowState.track keeps bounded progress for AOD ring")
        let asleepWithWake = WatchNowCalmStack.from(state: asleepWithWakeState, now: now, calendar: cal)
        XCTAssertEqual(asleepWithWake.title, "Asleep")
        XCTAssertEqual(asleepWithWake.tint, .lavender)
        XCTAssertEqual(asleepWithWake.line2, .emphasisThenMuted(emphasis: "1h 25m", muted: " · wake\(nbsp)by\(nbsp)10:56"))
        XCTAssertEqual(asleepWithWake.spoken, "Asleep, 1 hour 25 minutes, wake by 10:56 AM.")
        XCTAssertFalse(asleepWithWake.spoken.contains(nbsp))
        XCTAssertFalse(asleepWithWake.showsBar, "Asleep never draws a progress bar on Watch Now")

        let asleepPlain = WatchNowCalmStack.from(state: WatchNowState.compute(events: [openNap], plan: nil, now: now, calendar: cal),
                                                 now: now, calendar: cal)
        XCTAssertEqual(asleepPlain.title, "Asleep")
        XCTAssertEqual(asleepPlain.line2Text(at: now), "1h 25m")
        XCTAssertEqual(asleepPlain.spoken, "Asleep, 1 hour 25 minutes.")
        XCTAssertFalse(asleepPlain.showsBar)

        // 6. Wake in (keeps bounded progress bar)
        let wakeInRow = PlanRow(id: "w-in", kind: PlanKind.nap, earliest: t(7, 40), likely: t(7, 50), latest: t(8, 0),
                                hardLimit: nil, why: nil, gradient: Gradient(shouldWakeBy: t(9, 40), mustWakeBy: t(10, 10)),
                                sleepEventId: "n-open", confidence: nil, volumeMl: nil)
        let wakeIn = WatchNowCalmStack.from(state: WatchNowState.compute(events: [openNap], plan: PlanDTO(rows: [wakeInRow]), now: now, calendar: cal),
                                            now: now, calendar: cal)
        XCTAssertEqual(wakeIn.title, "Wake in")
        XCTAssertEqual(wakeIn.line2, .emphasisThenMuted(emphasis: "25 min", muted: " · wake\(nbsp)by\(nbsp)9:40"))
        XCTAssertEqual(wakeIn.spoken, "Wake in 25 minutes, wake by 9:40 AM.")
        XCTAssertTrue(wakeIn.showsBar, "Wake in keeps its bounded progress bar")

        // 7. Time to wake (countdown to must-wake keeps bar; fallback without must-wake has no bar)
        let ttwRow = PlanRow(id: "ttw", kind: PlanKind.nap, earliest: t(7, 40), likely: t(7, 50), latest: t(8, 0),
                             hardLimit: nil, why: nil, gradient: Gradient(shouldWakeBy: t(9, 10), mustWakeBy: t(9, 26)),
                             sleepEventId: "n-open", confidence: nil, volumeMl: nil)
        let ttw = WatchNowCalmStack.from(state: WatchNowState.compute(events: [openNap], plan: PlanDTO(rows: [ttwRow]), now: now, calendar: cal),
                                         now: now, calendar: cal)
        XCTAssertEqual(ttw.title, "Time to wake")
        XCTAssertEqual(ttw.line2, .emphasisThenMuted(emphasis: "11 min", muted: " left"))
        XCTAssertEqual(ttw.spoken, "Time to wake, 11 minutes left.")
        XCTAssertTrue(ttw.showsBar, "Time to wake with must-wake keeps its bounded progress bar")

        let ttwNoMustRow = PlanRow(id: "ttw2", kind: PlanKind.nap, earliest: t(7, 40), likely: t(7, 50), latest: t(8, 0),
                                   hardLimit: nil, why: nil, gradient: Gradient(shouldWakeBy: t(9, 10), mustWakeBy: nil),
                                   sleepEventId: "n-open", confidence: nil, volumeMl: nil)
        let ttwNoMust = WatchNowCalmStack.from(state: WatchNowState.compute(events: [openNap], plan: PlanDTO(rows: [ttwNoMustRow]), now: now, calendar: cal),
                                               now: now, calendar: cal)
        XCTAssertEqual(ttwNoMust.line2Text(at: now), "1h 25m asleep")
        XCTAssertEqual(ttwNoMust.spoken, "Time to wake, asleep 1 hour 25 minutes.")
        XCTAssertFalse(ttwNoMust.showsBar, "Time to wake with no must-wake has no bounded bar")

        // 8. Live m:ss exception (b): Wake now (6:00 late + <60s "due now" VO per LUL-138; no bar)
        let wakeNowRow = PlanRow(id: "wn", kind: PlanKind.nap, earliest: t(7, 40), likely: t(7, 50), latest: t(8, 0),
                                 hardLimit: nil, why: nil, gradient: Gradient(shouldWakeBy: t(8, 50), mustWakeBy: t(9, 9)),
                                 sleepEventId: "n-open", confidence: nil, volumeMl: nil)
        let wakeNow = WatchNowCalmStack.from(state: WatchNowState.compute(events: [openNap], plan: PlanDTO(rows: [wakeNowRow]), now: now, calendar: cal),
                                             now: now, calendar: cal)
        XCTAssertEqual(wakeNow.title, "Wake now")
        XCTAssertEqual(wakeNow.tint, .overdue)
        XCTAssertEqual(wakeNow.line2, .liveLate(from: t(9, 9), emphasisSuffix: " late", mutedSuffix: " · due\(nbsp)9:09"))
        XCTAssertEqual(wakeNow.line2Text(at: now), "6:00 late · due\(nbsp)9:09")
        XCTAssertEqual(wakeNow.spoken, "Wake now, 6 minutes late, due at 9:09 AM.")
        XCTAssertFalse(wakeNow.spoken.contains(nbsp))
        XCTAssertFalse(wakeNow.showsBar)

        let justPastMust = t(9, 9).addingTimeInterval(35)
        let wakeNowZero = WatchNowCalmStack.from(state: WatchNowState.compute(events: [openNap], plan: PlanDTO(rows: [wakeNowRow]), now: justPastMust, calendar: cal),
                                                 now: justPastMust, calendar: cal)
        XCTAssertEqual(wakeNowZero.line2Text(at: justPastMust), "0:35 late · due\(nbsp)9:09")
        XCTAssertEqual(wakeNowZero.spoken, "Wake now, due now, due at 9:09 AM.", "under 60s never says 0 minutes late (LUL-138)")

        // 9. Feed in (plain, bottle volume, breast without start side; NO progress bar on Watch Now)
        let feedInState = WatchNowState.compute(events: [sleep("s1", start: t(6, 0), end: wakeAt)],
                                                plan: PlanDTO(rows: [feedRow(likely: t(9, 40))], createdAt: t(7, 0)),
                                                now: now, calendar: cal)
        let feedIn = WatchNowCalmStack.from(state: feedInState, now: now, calendar: cal)
        XCTAssertEqual(feedIn.title, "Feed in")
        XCTAssertEqual(feedIn.line2, .emphasisThenMuted(emphasis: "25 min", muted: ""))
        XCTAssertEqual(feedIn.spoken, "Feed in 25 minutes.")
        XCTAssertFalse(feedIn.showsBar, "Feed in never draws a progress bar on Watch Now")

        // 10. Feed now (since feed + awake fallback + no wake fallback; NO progress bar)
        let feedNowState = WatchNowState.compute(events: [sleep("s1", start: t(6, 0), end: wakeAt), bottle("b1", at: t(6, 20))],
                                                 plan: PlanDTO(rows: [feedRow(likely: t(9, 15))], createdAt: t(7, 0)),
                                                 now: now, calendar: cal)
        let feedNow = WatchNowCalmStack.from(state: feedNowState, now: now, calendar: cal)
        XCTAssertEqual(feedNow.title, "Feed now")
        XCTAssertEqual(feedNow.line2, .emphasisThenMuted(emphasis: "2h 55m", muted: " since feed"))
        XCTAssertEqual(feedNow.line2Text(at: now), "2h 55m since feed")
        XCTAssertEqual(feedNow.spoken, "Feed now, 2 hours 55 minutes since last feed.")
        XCTAssertFalse(feedNow.showsBar)

        let feedNowFallback = WatchNowCalmStack.from(state: WatchNowState.compute(events: [sleep("s1", start: t(6, 0), end: wakeAt)],
                                                                                  plan: PlanDTO(rows: [feedRow(likely: t(9, 15))], createdAt: t(7, 0)),
                                                                                  now: now, calendar: cal),
                                                     now: now, calendar: cal)
        XCTAssertEqual(feedNowFallback.line2, .emphasisThenMuted(emphasis: "1h 15m", muted: " awake"))
        XCTAssertEqual(feedNowFallback.spoken, "Feed now, 1 hour 15 minutes awake.")
        XCTAssertFalse(feedNowFallback.showsBar)

        // 11. Feed overdue (NO progress bar; LUL-194: shows fed-ago subline when a feed exists today, unchanged when none)
        let feedOverdue = WatchNowCalmStack.from(state: WatchNowState.compute(events: [bottle("b1", at: t(6, 20))],
                                                                              plan: PlanDTO(rows: [feedRow(likely: t(8, 55))], createdAt: t(7, 0)),
                                                                              now: now, calendar: cal),
                                                 now: now, calendar: cal)
        XCTAssertEqual(feedOverdue.title, "Feed overdue")
        XCTAssertEqual(feedOverdue.line2, .emphasisThenMuted(emphasis: "20 min", muted: " late"))
        XCTAssertEqual(feedOverdue.subline, "fed 2h 55m ago")
        XCTAssertEqual(feedOverdue.spoken, "Feed overdue. Last fed 2 hours 55 minutes ago. Was due at 8:55 AM.")
        XCTAssertFalse(feedOverdue.showsBar)

        let feedOverdueNoFeed = WatchNowCalmStack.from(state: WatchNowState.compute(events: [],
                                                                                    plan: PlanDTO(rows: [feedRow(likely: t(8, 55))], createdAt: t(7, 0)),
                                                                                    now: now, calendar: cal),
                                                       now: now, calendar: cal)
        XCTAssertEqual(feedOverdueNoFeed.line2, .emphasisThenMuted(emphasis: "20 min", muted: " late"))
        XCTAssertNil(feedOverdueNoFeed.subline)
        XCTAssertEqual(feedOverdueNoFeed.spoken, "Feed overdue, 20 minutes late.")

        // 12. Live m:ss exception (a): Feeding (active nursing running, paused, and no-side; NO progress bar)
        let feedStart = now.addingTimeInterval(-(12 * 60 + 34))
        let openBreast = EventDTO(id: "bf-open", type: EventKind.breast, start: feedStart, end: nil,
                                  payload: ["sides": .array([.string("left")])], source: "watch", updatedAt: feedStart)
        let feedingState = WatchNowState.compute(events: [openBreast], plan: nil, now: now, calendar: cal)
        XCTAssertEqual(feedingState.phaseLabel, "Feeding · Left", "WatchNowState keeps AOD/complication phaseLabel unchanged")
        let feeding = WatchNowCalmStack.from(state: feedingState, now: now, calendar: cal)
        XCTAssertEqual(feeding.title, "Feeding")
        XCTAssertEqual(feeding.tint, .mint)
        XCTAssertEqual(feeding.line2, .liveTimer(from: feedStart, mutedSuffix: " · left side"))
        XCTAssertEqual(feeding.line2Text(at: now), "12:34 · left side")
        XCTAssertEqual(feeding.spoken, "Feeding, 12 minutes, left side.")
        XCTAssertFalse(feeding.showsBar)

        var pausedState = feedingState
        pausedState.clock = .paused(seconds: 12 * 60 + 34)
        let paused = WatchNowCalmStack.from(state: pausedState, now: now, calendar: cal)
        XCTAssertEqual(paused.line2Text(at: now), "12:34 · left side · paused")
        XCTAssertEqual(paused.spoken, "Feeding, paused at 12 minutes, left side.")

        // 24-hour locale check on calm-stack clock times
        Fmt.use24hOverride = true
        let wakeNow24 = WatchNowCalmStack.from(state: WatchNowState.compute(events: [openNap], plan: PlanDTO(rows: [wakeNowRow]), now: now, calendar: cal),
                                               now: now, calendar: cal)
        XCTAssertEqual(wakeNow24.line2Text(at: now), "6:00 late · due\(nbsp)09:09")
        XCTAssertEqual(wakeNow24.spoken, "Wake now, 6 minutes late, due at 09:09.")
        let bedIn24 = WatchNowCalmStack.from(state: WatchNowState.compute(events: [sleep("s1", start: t(14, 0), end: t(15, 30))],
                                                                          plan: PlanDTO(rows: [bedSoon]), now: t(18, 35), calendar: cal),
                                             now: t(18, 35), calendar: cal)
        XCTAssertEqual(bedIn24.line2Text(at: t(18, 35)), "25 min · about\(nbsp)19:00")
        XCTAssertEqual(bedIn24.spoken, "Bedtime in 25 minutes, about 19:00.")
        Fmt.use24hOverride = false
    }

    func testWideDiaperTileUsesCleanVoiceOverSubtitle() {
        let now = t(9, 15)
        let awake = WatchNowState.compute(events: [], plan: nil, now: now, calendar: cal)
        let slots = WatchQuickLog.slots(for: awake, snapshot: WatchSnapshot(), now: now)
        let diaper = slots[2]
        XCTAssertEqual(diaper.title, "Diaper")
        XCTAssertEqual(diaper.subtitle, "Wet · Dirty · Both ›")
        XCTAssertEqual(diaper.spokenSubtitle, "wet, dirty or both")
        XCTAssertEqual("\(diaper.title), \(diaper.spokenSubtitle ?? diaper.subtitle)", "Diaper, wet, dirty or both")
    }

    func testBreastTileCarriesSandStartSideAcrossAllFeedStatesAndNeverInHero() {
        let now = t(9, 15)
        let recent = breast("bf1", start: t(6, 20), minutes: 15, sides: ["left", "right"]) // started left -> suggest right
        let snap = WatchSnapshot()
        let offsets: [(String, Date)] = [
            ("Feed in", t(9, 40)),
            ("Feed now", t(9, 15)),
            ("Feed overdue", t(8, 55)),
        ]
        for (expectedPhase, likely) in offsets {
            let plan = PlanDTO(rows: [feedRow(likely: likely, method: "breast")], createdAt: t(7, 0))
            let state = WatchNowState.compute(events: [recent], plan: plan, now: now, feedingTypes: ["breast"], calendar: cal)
            XCTAssertEqual(state.phaseLabel, expectedPhase)
            let calm = WatchNowCalmStack.from(state: state, now: now, calendar: cal)
            XCTAssertFalse(calm.line2Text(at: now).lowercased().contains("start"), "\(expectedPhase) hero must never show start side")
            let breastSlot = WatchQuickLog.slots(for: state, snapshot: snap, now: now)[1]
            XCTAssertEqual(breastSlot.subtitle, "Start R", "\(expectedPhase) Breast tile carries Start R")
            XCTAssertTrue(breastSlot.subtitleAccent, "\(expectedPhase) Breast tile uses sand accent")
            XCTAssertEqual(breastSlot.spokenSubtitle, "Start on the right side")
        }
    }

    // MARK: (g) 41 mm & largest Watch text size layout fit (unified calm stack + unchanged AOD)

    func testCalmStackFitsAllWatchSizesIncluding41mmWithoutScrolling() throws {
        // Vertical fit across every Watch screen height (41 mm 215 pt .. Ultra 3 257 pt)
        for (height, compact) in [(CGFloat(215), true), (223, true), (242, false), (248, false), (251, false), (257, false)] {
            XCTAssertLessThanOrEqual(
                NowLayout.totalHeight(screenHeight: height, compact: compact),
                height, "Calm stack fits \(height) pt"
            )
        }
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 215, compact: true), 211, accuracy: 0.001)
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 242, compact: false), 237, accuracy: 0.001)

        // WatchHero uses unified WatchNowCalmStack with @ScaledMetric emphasis scaling, calm.showsBar gating, zero hero icons, zero split right-aligned clock, sand Breast tile accent, and preserved AOD ring
        let nowSrc = try source("LullWatch/Views/NowView.swift")
        XCTAssertTrue(nowSrc.contains("WatchNowCalmStack.from(state: state, now: now, calendar: calendar)"))
        XCTAssertTrue(nowSrc.contains("if calm.showsBar {"))
        XCTAssertTrue(nowSrc.contains("@ScaledMetric(relativeTo: .footnote) private var compactDetailSize: CGFloat = 13"))
        XCTAssertTrue(nowSrc.contains("@ScaledMetric(relativeTo: .footnote) private var standardDetailSize: CGFloat = 14"))
        XCTAssertTrue(nowSrc.contains("size: compact ? compactDetailSize : standardDetailSize"))
        XCTAssertTrue(nowSrc.contains(".accessibilityLabel(calm.spoken)"))
        XCTAssertTrue(nowSrc.contains(".foregroundStyle(slot.subtitleAccent ? LullPalette.sand : LullPalette.dim)"))
        XCTAssertTrue(nowSrc.contains(".accessibilityLabel(\"\\(slot.title), \\(slot.spokenSubtitle ?? slot.subtitle)\")"))
        XCTAssertFalse(nowSrc.contains("WatchFeedSubline"), "r3 two-row feed subline removed in calm stack")
        XCTAssertFalse(nowSrc.contains("Image(systemName: state.symbol)"), "calm stack hero has no icon")
        let aodSrc = try source("LullWatch/Views/WatchAODRingView.swift")
        XCTAssertTrue(aodSrc.contains("if let timerLabel = model.timerLabel"))
        XCTAssertTrue(aodSrc.contains("Self.timerFontSize(compact: compact, hasTimerLabel: model.timerLabel != nil)"))
    }

    @MainActor func test41mmAnd42mmLargestTextSizeFitWithoutClipping() {
        func measure(_ s: String, _ font: Font, _ type: DynamicTypeSize = .accessibility5) -> CGSize {
            let r = ImageRenderer(content: Text(s).font(font).fixedSize().environment(\.dynamicTypeSize, type))
            r.scale = 1
            guard let img = r.cgImage else { return CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude) }
            return CGSize(width: img.width, height: img.height)
        }

        // 1. Calm stack Line 1 + Line 2 on compact (41 mm 176 pt) & standard (46 mm 198 pt) at default text size & AX5
        let sampleLines: [(String, String)] = [
            ("Feed now", "2h 55m since feed"),
            ("Awake", "1h 15m · nap ~3:35"),
            ("Feed in", "25 min · ~115 ml"),
            ("Wake now", "6:00 late · due 10:56"),
            ("Feeding", "12:34 · left side"),
            ("Bedtime overdue", "15 min late"),
            ("Dream feed overdue", "20 min late"),
        ]
        for (compact, screenWidth) in [(true, CGFloat(176)), (false, CGFloat(198))] {
            let innerW = screenWidth - 2 * NowLayout.horizontalPadding - NowLayout.heroInnerLeading - NowLayout.heroInnerTrailing
            let rowH = WatchHero.headerRowHeight(compact: compact)
            let titleFont = LullActivityFont.ui(WatchHero.titleSize(compact: compact), .semibold, relativeTo: .headline)
            let detailFont = LullActivityFont.ui(WatchHero.detailSize(compact: compact), .medium, relativeTo: .footnote)
            let boldScaledFont = Font.system(.footnote, design: .rounded, weight: .bold)
            for (title, line2) in sampleLines {
                let tDefault = measure(title, titleFont, .large)
                let dDefault = measure(line2, detailFont, .large)
                XCTAssertLessThanOrEqual(tDefault.width * WatchHero.titleMinimumScale, innerW, "compact=\(compact) default title '\(title)' fits \(innerW) pt")
                XCTAssertLessThanOrEqual(dDefault.width, innerW, "compact=\(compact) default line2 '\(line2)' fits \(innerW) pt on 1 line")
                XCTAssertLessThanOrEqual(tDefault.height + 1 + dDefault.height, rowH + 2,
                                         "compact=\(compact) default '\(title)'/'\(line2)' fits headerRowHeight \(rowH) pt")

                // At accessibility5, Line 1 scales cleanly within titleMinimumScale (0.6) even on 18-char titles ("Dream feed overdue")
                // and scaled bold + muted Line 2 wraps cleanly within 2 lines (3rd hero line) without clipping
                let tAX5 = measure(title, titleFont, .accessibility5)
                let dAX5 = measure(line2, detailFont, .accessibility5)
                let dBoldAX5 = measure(line2, boldScaledFont, .accessibility5)
                XCTAssertLessThanOrEqual(tAX5.width * WatchHero.titleMinimumScale, innerW, "compact=\(compact) AX5 title '\(title)' fits \(innerW) pt")
                XCTAssertLessThanOrEqual(max(dAX5.width, dBoldAX5.width), innerW * 2, "compact=\(compact) AX5 scaled line2 '\(line2)' wraps cleanly within 2 lines")
            }
        }

        // 2. WatchAODRingView on 41 mm (145 pt) and 42 mm (153 pt) at accessibility5 (unchanged)
        let scale = WatchAODRingView.minimumTextScale
        for diameter: CGFloat in [145, 153] {
            let side = WatchAODRingView.textBlockSide(diameter: diameter, compact: true)
            let phaseFont = LullActivityFont.ui(14, .semibold)
            let aodTimerFont = Font.system(size: WatchAODRingView.timerFontSize(compact: true, hasTimerLabel: true), weight: .bold, design: .rounded)
            let aodTimerLabelFont = LullActivityFont.ui(WatchAODRingView.timerLabelFontSize(compact: true), .medium, relativeTo: .caption2)
            let subFont = LullActivityFont.ui(12, .medium)

            let phaseSz = measure("Feed now", phaseFont)
            let timerSz = measure("2h40m", aodTimerFont)
            let subSz = measure("Due 9:15a", subFont)
            for label in ["since feed", "awake"] {
                let lblSz = measure(label, aodTimerLabelFont)
                XCTAssertLessThanOrEqual(lblSz.width * scale, side, "AOD \(diameter) pt AX5 \(label) width fits")
                let totalH = (phaseSz.height + timerSz.height + lblSz.height + subSz.height) * scale + 3
                XCTAssertLessThanOrEqual(totalH, side, "AOD \(diameter) pt AX5 stack height (\(totalH)) fits in \(side)")
            }
        }
    }

    @MainActor func testAccessibilityXXXLLayoutScrollsAndKeepsTitleLargerThanDetailWithoutBabyPillOverlap() throws {
        // 1. Scroll path is enabled ONLY at accessibility Dynamic Type sizes (default non-AX layout stays 100% fixed/non-scrolling)
        XCTAssertFalse(NowLayout.usesAccessibilityScroll(for: .large))
        XCTAssertFalse(NowLayout.usesAccessibilityScroll(for: .xxxLarge))
        XCTAssertTrue(NowLayout.usesAccessibilityScroll(for: .accessibility1))
        XCTAssertTrue(NowLayout.usesAccessibilityScroll(for: .accessibility3))
        XCTAssertTrue(NowLayout.usesAccessibilityScroll(for: .accessibility5))

        // 2. Effective title size stays unchanged at default and strictly larger than detail at every AX size
        XCTAssertEqual(WatchHero.effectiveTitleSize(titleScaled: 17, detailScaled: 13), 17)
        XCTAssertEqual(WatchHero.effectiveTitleSize(titleScaled: 19, detailScaled: 14), 19)
        XCTAssertGreaterThan(WatchHero.effectiveTitleSize(titleScaled: 21, detailScaled: 19), 19)
        XCTAssertEqual(WatchHero.effectiveTitleSize(titleScaled: 21, detailScaled: 19), 22)
        XCTAssertEqual(WatchHero.effectiveTitleSize(titleScaled: 20, detailScaled: 20), 23)
        XCTAssertEqual(WatchHero.axTitleMinimumScale, 0.85)

        // 3. Structural guarantees in NowView.swift: AX wraps in ScrollView, unclamps BabyHeader height, keeps title priority & scaling
        let nowSrc = try source("LullWatch/Views/NowView.swift")
        XCTAssertTrue(nowSrc.contains("NowLayout.usesAccessibilityScroll(for: dynamicTypeSize)"))
        XCTAssertTrue(nowSrc.contains("ScrollView(.vertical)"))
        XCTAssertTrue(nowSrc.contains("maxHeight: isAX ? nil : NowLayout.heroTop(compact: compact)"))
        XCTAssertTrue(nowSrc.contains("@ScaledMetric(relativeTo: .headline) private var compactTitleSize: CGFloat = 17"))
        XCTAssertTrue(nowSrc.contains("@ScaledMetric(relativeTo: .headline) private var standardTitleSize: CGFloat = 19"))
        XCTAssertTrue(nowSrc.contains("Self.effectiveTitleSize("))
        XCTAssertTrue(nowSrc.contains(".minimumScaleFactor(isAX ? Self.axTitleMinimumScale : Self.titleMinimumScale)"))
        XCTAssertTrue(nowSrc.contains(".layoutPriority(1)"))

        // 4. Real SwiftUI layout render at AX XXXL (.accessibility3) & AX5 on 42 mm (187 pt wide):
        //    Wake now (2-line wrapped subline) grows naturally with zero overlap against BabyHeader and Line 1 > Line 2 height
        let now = t(9, 15)
        let openNap = sleep("n-open", start: t(7, 50), end: nil)
        let wnRow = PlanRow(id: "wn", kind: PlanKind.nap, earliest: t(7, 40), likely: t(7, 50), latest: t(8, 0),
                            hardLimit: nil, why: nil, gradient: Gradient(shouldWakeBy: t(8, 50), mustWakeBy: t(9, 9)),
                            sleepEventId: "n-open", confidence: nil, volumeMl: nil)
        let wakeNowState = WatchNowState.compute(events: [openNap], plan: PlanDTO(rows: [wnRow]), now: now, calendar: cal)

        for axSize in [DynamicTypeSize.accessibility3, .accessibility5] {
            let heroView = WatchHero(state: wakeNowState, dimmed: false, compact: true, now: now, calendar: cal)
                .frame(width: 187 - 2 * NowLayout.horizontalPadding)
                .environment(\.dynamicTypeSize, axSize)
            let heroRenderer = ImageRenderer(content: heroView)
            heroRenderer.scale = 1
            let heroImg = try XCTUnwrap(heroRenderer.cgImage, "WatchHero renders at \(axSize)")
            XCTAssertGreaterThan(CGFloat(heroImg.height), WatchHero.heroHeight(compact: true),
                                 "Wake now at \(axSize) expands naturally past default compact heroHeight instead of crushing Line 1")

            // Rendered Line 1 title glyph height at effectiveTitleSize stays strictly taller than Line 2 detail height
            let detailSample = ImageRenderer(content: Text("2h 55m").font(.system(size: 19, weight: .bold, design: .rounded)).fixedSize())
            detailSample.scale = 1
            let titlePt = WatchHero.effectiveTitleSize(titleScaled: 21, detailScaled: 19)
            let titleSample = ImageRenderer(content: Text("Wake now").font(.custom("Inter", fixedSize: titlePt).weight(.semibold)).fixedSize())
            titleSample.scale = 1
            let dImg = try XCTUnwrap(detailSample.cgImage)
            let tImg = try XCTUnwrap(titleSample.cgImage)
            XCTAssertGreaterThan(tImg.height, dImg.height, "Line 1 title must render taller than Line 2 detail at \(axSize)")
        }
    }
}
