import XCTest
@testable import Lull

/// plan.night: the model's decision (with the server's clock rule behind it) says when Home shows the night view.
@MainActor final class PlanNightTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func d(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    func ev(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func bedtime(_ day: Int, _ h: Int, _ m: Int, canWake: Date? = nil) -> PlanRow {
        PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: d(day, h, m), likely: d(day, h, m), latest: d(day, h, m + 20),
                gradient: canWake.map { Gradient(canWakeFrom: $0) })
    }
    func plan(created: Date, night: NightDTO?, known: Bool = true, bed: PlanRow? = nil) -> PlanDTO {
        PlanDTO(rows: bed.map { [$0] } ?? [], createdAt: created, night: night, nightKnown: known)
    }
    func isNight(_ events: [EventDTO], _ p: PlanDTO?, _ now: Date) -> Bool {
        let open = HomeModel.make(events: events, plan: p, now: now, calendar: cal).isNight
        XCTAssertEqual(DayRingGeometry.make(events: events, plan: p, now: now, calendar: cal).isNight, open, "the ring and the model agree")
        return open
    }

    // MARK: Reading the field

    func decode(_ json: String) throws -> PlanDTO {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try dec.decode(PlanDTO.self, from: Data(json.utf8))
    }

    func testTheFieldIsReadAsOpenClosedNullOrAbsent() throws {
        let open = try decode(#"{"rows":[],"createdAt":"2026-12-11T20:00:00Z","night":{"sleepEventId":"s1","startedAt":"2026-12-11T19:30:00Z"}}"#)
        XCTAssertTrue(open.nightKnown); XCTAssertEqual(open.night?.sleepEventId, "s1"); XCTAssertEqual(open.night?.isOpen, true)
        let closed = try decode(#"{"rows":[],"createdAt":"2026-12-12T08:00:00Z","night":{"sleepEventId":"s1","startedAt":"2026-12-11T19:30:00Z","endedAt":"2026-12-12T06:50:00Z"}}"#)
        XCTAssertEqual(closed.night?.isOpen, false)
        let null = try decode(#"{"rows":[],"createdAt":"2026-12-11T20:00:00Z","night":null}"#)
        XCTAssertTrue(null.nightKnown); XCTAssertNil(null.night)
        let older = try decode(#"{"rows":[],"createdAt":"2026-12-11T20:00:00Z"}"#)
        XCTAssertFalse(older.nightKnown, "an older server does not send it")
        let junk = try decode(#"{"rows":[],"createdAt":"2026-12-11T20:00:00Z","night":{"nope":1}}"#)
        XCTAssertFalse(junk.nightKnown, "an unreadable object is not a statement")
    }

    func testThePhonesCopyOfThePlanKeepsWhatTheServerSaid() throws {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        for p in [plan(created: d(11, 20), night: nil), plan(created: d(11, 20), night: NightDTO(sleepEventId: "s", startedAt: d(11, 19, 30)))] {
            let back = try dec.decode(PlanDTO.self, from: enc.encode(p))
            XCTAssertEqual(back.nightKnown, true); XCTAssertEqual(back.night, p.night)
        }
        let older = try dec.decode(PlanDTO.self, from: enc.encode(plan(created: d(11, 20), night: nil, known: false)))
        XCTAssertFalse(older.nightKnown)
    }

    // MARK: Home follows plan.night

    func testHomeShowsTheNightExactlyWhileItIsOpen() {
        let sleep = ev("s", d(11, 19, 30), d(12, 2, 0))
        let open = plan(created: d(11, 19, 40), night: NightDTO(sleepEventId: "s", startedAt: d(11, 19, 30)), bed: bedtime(11, 19, 10, canWake: d(12, 6, 0)))
        XCTAssertTrue(isNight([sleep], open, d(12, 3, 0)), "awake in the night, still the night")
        let closed = plan(created: d(12, 7, 0), night: NightDTO(sleepEventId: "s", startedAt: d(11, 19, 30), endedAt: d(12, 6, 50)))
        XCTAssertFalse(isNight([ev("s", d(11, 19, 30), d(12, 6, 50))], closed, d(12, 7, 30)))
    }

    func testTheModelCanCallAnEveningSleepNoNightAtAll() {
        // down at 8 PM, the model tied it to a nap row: the plan says null and is newer than the sleep
        let nap = ev("n", d(11, 20, 0), nil)
        let p = plan(created: d(11, 20, 5), night: nil)
        XCTAssertFalse(isNight([nap], p, d(11, 20, 30)), "the clock would say night; the model said no")
    }

    func testASleepNewerThanThePlanFollowsTheClockUntilThePlanCatchesUp() {
        let yesterdaysClosed = NightDTO(sleepEventId: "old", startedAt: d(10, 19, 30), endedAt: d(11, 6, 50))
        let p = plan(created: d(11, 14, 0), night: yesterdaysClosed, bed: bedtime(11, 19, 10))
        let down = ev("tonight", d(11, 19, 5), nil)   // logged after the plan was saved
        XCTAssertTrue(isNight([down], p, d(11, 19, 30)), "the plan has not heard of this sleep yet")
    }

    func testAnOpenNightWithTheBabyUpAtTheCloseTimeIsTheDay() {
        let p = plan(created: d(11, 19, 40), night: NightDTO(sleepEventId: "s", startedAt: d(11, 19, 30)), bed: bedtime(11, 19, 10, canWake: d(12, 6, 0)))
        let up = ev("s", d(11, 19, 30), d(12, 5, 30))   // woke at 5:30, before can-wake-from
        XCTAssertTrue(isNight([up], p, d(12, 5, 45)))
        XCTAssertFalse(isNight([up], p, d(12, 6, 5)), "still up when 6:00 comes: the morning")
        let asleep = ev("s", d(11, 19, 30), nil)
        XCTAssertTrue(isNight([asleep], p, d(12, 6, 5)), "asleep at 6:05 is still the night")
    }

    func testAnOpenNightWithNoBedtimeRowClosesAtFiveForAnAwakeBaby() {
        let p = plan(created: d(11, 19, 40), night: NightDTO(sleepEventId: "s", startedAt: d(11, 19, 30)))
        let up = ev("s", d(11, 19, 30), d(12, 4, 0))
        XCTAssertTrue(isNight([up], p, d(12, 4, 30)))
        XCTAssertFalse(isNight([up], p, d(12, 5, 5)))
    }

    func testAStaleOpenNightFromADaysAgoIsNotTrusted() {
        let p = plan(created: d(8, 20, 0), night: NightDTO(sleepEventId: "s", startedAt: d(8, 19, 30)))
        XCTAssertFalse(isNight([ev("s", d(8, 19, 30), d(9, 6, 40))], p, d(11, 14, 0)), "a plan left on the phone for three days")
    }

    func testTheRingOfAnOpenNightStartsWhenTheNightsSleepBegan() {
        let p = plan(created: d(11, 20, 0), night: NightDTO(sleepEventId: "s", startedAt: d(11, 19, 55)))
        let g = DayRingGeometry.make(events: [ev("s", d(11, 19, 55), nil)], plan: p, now: d(11, 21, 0), calendar: cal)
        XCTAssertTrue(g.isNight)
        XCTAssertEqual(g.start, d(11, 19, 55))
    }

    // MARK: The clock rule without a plan (the server's)

    func testWithoutAPlanTheServersClockRuleApplies() {
        // opens before 5:00, not 6:30
        XCTAssertTrue(isNight([ev("a", d(12, 4, 50), nil)], nil, d(12, 5, 10)))
        XCTAssertFalse(isNight([ev("b", d(12, 5, 40), nil)], nil, d(12, 6, 0)), "5:40 AM is a morning nap")
        // 18:30 and later with no bedtime row
        XCTAssertTrue(isNight([ev("c", d(11, 18, 30), nil)], nil, d(11, 18, 45)))
        XCTAssertFalse(isNight([ev("d", d(11, 18, 20), nil)], nil, d(11, 18, 35)), "18:20 is a nap")
        // a sleep that ended in under 20 minutes does not open the night
        XCTAssertFalse(isNight([ev("e", d(11, 19, 0), d(11, 19, 15))], nil, d(11, 19, 40)))
    }

    func testOnlyABedtimeRowForThisEveningCounts() {
        // yesterday's plan (bedtime 7:10 PM on the 10th), a sleep at 10 PM on the 11th: no row for this evening, so 18:30 decides
        let yesterdays = PlanDTO(rows: [bedtime(10, 19, 10)], createdAt: d(10, 14, 0))
        XCTAssertTrue(isNight([ev("a", d(11, 22, 0), nil)], yesterdays, d(11, 22, 20)))
        XCTAssertTrue(isNight([ev("b", d(11, 18, 30), nil)], yesterdays, d(11, 18, 45)))
        XCTAssertFalse(isNight([ev("c", d(11, 18, 0), nil)], yesterdays, d(11, 18, 20)), "before 18:30 with no row for this evening: a nap")
        // a plan that holds tomorrow's bedtime only
        let tomorrows = PlanDTO(rows: [bedtime(12, 19, 10)], createdAt: d(11, 21, 0))
        XCTAssertTrue(isNight([ev("d", d(11, 21, 30), nil)], tomorrows, d(11, 21, 40)))
        XCTAssertFalse(isNight([ev("e", d(11, 18, 0), nil)], tomorrows, d(11, 18, 20)))
        // a row for this evening, 7:10 PM: from 75 minutes before, no upper limit
        let today = PlanDTO(rows: [bedtime(11, 19, 10)], createdAt: d(11, 14, 0))
        XCTAssertTrue(isNight([ev("f", d(11, 17, 55), nil)], today, d(11, 18, 5)))
        XCTAssertFalse(isNight([ev("g", d(11, 17, 40), nil)], today, d(11, 17, 44)))
        XCTAssertTrue(isNight([ev("h", d(11, 23, 55), nil)], today, d(12, 0, 5)))
    }

    func testTheNightContinuesThroughAFeedAndTheNextSleep() {
        let first = ev("a", d(11, 19, 30), d(12, 2, 0)), again = ev("b", d(12, 2, 40), nil)
        XCTAssertTrue(isNight([first, again], nil, d(12, 4, 0)))
        // 5:10 start is not an opener by itself, the night is already open
        let late = ev("b", d(12, 5, 10), nil)
        XCTAssertTrue(isNight([first, late], nil, d(12, 5, 30)))
    }
}
