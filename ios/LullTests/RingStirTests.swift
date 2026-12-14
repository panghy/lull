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
    func stir(_ id: String, _ at: Date, _ details: [String] = [], sleep: String? = "s2") -> EventDTO {
        var p: [String: JSONValue] = ["level": "stirring", "details": .array(details.map { .string($0) })]
        if let sleep { p["sleepId"] = .string(sleep) }
        return EventDTO(id: id, type: EventKind.stir, start: at, payload: p, updatedAt: at)
    }
    func settled(_ at: Date, sleep: String? = "s2", id: String = "ok") -> EventDTO {
        EventDTO(id: id, type: EventKind.settled, start: at, end: at, payload: sleep.map { ["sleepId": .string($0)] } ?? [:], updatedAt: at)
    }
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
        XCTAssertEqual(card?.actionTitle, "Back asleep", "the main action")
        let after = StirCard(stir: s, events: base + [s, settled(t(11, 55))], now: t(12), calendar: cal)
        XCTAssertFalse(after?.offersBackAsleep ?? true, "settled")
        XCTAssertEqual(after?.note, "Back asleep at 11:55 AM")
        XCTAssertNil(after?.actionTitle, "settled: no main action, Edit only")
        let woke = StirCard(stir: s, events: [sleep("s1", t(8, 56), t(9, 50)), sleep("s2", t(11, 4), t(11, 58)), s], now: t(12), calendar: cal)
        XCTAssertFalse(woke?.offersBackAsleep ?? true, "the sleep is over")
        XCTAssertEqual(woke?.note, "The sleep ended at 11:58 AM")
    }

    func testABackAsleepInALaterSleepDoesNotSettleAStirInAnEarlierOne() {
        // a 10:10 stir in the 10:00-10:40 nap; the next sleep (from 11:04) has Back asleep at 11:30
        let nap = sleep("sx", t(10), t(10, 40))
        let early = stir("a", t(10, 10), sleep: "sx")
        for later in [settled(t(11, 30)), settled(t(11, 30), sleep: nil)] {
            let m = ring(now: t(12), [nap, early, later])
            XCTAssertEqual(m.entries.first?.kind, .stir(details: [], settledAt: nil), "the 10:10 badge has no check")
            let card = StirCard(stir: early, events: base + [nap, early, later], now: t(12), calendar: cal)
            XCTAssertEqual(card?.note, "The sleep ended at 10:40 AM")
            XCTAssertFalse(card?.offersBackAsleep ?? true)
        }
        // without ids, a settle inside the stir's own sleep (by time) still counts; one after the sleep's end does not
        let bare = stir("b", t(10, 10), sleep: nil)
        XCTAssertEqual(ring(now: t(12), [nap, bare, settled(t(10, 25), sleep: nil)]).entries.first?.kind, .stir(details: [], settledAt: t(10, 25)))
        XCTAssertEqual(ring(now: t(12), [nap, bare, settled(t(10, 50), sleep: nil)]).entries.first?.kind, .stir(details: [], settledAt: nil))
        XCTAssertEqual(StirCard(stir: bare, events: base + [nap, bare, settled(t(10, 25), sleep: nil)], now: t(12), calendar: cal)?.note,
                       "Back asleep at 10:25 AM")
        // a settle for another sleep never counts, even inside this one's time
        XCTAssertEqual(ring(now: t(12), [nap, early, settled(t(10, 25), sleep: "s2")]).entries.first?.kind, .stir(details: [], settledAt: nil))
    }

    func testTheGroupListsRowsKeepTheSettle() {
        let a = stir("a", t(11, 46)), ok = settled(t(11, 55))
        let events = base + [a, ok]
        XCTAssertEqual(DayRingModel.Entry(event: a, events: events, now: t(12))?.kind, .stir(details: [], settledAt: t(11, 55)))
        XCTAssertEqual(DayRingModel.Entry(event: a)?.kind, .stir(details: [], settledAt: nil), "no events: nothing to settle it")
        let g = PadEntryGroup(entries: [a], events: events, isNight: false, calendar: cal)
        XCTAssertEqual(g.rows.first?.kind, .stir(details: [], settledAt: t(11, 55)))
    }
}
