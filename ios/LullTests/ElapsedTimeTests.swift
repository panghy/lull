import XCTest
@testable import Lull

/// LUL-70: how long the baby has been awake or asleep, the source every Home surface shares (the pill, the timeline's now row), and
/// the app's "2h 05m" format.
@MainActor final class ElapsedTimeTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    func t(_ h: Int, _ m: Int = 0, day: Int = 11) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func bottle(_ id: String, _ at: Date) -> EventDTO {
        EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["takenMl": .number(120), "offeredMl": .number(120)], updatedAt: at)
    }
    func breast(_ id: String, _ at: Date, minutes: Double = 15) -> EventDTO {
        EventDTO(id: id, type: EventKind.breast, start: at, end: at.addingTimeInterval(minutes * 60), payload: ["sides": .array([.string("left")])], updatedAt: at)
    }
    func home(_ ev: [EventDTO], now: Date, plan: PlanDTO? = nil) -> HomeModel { HomeModel.make(events: ev, plan: plan, now: now, calendar: cal) }

    func testElapsedSourcePerState() throws {
        // awake: since the last wake (the nap ended 12:38)
        let awake = try XCTUnwrap(home([sleep("s1", t(11, 4), t(12, 38))], now: t(14, 43)).elapsed(now: t(14, 43)))
        XCTAssertEqual(awake.word, "Awake"); XCTAssertEqual(awake.since, t(12, 38))
        // asleep: since the sleep began
        let asleep = try XCTUnwrap(home([sleep("s1", t(11, 4), nil)], now: t(11, 46)).elapsed(now: t(11, 46)))
        XCTAssertEqual(asleep.word, "Asleep"); XCTAssertEqual(asleep.since, t(11, 4))
        // nothing logged and no plan: nothing says when the day began
        XCTAssertNil(home([], now: t(14)).elapsed(now: t(14)))
        // a wake more than 18 hours ago (a sleep never logged): none, as the server's `AWAKE_SINCE_MAX_MS`
        XCTAssertNotNil(home([sleep("s1", t(1), t(2))], now: t(20)).elapsed(now: t(20)), "18 hours: still shown")
        XCTAssertNil(home([sleep("s1", t(1), t(2))], now: t(20, 1)).elapsed(now: t(20, 1)), "past 18 hours: none")
        // a sleep running more than 24 hours (a wake never logged): none, bad data
        XCTAssertEqual(home([sleep("s1", t(1), nil)], now: t(1, day: 12)).elapsed(now: t(1, day: 12))?.word, "Asleep", "24 hours: still shown")
        XCTAssertNil(home([sleep("s1", t(1), nil)], now: t(1, 1, day: 12)).elapsed(now: t(1, 1, day: 12)), "past 24 hours: none")
    }

    func testElapsedHMFormatter() {
        XCTAssertEqual(Fmt.elapsedHM(0), "0m")
        XCTAssertEqual(Fmt.elapsedHM(59), "0m", "whole minutes, rounded down")
        XCTAssertEqual(Fmt.elapsedHM(59 * 60), "59m")
        XCTAssertEqual(Fmt.elapsedHM(60 * 60), "1h 00m")
        XCTAssertEqual(Fmt.elapsedHM(2 * 3600 + 5 * 60 + 59), "2h 05m")
        XCTAssertEqual(Fmt.elapsedHM(23 * 3600 + 59 * 60), "23h 59m")
        XCTAssertEqual(Fmt.elapsedHM(26 * 3600), "26h 00m", "no days")
        XCTAssertEqual(Fmt.elapsedHM(-90), "0m", "never negative")
        // a 24-hour phone writes it the same way
        Fmt.use24hOverride = true
        XCTAssertEqual(Fmt.elapsedHM(2 * 3600 + 5 * 60), "2h 05m")
        XCTAssertEqual(Fmt.elapsedHM(42 * 60), "42m")
    }

    /// "Since last feed" (LUL-70 #8): the start of the last feed logged today, a bottle or a breast feed. Yesterday's does not count; at
    /// night before noon, the evening before is the night's day.
    func testTheLastFeedIsTheStartOfTodaysLastFeed() {
        let naps = [sleep("s1", t(11, 4), t(12, 38))]
        XCTAssertEqual(home(naps + [bottle("b1", t(9, 30)), breast("f2", t(12, 50), minutes: 20)], now: t(14)).lastFeedAt, t(12, 50),
                       "the start, not the end")
        XCTAssertEqual(home(naps + [bottle("b1", t(9, 30)), bottle("b2", t(15))], now: t(14)).lastFeedAt, t(9, 30), "one logged ahead does not count")
        XCTAssertNil(home(naps + [bottle("b0", t(21, day: 10))], now: t(14)).lastFeedAt, "yesterday's feed: none today")
        XCTAssertNil(home(naps, now: t(14)).lastFeedAt, "nothing fed today")
        var deleted = bottle("b1", t(9, 30)); deleted.deleted = true
        XCTAssertNil(home(naps + [deleted], now: t(14)).lastFeedAt, "a deleted feed does not count")
        // at night (asleep since 7:45 PM), 2 AM: the 6:30 PM bottle is the night's day's
        let night = [sleep("n", t(19, 45, day: 10), nil), bottle("b", t(18, 30, day: 10))]
        let h = home(night, now: t(2))
        XCTAssertTrue(h.isNight)
        XCTAssertEqual(h.lastFeedAt, t(18, 30, day: 10))
    }
}
