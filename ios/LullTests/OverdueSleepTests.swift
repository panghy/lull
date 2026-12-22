import XCTest
@testable import Lull

/// A planned nap (or bedtime) whose put-down time passed with no sleep stays on Home until it is over: "Nap now" on the ring (counting
/// down to its down-by, LUL-50) and the headline, and first in Coming up ("was due 2:55 · down by 3:10"); "Nap overdue" past its down-by; gone at its planned
/// end, or once a sleep began after its cue.
@MainActor final class OverdueSleepTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let baby = BabyRef(name: "Theo", pronoun: .he)
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    func t(_ h: Int, _ m: Int = 0, _ s: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: h, minute: m, second: s))! }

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
        XCTAssertEqual(o.detail(calendar: cal), "was due 2:55 PM · down by 3:10 PM")
    }

    /// As the Live Activity (`LiveActivityProjection.putDownEnd`): shown 2 hours past its down-by, never before its planned end.
    func testPastDownByItIsNapOverdueForTwoHours() throws {
        let o = try XCTUnwrap(overdue(t(15, 20)))
        XCTAssertEqual(o.label, "Nap overdue")
        XCTAssertTrue(o.pastDownBy)
        XCTAssertEqual(o.overdueAt, t(15, 10), "the down-by")
        XCTAssertEqual(o.end, t(17, 10), "3:10 + 2 h, later than the planned end 3:40")
        XCTAssertNotNil(overdue(t(15, 41)), "past the planned end: still overdue")
        XCTAssertNotNil(overdue(t(17, 9)))
        XCTAssertNil(overdue(t(17, 10)), "gone 2 hours past its down-by")
    }

    /// No down-by: overdue 15 minutes past the ideal time (not at the plan's latest), and shown 2 hours past the ideal time or until its planned end.
    func testWithoutADownByItIsOverdueFifteenMinutesPastTheIdealTime() throws {
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 40), likely: t(14, 55), latest: t(15, 40),
                          gradient: Gradient(cueFrom: t(14, 40), idealDown: t(14, 55), shouldWakeBy: t(15, 40)))
        let p = PlanDTO(rows: [nap], dayStart: t(7), createdAt: t(7))
        XCTAssertEqual(overdue(t(15, 9), events: napEvents(), plan: p)?.label, "Nap now", "14 minutes late")
        let o = try XCTUnwrap(overdue(t(15, 10), events: napEvents(), plan: p))
        XCTAssertEqual(o.label, "Nap overdue", "15 minutes late (the plan's latest is 3:40)")
        XCTAssertEqual(o.overdueAt, t(15, 10))
        XCTAssertEqual(o.end, t(16, 55), "2:55 + 2 h")
        XCTAssertNil(overdue(t(16, 55), events: napEvents(), plan: p))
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

    func testBedtimeIsOverdueForTwoHoursPastItsDownBy() throws {
        let ev = napEvents() + [EventDTO(type: EventKind.sleep, start: t(14, 55), end: t(15, 40))]
        XCTAssertNil(overdue(t(18, 59), events: ev))
        let o = try XCTUnwrap(overdue(t(19, 5), events: ev))
        XCTAssertEqual(o.label, "Bedtime now")
        XCTAssertEqual(o.detail(calendar: cal), "was due 7:00 PM · down by 7:20 PM")
        let late = try XCTUnwrap(overdue(t(19, 21), events: ev), "past its down-by: overdue, not gone")
        XCTAssertEqual(late.label, "Bedtime overdue")
        XCTAssertEqual(late.end, t(21, 20))
        XCTAssertNotNil(overdue(t(21, 19), events: ev))
        XCTAssertNil(overdue(t(21, 20), events: ev), "gone 2 hours past its down-by")
    }

    // MARK: Where it shows

    func testTheRingCentreSaysNapNowCountingDownToTheDownBy() {
        let now = t(15, 0)
        let h = HomeModel.make(events: napEvents(), plan: plan(), now: now, calendar: cal)
        let c = RingCentre(home: h, plan: plan(), now: now, calendar: cal, feeds: [])
        XCTAssertEqual(c.label, "Nap now")
        XCTAssertTrue(c.isDue); XCTAssertTrue(c.isCountdown)
        XCTAssertEqual(c.seconds, 10 * 60, "to the down-by 3:10 (LUL-50)")
        let late = RingCentre(home: HomeModel.make(events: napEvents(), plan: plan(), now: t(15, 20), calendar: cal), plan: plan(), now: t(15, 20),
                              calendar: cal, feeds: [])
        XCTAssertEqual(late.label, "Nap overdue")
        XCTAssertEqual(late.tone, .overdue)
        XCTAssertEqual(late.seconds, 25 * 60, "how late: since the ideal 2:55")
    }

    // MARK: The coral stopwatch

    func centre(_ now: Date, events: [EventDTO]? = nil) -> RingCentre {
        let ev = events ?? napEvents()
        return RingCentre(home: HomeModel.make(events: ev, plan: plan(), now: now, calendar: cal), plan: plan(), now: now, calendar: cal, feeds: [])
    }

    func testDueIsSandCountingDownToTheDownByAndOverdueCountsUpHowLate() {
        let due = centre(t(15, 0))
        XCTAssertEqual(due.tone, .due)
        XCTAssertEqual(due.elapsedLabel, "Put down within", "LUL-132 (LUL-70 #10): named, never read as the awake time")
        XCTAssertTrue(due.showsElapsedWord); XCTAssertEqual(due.seconds, 10 * 60, "to the down-by 3:10 (LUL-50)")
        let over = centre(t(15, 20, 40))
        XCTAssertEqual(over.tone, .overdue); XCTAssertTrue(over.isOverdue)
        XCTAssertEqual(over.seconds, 25 * 60, "whole minutes, rounded down")
        XCTAssertEqual(over.chip, "was due 2:55 · awake 2h 20m")
        XCTAssertEqual(over.spoken, "Nap overdue, 25 minutes late, was due 2:55, awake for 2 hours 20 minutes")
        XCTAssertTrue(DayRingCenter.chipHiddenFromVoiceOver(over), "the stopwatch reads the chip")
        XCTAssertEqual(DayRingCenter.titleLabel(over, home: HomeModel.make(events: napEvents(), plan: plan(), now: t(15, 20), calendar: cal)), "Nap overdue")
        XCTAssertEqual(centre(t(13, 50)).tone, .normal)
    }

    func testBedtimeOverdueCountsUpFromItsIdealTime() {
        let ev = napEvents() + [EventDTO(type: EventKind.sleep, start: t(14, 55), end: t(15, 40))]
        let c = centre(t(20, 10), events: ev)
        XCTAssertEqual(c.label, "Bedtime overdue")
        XCTAssertEqual(c.seconds, 70 * 60)
        XCTAssertEqual(c.chip, "was due 7:00 · awake 4h 30m")
    }

    func testTheHeadline() {
        let now = t(15, 0)
        let h = HomeModel.make(events: napEvents(), plan: plan(), now: now, calendar: cal)
        XCTAssertEqual(h.headline(now: now, calendar: cal, baby: baby, plan: plan()), "Nap now · was due 2:55\u{00A0}PM · down by 3:10\u{00A0}PM")
        let late = HomeModel.make(events: napEvents(), plan: plan(), now: t(15, 20), calendar: cal)
        XCTAssertEqual(late.headline(now: t(15, 20), calendar: cal, baby: baby, plan: plan()), "Nap overdue · was due 2:55\u{00A0}PM")
    }

    func testComingUpShowsItFirst() throws {
        let now = t(15, 0)
        let up = try XCTUnwrap(TodayTimeline.sections(events: napEvents(), plan: plan(), now: now, calendar: cal, baby: baby)
            .first { $0.id == .comingUp }).entries
        XCTAssertEqual(up.first?.title, "Nap now")
        XCTAssertEqual(up.first?.detail, "was due 2:55 PM · down by 3:10 PM")
        XCTAssertEqual(up.filter { $0.id == "plan-n2" }.count, 1, "the nap once")
        let gone = TodayTimeline.sections(events: napEvents(), plan: plan(), now: t(17, 10), calendar: cal, baby: baby).first { $0.id == .comingUp }
        XCTAssertFalse(gone?.entries.contains { $0.id == "plan-n2" } ?? false, "2 hours past its down-by")
    }

    // MARK: Review on #189

    /// "Nap now" counts down to the down-by (LUL-50), named "Put down within" (LUL-132, was LUL-70 #10); its pill is the awake time (the down-by is in
    /// the zone bar), and its own chip once overdue.
    func testTheCentreCountsDownToTheDownByAndItsChip() {
        let now = t(15, 0)
        let c = RingCentre(home: HomeModel.make(events: napEvents(), plan: plan(), now: now, calendar: cal), plan: plan(), now: now, calendar: cal, feeds: [])
        XCTAssertTrue(c.showsElapsedWord); XCTAssertEqual(c.elapsedLabel, "Put down within")
        XCTAssertEqual(c.chip, "☀ Awake 2h 00m")
        XCTAssertFalse(c.hidesChip)
        let late = RingCentre(home: HomeModel.make(events: napEvents(), plan: plan(), now: t(15, 20), calendar: cal), plan: plan(), now: t(15, 20),
                              calendar: cal, feeds: [])
        XCTAssertFalse(late.hidesChip, "its own chip once overdue (never the next sleep's)")
        XCTAssertEqual(late.chip, "was due 2:55 · awake 2h 20m")
        XCTAssertFalse(late.showsElapsedWord, "the number is how late, not the awake time")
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
