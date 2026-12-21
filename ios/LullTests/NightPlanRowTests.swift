import XCTest
@testable import Lull

/// LUL-121 r2: with a night in progress the plan holds TWO bedtime rows (the night, with `sleepEventId`, and tonight's). Everything that
/// reads "the morning" must read the night's row: the ring's end, the morning window, the centre's wake, the plan-ready line.
@MainActor final class NightPlanRowTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; c.locale = Locale(identifier: "en_US_POSIX"); return c }()
    func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }

    func plan() -> PlanDTO {
        let night = PlanRow(id: "night", kind: PlanKind.bedtime, earliest: at(8, 20), likely: at(8, 20), latest: at(8, 20),
                            gradient: Gradient(canWakeFrom: at(9, 6, 0), shouldWakeBy: at(9, 6, 45), mustWakeBy: at(9, 7, 45)), sleepEventId: "s1")
        let tonight = PlanRow(id: "tonight", kind: PlanKind.bedtime, earliest: at(9, 19), likely: at(9, 19, 30), latest: at(9, 20),
                              gradient: Gradient(canWakeFrom: at(9, 20, 10), shouldWakeBy: at(9, 20, 40), mustWakeBy: at(9, 21, 0)))
        var p = PlanDTO(rows: [night, tonight], createdAt: at(9, 3))
        p.night = NightDTO(sleepEventId: "s1", startedAt: at(8, 20)); p.nightKnown = true
        return p
    }

    func testTheNightsBedtimeRowIsTheOneWithTheOpenSleep() {
        XCTAssertEqual(plan().nightBedtimeRow?.id, "night", "not the last bedtime row (tonight's)")
        var old = plan(); old.night = nil; old.rows[0].sleepEventId = nil
        XCTAssertEqual(old.nightBedtimeRow?.id, "tonight", "a plan without the night keeps the last bedtime row, as before")
    }

    func testTheRingEndsAtTheNightsWindowCloseNotAtTheFloor() {
        let open = EventDTO(id: "s1", type: EventKind.sleep, start: at(8, 20), end: nil, payload: [:], source: "tap", updatedAt: at(8, 20))
        let g = DayRingGeometry.make(events: [open], plan: plan(), now: at(9, 3, 15), calendar: cal)
        XCTAssertTrue(g.isNight)
        XCTAssertEqual(g.end, at(9, 7, 45), "the night row's mustWakeBy, the same row the plan-ready line reads")
    }

    func testTheCentreCountsToTheNightsMorningGradient() {
        let g = RingCentre.wakeGradient(isNight: true, own: nil, plan: plan())
        XCTAssertEqual(g?.mustWakeBy, at(9, 7, 45))
    }

    func testThePlanReadyWakeAndTheRingEndAreTheSameField() {
        XCTAssertEqual(OnboardingModel.morningWake(of: plan().nightBedtimeRow), at(9, 7, 45))
    }

    // MARK: LUL-121 r3: the night's row after a waking and a re-settle (the server ties it to the sleep IN PROGRESS)

    func testALaterSleepOfTheNightIsTheNightsRowNotTonights() {
        var p = plan()   // the night began with s1; after a waking and a re-settle the server's row names s2
        p.rows[0].sleepEventId = "s2"
        p.night = NightDTO(sleepEventId: "s1", startedAt: at(8, 20)); p.nightKnown = true
        XCTAssertEqual(p.nightBedtimeRow?.id, "night", "the night's row, not tonight's")
        XCTAssertEqual(RingCentre.wakeGradient(isNight: true, own: nil, plan: p)?.mustWakeBy, at(9, 7, 45))
    }

    func testARowOfALaterSleepNeedsATimeInsideTheNight() {
        var p = plan()
        p.rows[0].sleepEventId = "s2"; p.rows[0].likely = at(8, 18)   // before the night began: not this night's
        XCTAssertEqual(p.nightBedtimeRow?.id, "tonight", "falls back to the last bedtime row")
    }

    func testARowOfALaterSleepPlannedALittleBeforeItsRealStartStillMatches() {
        var p = plan()
        p.rows[0].sleepEventId = "s2"; p.rows[0].likely = at(8, 19, 30)   // 30 min before the night began (20:00)
        XCTAssertEqual(p.nightBedtimeRow?.id, "night", "within the 90 minute slack")
        p.rows[0].likely = at(8, 18, 0)                                    // 2 h before: not this night's
        XCTAssertEqual(p.nightBedtimeRow?.id, "tonight")
    }

    func testAnEndedNightUsesTheLastBedtimeRow() {
        var p = plan()
        p.night = NightDTO(sleepEventId: "s1", startedAt: at(8, 20), endedAt: at(9, 6, 30)); p.nightKnown = true
        XCTAssertEqual(p.nightBedtimeRow?.id, "tonight", "as on main")
    }

    func testAnUnmatchedNightIdUsesTheLastBedtimeRowWithoutCrashing() {
        var p = plan()
        p.night = NightDTO(sleepEventId: "gone", startedAt: at(9, 12)); p.nightKnown = true
        p.rows[0].sleepEventId = nil
        XCTAssertEqual(p.nightBedtimeRow?.id, "tonight")
        p.rows = []
        XCTAssertNil(p.nightBedtimeRow)
    }
}
