import XCTest
@testable import Lull

/// What Home v2 shows, as text and numbers: the centre, the chip, the sleep-zone bar, the status line.
@MainActor final class HomeV2Tests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }

    /// Nap 1 (11:04 ...), nap 2 at 2:55, bedtime at 7:00.
    func plan() -> PlanDTO {
        func row(_ id: String, _ kind: String, _ likely: Date, _ g: Gradient?) -> PlanRow {
            PlanRow(id: id, kind: kind, earliest: likely, likely: likely, latest: likely.addingTimeInterval(900), gradient: g)
        }
        let n1 = Gradient(cueFrom: t(10, 40), idealDown: t(11, 0), mustDownBy: t(11, 30), canWakeFrom: t(12, 5), shouldWakeBy: t(12, 35), mustWakeBy: t(13, 10))
        let n2 = Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), canWakeFrom: t(15, 40), shouldWakeBy: t(16, 0))
        return PlanDTO(rows: [row("n1", "nap", t(11, 0), n1), row("n2", "nap", t(14, 55), n2), row("bed", "bedtime", t(19, 0), nil)],
                       dayStart: t(7, 5), createdAt: t(7, 0))
    }

    func asleepHome(now: Date) -> HomeModel {
        let sleep = EventDTO(id: "s1", type: EventKind.sleep, start: t(11, 4), end: nil, payload: ["location": "crib"], updatedAt: t(11, 4))
        return HomeModel.make(events: [sleep], plan: plan(), now: now, calendar: cal)
    }
    func awakeHome(now: Date) -> HomeModel {
        let sleep = EventDTO(id: "s1", type: EventKind.sleep, start: t(11, 4), end: t(12, 38), payload: ["location": "crib"], updatedAt: t(12, 38))
        return HomeModel.make(events: [sleep], plan: plan(), now: now, calendar: cal)
    }

    // MARK: The centre

    func testDurationHasNoSeconds() {
        XCTAssertEqual(HomeModel.durationText(46 * 60 + 40), "46 min")
        XCTAssertEqual(HomeModel.durationText(2 * 3600 + 12 * 60), "2 h 12 min")
        XCTAssertEqual(HomeModel.durationText(3 * 3600), "3 h")
        XCTAssertEqual(HomeModel.durationText(20), "0 min")
        XCTAssertEqual(HomeModel.durationText(-5), "0 min")
    }

    func testTheCentreSaysAsleepForAndTheChipSaysWakeBy() {
        let h = asleepHome(now: t(11, 50))
        XCTAssertEqual(h.centerLabel, "Asleep for")
        XCTAssertEqual(h.centerValue(now: t(11, 50)), "46 min")
        XCTAssertEqual(h.chip(now: t(11, 50), calendar: cal), "wake by 1:10", "from the plan's wake zone: the must-wake point")
    }

    func testTheCentreWhenAwakeAndTheChipSaysDownBy() {
        let h = awakeHome(now: t(14, 50))
        XCTAssertEqual(h.centerLabel, "Awake for")
        XCTAssertEqual(h.centerValue(now: t(14, 50)), "2 h 12 min")
        XCTAssertEqual(h.chip(now: t(14, 50), calendar: cal), "down by 3:10")
    }

    func testNoChipWithoutAPlan() {
        let sleep = EventDTO(id: "s1", type: EventKind.sleep, start: t(11, 4), end: nil, updatedAt: t(11, 4))
        let h = HomeModel.make(events: [sleep], plan: nil, now: t(11, 50), calendar: cal)
        XCTAssertNil(h.chip(now: t(11, 50), calendar: cal))
        XCTAssertNil(h.zoneBar(now: t(11, 50)))
    }

    // MARK: The sleep-zone bar

    func testTheWakeBarHasTheFourLabeledMarks() throws {
        let h = asleepHome(now: t(11, 50))
        let bar = try XCTUnwrap(h.zoneBar(now: t(11, 50)))
        XCTAssertEqual(bar.title, "Wake window")
        XCTAssertEqual(bar.marks.map(\.label), ["asleep", "can wake", "should wake", "must wake"])
        XCTAssertEqual(bar.marks.map { Fmt.clock($0.time, calendar: cal) }, ["11:04", "12:05", "12:35", "1:10"])
        XCTAssertEqual(bar.timeLeft(now: t(11, 50)), "1 h 20 min left")
        XCTAssertEqual(bar.fraction(of: t(11, 50)), (46.0 * 60) / (126.0 * 60), accuracy: 0.001)
    }

    func testTheNapBarHasTheFourLabeledMarks() throws {
        let h = awakeHome(now: t(14, 50))
        let bar = try XCTUnwrap(h.zoneBar(now: t(14, 50)))
        XCTAssertEqual(bar.title, "Nap window")
        XCTAssertEqual(bar.marks.map(\.label), ["awake", "sleepy cues", "ideal", "down by"])
        XCTAssertEqual(bar.marks.map { Fmt.clock($0.time, calendar: cal) }, ["12:38", "2:35", "2:55", "3:10"])
        XCTAssertEqual(bar.timeLeft(now: t(14, 50)), "20 min left")
    }

    func testPastTheLimitSaysSo() {
        let bar = ZoneBarModel(title: "Nap window", start: t(12, 38), end: t(15, 10), marks: [])
        XCTAssertEqual(bar.timeLeft(now: t(15, 20)), "past the limit")
        XCTAssertEqual(bar.fraction(of: t(15, 20)), 1, "the marker stops at the end")
        XCTAssertEqual(bar.fraction(of: t(11, 0)), 0)
    }

    func testMissingMarksAreLeftOut() throws {
        var p = plan()
        p.rows[0].gradient?.canWakeFrom = nil
        let sleep = EventDTO(id: "s1", type: EventKind.sleep, start: t(11, 4), end: nil, updatedAt: t(11, 4))
        let bar = try XCTUnwrap(HomeModel.make(events: [sleep], plan: p, now: t(11, 50), calendar: cal).zoneBar(now: t(11, 50)))
        XCTAssertEqual(bar.marks.map(\.label), ["asleep", "should wake", "must wake"])
    }

    // MARK: The status line

    func testAsleepHeadlineProtectsBedtime() {
        XCTAssertEqual(asleepHome(now: t(11, 50)).headline(now: t(11, 50), calendar: cal), "Wake by 1:10 to protect a 7:00 bedtime.")
    }

    func testAwakeHeadlineInTheWindowSaysWhenToPutHimDown() {
        XCTAssertEqual(awakeHome(now: t(14, 50)).headline(now: t(14, 50), calendar: cal), "Put him down by 3:10 to keep bedtime at 7:00.")
    }

    func testAwakeHeadlineFarFromTheNapSaysWhenItIs() {
        XCTAssertEqual(awakeHome(now: t(13, 0)).headline(now: t(13, 0), calendar: cal), "Next nap around 2:55. Bedtime around 7:00.")
    }

    func testNoPlanNoHeadline() {
        let h = HomeModel.make(events: [], plan: nil, now: t(11, 0), calendar: cal)
        XCTAssertNil(h.headline(now: t(11, 0), calendar: cal))
    }

    // MARK: The ring

    func testTheRingMapsTheDayOntoTwoHundredSeventyDegrees() {
        let g = DayRingGeometry(start: t(7), end: t(19))
        XCTAssertEqual(g.degrees(at: t(7)), 135, accuracy: 0.01, "the wake-up anchor: bottom left")
        XCTAssertEqual(g.degrees(at: t(19)), 405, accuracy: 0.01, "bedtime: bottom right")
        XCTAssertEqual(g.degrees(at: t(13)), 270, accuracy: 0.01, "midday: top")
        XCTAssertEqual(g.degrees(at: t(3)), 135, "before the day starts: the start")
        XCTAssertEqual(g.degrees(at: t(23)), 405, "after: the end")
    }

    func testTheRingSpanComesFromThePlanOrTheFirstWake() {
        let sleeps = [EventDTO(id: "n", type: EventKind.sleep, start: t(0, 30), end: t(7, 5), updatedAt: t(7, 5))]
        let g = DayRingGeometry.make(events: sleeps, plan: plan(), now: t(12), calendar: cal)
        XCTAssertEqual(g.start, t(7, 5))
        XCTAssertEqual(g.end, t(19), "the plan's bedtime")
        let none = DayRingGeometry.make(events: [], plan: nil, now: t(12), calendar: cal)
        XCTAssertEqual(none.start, t(6, 30))
        XCTAssertEqual(none.end, t(19, 30), "13 h after the start when there is no plan")
    }

    func testAPlannedNapIsADottedCapsuleWithItsOwnLength() {
        let caps = DayRingGeometry.plannedNaps(plan: plan(), now: t(12))
        XCTAssertEqual(caps.map(\.id), ["n2"], "past rows are not drawn as plans")
        XCTAssertEqual(caps[0].start, t(14, 55))
        XCTAssertEqual(caps[0].end, t(16, 0), "to the should-wake point")
    }

    func testFeedsAreIconsAndAnOpenFeedIsATail() {
        let feeds = [EventDTO(id: "f1", type: EventKind.bottle, start: t(9, 0), end: t(9, 0), updatedAt: t(9)),
                     EventDTO(id: "f2", type: EventKind.breast, start: t(12, 0), end: nil, payload: ["sides": ["left"]], updatedAt: t(12)),
                     EventDTO(id: "d", type: EventKind.diaper, start: t(10, 0), end: t(10, 0), updatedAt: t(10))]
        let marks = DayRingGeometry.feedMarks(events: feeds, now: t(12, 20))
        XCTAssertEqual(marks.map(\.id), ["f1", "f2"], "no diapers on the ring")
        XCTAssertEqual(marks[0].isBreast, false)
        XCTAssertEqual(marks[1].isBreast, true)
        XCTAssertEqual(marks[1].tailEnd, t(12, 20), "a running feed has a tail to now")
        XCTAssertNil(marks[0].tailEnd)
    }
}
