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

    // MARK: (f) 41 mm & largest Watch text size layout fit (standard + full-width subline)

    func testLabeledClockFitsAllWatchSizesIncluding41mmWithoutScrolling() throws {
        // Vertical fit across every Watch screen height (41 mm 215 pt .. Ultra 3 257 pt)
        for (height, compact) in [(CGFloat(215), true), (223, true), (242, false), (248, false), (251, false), (257, false)] {
            XCTAssertLessThanOrEqual(
                NowLayout.totalHeight(screenHeight: height, compact: compact, fullWidthSubline: false, hasClockLabel: true),
                height, "Feed now standard subline fits \(height) pt"
            )
            XCTAssertLessThanOrEqual(
                NowLayout.totalHeight(screenHeight: height, compact: compact, fullWidthSubline: true, hasClockLabel: true),
                height, "Feed now full-width subline fits \(height) pt"
            )
        }

        // Full-width subline keeps Row 1 at fullWidthHeaderRowHeight (214 pt compact / 240 pt standard) and places clockLabel on Row 2
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 215, compact: true, fullWidthSubline: true, hasClockLabel: true), 214, accuracy: 0.001)
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 242, compact: false, fullWidthSubline: true, hasClockLabel: true), 240, accuracy: 0.001)

        // Views render clockLabel / timerLabel directly under the clock; both plain & full-width subline keep FULL clockSize(compact:) (22/26 pt)
        let nowSrc = try source("LullWatch/Views/NowView.swift")
        XCTAssertTrue(nowSrc.contains("if !fullWidth, let clockLabel = state.clockLabel"))
        XCTAssertTrue(nowSrc.contains("HStack(alignment: .firstTextBaseline, spacing: 4)"))
        XCTAssertTrue(nowSrc.contains("state.heroAccessibilityLabel(at: now)"))
        XCTAssertFalse(nowSrc.contains("labeledClockSize"), "plain & full-width Feed now both keep full WatchHero.clockSize(compact:)")
        XCTAssertFalse(nowSrc.contains("labeledFullWidthHeaderRowHeight"), "full-width subline keeps standard fullWidthHeaderRowHeight and full clockSize")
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

        // 1. WatchHero plain subline (full 22/26 pt clock stacked over clockLabel in Row 1) on compact (41 mm) & standard (45/46 mm)
        for compact in [true, false] {
            let colW = WatchHero.clockWidth(compact: compact)
            let rowH = WatchHero.labeledHeaderRowHeight(compact: compact)
            let fullClockSize = WatchHero.clockSize(compact: compact)
            XCTAssertEqual(fullClockSize, compact ? 22 : 26, "plain Feed now keeps full 22/26 pt clock size")
            let clockFont = Font.system(size: fullClockSize, weight: .bold, design: .rounded)
            let labelFont = LullActivityFont.ui(WatchHero.clockLabelSize(compact: compact), .medium, relativeTo: .caption2)

            let clockDefault = measure("2:40:00", clockFont, .large)
            let clockAX5 = measure("2:40:00", clockFont, .accessibility5)
            for label in ["since feed", "awake"] {
                let lblDefault = measure(label, labelFont, .large)
                let lblAX5 = measure(label, labelFont, .accessibility5)
                XCTAssertLessThanOrEqual(clockDefault.height + lblDefault.height, rowH,
                                         "compact=\(compact) default \(label) fits unscaled with full \(fullClockSize) pt clock in \(rowH) pt")
                XCTAssertLessThanOrEqual(clockAX5.width * 0.6, colW, "compact=\(compact) AX5 timer width fits")
                XCTAssertLessThanOrEqual(lblAX5.width * 0.55, colW, "compact=\(compact) AX5 \(label) width fits")
                XCTAssertLessThanOrEqual(clockAX5.height * 0.6 + lblAX5.height * 0.55, rowH,
                                         "compact=\(compact) AX5 \(label) stack height fits")
            }
        }

        // 2. WatchHero full-width subline (Due 9:15a · start R / ~115 ml): Row 1 keeps FULL clockSize(compact:) (22/26 pt), Row 2 puts clockLabel on the right
        for (compact, screenWidth) in [(true, CGFloat(176)), (false, CGFloat(198))] {
            let colW = WatchHero.clockWidth(compact: compact)
            let row1H = WatchHero.fullWidthHeaderRowHeight(compact: compact)
            let fullClockSize = WatchHero.clockSize(compact: compact)
            XCTAssertEqual(fullClockSize, compact ? 22 : 26, "full-width Feed now keeps full Panel-1 clock size")
            let fullClockFont = Font.system(size: fullClockSize, weight: .bold, design: .rounded)
            let clockAX5 = measure("2:40:00", fullClockFont, .accessibility5)
            XCTAssertLessThanOrEqual(clockAX5.width * 0.68, colW, "compact=\(compact) full-width Row 1 clock width fits")
            XCTAssertLessThanOrEqual(clockAX5.height * 0.68, row1H, "compact=\(compact) full-width Row 1 clock height fits")

            let innerW = screenWidth - 2 * NowLayout.horizontalPadding - NowLayout.heroInnerLeading - NowLayout.heroInnerTrailing
            let subFont = LullActivityFont.ui(11, .medium)
            let labelFont = LullActivityFont.ui(WatchHero.clockLabelSize(compact: compact), .medium, relativeTo: .caption2)
            let subFallbackDefault = measure("Due 9:15a", subFont, .large)
            let subFallbackAX5 = measure("Due 9:15a", subFont, .accessibility5)
            for label in ["since feed", "awake"] {
                let lblDefault = measure(label, labelFont, .large)
                let lblAX5 = measure(label, labelFont, .accessibility5)
                XCTAssertLessThanOrEqual(subFallbackDefault.width + 4 + lblDefault.width, innerW,
                                         "compact=\(compact) Row 2 default subline + \(label) fits in \(innerW) pt")
                XCTAssertLessThanOrEqual(subFallbackAX5.width * 0.62 + 4 + lblAX5.width * 0.75, innerW,
                                         "compact=\(compact) Row 2 AX5 subline + \(label) fits in \(innerW) pt")
            }
        }

        // 3. WatchAODRingView on 41 mm (145 pt) and 42 mm (153 pt) at accessibility5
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
}
