import XCTest
@testable import Lull

/// The Today timeline of the iPad: the day's wake-up, feeds (clustered), sleeps, decisions as question → answer, now, the next nap and bedtime.
@MainActor final class TodayTimelineTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let baby = BabyRef(name: "Arden", pronoun: .he)
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func bottle(_ id: String, _ at: Date, ml: Double = 120) -> EventDTO { EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["takenMl": .number(ml)], updatedAt: at) }
    func plan() -> PlanDTO {
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 50), likely: t(14, 55), latest: t(15, 10),
                          gradient: Gradient(idealDown: t(14, 55), shouldWakeBy: t(15, 45)))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))
        return PlanDTO(rows: [nap, bed], dayStart: t(7, 5), createdAt: t(7))
    }
    func build(_ ev: [EventDTO], now: Date) -> [TodayTimeline.Entry] {
        TodayTimeline.entries(events: ev, plan: plan(), now: now, calendar: cal, baby: baby)
    }

    func testComingUpFirstThenNowThenTheDayNewestFirst() {
        let ev = [sleep("s1", t(8, 56), t(9, 50)), bottle("f1", t(7, 40)), sleep("s2", t(11, 4), t(12, 38))]
        let e = build(ev, now: t(13, 20))
        XCTAssertEqual(e.map(\.kind), [.heading, .planned, .planned, .now, .sleep, .sleep, .feed, .wake])
        XCTAssertEqual(e.dropFirst().map(\.time), [t(14, 55), t(19), t(13, 20), t(11, 4), t(8, 56), t(7, 40), t(7, 5)])
        XCTAssertEqual(e[0].title, "Coming up", "no predicted feeds: just what is planned")
        XCTAssertEqual(e[1].title, "Next nap"); XCTAssertEqual(e[1].detail, "~2:55 pm for ~50 min")
        XCTAssertEqual(e[2].title, "Bedtime"); XCTAssertEqual(e[2].detail, "~7:00 pm")
        XCTAssertEqual(e[3].title, "Now")
        XCTAssertEqual(e[5].title, "Sleep"); XCTAssertEqual(e[5].detail, "8:56 am – 9:50 am · 54 min")
        XCTAssertEqual(e[7].title, "Woke up")
        XCTAssertEqual(e.map(\.isFuture), [true, true, true, false, false, false, false, false])
        XCTAssertFalse(build(ev, now: t(20)).contains { $0.kind == .heading }, "nothing coming up: no heading")
    }

    func testFeedsCloseTogetherAreOneEntry() {
        let ev = [bottle("a", t(14, 5)), bottle("b", t(14, 20)), bottle("c", t(14, 40)), bottle("d", t(17, 0), ml: 90)]
        let feeds = build(ev, now: t(18)).filter { $0.kind == .feed }   // newest first
        XCTAssertEqual(feeds.count, 2)
        // newest first
        XCTAssertEqual(feeds[1].title, "3 feeds"); XCTAssertEqual(feeds[1].detail, "2:05 pm – 2:40 pm")
        XCTAssertEqual(feeds[1].eventIDs, ["a", "b", "c"])
        XCTAssertEqual(feeds[0].title, "Bottle"); XCTAssertEqual(feeds[0].detail, "5:00 pm · 90 ml", "a single feed shows its time")
    }

    func testADecisionReadsQuestionThenAnswer() {
        let d = EventDTO(id: "d", type: EventKind.decision, start: t(12, 30), payload: ["choice": "ten_more", "promptId": "nap-2:should_wake_by"], updatedAt: t(12, 30))
        let e = build([d], now: t(13)).first { $0.kind == .decision }
        XCTAssertEqual(e?.title, "Wake Arden?")
        XCTAssertEqual(e?.detail, "→ 10 more minutes")
        XCTAssertEqual(e?.eventIDs, ["d"])
    }

    func testAnOpenSleepIsStillGoingAndNothingShowsIdsOrKeys() {
        let e = build([sleep("s", t(11, 4), nil)], now: t(11, 50))
        let s = e.first { $0.kind == .sleep }
        XCTAssertEqual(s?.detail, "since 11:04 am · 46 min so far")
        for entry in e { XCTAssertFalse(DecisionText.looksLikeAnId(entry.title + entry.detail), "\(entry)") }
    }

    func testPastPlanRowsAreNotShownAsPlanned() {
        let e = build([], now: t(16))
        XCTAssertEqual(e.filter { $0.kind == .planned }.map(\.title), ["Bedtime"], "the 2:55 nap row is in the past")
    }

    func testWhatWasLoggedIsNewestFirstAndFollowsNow() {
        let ev = [sleep("s1", t(8, 56), t(9, 50)), bottle("f1", t(7, 40)), bottle("f2", t(12, 40))]
        let e = build(ev, now: t(13, 20))
        let nowIndex = e.firstIndex { $0.kind == .now }!
        let logged = e[(nowIndex + 1)...]
        XCTAssertEqual(logged.map(\.time), logged.map(\.time).sorted(by: >), "the day so far runs newest first")
        XCTAssertEqual(logged.last?.kind, .wake, "the wake-up is last")
    }
}
