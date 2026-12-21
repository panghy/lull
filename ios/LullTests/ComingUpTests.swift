import XCTest
@testable import Lull

/// "Coming up", collapsed by default: the next nap, the next feed (bottle or breast), the dream feed and bedtime, in time order; every
/// planned event when expanded; no toggle when nothing is hidden. The choice lasts until the next day starts.
@MainActor final class ComingUpTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let baby = BabyRef(name: "Theo", pronoun: .he)
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    func t(_ h: Int, _ m: Int = 0, day: Int = 15) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }

    func nap(_ id: String, _ h: Int, _ m: Int) -> PlanRow {
        PlanRow(id: id, kind: PlanKind.nap, earliest: t(h, m).addingTimeInterval(-900), likely: t(h, m), latest: t(h, m).addingTimeInterval(900))
    }
    func feed(_ id: String, _ h: Int, _ m: Int, _ method: FeedPrediction.Method, ml: Double? = 120, dream: Bool = false) -> FeedPrediction {
        FeedPrediction(id: id, method: method, earliest: t(h, m).addingTimeInterval(-900), likely: t(h, m), latest: t(h, m).addingTimeInterval(900),
                       volume: method == .breast ? nil : ml.map { VolumeRange(min: $0 - 10, max: $0 + 10) }, why: nil, isDueNow: false, at: t(h, m),
                       isDreamFeed: dream)
    }
    /// The mock's morning: 10 planned events at 7:20 AM.
    func morning() -> [TodayTimeline.Entry] {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 15))
        let plan = PlanDTO(rows: [nap("n1", 8, 30), nap("n2", 11, 40), nap("n3", 15, 35), bed], dayStart: t(6, 50), createdAt: t(6, 50))
        let feeds = [feed("f1", 9, 10, .bottle), feed("f2", 11, 15, .breast), feed("f3", 13, 30, .bottle), feed("f4", 16, 0, .breast),
                     feed("f5", 18, 15, .bottle, ml: 150), feed("df", 22, 30, .bottle, ml: 90, dream: true)]
        let s = TodayTimeline.sections(events: [], plan: plan, now: t(7, 20), calendar: cal, baby: baby, feeds: feeds)
        return s.first { $0.id == .comingUp }?.entries ?? []
    }

    func testCollapsedShowsTheNextOfEachKindInTimeOrder() {
        let all = morning()
        XCTAssertEqual(all.count, 10)
        let short = ComingUp.collapsed(all)
        XCTAssertEqual(short.map(\.title), ["Next nap", "Bottle", "Bedtime", "Dream feed"])
        XCTAssertEqual(short.map(\.time), short.map(\.time).sorted(), "in time order")
        XCTAssertEqual(ComingUp.hiddenCount(all), 6)
    }

    /// The next feed is whichever comes first, bottle or breast.
    func testTheNextFeedIsTheSoonestOfEitherKind() {
        let plan = PlanDTO(rows: [nap("n1", 10, 0)], dayStart: t(6, 50), createdAt: t(6, 50))
        let feeds = [feed("b", 9, 30, .breast), feed("o", 9, 50, .bottle)]
        let all = TodayTimeline.sections(events: [], plan: plan, now: t(7, 20), calendar: cal, baby: baby, feeds: feeds)
            .first { $0.id == .comingUp }!.entries
        XCTAssertEqual(ComingUp.collapsed(all).map(\.title), ["Breast feed", "Next nap"])
    }

    /// In the evening (a bottle, bedtime, the dream feed) nothing is hidden: no toggle.
    func testNoToggleWhenNothingIsHidden() {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 15))
        let plan = PlanDTO(rows: [bed], dayStart: t(6, 50), createdAt: t(6, 50))
        let all = TodayTimeline.sections(events: [], plan: plan, now: t(17, 40), calendar: cal, baby: baby,
                                         feeds: [feed("f5", 18, 15, .bottle), feed("df", 22, 30, .bottle, ml: 90, dream: true)])
            .first { $0.id == .comingUp }!.entries
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(ComingUp.hiddenCount(all), 0)
        XCTAssertNil(ComingUp.toggle(all, expanded: false))
        XCTAssertEqual(ComingUp.rows(all, expanded: false).count, 3)
    }

    func testTheToggleAndTheRows() {
        let all = morning()
        XCTAssertEqual(ComingUp.rows(all, expanded: false).count, 4)
        XCTAssertEqual(ComingUp.rows(all, expanded: true).count, 10)
        let closed = ComingUp.toggle(all, expanded: false)!, open = ComingUp.toggle(all, expanded: true)!
        XCTAssertEqual(closed.header, "Show all 10"); XCTAssertEqual(open.header, "Show less")
        XCTAssertEqual(closed.footer, "6 more planned"); XCTAssertEqual(open.footer, "Show less")
        XCTAssertEqual(closed.spoken, "Show all 10 planned events"); XCTAssertEqual(open.spoken, "Show fewer planned events")
    }

    /// Expanded lasts until the next day starts (the plan's day start: the wake-up), then the list is short again.
    func testTheChoiceLastsUntilTheNextDayStarts() {
        let today = PlanDTO(rows: [], dayStart: t(6, 50), createdAt: t(6, 50))
        let key = ComingUp.dayKey(plan: today, now: t(14), calendar: cal)
        XCTAssertTrue(ComingUp.isExpanded(stored: key, plan: today, now: t(21), calendar: cal), "the same day, in the evening")
        XCTAssertTrue(ComingUp.isExpanded(stored: key, plan: today, now: t(2, day: 16), calendar: cal), "after midnight, the night before the wake-up")
        let tomorrow = PlanDTO(rows: [], dayStart: t(6, 40, day: 16), createdAt: t(6, 40, day: 16))
        XCTAssertFalse(ComingUp.isExpanded(stored: key, plan: tomorrow, now: t(7, day: 16), calendar: cal), "a new day: short again")
        XCTAssertFalse(ComingUp.isExpanded(stored: "", plan: today, now: t(14), calendar: cal))
        // no plan yet: the calendar day
        XCTAssertEqual(ComingUp.dayKey(plan: nil, now: t(14), calendar: cal), ComingUp.dayKey(plan: nil, now: t(20), calendar: cal))
        XCTAssertNotEqual(ComingUp.dayKey(plan: nil, now: t(14), calendar: cal), ComingUp.dayKey(plan: nil, now: t(9, day: 16), calendar: cal))
    }
}
