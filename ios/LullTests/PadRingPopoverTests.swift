import XCTest
import SwiftUI
@testable import Lull

/// The iPad's larger ring popovers: a nap with planned and actual times, how it went against the plan, its stirs and the planner's reason;
/// a group with each entry's full detail.
@MainActor final class PadRingPopoverTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    func sleep(_ id: String, _ s: Date, _ e: Date?, place: String = "crib") -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: s, end: e, payload: ["location": .string(place)], updatedAt: s)
    }
    func stir(_ at: Date, _ level: String, _ details: [String] = [], sleep: String = "s2") -> EventDTO {
        var p: [String: JSONValue] = ["level": .string(level), "sleepId": .string(sleep)]
        if !details.isEmpty { p["details"] = .array(details.map { .string($0) }) }
        return EventDTO(id: "st-\(at.timeIntervalSince1970)", type: EventKind.stir, start: at, end: at, payload: p, updatedAt: at)
    }
    /// Nap 2 as in the mock: planned 11:00–12:30 (cues 10:45, down by 11:10, must wake 12:45), why "Nap 1 was short".
    func plan() -> PlanDTO {
        let n2 = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(10, 45), likely: t(11, 0), latest: t(11, 10), why: "Nap 1 was short (54 min), so a longer middle nap.",
                         gradient: Lull.Gradient(cueFrom: t(10, 45), idealDown: t(11, 0), mustDownBy: t(11, 10), canWakeFrom: t(12, 0), shouldWakeBy: t(12, 30), mustWakeBy: t(12, 45)),
                         sleepEventId: "s2")
        return PlanDTO(rows: [n2], dayStart: t(7, 5), createdAt: t(7))
    }

    // MARK: A nap

    func testANapShowsPlannedAndActualAndHowItWentAgainstThePlan() throws {
        let s2 = sleep("s2", t(11, 4), t(12, 38))
        let ev = [sleep("s1", t(8, 56), t(9, 50)), s2, stir(t(12, 2), "crying", ["eyes_open"])]
        let d = try XCTUnwrap(PadNapDetail(sleep: s2, events: ev, plan: plan(), isNight: false, calendar: cal))
        XCTAssertEqual(d.title, "Nap 2", "the day's second nap")
        XCTAssertEqual(d.subtitle, "11:04 AM – 12:38 PM · 1 h 34 min · crib")
        XCTAssertEqual(d.lines.map(\.label), ["Planned", "Actual", "Fell asleep", "Woke up", "Stirred"])
        XCTAssertEqual(d.lines[0].value, "11:00 AM – 12:30 PM · 1 h 30 min")
        XCTAssertEqual(d.lines[1].value, "11:04 AM – 12:38 PM · 1 h 34 min")
        XCTAssertEqual(d.lines[2].value, "4 min after the plan, in the window (10:45 – 11:10 AM)")
        XCTAssertEqual(d.lines[3].value, "8 min later than planned, before the must-wake time of 12:45 PM")
        XCTAssertTrue(d.lines[4].value.hasPrefix("12:02 PM, Crying"), d.lines[4].value)
        XCTAssertEqual(d.why, "Nap 1 was short (54 min), so a longer middle nap.")
        XCTAssertEqual(d.askText, "About nap 2 (11:04 AM – 12:38 PM, 1 h 34 min): ")
    }

    func testANapWithoutAPlanRowShowsWhatHappenedOnly() throws {
        let s = sleep("s1", t(8, 56), t(9, 50))
        let d = try XCTUnwrap(PadNapDetail(sleep: s, events: [s], plan: PlanDTO(rows: [], dayStart: t(7, 5), createdAt: t(7)), isNight: false, calendar: cal))
        XCTAssertEqual(d.title, "Nap 1")
        XCTAssertEqual(d.lines.map(\.label), [], "no plan: nothing to compare; Actual would only repeat the subtitle")
        XCTAssertNil(d.why)
    }

    // MARK: The plan row it was planned with (the event's plannedRow)

    func testAPastNapKeepsThePlanItWasPlannedWithAfterThePlanDropsIt() throws {
        var s2 = sleep("s2", t(11, 4), t(12, 38))
        s2.plannedRow = plan().rows[0]
        // the plan in force now has moved on: no row for this nap
        let later = PlanDTO(rows: [], dayStart: t(7, 5), createdAt: t(13))
        let d = try XCTUnwrap(PadNapDetail(sleep: s2, events: [s2], plan: later, isNight: false, calendar: cal))
        XCTAssertEqual(d.lines.map(\.label), ["Planned", "Actual", "Fell asleep", "Woke up"])
        XCTAssertEqual(d.lines[0].value, "11:00 AM – 12:30 PM · 1 h 30 min")
        XCTAssertEqual(d.lines[2].value, "4 min after the plan, in the window (10:45 – 11:10 AM)")
        XCTAssertEqual(d.why, "Nap 1 was short (54 min), so a longer middle nap.")
    }

    func testThePlanItWasPlannedWithWinsOverTodaysRow() throws {
        // the plan in force still has a row by that name, but shifted since the nap: the card compares with what was planned then
        var s2 = sleep("s2", t(11, 4), t(12, 38))
        s2.plannedRow = plan().rows[0]
        var now = plan(); now.rows[0] = now.rows[0].shifted(by: 3600); now.rows[0].why = "Moved after a long nap."
        let d = try XCTUnwrap(PadNapDetail(sleep: s2, events: [s2], plan: now, isNight: false, calendar: cal))
        XCTAssertEqual(d.lines[0].value, "11:00 AM – 12:30 PM · 1 h 30 min")
        XCTAssertEqual(d.why, "Nap 1 was short (54 min), so a longer middle nap.")
    }

    func testEarlyAndLateAgainstThePlanAndTheWindow() throws {
        let early = sleep("s2", t(10, 40), t(12, 20))
        let d = try XCTUnwrap(PadNapDetail(sleep: early, events: [early], plan: plan(), isNight: false, calendar: cal))
        XCTAssertEqual(d.lines.first { $0.label == "Fell asleep" }?.value, "20 min before the plan, before the window (10:45 – 11:10 AM)")
        XCTAssertEqual(d.lines.first { $0.label == "Woke up" }?.value, "10 min earlier than planned, before the must-wake time of 12:45 PM")
        let late = sleep("s2", t(11, 0), t(12, 50))
        let l = try XCTUnwrap(PadNapDetail(sleep: late, events: [late], plan: plan(), isNight: false, calendar: cal))
        XCTAssertEqual(l.lines.first { $0.label == "Fell asleep" }?.value, "on the plan, in the window (10:45 – 11:10 AM)")
        XCTAssertEqual(l.lines.first { $0.label == "Woke up" }?.value, "20 min later than planned, after the must-wake time of 12:45 PM")
    }

    func testAnOpenSleepIsNotAPastNapAndANightSleepIsCalledSo() {
        XCTAssertNil(PadNapDetail(sleep: sleep("o", t(11), nil), events: [], plan: nil, isNight: false, calendar: cal), "the current sleep has its own card")
        let n = sleep("n", t(19, 10), t(23, 40))
        XCTAssertEqual(PadNapDetail(sleep: n, events: [n], plan: nil, isNight: true, calendar: cal)?.title, "Night sleep")
    }

    // MARK: A group

    func bottle(_ id: String, _ at: Date, offered: Double, taken: Double) -> EventDTO {
        EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["offeredMl": .number(offered), "takenMl": .number(taken), "milk": "formula"], updatedAt: at)
    }
    func diaper(_ id: String, _ at: Date, _ kind: String) -> EventDTO { EventDTO(id: id, type: EventKind.diaper, start: at, end: at, payload: ["kind": .string(kind)], updatedAt: at) }

    func testAGroupsTitleContextAndEachEntrysFullDetail() {
        let s1 = sleep("s1", t(8, 56), t(9, 50)), s2 = sleep("s2", t(11, 4), t(12, 38))
        let b = bottle("b", t(14, 12), offered: 90, taken: 60), d = diaper("d", t(14, 16), "both")
        let g = PadEntryGroup(entries: [b, d], events: [s1, s2, b, d], isNight: false, calendar: cal)
        XCTAssertEqual(g.title, "2 entries")
        XCTAssertEqual(g.subtitle, "2:12 – 2:16 PM · after nap 2")
        XCTAssertEqual(g.rows.map(\.heading), ["Bottle", "Diaper · wet and dirty"])
        XCTAssertEqual(g.rows.map(\.time), ["2:12 PM", "2:16 PM"])
        XCTAssertEqual(g.rows[0].detail, "60 ml formula. Offered 90 ml, took 60 ml.")
        XCTAssertEqual(g.rows[1].detail, "", "the heading already says wet and dirty: nothing repeated (notes will go here)")
        // before any nap, and by night
        XCTAssertEqual(PadEntryGroup(entries: [b, d], events: [b, d], isNight: false, calendar: cal).subtitle, "2:12 – 2:16 PM · before the first nap")
        XCTAssertEqual(PadEntryGroup(entries: [b, d], events: [b, d], isNight: true, calendar: cal).subtitle, "2:12 – 2:16 PM · night waking")
    }

    func testABreastFeedsDetailHasItsSidesAndLength() {
        let f = EventDTO(id: "f", type: EventKind.breast, start: t(10, 25), end: t(10, 39), payload: ["sides": ["left"]], updatedAt: t(10, 25))
        XCTAssertEqual(PadEntryGroup(entries: [f], events: [f], isNight: false, calendar: cal).rows[0].detail, "Left, 14 min.")
        let full = bottle("b", t(9), offered: 120, taken: 120)
        XCTAssertEqual(PadEntryGroup(entries: [full], events: [full], isNight: false, calendar: cal).rows[0].detail, "120 ml formula.", "no 'offered' when all was taken")
    }

    // MARK: Sizes

    func testThePopoverWidthsOnTheIPad() {
        XCTAssertEqual(PadPopover.width(.group), 480)
        XCTAssertEqual(PadPopover.width(.nap), 500)
        XCTAssertEqual(PadPopover.width(.editor), 440)
        XCTAssertTrue((440...500).contains(PadPopover.width(.card)))
    }
}
