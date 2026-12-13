import XCTest
@testable import Lull

/// Stirs on the ring (mock "Back asleep after a stir"): a sand badge per stir in the badges' family, settled once he is back asleep
/// (a lavender outline with a check), merged like the others into a sand "…", and a popover with Back asleep.
@MainActor final class RingStirTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    let l = DayRingLayout(boxWidth: 360)

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func stir(_ id: String, _ at: Date, _ details: [String] = []) -> EventDTO {
        EventDTO(id: id, type: EventKind.stir, start: at, payload: ["level": "stirring", "details": .array(details.map { .string($0) }), "sleepId": "s2"], updatedAt: at)
    }
    func settled(_ at: Date) -> EventDTO { EventDTO(id: "ok", type: EventKind.settled, start: at, end: at, payload: ["sleepId": "s2"], updatedAt: at) }
    func bottle(_ id: String, _ at: Date) -> EventDTO { EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["takenMl": 60], updatedAt: at) }
    var base: [EventDTO] { [sleep("s1", t(8, 56), t(9, 50)), sleep("s2", t(11, 4), nil)] }
    func ring(now: Date, _ extra: [EventDTO]) -> DayRingModel {
        let ev = base + extra
        let h = HomeModel.make(events: ev, plan: nil, now: now, calendar: cal)
        return DayRingModel.make(events: ev, plan: nil, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
    }

    func testAStirIsAnEntryOnTheRingWithItsSigns() {
        let m = ring(now: t(12), [stir("a", t(11, 46), ["fussing", "eyes_open"])])
        XCTAssertEqual(m.entries.map(\.id), ["a"])
        XCTAssertEqual(m.entries.first?.kind, .stir(details: ["fussing", "eyes_open"], settledAt: nil))
        XCTAssertEqual(RingEntryText.label(m.entries[0], calendar: cal), "Stirred, 11:46 AM, fussing, eyes open")
        XCTAssertEqual(RingEntryText.row(m.entries[0], calendar: cal), RingEntryText.Row(time: "11:46 AM", title: "Stirred", detail: "fussing, eyes open"))
    }

    func testAStirIsSettledOnceHeIsBackAsleep() {
        let m = ring(now: t(12), [stir("a", t(11, 46)), settled(t(11, 55))])
        XCTAssertEqual(m.entries.first?.kind, .stir(details: [], settledAt: t(11, 55)))
        XCTAssertEqual(RingEntryText.label(m.entries[0], calendar: cal), "Stirred at 11:46 AM, back asleep at 11:55 AM")
        XCTAssertEqual(RingEntryText.row(m.entries[0], calendar: cal).detail, "back asleep at 11:55 AM")
        // a later stir is not the settled one's
        let two = ring(now: t(12, 10), [stir("a", t(11, 46)), settled(t(11, 55)), stir("b", t(12, 5))])
        XCTAssertEqual(two.entries.map(\.kind), [.stir(details: [], settledAt: t(11, 55)), .stir(details: [], settledAt: nil)])
    }

    func testTouchingStirsMergeIntoASandGroup() {
        let m = ring(now: t(12), [stir("a", t(11, 46)), stir("b", t(11, 50))])
        let markers = m.markers(layout: l)
        XCTAssertEqual(markers.count, 1)
        XCTAssertEqual(markers[0].ids, ["a", "b"])
        XCTAssertEqual(m.tint(of: markers[0]), .stirs)
        XCTAssertEqual(RingEntryText.groupLabel(m.entries, calendar: cal), "2 entries, 11:46 to 11:50 AM: 2 stirs")
        let mixed = ring(now: t(12), [stir("a", t(11, 46)), bottle("f", t(11, 48))])
        XCTAssertEqual(mixed.tint(of: mixed.markers(layout: l)[0]), .mixed)
        XCTAssertEqual(RingEntryText.contents(mixed.entries), "a bottle and a stir")
    }

    func testTappingAStirOpensItsCard() {
        let m = ring(now: t(12), [stir("a", t(11, 46), ["crying"])])
        let target = m.entryTargets(layout: l, calendar: cal).first
        XCTAssertEqual(target?.action, .stir(id: "a"))
        XCTAssertEqual(target?.identifier, "ring.stir")
        XCTAssertEqual(target?.hint, "Double-tap for details")
        XCTAssertTrue(target?.isEntry ?? false)
    }

    func testTheStirCardSaysWhenHowLongAgoAndHowFarIntoTheSleep() {
        let s = stir("a", t(11, 46), ["fussing", "eyes_open"])
        let card = StirCard(stir: s, events: base + [s], now: t(12), calendar: cal)
        XCTAssertEqual(card?.title, "Stirred")
        XCTAssertEqual(card?.subtitle, "11:46 AM · 14 min ago · 42 min into the sleep")
        XCTAssertEqual(card?.signs, ["Fussing", "Eyes open"])
        XCTAssertEqual(card?.note, "Still counted as asleep")
        XCTAssertTrue(card?.offersBackAsleep ?? false, "in the open sleep, not settled")
        let after = StirCard(stir: s, events: base + [s, settled(t(11, 55))], now: t(12), calendar: cal)
        XCTAssertFalse(after?.offersBackAsleep ?? true, "settled")
        XCTAssertEqual(after?.note, "Back asleep at 11:55 AM")
        let woke = StirCard(stir: s, events: [sleep("s1", t(8, 56), t(9, 50)), sleep("s2", t(11, 4), t(11, 58)), s], now: t(12), calendar: cal)
        XCTAssertFalse(woke?.offersBackAsleep ?? true, "the sleep is over")
        XCTAssertEqual(woke?.note, "The sleep ended at 11:58 AM")
    }
}
