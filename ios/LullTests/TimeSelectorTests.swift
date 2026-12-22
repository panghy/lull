import XCTest
import SwiftData
@testable import Lull

/// The app-wide time selector: a readout with a relative hint, -5/-1/Now/+1/+5, a cap at now, the day when it is not today.
@MainActor final class TimeSelectorTests: XCTestCase {
    /// The stores' contexts need their containers alive for the whole test: a container that goes out of scope crashes the next fetch.
    var containers: [ModelContainer] = []
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }()
    let en = Locale(identifier: "en_US")
    var now: Date!

    override func setUp() { now = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 14, minute: 50))! }

    func t(_ h: Int, _ m: Int, day: Int = 11) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    func sel(_ d: Date, earliest: Date? = nil) -> TimeSelection { TimeSelection(value: d, now: now, earliest: earliest, calendar: cal, locale: en) }

    // MARK: Readout and hint

    func testReadoutIsTheTimeWithAmPm() {
        XCTAssertEqual(sel(t(14, 38)).readout, "2:38 PM")
        XCTAssertEqual(sel(t(9, 5)).readout, "9:05 AM")
        XCTAssertEqual(sel(t(0, 30)).readout, "12:30 AM")
    }

    /// LUL-107: the readout is `Fmt.time`, not the locale's own short style: a 12-hour phone outside the US is "2:38 PM", not
    /// "2:38 pm" (en_GB, en_AU, en_IN) or "2:38 p.m." (en_CA); a 24-hour phone is "07:25" (the locale's "7:25" had no zero).
    func testReadoutIsTheOneTimeStyleInEveryRegion() {
        defer { Fmt.use24hOverride = nil }
        Fmt.use24hOverride = false
        for id in ["en_GB", "en_AU", "en_IN", "en_CA", "en_US"] {
            var c = cal; c.locale = Locale(identifier: id)
            let s = TimeSelection(value: t(14, 38), now: now, calendar: c, locale: Locale(identifier: id))
            XCTAssertEqual(s.readout, "2:38 PM", id)
            XCTAssertEqual(s.wheelNote, "Only up to now (2:50 PM)", id)
        }
        Fmt.use24hOverride = true
        let early = TimeSelection(value: t(7, 25), now: now, calendar: cal, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(early.readout, "07:25")
        XCTAssertEqual(early.wheelNote, "Only up to now (14:50)")
        Fmt.use24hOverride = false
        XCTAssertEqual(early.readout, "7:25 AM")
    }

    func testHintCountsBackFromNow() {
        XCTAssertEqual(sel(now).hint, "now")
        XCTAssertEqual(sel(t(14, 38)).hint, "12 min ago")
        XCTAssertEqual(sel(t(14, 49)).hint, "1 min ago")
        XCTAssertEqual(sel(t(13, 0)).hint, "1 h 50 min ago")
        XCTAssertEqual(sel(t(12, 50)).hint, "2 h ago")
        XCTAssertEqual(sel(t(9, 16)).hint, "5 h 34 min ago")
    }

    func testTheDayIsNamedWhenItIsNotToday() {
        XCTAssertNil(sel(t(9, 40)).dayLabel)
        XCTAssertEqual(sel(t(21, 40, day: 10)).dayLabel, "Yesterday")
        XCTAssertEqual(sel(t(21, 40, day: 8)).dayLabel, "Tue", "older than yesterday: the weekday")
        XCTAssertEqual(sel(t(21, 40, day: 10)).hint, "17 h 10 min ago")
    }

    func testOlderThanADayHintsInDays() {
        XCTAssertEqual(sel(t(14, 50, day: 9)).hint, "2 days ago")
    }

    // MARK: Nudges and the cap at now

    func testNudgesMoveByMinutes() {
        var s = sel(t(14, 38))
        s.nudge(-5); XCTAssertEqual(s.value, t(14, 33))
        s.nudge(-1); XCTAssertEqual(s.value, t(14, 32))
        s.nudge(1); s.nudge(5); XCTAssertEqual(s.value, t(14, 38))
        XCTAssertFalse(s.limitHit)
    }

    func testItNeverGoesPastNow() {
        var s = sel(t(14, 48))
        s.nudge(5)
        XCTAssertEqual(s.value, now, "a press that would pass now stops at now")
        XCTAssertTrue(s.limitHit)
        XCTAssertEqual(s.hint, "now · can't be later")
        s.nudge(-1)
        XCTAssertFalse(s.limitHit, "the note goes with the next change")
    }

    func testThePlusButtonsAreOffAtNow() {
        XCTAssertFalse(sel(now).canAdd)
        XCTAssertFalse(sel(now.addingTimeInterval(-20)).canAdd, "within the same minute counts as now")
        XCTAssertTrue(sel(t(14, 40)).canAdd)
    }

    func testNowResets() {
        var s = sel(t(9, 0))
        s.setNow()
        XCTAssertEqual(s.value, now)
        XCTAssertFalse(s.limitHit)
    }

    func testAWheelPickPastNowIsCappedAndSaysSo() {
        var s = sel(t(14, 0))
        s.pick(t(16, 30))
        XCTAssertEqual(s.value, now)
        XCTAssertTrue(s.limitHit)
        s.pick(t(11, 15))
        XCTAssertEqual(s.value, t(11, 15))
        XCTAssertFalse(s.limitHit)
    }

    func testAnEarliestLimitStopsMinusButtons() {
        var s = sel(t(14, 31), earliest: t(14, 30))
        XCTAssertTrue(s.canSubtract)
        s.nudge(-5)
        XCTAssertEqual(s.value, t(14, 30), "an end is never before its start")
        XCTAssertFalse(s.canSubtract)
        s.pick(t(13, 0))
        XCTAssertEqual(s.value, t(14, 30))
    }

    func testAValueFromTheFutureIsShownAsNow() {
        // the phone's clock moved back, or the event came from a phone that was ahead
        XCTAssertEqual(sel(t(15, 30)).hint, "now")
    }

    func testTheWheelRangeEndsAtNow() {
        XCTAssertEqual(sel(t(14, 0)).wheelRange.upperBound, now)
        XCTAssertEqual(sel(t(14, 0), earliest: t(13, 0)).wheelRange.lowerBound, t(13, 0))
    }

    // MARK: Long-press repeat

    func testRepeatSpeedsUpTheLongerItIsHeld() {
        XCTAssertEqual(TimeSelection.repeatInterval(afterRepeats: 0), 0.30, accuracy: 0.001)
        XCTAssertLessThan(TimeSelection.repeatInterval(afterRepeats: 10), TimeSelection.repeatInterval(afterRepeats: 0))
        XCTAssertGreaterThanOrEqual(TimeSelection.repeatInterval(afterRepeats: 100), 0.05)
    }

    // MARK: Review fixes

    func testTheWheelRangeIsValidWhenTheEarliestIsInTheFuture() {
        // an event from a phone whose clock is ahead: its start is later than this phone's now
        let s = sel(t(14, 40), earliest: t(15, 30))
        let r = s.wheelRange
        XCTAssertLessThanOrEqual(r.lowerBound, r.upperBound, "an invalid range would stop the app")
        XCTAssertEqual(r.upperBound, now)
    }

    func testMovingDownFromAFutureValueIsNotACapMessage() {
        var s = sel(t(15, 30))
        s.nudge(-1)
        XCTAssertEqual(s.value, now, "still later than now: stops at now")
        XCTAssertFalse(s.limitHit, "a minus press is not the + limit")
        s.nudge(5)
        XCTAssertTrue(s.limitHit)
    }

    func testAStepThatChangesNothingSaysSo() {
        var s = sel(now)
        XCTAssertFalse(s.nudge(5), "at the cap: nothing moved")
        var e = sel(t(14, 30), earliest: t(14, 30))
        XCTAssertFalse(e.nudge(-1))
        var m = sel(t(14, 30))
        XCTAssertTrue(m.nudge(-1))
    }

    func testTheCapNoteFadesWithTime() {
        var s = sel(t(14, 40))
        s.nudge(5); s.nudge(5); s.nudge(5)
        XCTAssertTrue(s.limitHit)
        XCTAssertTrue(TimeSelection.limitNoteVisible(hitAt: now, now: now.addingTimeInterval(10)))
        XCTAssertFalse(TimeSelection.limitNoteVisible(hitAt: now, now: now.addingTimeInterval(30)), "gone on a later redraw")
        XCTAssertFalse(TimeSelection.limitNoteVisible(hitAt: nil, now: now))
    }

    func testMovingTheStartPastTheEndMovesTheEnd() {
        var d = EventDraft(now: t(14, 40))
        d.type = EventKind.sleep
        d.start = t(14, 0); d.end = t(14, 30)
        d.moveStart(to: t(14, 20))
        XCTAssertEqual(d.end, t(14, 30), "still after the start: untouched")
        d.moveStart(to: t(14, 45))
        XCTAssertEqual(d.end, t(14, 45), "the end goes along")
        var open = EventDraft(now: t(14, 40)); open.start = t(14, 0)
        open.moveStart(to: t(14, 10))
        XCTAssertNil(open.end)
    }

    func testANapEndGoesAlongWithItsStart() {
        let mock = MockAPIClient(clock: { self.t(14, 50) }, seed: false)
        let container = try! LullSchema.container(inMemory: true)
        containers.append(container)
        let session = SessionStore(useKeychain: false); session.token = "t"
        let store = AppStore(api: mock, context: container.mainContext, session: session, clock: { self.t(14, 50) }, calendar: cal)
        let registrar = DeviceRegistrar(api: mock)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.t(14, 50) }, requestNotifications: { true },
                                registerDevice: { await registrar.registerManifest() })
        m.addNap()
        let id = m.backfill.naps[0].id
        m.setNapStart(id, t(13, 0)); m.setNapEnd(id, t(13, 30))
        m.setNapStart(id, t(13, 50))
        XCTAssertEqual(m.nap(id)?.end, t(13, 50))
    }

    func testTheLabelIsWhenForAnInstant() {
        XCTAssertEqual(TimeSelector.startLabel(type: EventKind.diaper), "When")
        XCTAssertEqual(TimeSelector.startLabel(type: EventKind.bottle), "When")
        XCTAssertEqual(TimeSelector.startLabel(type: EventKind.note), "When")
        XCTAssertEqual(TimeSelector.startLabel(type: EventKind.sleep), "Fell asleep")
        XCTAssertEqual(TimeSelector.startLabel(type: EventKind.breast), "Started")
    }

    func testTheButtonsAreReadAsEarlierAndLater() {
        XCTAssertEqual(TimeSelector.spokenStep(-5), "5 minutes earlier")
        XCTAssertEqual(TimeSelector.spokenStep(-1), "1 minute earlier")
        XCTAssertEqual(TimeSelector.spokenStep(1), "1 minute later")
        XCTAssertEqual(TimeSelector.spokenStep(5), "5 minutes later")
    }

    // MARK: The hold stops however the touch ends

    func testAHoldRepeatsUntilItIsStopped() async {
        let r = HoldRepeater(); r.delay = 0.02; r.interval = { _ in 0.01 }
        var steps = 0
        r.start { steps += 1; return true }
        try? await Task.sleep(for: .seconds(0.2))
        XCTAssertGreaterThan(steps, 3)
        XCTAssertTrue(r.repeated)
        r.stop()
        let at = steps
        try? await Task.sleep(for: .seconds(0.1))
        XCTAssertEqual(steps, at, "stopped: no more steps (a cancelled touch, a scroll, backgrounding or a disabled button all call stop)")
        XCTAssertFalse(r.isRunning)
    }

    func testAShortPressNeverRepeats() async {
        let r = HoldRepeater(); r.delay = 0.2
        var steps = 0
        r.start { steps += 1; return true }
        try? await Task.sleep(for: .seconds(0.05))
        r.stop()   // lifted before the hold began
        try? await Task.sleep(for: .seconds(0.3))
        XCTAssertEqual(steps, 0)
        XCTAssertFalse(r.repeated, "so the release counts as one short press")
    }

    func testAHoldStopsByItselfWhenAStepMovesNothing() async {
        let r = HoldRepeater(); r.delay = 0.01; r.interval = { _ in 0.01 }
        var steps = 0
        r.start { steps += 1; return steps < 3 }
        try? await Task.sleep(for: .seconds(0.2))
        XCTAssertEqual(steps, 3)
        XCTAssertFalse(r.isRunning)
    }

    func testStartingAgainReplacesTheOldHold() async {
        let r = HoldRepeater(); r.delay = 0.01; r.interval = { _ in 0.01 }
        var a = 0, b = 0
        r.start { a += 1; return true }
        r.start { b += 1; return true }
        try? await Task.sleep(for: .seconds(0.1))
        r.stop()
        XCTAssertEqual(a, 0, "only one hold at a time")
        XCTAssertGreaterThan(b, 0)
    }

    // MARK: Option B (one layout everywhere)

    func testNowIsPickedOnlyWhenTheTimeIsNow() {
        XCTAssertTrue(sel(now).isNow, "Now gets the accent stroke")
        XCTAssertTrue(sel(now.addingTimeInterval(-20)).isNow, "to the minute")
        XCTAssertFalse(sel(t(14, 49)).isNow)
    }

    func testTheWheelSaysItStopsAtNow() {
        XCTAssertEqual(sel(t(14, 38)).wheelNote, "Only up to now (2:50 PM)")
    }

    func testTheLineIsYellowAtTheCapAndOnAnEarlierDay() {
        var s = sel(now); s.nudge(1)
        XCTAssertTrue(s.hintWarns, "now · can't be later")
        XCTAssertEqual(s.hint, "now · can't be later")
        XCTAssertFalse(s.canAdd, "+1 and +5 dimmed")
        XCTAssertTrue(sel(t(23, 40, day: 10)).hintWarns, "Yesterday")
        XCTAssertFalse(sel(t(14, 38)).hintWarns)
    }

    func testTheTimeDropsUnderItsLabelAtTheAccessibilitySizes() {
        XCTAssertFalse(TimeSelector.stacksTime(.large))
        XCTAssertFalse(TimeSelector.stacksTime(.xxxLarge))
        XCTAssertTrue(TimeSelector.stacksTime(.accessibility1))
    }

    // MARK: Implied day (LUL-146)

    func testImpliedDayNilLeavesDayLabelAndWarningUnchanged() {
        let today = TimeSelection(value: t(9, 40), now: now, calendar: cal, locale: en, impliedDay: nil)
        XCTAssertNil(today.dayLabel)
        XCTAssertFalse(today.hintWarns)

        let yesterday = TimeSelection(value: t(21, 40, day: 10), now: now, calendar: cal, locale: en, impliedDay: nil)
        XCTAssertEqual(yesterday.dayLabel, "Yesterday")
        XCTAssertTrue(yesterday.hintWarns)
    }

    func testImpliedDayYesterdaySuppressesYesterdayAndFlagsTodayAndEarlierDays() {
        let nightNow = t(3, 15, day: 11)
        let impliedYesterday = t(12, 0, day: 10)

        let yesterdayNap = TimeSelection(value: t(17, 10, day: 10), now: nightNow, calendar: cal, locale: en, impliedDay: impliedYesterday)
        XCTAssertNil(yesterdayNap.dayLabel, "heading already says Add yesterday's naps")
        XCTAssertFalse(yesterdayNap.hintWarns)

        let midnightNap = TimeSelection(value: t(0, 15, day: 11), now: nightNow, calendar: cal, locale: en, impliedDay: impliedYesterday)
        XCTAssertEqual(midnightNap.dayLabel, "Today", "crossing midnight under yesterday's heading flags Today")
        XCTAssertTrue(midnightNap.hintWarns)

        let twoDaysAgo = TimeSelection(value: t(17, 10, day: 9), now: nightNow, calendar: cal, locale: en, impliedDay: impliedYesterday)
        XCTAssertEqual(twoDaysAgo.dayLabel, "Wed")
        XCTAssertTrue(twoDaysAgo.hintWarns)
    }

    func testImpliedDayTodaySuppressesTodayAndFlagsYesterday() {
        for clock in [t(14, 0, day: 11), t(21, 0, day: 11)] {
            let todayNap = TimeSelection(value: t(13, 0, day: 11), now: clock, calendar: cal, locale: en, impliedDay: clock)
            XCTAssertNil(todayNap.dayLabel)
            XCTAssertFalse(todayNap.hintWarns)

            let yesterdayNap = TimeSelection(value: t(13, 0, day: 10), now: clock, calendar: cal, locale: en, impliedDay: clock)
            XCTAssertEqual(yesterdayNap.dayLabel, "Yesterday")
            XCTAssertTrue(yesterdayNap.hintWarns)
        }
    }
}
