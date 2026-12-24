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
        var p = plan(created: d(11, 20, 5), night: nil)
        p.rows.append(PlanRow(id: "n3", kind: PlanKind.nap, earliest: d(11, 20, 0), likely: d(11, 20, 0), latest: d(11, 20, 20), sleepEventId: "n"))
        XCTAssertFalse(isNight([nap], p, d(11, 20, 30)), "the clock would say night; the model tied it to a nap row")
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

    // MARK: Review of the first version

    func testTheCloseTimeIsTheServersWhateverTheTimeTheNightBegan() {
        // bedtime row 7:10 PM, can wake from 6:00 AM; he went down at 8:30 PM (more than 75 minutes after the row)
        let p = plan(created: d(11, 20, 40), night: NightDTO(sleepEventId: "s", startedAt: d(11, 20, 30)), bed: bedtime(11, 19, 10, canWake: d(12, 6, 0)))
        let up = ev("s", d(11, 20, 30), d(12, 4, 50))
        XCTAssertTrue(isNight([up], p, d(12, 5, 20)), "awake since 4:50, but the close time is 6:00, not 5:00")
        XCTAssertFalse(isNight([up], p, d(12, 6, 5)))
        // first asleep after midnight, the row is from the evening before
        let late = plan(created: d(12, 0, 40), night: NightDTO(sleepEventId: "s", startedAt: d(12, 0, 30)), bed: bedtime(11, 19, 10, canWake: d(12, 6, 0)))
        XCTAssertTrue(isNight([ev("s", d(12, 0, 30), d(12, 4, 0))], late, d(12, 5, 20)))
        XCTAssertFalse(isNight([ev("s", d(12, 0, 30), d(12, 4, 0))], late, d(12, 6, 10)))
        // a can-wake time more than 18 hours after the start is not used: 5:00
        let far = plan(created: d(11, 20, 40), night: NightDTO(sleepEventId: "s", startedAt: d(11, 20, 30)), bed: bedtime(11, 19, 10, canWake: d(12, 15, 0)))
        XCTAssertFalse(isNight([ev("s", d(11, 20, 30), d(12, 4, 0))], far, d(12, 5, 10)))
    }

    func testAWakeAtOrAfterTheCloseTimeEndsThatNightForGood() {
        // an old plan, still carrying the open night; woke at 6:40, a nap at 9:00
        let p = plan(created: d(11, 19, 40), night: NightDTO(sleepEventId: "s", startedAt: d(11, 19, 30)), bed: bedtime(11, 19, 10, canWake: d(12, 6, 0)))
        let night = ev("s", d(11, 19, 30), d(12, 6, 40))
        let nap = ev("nap", d(12, 9, 0), nil)
        XCTAssertFalse(isNight([night], p, d(12, 7, 30)))
        XCTAssertFalse(isNight([night, nap], p, d(12, 9, 30)), "a morning nap does not bring back last night")
        let g = DayRingGeometry.make(events: [night, nap], plan: p, now: d(12, 9, 30), calendar: cal)
        XCTAssertFalse(g.isNight)
        // a stir before the close time does not end it
        let stir = ev("s", d(11, 19, 30), d(12, 3, 0)), back = ev("b", d(12, 3, 40), nil)
        XCTAssertTrue(isNight([stir, back], p, d(12, 4, 0)))
    }

    func testASleepThatAPlanRowNamesIsKnownToThePlanEvenWhenItChanges() {
        // the model tied the 6:00 PM sleep to a nap row (night: null); the parent taps Awake at 6:40
        var p = plan(created: d(11, 18, 5), night: nil, bed: bedtime(11, 19, 10))
        p.rows.append(PlanRow(id: "n3", kind: PlanKind.nap, earliest: d(11, 18, 0), likely: d(11, 18, 0), latest: d(11, 18, 20), sleepEventId: "nap"))
        var nap = ev("nap", d(11, 18, 0), d(11, 18, 40)); nap.updatedAt = d(11, 18, 41)
        XCTAssertFalse(isNight([nap], p, d(11, 18, 45)), "no flash of the night view until the next plan")
        // an unnamed sleep that changed after the plan still follows the clock
        var other = ev("other", d(11, 18, 50), nil); other.updatedAt = d(11, 18, 50)
        XCTAssertTrue(isNight([nap, other], p, d(11, 19, 0)))
    }

    func testTheServersTimesWithMillisecondsDecodeWithTheAppsOwnDecoder() throws {
        let json = #"{"rows":[],"createdAt":"2026-12-11T20:00:00.123Z","night":{"sleepEventId":"s1","startedAt":"2026-12-11T19:30:00.456Z","endedAt":"2026-12-12T06:50:00.789Z"}}"#
        let p = try LullJSON.decoder.decode(PlanDTO.self, from: Data(json.utf8))
        XCTAssertTrue(p.nightKnown)
        XCTAssertEqual(p.night?.sleepEventId, "s1")
        XCTAssertEqual(try XCTUnwrap(p.night?.startedAt).timeIntervalSince1970, d(11, 19, 30).timeIntervalSince1970 + 0.456, accuracy: 0.01)
        XCTAssertEqual(p.night?.isOpen, false)
        let open = try LullJSON.decoder.decode(PlanDTO.self, from: Data(#"{"rows":[],"createdAt":"2026-12-11T20:00:00.123Z","night":{"sleepEventId":"s1","startedAt":"2026-12-11T19:30:00.456Z"}}"#.utf8))
        XCTAssertEqual(open.night?.isOpen, true)
        let null = try LullJSON.decoder.decode(PlanDTO.self, from: Data(#"{"rows":[],"createdAt":"2026-12-11T20:00:00.123Z","night":null}"#.utf8))
        XCTAssertTrue(null.nightKnown); XCTAssertNil(null.night)
    }

    func testTheRingAlsoDoesNotTrustAnOpenNightOlderThanEighteenHours() {
        // a plan a day old with its night still open; tonight's sleep began at 7:05 PM
        let p = plan(created: d(10, 20, 0), night: NightDTO(sleepEventId: "old", startedAt: d(10, 19, 10)))
        let g = DayRingGeometry.make(events: [ev("old", d(10, 19, 10), d(11, 6, 40)), ev("tonight", d(11, 19, 5), nil)], plan: p, now: d(11, 21, 0), calendar: cal)
        XCTAssertTrue(g.isNight)
        XCTAssertEqual(g.start, d(11, 19, 5), "tonight's sleep, not last night's open night")
    }

    // MARK: A sleep older than the plan that runs into the night (the 10:20 PM evening)

    func testAStillGoingSleepOlderThanThePlanBecomesTheNightAtBedtimeWhilePlanNightIsNull() {
        // asleep since 17:40; the plan was saved at 18:00 with night null and a bedtime at 19:15; nothing logged since
        let p = plan(created: d(11, 18, 0), night: nil, bed: bedtime(11, 19, 15))
        let asleep = ev("s", d(11, 17, 40), nil)
        XCTAssertFalse(isNight([asleep], p, d(11, 18, 30)), "before the bedtime it is a nap")
        XCTAssertFalse(isNight([asleep], p, d(11, 19, 10)))
        XCTAssertTrue(isNight([asleep], p, d(11, 19, 15)), "the bedtime itself")
        XCTAssertTrue(isNight([asleep], p, d(11, 22, 20)), "10:20 PM: the night, with no plan newer than the sleep")
        XCTAssertEqual(DayRingGeometry.make(events: [asleep], plan: p, now: d(11, 22, 20), calendar: cal).start, d(11, 17, 40), "the ring starts when the sleep began")
        // a nap row names the sleep and its end is still ahead: the model's decision, the phone leaves it
        var named = p
        named.rows.append(PlanRow(id: "n", kind: PlanKind.nap, earliest: d(11, 17, 40), likely: d(11, 17, 40), latest: d(11, 18, 0),
                                  gradient: Gradient(shouldWakeBy: d(11, 20, 0)), sleepEventId: "s"))
        XCTAssertFalse(isNight([asleep], named, d(11, 19, 30)), "the nap row's end (8 PM) is ahead at 7:30 PM")
        XCTAssertTrue(isNight([asleep], named, d(11, 22, 20)), "its end has long passed: bedtime came, the night")
    }

    func testASleepTheServerLinkedToTheBedtimeRowIsStillTheNight() {
        // 5:40 PM asleep, named on the bedtime row (7:00 PM) by the server's own linking; night null; plan from 5:41 PM
        var p = plan(created: d(11, 17, 41), night: nil, bed: bedtime(11, 19, 0))
        p.rows[0].sleepEventId = "s"
        let asleep = ev("s", d(11, 17, 40), nil)
        XCTAssertFalse(isNight([asleep], p, d(11, 18, 30)))
        XCTAssertTrue(isNight([asleep], p, d(11, 22, 20)), "by time, not by name")
    }

    func testAPlanSavedAfterTheBedtimeIsLeftAlone() {
        // asleep since 5:40 PM, bedtime 7:00 PM; a plan saved at 8:00 PM says night null: the decision came after the bedtime
        let p = plan(created: d(11, 20, 0), night: nil, bed: bedtime(11, 19, 0))
        XCTAssertFalse(isNight([ev("s", d(11, 17, 40), nil)], p, d(11, 22, 20)))
    }

    func testASleepThatStartsAtEightOrLaterIsTheNightEvenWithALaterBedtimeRow() {
        // TestFlight 3: asleep since 8:00 PM, the plan's bedtime row is at 11:30 PM, 10:20 PM
        let p = plan(created: d(11, 20, 5), night: nil, known: false, bed: bedtime(11, 23, 30))
        XCTAssertTrue(isNight([ev("s", d(11, 20, 0), nil)], p, d(11, 22, 20)))
        XCTAssertTrue(isNight([ev("t", d(11, 20, 30), nil)], p, d(11, 20, 40)))
        // a catnap from before 8 PM still waits for the bedtime row
        XCTAssertFalse(isNight([ev("c", d(11, 19, 20), nil)], PlanDTO(rows: [bedtime(11, 21, 0)], createdAt: d(11, 14, 0)), d(11, 20, 5)))
        // unless a nap row names it and its end is ahead
        var named = plan(created: d(11, 20, 5), night: nil, bed: bedtime(11, 23, 30))
        named.rows.append(PlanRow(id: "n", kind: PlanKind.nap, earliest: d(11, 20, 0), likely: d(11, 20, 0), latest: d(11, 20, 20), sleepEventId: "s"))
        XCTAssertFalse(isNight([ev("s", d(11, 20, 0), nil)], named, d(11, 20, 30)))
    }

    func testTheRingUsesTheSameTwentyFourHoursForAStillOpenNightSleep() {
        // a night sleep never ended in the log: at 2 PM the next day (18.5 hours) it is still the night, ring from its start
        let asleep = ev("s", d(11, 19, 10), nil)
        let g = DayRingGeometry.make(events: [asleep], plan: nil, now: d(12, 14, 0), calendar: cal)
        XCTAssertEqual(g.isNight, HomeModel.make(events: [asleep], plan: nil, now: d(12, 14, 0), calendar: cal).isNight)
        XCTAssertEqual(g.start, d(11, 19, 10), "from the sleep's own start, not the 7:30 PM guess")
    }

    func testASleepTheModelTiedToANapBecomesTheNightAtBedtimeNotWhenTheNapRowsWakeTimePasses() {
        // 6:40 PM sleep tied to a nap row (wake by 7:10 PM), bedtime 7:45 PM, a plan from 6:41 PM, night null
        var p = plan(created: d(11, 18, 41), night: nil, bed: bedtime(11, 19, 45))
        p.rows.append(PlanRow(id: "n3", kind: PlanKind.nap, earliest: d(11, 18, 40), likely: d(11, 18, 40), latest: d(11, 19, 0),
                              gradient: Gradient(shouldWakeBy: d(11, 19, 10)), sleepEventId: "s"))
        let asleep = ev("s", d(11, 18, 40), nil)
        XCTAssertFalse(isNight([asleep], p, d(11, 19, 5)), "a nap")
        XCTAssertFalse(isNight([asleep], p, d(11, 19, 11)), "the nap row's wake time passed: still not the night, bedtime has not come")
        XCTAssertFalse(isNight([asleep], p, d(11, 19, 44)))
        XCTAssertTrue(isNight([asleep], p, d(11, 19, 45)), "bedtime came")
        XCTAssertTrue(isNight([asleep], p, d(11, 22, 20)))
    }

    func testTheEightPMClockOnlyAppliesWhenNoBedtimeIsStillAhead() {
        // bedtime 21:00, a catnap from 19:20: not the night at 20:05, the night once bedtime comes
        let p = PlanDTO(rows: [bedtime(11, 21, 0)], createdAt: d(11, 14, 0))
        let nap = ev("c", d(11, 19, 20), nil)
        XCTAssertFalse(isNight([nap], p, d(11, 20, 5)))
        XCTAssertTrue(isNight([nap], p, d(11, 21, 0)))
        // paid tier with no bedtime row at all: the 8 PM clock still decides
        let bare = PlanDTO(rows: [], createdAt: d(11, 14, 0))
        XCTAssertFalse(isNight([ev("d", d(11, 17, 40), nil)], bare, d(11, 19, 59)))
        XCTAssertTrue(isNight([ev("d", d(11, 17, 40), nil)], bare, d(11, 20, 0)))
        // free tier (plan == nil): pre-18:00 open sleeps flip at 22:00 (Rule B)
        XCTAssertFalse(isNight([ev("d", d(11, 17, 40), nil)], nil, d(11, 21, 59)))
        XCTAssertTrue(isNight([ev("d", d(11, 17, 40), nil)], nil, d(11, 22, 0)))
    }

    func testAStillGoingSleepIsNotAskedTheClockAgainUntilHeWakes() {
        // no bedtime row, asleep since 17:40: night at 22:00, still at 4:45, 5:30 and 6:45 while he sleeps
        let asleep = ev("s", d(11, 17, 40), nil)
        for now in [d(11, 22, 0), d(12, 4, 45), d(12, 5, 30), d(12, 6, 45)] {
            XCTAssertTrue(isNight([asleep], nil, now), "\(now)")
        }
        // the close applies to a wake-up: up at 7:00 after 5:00, the day
        XCTAssertFalse(isNight([ev("s", d(11, 17, 40), d(12, 7, 0))], nil, d(12, 7, 10)))
        XCTAssertEqual(HomeModel.make(events: [asleep], plan: nil, now: d(12, 5, 30), calendar: cal).nightCloseAt, d(12, 5, 0))
    }

    func testTheRingDoesNotUseADayOldPlansBedtimeRow() {
        // a plan a day old: bedtime row at 7:10 PM yesterday and the night still open; tonight's sleep began at 7:05 PM
        let old = plan(created: d(10, 20, 0), night: NightDTO(sleepEventId: "old", startedAt: d(10, 19, 10)), bed: bedtime(10, 19, 10))
        let g = DayRingGeometry.make(events: [ev("old", d(10, 19, 10), d(11, 6, 40)), ev("tonight", d(11, 19, 5), nil)], plan: old, now: d(11, 21, 0), calendar: cal)
        XCTAssertTrue(g.isNight)
        XCTAssertEqual(g.start, d(11, 19, 5), "not yesterday's bedtime")
    }

    // MARK: The status line names the real close time

    func testTheNightStatusLineNamesTheCloseTime() {
        let p = plan(created: d(11, 19, 40), night: NightDTO(sleepEventId: "s", startedAt: d(11, 19, 30)), bed: bedtime(11, 19, 10, canWake: d(12, 6, 0)))
        let up = ev("s", d(11, 19, 30), d(12, 2, 0))
        for now in [d(12, 3, 0), d(12, 5, 20)] {
            let h = HomeModel.make(events: [up], plan: p, now: now, calendar: cal)
            XCTAssertEqual(h.headline(now: now, calendar: cal), "Before 6:00\u{00A0}AM it's still night.", "\(now)")
        }
        // no can-wake time: 5:00
        let q = plan(created: d(11, 19, 40), night: NightDTO(sleepEventId: "s", startedAt: d(11, 19, 30)))
        XCTAssertEqual(HomeModel.make(events: [up], plan: q, now: d(12, 3, 0), calendar: cal).headline(now: d(12, 3, 0), calendar: cal), "Before 5:00\u{00A0}AM it's still night.")
    }

    func testStillAsleepWhenTheBedtimeCameStaysInTheFallback() {
        // the server's clock rule gets this case too: asleep since 5:40 PM, bedtime row 7:10 PM, at 10:20 PM, no plan.night
        let p = PlanDTO(rows: [bedtime(11, 19, 10)], createdAt: d(11, 14, 0))
        XCTAssertTrue(isNight([ev("s", d(11, 17, 40), nil)], p, d(11, 22, 20)))
    }

    // MARK: The clock rule without a plan (the server's)

    func testWithoutAPlanTheServersClockRuleApplies() {
        // opens before 5:00, not 6:30
        XCTAssertTrue(isNight([ev("a", d(12, 4, 50), nil)], nil, d(12, 5, 10)))
        XCTAssertFalse(isNight([ev("b", d(12, 5, 40), nil)], nil, d(12, 6, 0)), "5:40 AM is a morning nap")
        // LUL-156 Rule B: 18:00-19:59 open sleeps stay day until 20:00 (or 90 min); >= 20:00 is provisional night straight away
        XCTAssertFalse(isNight([ev("c", d(11, 18, 30), nil)], nil, d(11, 18, 45)), "18:30 stays day before 20:00")
        XCTAssertTrue(isNight([ev("c", d(11, 18, 30), nil)], nil, d(11, 20, 0)), "18:30 flips to night at 20:00")
        XCTAssertTrue(isNight([ev("c2", d(11, 20, 0), nil)], nil, d(11, 20, 5)), "20:00 is provisional night straight away")
        XCTAssertFalse(isNight([ev("d", d(11, 18, 20), nil)], nil, d(11, 18, 35)), "18:20 is a nap")
        // a finished short evening sleep (< 90 min, before 22:00) does not open the night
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
        // LUL-156 free tier: continuation stops at the 05:00 morning close (04:50 continues, 05:10 is a morning nap); paid tier unchanged
        let beforeClose = ev("b0", d(12, 4, 50), nil)
        XCTAssertTrue(isNight([first, beforeClose], nil, d(12, 5, 30)))
        let late = ev("b", d(12, 5, 10), nil)
        XCTAssertFalse(isNight([first, late], nil, d(12, 5, 30)), "free tier: 5:10 after waking at 2:00 is past the 5:00 close")
        XCTAssertTrue(isNight([first, late], PlanDTO(rows: [], createdAt: d(11, 14, 0)), d(12, 5, 30)), "paid tier unchanged")
        // LUL-124: sleep starting <= 30 min after a pre-05:00 waking (04:50 -> 05:05 / 05:20) continues the night on free tier too; > 30 min (05:25) is a nap
        let preFiveWake = ev("a2", d(11, 19, 30), d(12, 4, 50))
        XCTAssertTrue(isNight([preFiveWake, ev("b15", d(12, 5, 5), nil)], nil, d(12, 5, 15)), "free tier (LUL-124): 04:50 -> 05:05 (15 min) is night")
        XCTAssertTrue(isNight([preFiveWake, ev("b30", d(12, 5, 20), nil)], nil, d(12, 5, 25)), "free tier (LUL-124): 04:50 -> 05:20 (30 min) is night")
        XCTAssertFalse(isNight([preFiveWake, ev("b35", d(12, 5, 25), nil)], nil, d(12, 5, 30)), "free tier (LUL-124): 04:50 -> 05:25 (35 min) is nap")
    }

    /// Rendered `dayRing` accessibility value ("day" / "night", HomeView: `h.isNight ? "night" : "day"`) matches the plan/clock rule.
    func testDayRingAccessibilityValueMatchesDayAndNightRule() throws {
        let lastNight = ev("lastNight", d(11, 19, 30), d(12, 6, 50))
        let morningNap = ev("nap1", d(12, 9, 45), d(12, 11, 0))
        for now in [d(12, 14, 35), d(12, 19, 20)] {
            let h = HomeModel.make(events: [lastNight, morningNap], plan: nil, now: now, calendar: cal)
            XCTAssertFalse(h.isNight, "afternoon/evening with last night in log stays on the day ring")
        }
        let openSleep = ev("night", d(11, 19, 45), nil)
        let openPlan = plan(created: d(11, 19, 50), night: NightDTO(sleepEventId: "night", startedAt: d(11, 19, 45)),
                            bed: bedtime(11, 19, 30, canWake: d(12, 6, 0)))
        let hNight = HomeModel.make(events: [openSleep], plan: openPlan, now: d(12, 0, 30), calendar: cal)
        XCTAssertTrue(hNight.isNight, "open plan night at 00:30 uses the night ring")
        let homeView = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Lull/Home/HomeView.swift")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: homeView.path), "the app sources are not on this runner")
        let src = try String(contentsOf: homeView, encoding: .utf8)
        XCTAssertTrue(src.contains(#".accessibilityIdentifier("dayRing").accessibilityValue(h.isNight ? "night" : "day")"#),
                      "HomeView exposes dayRing accessibilityValue directly from h.isNight")
    }
}
