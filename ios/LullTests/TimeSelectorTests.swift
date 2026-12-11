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
}
