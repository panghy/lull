import XCTest
@testable import Lull

/// The Today feed (the iPhone's second page, the iPad's right column): "Coming up" (predicted feeds, the next nap, bedtime), soonest
/// first, then "Earlier today" (or "Earlier tonight"), newest first, with a quiet summary. No Now row.
@MainActor final class TodayTimelineTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let baby = BabyRef(name: "Arden", pronoun: .he)
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    func t(_ h: Int, _ m: Int = 0, day: Int = 11) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    func sleep(_ id: String, _ s: Date, _ e: Date?, location: String? = nil) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: s, end: e, payload: location.map { ["location": .string($0)] } ?? [:], updatedAt: s)
    }
    func bottle(_ id: String, _ at: Date, ml: Double = 120, note: String? = nil, by member: String? = nil) -> EventDTO {
        var p: [String: JSONValue] = ["takenMl": .number(ml), "offeredMl": .number(ml), "milk": "formula"]
        if let note { p["note"] = .string(note) }
        return EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: p, updatedAt: at, memberId: member)
    }
    func diaper(_ id: String, _ at: Date, _ kind: String = "wet") -> EventDTO {
        EventDTO(id: id, type: EventKind.diaper, start: at, end: at, payload: ["kind": .string(kind)], updatedAt: at)
    }
    func plan() -> PlanDTO {
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 50), likely: t(14, 55), latest: t(15, 10),
                          gradient: Gradient(idealDown: t(14, 55), shouldWakeBy: t(15, 45)))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))
        return PlanDTO(rows: [nap, bed], dayStart: t(7, 5), createdAt: t(7))
    }
    let me = MemberDTO(id: "m-me", displayName: "Clement", role: .owner)
    let sam = MemberDTO(id: "m-sam", displayName: "Sam", role: .caregiver)
    var account: AccountDTO { AccountDTO(member: me, members: [me, sam]) }
    func build(_ ev: [EventDTO], now: Date, usePlan: Bool = true) -> [TodayTimeline.Section] {
        TodayTimeline.sections(events: ev, plan: usePlan ? plan() : nil, now: now, calendar: cal, baby: baby, account: account)
    }

    func testComingUpSoonestFirstThenEarlierTodayNewestFirstWithNoNowRow() {
        let ev = [sleep("s1", t(8, 56), t(9, 50)), bottle("f1", t(7, 40)), sleep("s2", t(11, 4), t(12, 38), location: "crib"), diaper("d1", t(13))]
        let s = build(ev, now: t(13, 20))
        XCTAssertEqual(s.map(\.id), [.comingUp, .earlier])
        XCTAssertEqual(s.map(\.title), ["Coming up", "Earlier today"])
        XCTAssertNil(s[0].summary, "Coming up has no summary")
        XCTAssertEqual(s[0].entries.map(\.title), ["Next nap", "Bedtime"])
        XCTAssertEqual(s[0].entries.map(\.detail), ["~2:55 pm for ~50 min", "~7:00 pm"])
        XCTAssertTrue(s[0].entries.allSatisfy(\.isFuture))
        let earlier = s[1].entries
        XCTAssertEqual(earlier.map(\.kind), [.diaper, .sleep, .sleep, .feed, .wake])
        XCTAssertEqual(earlier.map(\.time), [t(13), t(11, 4), t(8, 56), t(7, 40), t(7, 5)], "newest first, the wake-up last")
        XCTAssertFalse(s.flatMap(\.entries).contains { $0.title == "Now" || $0.id == "now" }, "no Now row")
        XCTAssertEqual(earlier[1].title, "Nap 2"); XCTAssertEqual(earlier[1].detail, "11:04 am – 12:38 pm · crib"); XCTAssertEqual(earlier[1].trailing, "1 h 34")
        XCTAssertEqual(earlier[2].title, "Nap 1"); XCTAssertEqual(earlier[2].detail, "8:56 am – 9:50 am"); XCTAssertEqual(earlier[2].trailing, "54 min")
        XCTAssertEqual(earlier[0].title, "Diaper"); XCTAssertEqual(earlier[0].detail, "1:00 pm · wet")
        XCTAssertEqual(earlier[4].title, "Woke up"); XCTAssertEqual(earlier[4].detail, "7:05 am")
    }

    func testTheSummaryCountsFeedsNapsAndDiapersAndLeavesOutNone() {
        let ev = [sleep("s1", t(8, 56), t(9, 50)), bottle("f1", t(7, 40)), sleep("s2", t(11, 4), t(12, 38)), diaper("d1", t(13)), diaper("d2", t(10)),
                  bottle("f2", t(10, 30)), bottle("f3", t(12, 50))]
        XCTAssertEqual(build(ev, now: t(13, 20)).last?.summary, "3 feeds · 2 naps · 2 diapers")
        XCTAssertEqual(build([bottle("f1", t(7, 40)), sleep("s1", t(8, 56), t(9, 50)), diaper("d1", t(10))], now: t(13)).last?.summary, "1 feed · 1 nap · 1 diaper")
        XCTAssertEqual(build([bottle("f1", t(7, 40)), bottle("f2", t(9))], now: t(13)).last?.summary, "2 feeds", "none of a kind: left out")
        XCTAssertNil(build([], now: t(13)).last?.summary, "only the wake-up: no summary")
    }

    func testEachFeedIsItsOwnRowWithWhoLoggedItAndTheNote() {
        let ev = [bottle("a", t(12, 50), ml: 90, note: "He pushed the last bit away.", by: "m-sam"), bottle("b", t(12, 40), by: "m-me"), bottle("c", t(12, 30))]
        let feeds = build(ev, now: t(13)).last!.entries.filter { $0.kind == .feed }
        XCTAssertEqual(feeds.map(\.eventIDs), [["a"], ["b"], ["c"]], "close feeds are not merged")
        XCTAssertEqual(feeds[0].title, "Bottle")
        XCTAssertEqual(feeds[0].detail, "12:50 pm · 90 ml formula")
        XCTAssertEqual(feeds[0].footnote, "Logged by Sam · “He pushed the last bit away.”")
        XCTAssertEqual(feeds[1].footnote, "Logged by you")
        XCTAssertNil(feeds[2].footnote, "no member, no note: no third line")
    }

    func testADecisionReadsQuestionThenAnswerAndWhoAnswered() {
        let d = EventDTO(id: "d", type: EventKind.decision, start: t(12, 30), payload: ["choice": "ten_more", "promptId": "nap-2:should_wake_by"],
                         updatedAt: t(12, 30), memberId: "m-me")
        let e = build([d], now: t(13)).last!.entries.first { $0.kind == .decision }
        XCTAssertEqual(e?.title, "Wake Arden?")
        XCTAssertEqual(e?.detail, "12:30 pm → 10 more minutes")
        XCTAssertEqual(e?.footnote, "Answered by you")
        XCTAssertEqual(e?.eventIDs, ["d"])
    }

    func testAtNightTheHeadingIsEarlierTonightAndAnEmptyComingUpIsHidden() {
        // the evening of the 10th into the 11th: put down 7:10 pm, awake 11:40 pm, back down at 12:05 am, now 2:14 am
        let ev = [bottle("day", t(15, day: 10)), sleep("night", t(19, 10, day: 10), t(23, 40, day: 10), location: "crib"),
                  bottle("dream", t(22, 30, day: 10)), diaper("d", t(23, 42, day: 10)), sleep("again", t(0, 5), nil)]
        let s = build(ev, now: t(2, 14), usePlan: false)
        XCTAssertEqual(s.map(\.id), [.earlier], "nothing coming up at night: no Coming up section")
        XCTAssertEqual(s[0].title, "Earlier tonight")
        XCTAssertEqual(s[0].summary, "1 feed · 1 diaper", "a night sleep is not a nap; the afternoon's bottle is not tonight's")
        let e = s[0].entries
        XCTAssertEqual(e.map(\.id), ["sleep-again", "diaper-d", "sleep-night", "feed-dream"])
        XCTAssertEqual(e[0].title, "Asleep"); XCTAssertEqual(e[0].detail, "since 12:05 am"); XCTAssertEqual(e[0].trailing, "2 h 9 so far")
        XCTAssertEqual(e[2].title, "Night sleep"); XCTAssertEqual(e[2].detail, "7:10 pm – 11:40 pm · crib"); XCTAssertEqual(e[2].trailing, "4 h 30")
        XCTAssertFalse(e.contains { $0.kind == .wake }, "no wake-up at night")
    }

    func testAtNightComingUpHasOnlyWhatIsBeforeTheMorning() {
        // 2:14 am in the night: tomorrow's nap and bedtime are not "coming up" yet
        let tomorrowNap = PlanRow(id: "n1", kind: PlanKind.nap, earliest: t(9), likely: t(9, 10), latest: t(9, 30))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))
        let p = PlanDTO(rows: [tomorrowNap, bed], dayStart: nil, createdAt: t(19, 0, day: 10))
        let ev = [sleep("night", t(19, 10, day: 10), nil)]
        let s = TodayTimeline.sections(events: ev, plan: p, now: t(2, 14), calendar: cal, baby: baby)
        XCTAssertEqual(s.map(\.id), [.earlier], "nothing before the morning: no Coming up")
        XCTAssertEqual(s.first?.title, "Earlier tonight")
    }

    func testAnEmptyComingUpIsHiddenByDayToo() {
        XCTAssertEqual(build([bottle("f", t(19, 30))], now: t(20)).map(\.id).first, .earlier, "after bedtime's row: nothing coming up")
    }

    func testAnOpenNapIsStillGoingAndNothingShowsIdsOrKeys() {
        let s = build([sleep("s", t(11, 4), nil)], now: t(11, 50))
        let nap = s.last!.entries.first { $0.kind == .sleep }
        XCTAssertEqual(nap?.title, "Asleep"); XCTAssertEqual(nap?.detail, "since 11:04 am"); XCTAssertEqual(nap?.trailing, "46 min so far")
        for entry in s.flatMap(\.entries) { XCTAssertFalse(DecisionText.looksLikeAnId(entry.title + entry.detail), "\(entry)") }
    }

    func testEntriesAtTheSameTimeHaveAStableOrderAndTheWakeUpStaysLast() {
        let ev = [bottle("f-b", t(10)), diaper("d-a", t(10)), bottle("f-a", t(10))]
        let first = build(ev, now: t(13)).last!.entries.map(\.id)
        for order in [ev.reversed(), [ev[1], ev[0], ev[2]]] {
            XCTAssertEqual(build(Array(order), now: t(13)).last!.entries.map(\.id), first, "same-time rows keep one order")
        }
        XCTAssertEqual(first.last, "wake")
    }

    func testAnOpenNapStaysAtTheTopOfEarlierAboveWhatWasLoggedDuringIt() {
        let s = build([sleep("s", t(11, 4), nil), diaper("d1", t(11, 30))], now: t(11, 50))
        XCTAssertEqual(s.last!.entries.first?.kind, .sleep)
    }

    func testADeletedFeedIsNotCounted() {
        var gone = bottle("f2", t(9)); gone.deletedAt = t(9, 5)
        XCTAssertEqual(build([bottle("f1", t(7, 40)), gone], now: t(13)).last?.summary, "1 feed")
    }

    func testPastPlanRowsAreNotComingUp() {
        XCTAssertEqual(build([], now: t(16)).first?.entries.filter { $0.kind == .planned }.map(\.title), ["Bedtime"], "the 2:55 nap row is in the past")
    }

    func testDurationsReadShort() {
        XCTAssertEqual(TodayTimeline.shortDuration(54 * 60), "54 min")
        XCTAssertEqual(TodayTimeline.shortDuration(94 * 60), "1 h 34")
        XCTAssertEqual(TodayTimeline.shortDuration(120 * 60), "2 h")
    }
}
