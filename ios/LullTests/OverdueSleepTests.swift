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

    /// Only a real nap (20 min or more, near its time: `PlanShift.isNap`) ends it; a short false start does not.
    func testANapEndsItButAFalseStartDoesNot() {
        let short = napEvents() + [EventDTO(type: EventKind.sleep, start: t(14, 50), end: t(15, 2))]
        XCTAssertNotNil(overdue(t(15, 5), events: short), "12 minutes: a false start, still due")
        let nap = napEvents() + [EventDTO(type: EventKind.sleep, start: t(14, 45), end: t(15, 8))]
        XCTAssertNil(overdue(t(15, 9), events: nap), "23 minutes: he napped")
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

    // MARK: Review on #189

    /// The number is the awake time, not how late: the centre says so, and its chip is the down-by while "Nap now", none once overdue.
    func testTheCentreNamesTheAwakeTimeAndItsChip() {
        let now = t(15, 0)
        let c = RingCentre(home: HomeModel.make(events: napEvents(), plan: plan(), now: now, calendar: cal), plan: plan(), now: now, calendar: cal, feeds: [])
        XCTAssertTrue(c.showsElapsedWord)
        XCTAssertEqual(c.chip, "down by 3:10")
        XCTAssertFalse(c.hidesChip)
        let late = RingCentre(home: HomeModel.make(events: napEvents(), plan: plan(), now: t(15, 20), calendar: cal), plan: plan(), now: t(15, 20),
                              calendar: cal, feeds: [])
        XCTAssertTrue(late.hidesChip, "no chip once overdue (not the next sleep's)")
        XCTAssertNil(late.chip)
        let calm = RingCentre(home: HomeModel.make(events: napEvents(), plan: plan(), now: t(14), calendar: cal), plan: plan(), now: t(14),
                              calendar: cal, feeds: [])
        XCTAssertFalse(calm.showsElapsedWord); XCTAssertFalse(calm.hidesChip)
    }

    /// The planner's line ("Mostly on track. Nap near 3:45.") is not shown under an overdue nap.
    func testThePlannersLineIsHiddenWhileANapIsOverdue() {
        let now = t(15, 0)
        let h = HomeModel.make(events: napEvents(), plan: plan(), now: now, calendar: cal)
        XCTAssertNil(HomeModel.statusDetail(statusLine: "Mostly on track. Nap near 3:45.", headline: "Nap now", home: h, plan: plan(), now: now))
        let calm = HomeModel.make(events: napEvents(), plan: plan(), now: t(14), calendar: cal)
        XCTAssertEqual(HomeModel.statusDetail(statusLine: "Mostly on track.", headline: "Next nap", home: calm, plan: plan(), now: t(14)), "Mostly on track.")
        XCTAssertNil(HomeModel.statusDetail(statusLine: "Next nap", headline: "Next nap", home: calm, plan: plan(), now: t(14)), "not the headline again")
    }

    // MARK: The server's put-down guard (#188: sleepSatisfiesPutDown)

    /// A sleep counts for a row only if it is that row's (the row the planner tied to it, else the nearest untied row by its likely
    /// time), and is a real sleep (20 min or more) that ran until the down-by; a nap (not bedtime) also counts if it began after the cue.
    func overdue(_ now: Date, events: [EventDTO], plan: PlanDTO) -> OverdueSleep? {
        OverdueSleep.find(home: HomeModel.make(events: events, plan: plan, now: now, calendar: cal), plan: plan, now: now)
    }

    /// Bedtime: cue 6:40, ideal 7:00, down by 7:20.
    func bedPlan() -> PlanDTO {
        PlanDTO(rows: [PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 20),
                               gradient: Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20)))], dayStart: t(7), createdAt: t(7))
    }

    /// Nap 1 near 11:30 (down by 11:45); nap 2: cue 12:30, ideal 1:00, down by 1:15.
    func twoNaps(nap1Tied: String? = nil) -> PlanDTO {
        var n1 = PlanRow(id: "n1", kind: PlanKind.nap, earliest: t(11, 15), likely: t(11, 30), latest: t(11, 45),
                         gradient: Gradient(cueFrom: t(11, 15), idealDown: t(11, 30), mustDownBy: t(11, 45)))
        n1.sleepEventId = nap1Tied
        let n2 = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(12, 40), likely: t(13), latest: t(13, 15),
                         gradient: Gradient(cueFrom: t(12, 30), idealDown: t(13), mustDownBy: t(13, 15)))
        return PlanDTO(rows: [n1, n2], dayStart: t(7), createdAt: t(7))
    }

    func testABedtimeCatnapThatEndsBeforeDownByIsNotBedtime() throws {
        let catnap = [EventDTO(type: EventKind.sleep, start: t(18, 45), end: t(19, 10))]   // 25 min, after the cue
        let o = try XCTUnwrap(overdue(t(19, 10), events: catnap, plan: bedPlan()), "a catnap is not bedtime: still due")
        XCTAssertEqual(o.label, "Bedtime now")
        XCTAssertEqual(o.row.id, "bed")
    }

    func testALateEarlierNapDoesNotCountForTheNextNap() throws {
        // untied: 12:00 is nearer nap 1's 11:30 than nap 2's 1:00
        let late = [EventDTO(type: EventKind.sleep, start: t(12), end: t(12, 40))]
        let o = try XCTUnwrap(overdue(t(13, 5), events: late, plan: twoNaps()), "nap 2 still due")
        XCTAssertEqual(o.row.id, "n2")
        // tied by the planner to nap 1, though it began after nap 2's cue and ran past its ideal time
        let tied = [EventDTO(id: "late-1", type: EventKind.sleep, start: t(12, 35), end: t(13, 5))]
        let p = try XCTUnwrap(overdue(t(13, 10), events: tied, plan: twoNaps(nap1Tied: "late-1")), "nap 2 still due")
        XCTAssertEqual(p.row.id, "n2")
    }

    func testANapInsideItsOwnWindowCountsThoughItEndsBeforeDownBy() {
        let own = [EventDTO(type: EventKind.sleep, start: t(12, 32), end: t(12, 55))]   // after nap 2's 12:30 cue, 23 min
        XCTAssertNil(overdue(t(13, 5), events: own, plan: twoNaps()), "he had nap 2")
        let short = [EventDTO(type: EventKind.sleep, start: t(12, 32), end: t(12, 45))]   // 13 min: a false start
        XCTAssertEqual(overdue(t(13, 5), events: short, plan: twoNaps())?.row.id, "n2")
    }

    /// A real nap of its own that ran until the down-by counts whenever it began.
    func testARealSleepThatRanUntilDownByCounts() {
        let across = [EventDTO(type: EventKind.sleep, start: t(12, 20), end: t(13, 16))]   // before the cue, across 1:15
        XCTAssertNil(overdue(t(13, 20), events: across, plan: twoNaps()))
    }

    /// Home's model is passed in: the same Coming up.
    func testComingUpTakesTheHomeModel() {
        let now = t(15, 0)
        let ev = napEvents()   // once: each call makes new event ids
        let h = HomeModel.make(events: ev, plan: plan(), now: now, calendar: cal)
        let a = TodayTimeline.sections(events: ev, plan: plan(), now: now, calendar: cal, baby: baby)
        let b = TodayTimeline.sections(events: ev, plan: plan(), now: now, calendar: cal, baby: baby, home: h)
        XCTAssertEqual(a, b)
    }
}
