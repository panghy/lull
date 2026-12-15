import XCTest
@testable import Lull

/// A planned nap (or bedtime) whose put-down time passed with no sleep stays on Home until it is over: "Nap now" over the awake time on
/// the ring and the headline, and first in Coming up ("was due 2:55 · down by 3:10"); "Nap overdue" past its down-by; gone at its planned
/// end, or once a sleep began after its cue.
@MainActor final class OverdueSleepTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let baby = BabyRef(name: "Theo", pronoun: .he)
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: h, minute: m))! }

    /// Up at 7:00, a nap at 12:00–13:00; the next nap: cue 2:40, ideal 2:55, down by 3:10, wake by 3:40 (45 min); bedtime ideal 7:00, down by 7:20.
    func plan() -> PlanDTO {
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 40), likely: t(14, 55), latest: t(15, 10),
                          gradient: Gradient(cueFrom: t(14, 40), idealDown: t(14, 55), mustDownBy: t(15, 10), shouldWakeBy: t(15, 40)))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 20),
                          gradient: Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20)))
        return PlanDTO(rows: [nap, bed], dayStart: t(7), createdAt: t(7))
    }
    func napEvents() -> [EventDTO] { [EventDTO(type: EventKind.sleep, start: t(12), end: t(13))] }
    func overdue(_ now: Date, events: [EventDTO]? = nil) -> OverdueSleep? {
        OverdueSleep.find(home: HomeModel.make(events: events ?? napEvents(), plan: plan(), now: now, calendar: cal), plan: plan(), now: now)
    }

    func testBeforeTheIdealTimeNothingIsOverdue() {
        XCTAssertNil(overdue(t(14, 50)))
    }

    func testBetweenTheIdealTimeAndDownByItIsNapNow() throws {
        let o = try XCTUnwrap(overdue(t(15, 0)))
        XCTAssertEqual(o.label, "Nap now")
        XCTAssertFalse(o.pastDownBy)
        XCTAssertEqual(o.detail(calendar: cal), "was due 2:55 pm · down by 3:10 pm")
    }

    func testPastDownByItIsNapOverdueUntilThePlannedEnd() throws {
        let o = try XCTUnwrap(overdue(t(15, 20)))
        XCTAssertEqual(o.label, "Nap overdue")
        XCTAssertTrue(o.pastDownBy)
        XCTAssertNotNil(overdue(t(15, 35)), "until the planned end: 2:55 + 45 min = 3:40")
        XCTAssertNil(overdue(t(15, 41)), "gone after it")
    }

    func testASleepLoggedAfterItsCueEndsIt() {
        let ev = napEvents() + [EventDTO(type: EventKind.sleep, start: t(14, 50), end: t(15, 2))]
        XCTAssertNil(overdue(t(15, 5), events: ev), "he napped (a short one): not overdue")
        let asleep = napEvents() + [EventDTO(type: EventKind.sleep, start: t(15, 0))]
        XCTAssertNil(overdue(t(15, 5), events: asleep), "asleep now")
    }

    func testBedtimeUntilItsDownBy() throws {
        let ev = napEvents() + [EventDTO(type: EventKind.sleep, start: t(14, 55), end: t(15, 40))]
        XCTAssertNil(overdue(t(18, 59), events: ev))
        let o = try XCTUnwrap(overdue(t(19, 5), events: ev))
        XCTAssertEqual(o.label, "Bedtime now")
        XCTAssertEqual(o.detail(calendar: cal), "was due 7:00 pm · down by 7:20 pm")
        XCTAssertNil(overdue(t(19, 21), events: ev), "gone past its down-by")
    }

    // MARK: Where it shows

    func testTheRingCentreSaysNapNowOverTheAwakeTime() {
        let now = t(15, 0)
        let h = HomeModel.make(events: napEvents(), plan: plan(), now: now, calendar: cal)
        let c = RingCentre(home: h, plan: plan(), now: now, calendar: cal, feeds: [])
        XCTAssertEqual(c.label, "Nap now")
        XCTAssertTrue(c.isDue)
        XCTAssertEqual(c.elapsedLabel, h.centerLabel)
        XCTAssertEqual(c.seconds, 2 * 3600, "awake since 1 pm")
        let late = RingCentre(home: HomeModel.make(events: napEvents(), plan: plan(), now: t(15, 20), calendar: cal), plan: plan(), now: t(15, 20),
                              calendar: cal, feeds: [])
        XCTAssertEqual(late.label, "Nap overdue")
    }

    func testTheHeadline() {
        let now = t(15, 0)
        let h = HomeModel.make(events: napEvents(), plan: plan(), now: now, calendar: cal)
        XCTAssertEqual(h.headline(now: now, calendar: cal, baby: baby, plan: plan()), "Nap now · was due 2:55pm · down by 3:10pm")
        let late = HomeModel.make(events: napEvents(), plan: plan(), now: t(15, 20), calendar: cal)
        XCTAssertEqual(late.headline(now: t(15, 20), calendar: cal, baby: baby, plan: plan()), "Nap overdue · was due 2:55pm")
    }

    func testComingUpShowsItFirst() throws {
        let now = t(15, 0)
        let up = try XCTUnwrap(TodayTimeline.sections(events: napEvents(), plan: plan(), now: now, calendar: cal, baby: baby)
            .first { $0.id == .comingUp }).entries
        XCTAssertEqual(up.first?.title, "Nap now")
        XCTAssertEqual(up.first?.detail, "was due 2:55 pm · down by 3:10 pm")
        XCTAssertEqual(up.filter { $0.id == "plan-n2" }.count, 1, "the nap once")
        let gone = TodayTimeline.sections(events: napEvents(), plan: plan(), now: t(15, 41), calendar: cal, baby: baby).first { $0.id == .comingUp }
        XCTAssertFalse(gone?.entries.contains { $0.id == "plan-n2" } ?? false, "past its end")
    }
}
