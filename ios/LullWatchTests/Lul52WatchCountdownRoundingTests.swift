import XCTest
@testable import LullWatch

/// LUL-52: the baby switcher's countdowns ("Nap in 23m", "Feed in 1m") round the time left up to the whole minute, as the phone's ring
/// does; elapsed times ("Asleep 14m") still round down.
final class Lul52WatchCountdownRoundingTests: XCTestCase {
    private let now = Fixture.now

    func testCountdownRoundsUp() {
        XCTAssertEqual(WatchFmt.countdown(22 * 60 + 50), "23m")
        XCTAssertEqual(WatchFmt.countdown(10), "1m")
        XCTAssertEqual(WatchFmt.countdown(23 * 60), "23m")
        XCTAssertEqual(WatchFmt.countdown(60 * 60), "1h 00m")
        XCTAssertEqual(WatchFmt.countdown(60 * 60 + 1), "1h 01m")
        XCTAssertEqual(WatchFmt.countdown(0), "0m")
        XCTAssertEqual(WatchFmt.countdown(-30), "0m")
    }

    func testDurationStillRoundsDown() {
        XCTAssertEqual(WatchFmt.duration(14 * 60 + 59), "14m")
        XCTAssertEqual(WatchFmt.duration(60 * 60 + 59), "1h 00m")
        XCTAssertEqual(WatchFmt.duration(-5), "0m")
    }

    private func state(_ mode: WatchNowState.Mode, _ label: String, _ clock: LullActivityPresentation.Clock, overdue: Bool = false, bedtime: Bool = false) -> WatchNowState {
        WatchNowState(mode: mode, phaseLabel: label, symbol: "moon", tint: .lavender, clock: clock, track: .solid, subline: nil, isOverdue: overdue,
                      openSleepId: nil, openFeedId: nil, isBedtime: bedtime)
    }

    func testSwitcherCountdownsRoundUp() {
        let to = now.addingTimeInterval(22 * 60 + 50)
        XCTAssertEqual(WatchBabySummary.text(state(.awake, "Feed in", .countDown(to: to)), now: now), "Feed in 23m")
        XCTAssertEqual(WatchBabySummary.text(state(.asleep, "Wake in", .countDown(to: to)), now: now), "Wake in 23m")
        XCTAssertEqual(WatchBabySummary.text(state(.asleep, "Dream feed in", .countDown(to: now.addingTimeInterval(10))), now: now), "Dream feed in 1m")
        XCTAssertEqual(WatchBabySummary.text(state(.awake, "Next nap in", .countDown(to: to)), now: now), "Nap in 23m")
        XCTAssertEqual(WatchBabySummary.text(state(.awake, "Bedtime in", .countDown(to: now.addingTimeInterval(10)), bedtime: true), now: now), "Bedtime in 1m")
        XCTAssertEqual(WatchBabySummary.text(state(.awake, "Next nap in", .countDown(to: now.addingTimeInterval(20 * 60))), now: now), "Nap in 20m")
    }

    func testSwitcherCountUpsStillRoundDown() {
        let from = now.addingTimeInterval(-(14 * 60 + 59))
        XCTAssertEqual(WatchBabySummary.text(state(.asleep, "Asleep", .countUp(from: from)), now: now), "Asleep 14m")
        XCTAssertEqual(WatchBabySummary.text(state(.nursing, "Feeding", .countUp(from: from)), now: now), "Feeding 14m")
        XCTAssertEqual(WatchBabySummary.text(state(.awake, "Nap now", .countUp(from: from), overdue: true), now: now), "Overdue 14m")
        XCTAssertEqual(WatchBabySummary.text(state(.awake, "Feed overdue", .countUp(from: from), overdue: true), now: now), "Feed overdue 14m")
        XCTAssertEqual(WatchBabySummary.text(state(.asleep, "Overdue", .countUp(from: from), overdue: true), now: now), "Overdue 14m")
    }
}
