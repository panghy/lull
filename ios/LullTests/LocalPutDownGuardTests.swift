import XCTest
@testable import Lull

/// The local backup "Put him down now" nudge (time-sensitive since #188) is dropped by the server's own rule (`sleepSatisfiesPutDown`,
/// mirrored by `OverdueSleep.had`): a sleep that is the row's (the row tied to it, else the nearest untied row) and is open, or a real
/// sleep (20 min or more) that ran until the down-by, or, for a nap, a real nap that began at or after the cue. A row the planner tied
/// to a sleep has no put-down, as on the server.
@MainActor final class LocalPutDownGuardTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: h, minute: m))! }
    func sleep(_ a: Date, _ b: Date?, id: String = UUID().uuidString) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: a, end: b) }

    /// The ids of the put-down nudges still due, seen from early in the day (so the time filter keeps them all).
    func downs(_ plan: PlanDTO, _ events: [EventDTO]) -> [String] {
        LocalNudges(center: PlannerFieldsTests.FakeCenter()).points(plan: plan, events: events, now: t(6)).filter { $0.id.hasSuffix(".down") }.map(\.id)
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

    func testABedtimeCatnapBeforeDownByKeepsTheBedtimeNudge() {
        XCTAssertEqual(downs(bedPlan(), [sleep(t(18, 45), t(19, 10))]), ["bed.down"], "a 25-minute catnap that ended before 7:20")
        XCTAssertEqual(downs(bedPlan(), []), ["bed.down"])
    }

    func testBedtimeIsMetByAnOpenSleepOrARealOneAcrossDownBy() {
        XCTAssertEqual(downs(bedPlan(), [sleep(t(18, 55), nil)]), [], "asleep")
        XCTAssertEqual(downs(bedPlan(), [sleep(t(18, 55), t(19, 20))]), [], "25 minutes, until the down-by")
        XCTAssertEqual(downs(bedPlan(), [sleep(t(19, 10), t(19, 25))]), ["bed.down"], "a 15-minute false start across it")
    }

    func testALateEarlierNapKeepsTheNextNapsNudge() {
        XCTAssertEqual(downs(twoNaps(), [sleep(t(12), t(12, 40))]), ["n2.down"], "untied: nearer nap 1, nap 1 is met")
        let tied = sleep(t(12, 35), t(13, 5), id: "late-1")
        XCTAssertEqual(downs(twoNaps(nap1Tied: "late-1"), [tied]), ["n2.down"], "tied to nap 1: nap 1 has none, nap 2 keeps its own")
    }

    func testANapInsideItsOwnWindowMeetsIt() {
        XCTAssertEqual(downs(twoNaps(), [sleep(t(12, 32), t(12, 55))]), ["n1.down"], "after nap 2's cue, 23 min")
        XCTAssertEqual(downs(twoNaps(), [sleep(t(12, 32), t(12, 45))]), ["n1.down", "n2.down"], "13 minutes: a false start")
    }

    /// The server adds no put-down for a row the planner tied to a sleep (`planPoints`), whatever the sleep.
    func testARowTiedToASleepHasNoPutDown() {
        XCTAssertEqual(downs(twoNaps(nap1Tied: "s0"), []), ["n2.down"])
    }
}
