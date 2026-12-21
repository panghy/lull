import XCTest
@testable import Lull

/// Every upcoming nap in "Coming up" says when and how long ("~2:55 PM for ~50 min"), with the same planned length the ring draws for it
/// (from the ideal put-down time, else the likely one, to the should-wake time, else 65 min later; at least 20 min), rounded to 5 min. The
/// ring's nap card says the same. Bedtime stays time-only in the list.
@MainActor final class ComingUpNapLengthTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let baby = BabyRef(name: "Arden", pronoun: .he)
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }

    func comingUp(_ nap: PlanRow) -> [TodayTimeline.Entry] {
        let bedtime = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))
        let plan = PlanDTO(rows: [nap, bedtime], dayStart: t(7, 5), createdAt: t(7))
        let s = TodayTimeline.sections(events: [], plan: plan, now: t(13, 20), calendar: cal, baby: baby)
        return s.first { $0.id == .comingUp }?.entries ?? []
    }

    func testANapWithAGradientSaysItsPlannedLength() {
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 50), likely: t(14, 55), latest: t(15, 10),
                          gradient: Gradient(idealDown: t(14, 55), shouldWakeBy: t(15, 45)))
        let up = comingUp(nap)
        XCTAssertEqual(up.map(\.title), ["Next nap", "Bedtime"])
        XCTAssertEqual(up[0].detail, "~2:55 PM for ~50 min")
        XCTAssertEqual(up[1].detail, "~7:00 PM", "bedtime stays time-only")
    }

    /// No gradient: the ring draws 65 min from the likely time, and the list says so.
    func testANapWithoutAGradientSaysTheRingsLength() {
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(15, 25), likely: t(15, 35), latest: t(15, 50))
        XCTAssertEqual(comingUp(nap)[0].detail, "~3:35 PM for ~1 h 5 min")
        XCTAssertEqual(DayRingGeometry.plannedNapMinutes(nap), 65)
    }

    /// A should-wake time with no ideal put-down time: from the likely time.
    func testAShouldWakeTimeWithoutAnIdealTimeCountsFromTheLikelyOne() {
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(15, 25), likely: t(15, 35), latest: t(15, 50),
                          gradient: Gradient(shouldWakeBy: t(16, 20)))
        XCTAssertEqual(comingUp(nap)[0].detail, "~3:35 PM for ~45 min")
    }

    /// Short naps round to 5 min, and are never shorter than the ring's 20 min.
    func testAShortNapRoundsToFiveMinutes() {
        let n33 = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 50), likely: t(14, 55), latest: t(15, 10),
                          gradient: Gradient(idealDown: t(14, 55), shouldWakeBy: t(15, 28)))
        XCTAssertEqual(comingUp(n33)[0].detail, "~2:55 PM for ~35 min", "33 min rounds to 35")
        let n12 = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 50), likely: t(14, 55), latest: t(15, 10),
                          gradient: Gradient(idealDown: t(14, 55), shouldWakeBy: t(15, 7)))
        XCTAssertEqual(comingUp(n12)[0].detail, "~2:55 PM for ~20 min", "as long as the ring draws it")
    }

    /// The ring's nap card and the list agree, gradient or not.
    func testTheRingsNapCardSaysTheSame() {
        for nap in [PlanRow(id: "a", kind: PlanKind.nap, earliest: t(15, 25), likely: t(15, 35), latest: t(15, 50)),
                    PlanRow(id: "b", kind: PlanKind.nap, earliest: t(14, 50), likely: t(14, 55), latest: t(15, 10),
                            gradient: Gradient(idealDown: t(14, 55), shouldWakeBy: t(15, 28)))] {
            XCTAssertEqual(PlannedSleepCard(row: nap, calendar: cal)?.summary, comingUp(nap)[0].detail, nap.id)
        }
    }

    /// The ring's capsule for that nap spans the same length.
    func testTheRingsCapsuleSpansTheSameLength() {
        let nap = PlanRow(id: "a", kind: PlanKind.nap, earliest: t(15, 25), likely: t(15, 35), latest: t(15, 50))
        let c = DayRingGeometry.plannedNaps(plan: PlanDTO(rows: [nap], dayStart: t(7, 5), createdAt: t(7)), now: t(13, 20))[0]
        XCTAssertEqual(Int(c.end.timeIntervalSince(c.at) / 60), DayRingGeometry.plannedNapMinutes(nap))
    }
}
