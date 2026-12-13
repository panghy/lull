import XCTest
@testable import Lull

/// The ring's centre: within 60 minutes of the next event it counts down ("Nap in 18 min", "Bedtime in 42 min", "Wake in 25 min");
/// otherwise, or once the event is overdue, it shows the elapsed time as before. Whole minutes only.
@MainActor final class RingCentreTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0, _ s: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m, second: s))! }

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    /// Nap 2 (ideal down 2:55, should wake 3:45) and bedtime (ideal down 7:00 PM; the morning should-wake 6:50 AM).
    func plan() -> PlanDTO {
        let n2 = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 40), likely: t(15, 5), latest: t(15, 10),
                         gradient: Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), canWakeFrom: t(15, 30), shouldWakeBy: t(15, 45), mustWakeBy: t(16, 0)))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19, 5), latest: t(19, 20),
                          gradient: Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)))
        return PlanDTO(rows: [n2, bed], dayStart: t(7, 5), createdAt: t(7))
    }
    func centre(_ ev: [EventDTO], now: Date, plan p: PlanDTO? = nil) -> RingCentre {
        let p = p ?? plan()
        return RingCentre(home: HomeModel.make(events: ev, plan: p, now: now, calendar: cal), plan: p, now: now)
    }
    func napped() -> [EventDTO] { [sleep("s1", t(8, 56), t(9, 50)), sleep("s2", t(11, 4), t(12, 38))] }

    func testWithinAnHourOfTheNextNapItCountsDown() {
        let c = centre(napped(), now: t(14, 37))
        XCTAssertEqual(c, RingCentre(label: "Nap in", seconds: 18 * 60, isCountdown: true))
        XCTAssertEqual(c.spoken, "Nap in 18 min")
    }

    func testWithinAnHourOfBedtimeItCountsDownToBedtime() {
        // after the last nap (it ended 4:05): bedtime at 7:00 is 42 minutes away at 6:18
        let ev = napped() + [sleep("s3", t(14, 55), t(16, 5))]
        let c = centre(ev, now: t(18, 18))
        XCTAssertEqual(c.label, "Bedtime in"); XCTAssertEqual(c.seconds, 42 * 60); XCTAssertTrue(c.isCountdown)
    }

    func testMoreThanAnHourAwayItShowsTheElapsedTime() {
        let c = centre(napped(), now: t(13, 50))   // 65 minutes before 2:55
        XCTAssertFalse(c.isCountdown)
        XCTAssertEqual(c.label, "Awake for"); XCTAssertEqual(c.seconds, 72 * 60, "since 12:38")
        XCTAssertEqual(centre(napped(), now: t(13, 55)).label, "Nap in", "exactly 60 minutes: counting")
    }

    func testOverdueShowsTheElapsedTimeNotANegativeCountdown() {
        let c = centre(napped(), now: t(15, 2))   // the ideal 2:55 has passed
        XCTAssertFalse(c.isCountdown)
        XCTAssertEqual(c.label, "Awake for")
        XCTAssertEqual(c.seconds, (2 * 60 + 24) * 60)
    }

    func testAsleepItCountsDownToTheShouldWakeTime() {
        let ev = napped() + [sleep("s3", t(14, 55), nil)]
        XCTAssertEqual(centre(ev, now: t(15, 20)), RingCentre(label: "Wake in", seconds: 25 * 60, isCountdown: true))
        let early = centre(ev, now: t(14, 59))   // 46 minutes to 3:45
        XCTAssertEqual(early.label, "Wake in")
        XCTAssertEqual(centre(ev, now: t(15, 50)).label, "Asleep for", "past should-wake: elapsed again")
    }

    func testByNightItCountsDownToTheMorningOnlyInItsLastHour() {
        let ev = [sleep("n1", t(19, 10), t(23, 40)), sleep("n2", t(24, 5), nil)]
        let p = PlanDTO(rows: [plan().rows[1]], dayStart: t(7, 5), createdAt: t(19))
        let mid = centre(ev, now: t(26, 14), plan: p)
        XCTAssertEqual(mid.label, "Asleep for"); XCTAssertFalse(mid.isCountdown)
        let late = centre(ev, now: t(30, 20), plan: p)   // 6:20 AM, should wake 6:50
        XCTAssertEqual(late, RingCentre(label: "Wake in", seconds: 30 * 60, isCountdown: true))
    }

    func testWholeMinutesRoundedUpSoItNeverSaysZeroBeforeTheTime() {
        let c = centre(napped(), now: t(14, 36, 30))   // 18 min 30 s left
        XCTAssertEqual(c.seconds, 19 * 60)
        XCTAssertEqual(centre(napped(), now: t(14, 54, 45)).seconds, 60, "15 s left: 1 min")
    }

    func testWithNoPlanItIsTheElapsedTimeAndStirringIsUnchanged() {
        let none = centre(napped(), now: t(14, 37), plan: PlanDTO(rows: [], dayStart: t(7, 5), createdAt: t(7)))
        XCTAssertFalse(none.isCountdown); XCTAssertEqual(none.label, "Awake for")
        let stir = EventDTO(id: "st", type: EventKind.stir, start: t(15, 10), end: nil, updatedAt: t(15, 10))
        let c = centre(napped() + [sleep("s3", t(14, 55), nil), stir], now: t(15, 20))
        XCTAssertEqual(c.label, "Stirring at"); XCTAssertFalse(c.isCountdown)
    }
}
