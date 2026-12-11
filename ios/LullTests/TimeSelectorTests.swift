import XCTest
@testable import Lull

/// The app-wide time selector: a readout with a relative hint, -5/-1/Now/+1/+5, a cap at now, the day when it is not today.
@MainActor final class TimeSelectorTests: XCTestCase {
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
}
