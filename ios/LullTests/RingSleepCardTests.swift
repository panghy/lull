import XCTest
import SwiftUI
@testable import Lull

/// Tapping a sleep on the day ring: what each pill opens, the cards' contents, and the message "Ask about this nap" starts in Chat.
@MainActor final class RingSleepCardTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    let l = DayRingLayout(boxWidth: 360)

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func bottle(_ id: String, _ at: Date) -> EventDTO { EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["takenMl": 120], updatedAt: at) }
    func nap1() -> PlanRow {
        PlanRow(id: "n1", kind: PlanKind.nap, earliest: t(11), likely: t(11, 4), latest: t(11, 30),
                gradient: Lull.Gradient(cueFrom: t(10, 40), idealDown: t(11, 0), mustDownBy: t(11, 30), canWakeFrom: t(12, 5), shouldWakeBy: t(12, 35), mustWakeBy: t(13, 10)),
                sleepEventId: "s2")
    }
    func nap2(why: String? = "Wake window about 2 h 15 for this age.") -> PlanRow {
        PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 50), likely: t(14, 55), latest: t(15, 10), why: why,
                gradient: Lull.Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), canWakeFrom: t(15, 40), shouldWakeBy: t(15, 45)))
    }
    func bed() -> PlanRow {
        PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 20), why: "A short last nap, so an early bedtime.",
                gradient: Lull.Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)))
    }
    func plan() -> PlanDTO { PlanDTO(rows: [nap1(), nap2(), bed()], dayStart: t(7, 5), createdAt: t(7)) }
    func ring(_ ev: [EventDTO], now: Date, plan p: PlanDTO? = nil) -> (DayRingModel, HomeModel) {
        let p = p ?? plan()
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        return (DayRingModel.make(events: ev, plan: p, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false), h)
    }

    // MARK: What a tap opens

    func testEachSleepOnTheRingIsATargetForItsKind() {
        let (m, _) = ring([sleep("s1", t(8, 56), t(9, 50)), sleep("s2", t(11, 4), nil)], now: t(11, 50))
        let ts = m.targets(layout: l, calendar: cal)
        XCTAssertEqual(ts.map(\.action), [.sleep(id: "s1", isOpen: false), .sleep(id: "s2", isOpen: true), .planned(rowID: "n2"), .planned(rowID: "bed")])
        XCTAssertEqual(ts.map(\.label), ["Nap 8:56–9:50 AM", "Asleep since 11:04 AM", "Planned nap about 2:55 PM", "Bedtime about 7:00 PM"])
        XCTAssertEqual(ts.map(\.identifier), ["ring.sleep", "ring.sleepNow", "ring.planned", "ring.bedtime"])
    }

    func testTheOpenSleepsTargetCoversItsExpectedRestToo() throws {
        let (m, _) = ring([sleep("s2", t(11, 4), nil)], now: t(11, 50))
        let open = try XCTUnwrap(m.targets(layout: l, calendar: cal).first { $0.action == .sleep(id: "s2", isOpen: true) })
        XCTAssertEqual(try XCTUnwrap(open.arc).upperBound, m.degrees(at: t(12, 35)), accuracy: 1e-9, "to should-wake, the dotted part")
    }

    func testByNightThereIsNoBedtimeTargetAndSleepsAreCalledSleeps() {
        let nb = PlanRow(id: "nb", kind: PlanKind.bedtime, earliest: t(19, 10), likely: t(19, 10), latest: t(19, 30),
                         gradient: Lull.Gradient(canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)), sleepEventId: "n1")
        let p = PlanDTO(rows: [nb], dayStart: t(7, 5), createdAt: t(19))
        let (m, _) = ring([sleep("n1", t(19, 10), t(23, 40)), sleep("n2", t(24, 5), nil)], now: t(26, 14), plan: p)
        XCTAssertTrue(m.isNight)
        let ts = m.targets(layout: l, calendar: cal)
        XCTAssertEqual(ts.map(\.action), [.sleep(id: "n1", isOpen: false), .sleep(id: "n2", isOpen: true)])
        XCTAssertEqual(ts[0].label, "Sleep 7:10–11:40 PM")
    }

    func testAFeedOnTopOfASleepTakesTheTapAndTheRestOfThePillOpensTheSleep() throws {
        let (m, _) = ring([sleep("s1", t(8, 56), t(9, 50)), bottle("f", t(9, 10))], now: t(11))
        let ts = m.targets(layout: l, calendar: cal)
        let feed = try XCTUnwrap(ts.first { $0.action == .entry(id: "f") })
        XCTAssertEqual(DayRingModel.target(at: feed.center, in: ts, layout: l)?.action, .entry(id: "f"))
        let onPill = l.point(.degrees(m.degrees(at: t(9, 45))), radius: l.radius)
        XCTAssertEqual(DayRingModel.target(at: onPill, in: ts, layout: l)?.action, .sleep(id: "s1", isOpen: false))
        // 20 pt outside the track still counts (a 44 pt area); the centre of the ring does not
        let outside = l.point(.degrees(m.degrees(at: t(9, 45))), radius: l.radius + 20)
        XCTAssertEqual(DayRingModel.target(at: outside, in: ts, layout: l)?.action, .sleep(id: "s1", isOpen: false))
        XCTAssertNil(DayRingModel.target(at: l.center, in: ts, layout: l))
        let farOnTrack = l.point(.degrees(m.degrees(at: t(16))), radius: l.radius)
        XCTAssertNil(DayRingModel.target(at: farOnTrack, in: ts.filter { if case .planned = $0.action { return false }; return true }, layout: l))
    }

    func testAShortSleepStillHasA44PointTarget() throws {
        let (m, _) = ring([sleep("s", t(10), t(10, 3))], now: t(11))
        let s = try XCTUnwrap(m.targets(layout: l, calendar: cal).first)
        let beyond = l.point(.degrees(try XCTUnwrap(s.arc).upperBound + Double(20 / l.radius) * 180 / .pi), radius: l.radius)
        XCTAssertEqual(DayRingModel.target(at: beyond, in: [s], layout: l)?.action, s.action, "22 pt past either end")
    }

    // MARK: The cards

    func testAPlannedNapsCardIsTheTimeAndTheLengthWithNoWindow() throws {
        let c = try XCTUnwrap(PlannedSleepCard(row: nap2(), calendar: cal))
        XCTAssertEqual(c.title, "Next nap")
        XCTAssertEqual(c.summary, "~2:55 PM for ~50 min", "the ideal time and the predicted length")
        XCTAssertFalse(c.summary.contains("–"), "no put-down window")
        XCTAssertEqual(c.why, "Wake window about 2 h 15 for this age.")
        XCTAssertNil(c.actionTitle, "no main action: Ask about this nap is a quiet link")
        XCTAssertEqual(c.askText, "About the nap at about 2:55 PM (about 50 min): ")
    }

    func testABedtimeCardAndAPlanRowWithoutAnExplanation() throws {
        let b = try XCTUnwrap(PlannedSleepCard(row: bed(), calendar: cal))
        XCTAssertEqual(b.title, "Bedtime")
        XCTAssertEqual(b.summary, "~7:00 PM for ~11 h 50 min")
        XCTAssertEqual(b.askText, "About bedtime at about 7:00 PM (about 11 h 50 min): ")
        XCTAssertNil(try XCTUnwrap(PlannedSleepCard(row: nap2(why: nil), calendar: cal)).why, "no explanation: times only")
        XCTAssertNil(PlannedSleepCard(row: PlanRow(id: "df", kind: PlanKind.dreamFeed, earliest: t(22), likely: t(22), latest: t(22)), calendar: cal), "not a sleep")
    }

    func testAPlannedNapWithNoGradientUsesItsOwnTime() throws {
        let row = PlanRow(id: "n", kind: PlanKind.nap, earliest: t(14, 40), likely: t(14, 55), latest: t(15, 10))
        let c = try XCTUnwrap(PlannedSleepCard(row: row, calendar: cal))
        XCTAssertEqual(c.summary, "~2:55 PM for ~1 h 5 min", "no should-wake: the length the ring draws (65 min), as Coming up says")
    }

    func testTheCurrentSleepsCardSaysWhenItBeganHowLongAndTheWakeWindow() throws {
        let (_, h) = ring([sleep("s2", t(11, 4), nil)], now: t(11, 50))
        let c = try XCTUnwrap(CurrentSleepCard(home: h, plan: plan(), now: t(11, 50), calendar: cal))
        XCTAssertEqual(c.sleepID, "s2")
        XCTAssertEqual(c.title, "Nap now")
        XCTAssertEqual(c.lines.map(\.label), ["Fell asleep", "Asleep for", "Should wake by", "Must wake by"])
        XCTAssertEqual(c.lines.map(\.value), ["11:04 AM", "46 min", "12:35 PM", "1:10 PM"])
        XCTAssertEqual(c.askText, "About the nap now (asleep since 11:04 AM, should wake by 12:35 PM, must wake by 1:10 PM): ")
        XCTAssertEqual(c.actionTitle, "Wake up", "the main action; Edit start is the secondary")
        XCTAssertNil(CurrentSleepCard(home: ring([sleep("s1", t(8, 56), t(9, 50))], now: t(11)).1, plan: plan(), now: t(11), calendar: cal), "awake: no card")
    }

    func testByNightTheCurrentCardUsesTheMorningWindow() throws {
        let nb = PlanRow(id: "nb", kind: PlanKind.bedtime, earliest: t(19, 10), likely: t(19, 10), latest: t(19, 30),
                         gradient: Lull.Gradient(canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)), sleepEventId: "n1")
        let p = PlanDTO(rows: [nb], dayStart: t(7, 5), createdAt: t(19))
        let (_, h) = ring([sleep("n1", t(19, 10), t(23, 40)), sleep("n2", t(24, 5), nil)], now: t(26, 14), plan: p)
        let c = try XCTUnwrap(CurrentSleepCard(home: h, plan: p, now: t(26, 14), calendar: cal))
        XCTAssertEqual(c.title, "Asleep now")
        XCTAssertEqual(c.lines.map(\.value), ["12:05 AM", "2 h 9 min", "6:50 AM", "7:00 AM"])
        XCTAssertTrue(c.askText.hasPrefix("About the night sleep now (asleep since 12:05 AM"), c.askText)
    }
}
