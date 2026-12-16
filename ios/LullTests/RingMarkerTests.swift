import XCTest
import SwiftUI
@testable import Lull

/// Feeds and diapers on the ring (revised Option A): a glyph badge per entry, r 13 u on the track; badges whose centres are under 28 u
/// apart along the track merge (repeatedly) into one "…" marker at their average angle, mint for feeds, peach for diapers, white for both.
@MainActor final class RingMarkerTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    /// u = 1 at 360 wide: 28 u along the track at r 146 is 10.99 degrees.
    let l = DayRingLayout(boxWidth: 360)
    let st = DayRingGeometry.startDegrees, end = DayRingGeometry.startDegrees + DayRingGeometry.sweep
    func p(_ id: String, _ d: Double) -> DayRingLayout.MarkPoint { DayRingLayout.MarkPoint(id: id, degrees: d) }
    func deg(_ length: Double) -> Double { length / 146 * 180 / .pi }

    // MARK: Sizes

    func testABadgeFillsTheTrackAndTwoMergeUnder28UnitsApart() {
        XCTAssertEqual(l.badgeRadius, 13)
        XCTAssertLessThanOrEqual(2 * l.badgeRadius, l.trackWidth - 2, "1 u of track to spare on each side")
        XCTAssertLessThan(l.radius + l.badgeRadius, l.labelRadius - 6, "clear of the time labels")
        XCTAssertGreaterThan(l.radius - l.badgeRadius, l.windowRadius, "clear of the window line")
        XCTAssertEqual(l.markerMergeDegrees, deg(28), accuracy: 1e-9)
        XCTAssertEqual(DayRingLayout(boxWidth: 362).markerMergeDegrees, l.markerMergeDegrees, accuracy: 1e-9, "an angle: the same at every size")
    }

    // MARK: Merging

    func testNoEntriesNoMarkersAndOneEntryIsOneBadge() {
        XCTAssertEqual(l.markers([]), [])
        XCTAssertEqual(l.markers([p("a", 200)]), [DayRingLayout.Marker(ids: ["a"], degrees: 200)])
        XCTAssertFalse(l.markers([p("a", 200)])[0].isGroup)
    }

    func testBadgesUnder28UnitsApartMergeAtTheirAverageAngle() {
        let m = l.markers([p("b", 200 + deg(27)), p("a", 200)])
        XCTAssertEqual(m.map(\.ids), [["a", "b"]], "in time order")
        XCTAssertEqual(m[0].degrees, 200 + deg(27) / 2, accuracy: 1e-9)
        XCTAssertTrue(m[0].isGroup)
        XCTAssertEqual(l.markers([p("a", 200), p("b", 200 + deg(29))]).map(\.ids), [["a"], ["b"]], "29 u apart: they do not touch")
    }

    func testMergingRepeatsUntilNothingTouchesAndAGroupSitsAtTheAverageOfItsEntries() {
        // 0, 10 and 20 u: the first two merge at 5 u, which is 15 u from the third, so all three merge at their average, 10 u
        let m = l.markers([p("a", 200), p("b", 200 + deg(10)), p("c", 200 + deg(20))])
        XCTAssertEqual(m.map(\.ids), [["a", "b", "c"]])
        XCTAssertEqual(m[0].degrees, 200 + deg(10), accuracy: 1e-9)
        // 0, 20 and 40 u: the first two merge at 10 u, 30 u from the third: they no longer touch
        XCTAssertEqual(l.markers([p("a", 200), p("b", 200 + deg(20)), p("c", 200 + deg(40))]).map(\.ids), [["a", "b"], ["c"]])
        // a group that grows can reach the next badge: 0, 20, 34 and 60 u
        let grown = l.markers([p("a", 200), p("b", 200 + deg(20)), p("c", 200 + deg(34)), p("d", 200 + deg(60))])
        XCTAssertEqual(grown.map(\.ids), [["a", "b", "c"], ["d"]])
        for i in 1..<grown.count { XCTAssertGreaterThanOrEqual(grown[i].degrees - grown[i - 1].degrees, l.markerMergeDegrees - 1e-9, "nothing touches") }
    }

    func testNearTheRingsEndsABadgeIsKeptClearOfTheAnchor() {
        let clear = deg(15 + 13 + 1)
        XCTAssertEqual(l.markers([p("wake", st)])[0].degrees, st + clear, accuracy: 1e-9)
        XCTAssertEqual(l.markers([p("bed", end)])[0].degrees, end - clear, accuracy: 1e-9)
        XCTAssertEqual(l.markers([p("a", st + 1), p("b", st + 5)]).map(\.ids), [["a", "b"]], "both held clear of the sun badge: one group")
        XCTAssertEqual(l.markers([p("mid", st + 40)])[0].degrees, st + 40, accuracy: 1e-9)
    }

    // MARK: The model

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func bottle(_ id: String, _ at: Date, ml: Double? = 60, milk: String? = "formula", end: Bool = true) -> EventDTO {
        var p: [String: JSONValue] = [:]
        if let ml { p["takenMl"] = .number(ml) }
        if let milk { p["milk"] = .string(milk) }
        return EventDTO(id: id, type: EventKind.bottle, start: at, end: end ? at : nil, payload: p, updatedAt: at)
    }
    func breast(_ id: String, _ s: Date, _ e: Date?, side: String = "left") -> EventDTO {
        EventDTO(id: id, type: EventKind.breast, start: s, end: e, payload: ["sides": [.string(side)]], updatedAt: s)
    }
    func diaper(_ id: String, _ at: Date, _ kind: String) -> EventDTO { EventDTO(id: id, type: EventKind.diaper, start: at, end: at, payload: ["kind": .string(kind)], updatedAt: at) }
    func plan() -> PlanDTO {
        PlanDTO(rows: [PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))], dayStart: t(7, 5), createdAt: t(7))
    }
    func ring(_ ev: [EventDTO], now: Date, plan p: PlanDTO? = nil) -> DayRingModel {
        let p = p ?? plan()
        return DayRingModel.make(events: ev, plan: p, now: now, calendar: cal, home: HomeModel.make(events: ev, plan: p, now: now, calendar: cal),
                                 feedPaused: false, planIsStale: false)
    }

    func testDiapersJoinTheRingWithTheirKind() {
        let m = ring([diaper("d1", t(9, 52), "wet"), diaper("d2", t(11), "dirty"), diaper("d3", t(13), "both"), diaper("x", t(6), "wet")], now: t(14))
        XCTAssertEqual(m.diapers.map(\.id), ["d1", "d2", "d3"], "not before the day")
        XCTAssertEqual(m.diapers.map(\.kind), [.wet, .dirty, .both])
        XCTAssertEqual(m.entries.map(\.id), ["d1", "d2", "d3"])
    }

    func testEachMarkersColourSaysWhatIsInIt() {
        // the busy afternoon: cluster feeding 12:40, 12:55, 1:10 (mint "…"), a wet diaper 1:40 alone, a bottle 2:25 and a diaper 2:29 (white "…")
        let ev = [bottle("f1", t(12, 40)), breast("f2", t(12, 55), t(13, 5)), breast("f3", t(13, 10), t(13, 20)), diaper("d1", t(13, 40), "wet"),
                  bottle("f4", t(14, 25)), diaper("d2", t(14, 29), "both"), diaper("w1", t(9, 52), "wet"), diaper("w2", t(10, 0), "dirty")]
        let m = ring(ev, now: t(14, 30))
        let markers = m.markers(layout: l)
        XCTAssertEqual(markers.map(\.ids), [["w1", "w2"], ["f1", "f2", "f3"], ["d1"], ["f4", "d2"]])
        XCTAssertEqual(markers.map { m.tint(of: $0) }, [.diapers, .feeds, .diapers, .mixed])
        XCTAssertEqual(markers[2].isGroup, false)
    }

    func testTheRunningFeedHasNoBadgeAndABottleWithNoEndDoes() {
        let m = ring([bottle("b", t(14, 0), end: false), breast("run", t(14, 20), nil)], now: t(14, 40))
        XCTAssertNotNil(m.runningFeed)
        XCTAssertEqual(m.markers(layout: l).flatMap(\.ids), ["b"])
    }

    func testTheNightRingHasBadgesForFeedsAndDiapers() {
        let nb = PlanRow(id: "nb", kind: PlanKind.bedtime, earliest: t(19, 10), likely: t(19, 10), latest: t(19, 30),
                         gradient: Lull.Gradient(canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)), sleepEventId: "n1")
        let p = PlanDTO(rows: [nb], dayStart: t(7, 5), createdAt: t(19))
        let ev = [sleep("n1", t(19, 10), t(26, 0)), bottle("df", t(22, 30)), bottle("top", t(22, 38), ml: 30),
                  diaper("nd", t(23, 42), "wet"), breast("nb1", t(23, 48), t(23, 56)), bottle("nt", t(23, 58), ml: 30)]
        let m = ring(ev, now: t(27))
        XCTAssertTrue(m.isNight)
        let markers = m.markers(layout: l)
        XCTAssertEqual(markers.map(\.ids), [["df", "top"], ["nd", "nb1", "nt"]])
        XCTAssertEqual(markers.map { m.tint(of: $0) }, [.feeds, .mixed])
    }

    func testTheTappedGroupIsTheMarkerHoldingThoseEntries() {
        let ev = [bottle("f4", t(14, 25)), diaper("d2", t(14, 29), "both"), diaper("d1", t(13, 40), "wet")]
        let m = ring(ev, now: t(14, 30))
        XCTAssertEqual(m.marker(withIDs: ["f4", "d2"], layout: l)?.ids, ["f4", "d2"], "its popover is open: the sand ring goes on it")
        XCTAssertNil(m.marker(withIDs: ["f4"], layout: l), "not a marker of its own any more")
        XCTAssertNil(m.marker(withIDs: nil, layout: l))
    }

    func testThePopoverHeaderIsShownInSmallCapsButReadInWords() {
        let two = [entry(bottle("b", t(14, 12))), entry(diaper("d", t(14, 16), "both"))]
        XCTAssertEqual(RingEntryText.header(two, calendar: cal), "2 entries · 2:12 PM – 2:16 PM", "VoiceOver reads it like this")
        XCTAssertEqual(RingEntryText.header(two, calendar: cal).uppercased(), "2 ENTRIES · 2:12 PM – 2:16 PM", "drawn like this")
    }

    // MARK: Words

    func entry(_ e: EventDTO) -> DayRingModel.Entry { DayRingModel.Entry(event: e)! }

    func testEachEntrysVoiceOverLabel() {
        XCTAssertEqual(RingEntryText.label(entry(bottle("b", t(14, 12))), calendar: cal), "Bottle, 60 millilitres, 2:12 PM")
        XCTAssertEqual(RingEntryText.label(entry(bottle("b", t(14, 12), ml: nil)), calendar: cal), "Bottle, 2:12 PM")
        XCTAssertEqual(RingEntryText.label(entry(breast("f", t(10, 25), t(10, 35))), calendar: cal), "Breast feed, left, 10:25 AM")
        XCTAssertEqual(RingEntryText.label(entry(diaper("d", t(14, 16), "both")), calendar: cal), "Diaper, wet and dirty, 2:16 PM")
        XCTAssertEqual(RingEntryText.label(entry(diaper("d", t(14, 16), "wet")), calendar: cal), "Diaper, wet, 2:16 PM")
        XCTAssertNil(DayRingModel.Entry(event: sleep("s", t(9), t(10))), "a sleep is not a marker")
    }

    func testAGroupsVoiceOverLabelNamesItsKindsAndSpan() {
        let two = [entry(bottle("b", t(14, 12))), entry(diaper("d", t(14, 16), "both"))]
        XCTAssertEqual(RingEntryText.groupLabel(two, calendar: cal), "2 entries, 2:12 to 2:16 PM: a bottle and a diaper")
        let three = [entry(bottle("a", t(12, 40))), entry(breast("b", t(12, 55), t(13, 5))), entry(breast("c", t(13, 10), t(13, 20)))]
        XCTAssertEqual(RingEntryText.groupLabel(three, calendar: cal), "3 entries, 12:40 to 1:10 PM: a bottle and 2 breast feeds")
        let night = [entry(diaper("d", t(23, 42), "wet")), entry(breast("b", t(23, 48), t(23, 56))), entry(bottle("t", t(23, 58), ml: 30))]
        XCTAssertEqual(RingEntryText.groupLabel(night, calendar: cal), "3 entries, 11:42 to 11:58 PM: a bottle, a breast feed and a diaper")
        let across = [entry(bottle("a", t(11, 50))), entry(bottle("b", t(12, 5)))]
        XCTAssertEqual(RingEntryText.groupLabel(across, calendar: cal), "2 entries, 11:50 AM to 12:05 PM: 2 bottles")
    }

    func testThePopoversHeaderAndRows() {
        let night = [entry(diaper("d", t(23, 42), "both")), entry(breast("b", t(23, 48), t(23, 58))), entry(bottle("t", t(23, 58), ml: 60))]
        XCTAssertEqual(RingEntryText.header(night, calendar: cal), "3 entries · 11:42 PM – 11:58 PM")
        let rows = night.map { RingEntryText.row($0, calendar: cal) }
        XCTAssertEqual(rows.map(\.time), ["11:42 PM", "11:48 PM", "11:58 PM"])
        XCTAssertEqual(rows.map(\.title), ["Diaper", "Breast feed", "Bottle"])
        XCTAssertEqual(rows.map(\.detail), ["wet and dirty", "left, 10 min", "60 ml formula"])
        XCTAssertEqual(RingEntryText.row(entry(bottle("m", t(9), ml: 90, milk: "breast_milk")), calendar: cal).detail, "90 ml breast milk")
        XCTAssertEqual(RingEntryText.row(entry(bottle("n", t(9), ml: nil, milk: nil)), calendar: cal).detail, "", "nothing made up")
    }

    func testEveryTargetCanBeTappedEvenABadgeOnASleepPill() {
        // a bottle at 9:20 sits on the 8:56–9:50 nap's pill: the tap area must hold its centre (overlapping shapes once cancelled out)
        let m = ring([sleep("s1", t(8, 56), t(9, 50)), bottle("f", t(9, 20)), diaper("d", t(12), "wet")], now: t(13))
        let ts = m.targets(layout: l, calendar: cal)
        let area = DayRingHitLayer.area(targets: ts, layout: l)
        for t in ts { XCTAssertTrue(area.contains(t.center), "\(t.id) at \(t.center)") }
    }
}
