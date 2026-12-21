import XCTest
import SwiftUI
@testable import Lull

/// LUL-105: at the largest text two sleep start labels 40 minutes apart ("10:30" and "11:10", LUL-103's day) overprint on the Home ring:
/// the ring's labels stop growing at xxxLarge, but a label is then wider than the arc between the two. P&D's rule: when two ring labels
/// would overlap, the label of the LONGER sleep stays and the other is hidden; equal sleeps keep the LATER one. A chain is settled
/// longest first: each label, from the longest sleep down (the later one on a tie), stays unless it would overlap one already kept.
/// The hidden time is still in Coming up, History and VoiceOver (the sleeps themselves are untouched). Nothing is offset or stacked.
@MainActor final class Lul105LabelOverlapTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    let widths: [CGFloat] = [230, 335, 362, 760]

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: e ?? s) }
    func bottle(_ id: String, _ at: Date) -> EventDTO { EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["takenMl": 120], updatedAt: at) }
    var plan: PlanDTO {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 20),
                          gradient: Lull.Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)))
        return PlanDTO(rows: [bed], dayStart: t(6, 57), createdAt: t(17, 34))
    }
    /// LUL-103's day: sleeps at 8:55, 10:30 (32 min), 11:10 (38 min), 1:16 and 5:09 PM; bottles; now 6:54 PM.
    func lul103(_ nap1030End: Date? = nil) -> [EventDTO] {
        [sleep("s0855", t(8, 55), t(9, 40)), sleep("s1050", t(10, 30), nap1030End ?? t(11, 2)), sleep("s1110", t(11, 10), t(11, 48)),
         sleep("s1316", t(13, 16), t(15, 23)), sleep("s1709", t(17, 9), t(17, 32)),
         bottle("b0700", t(7, 5)), bottle("b1035", t(12, 5)), bottle("b1508", t(15, 8)), bottle("b1827", t(18, 27))]
    }
    var at: Date { t(18, 54) }
    func ring(_ ev: [EventDTO]) -> DayRingModel {
        let h = HomeModel.make(events: ev, plan: plan, now: at, calendar: cal)
        return DayRingModel.make(events: ev, plan: plan, now: at, calendar: cal, home: h, feedPaused: false, planIsStale: false)
    }
    /// A day of only the given sleeps (and the 8:55 and 1:16 PM ones, far from them).
    func chainDay(_ naps: [(String, Date, Date)]) -> DayRingModel {
        ring([sleep("s0855", t(8, 55), t(9, 40)), sleep("s1316", t(13, 16), t(15, 23))] + naps.map { sleep($0.0, $0.1, $0.2) })
    }
    func shown(_ m: DayRingModel, _ w: CGFloat, _ size: DynamicTypeSize) -> [String] {
        m.placedLabels(layout: DayRingLayout(boxWidth: w), typeSize: size).map(\.label.text)
    }
    /// No two drawn labels' boxes share any area.
    func assertNoOverprint(_ m: DayRingModel, _ w: CGFloat, _ size: DynamicTypeSize, file: StaticString = #filePath, line: UInt = #line) {
        let l = DayRingLayout(boxWidth: w)
        let boxes = m.placedLabels(layout: l, typeSize: size).map { ($0.label.text, l.labelBox(text: $0.label.text, style: $0.label.style, degrees: $0.degrees, typeSize: size)) }
        for i in boxes.indices { for j in boxes.indices where j > i {
            XCTAssertFalse(boxes[i].1.intersects(boxes[j].1), "labels \(boxes[i].0) and \(boxes[j].0) overprint at \(size) on the \(w) pt ring", file: file, line: line)
        } }
    }

    // MARK: The report

    /// The reported day at the largest text: the two labels do not overprint, on every ring size.
    func testNoTwoLabelsOverprintAtTheLargestText() {
        let m = ring(lul103())
        for w in widths { assertNoOverprint(m, w, .xxxLarge); assertNoOverprint(m, w, .accessibility3) }
    }

    /// 10:30 is 32 minutes of sleep and 11:10 is 38: the longer one's label stays, the shorter is hidden.
    func testTheLongerSleepsLabelStays() {
        let m = ring(lul103())
        for w in widths {
            let s = shown(m, w, .xxxLarge)
            XCTAssertTrue(s.contains("11:10"), "the 38 minute sleep keeps its label (\(w) pt): \(s)")
            XCTAssertFalse(s.contains("10:30"), "the 32 minute sleep's label is hidden (\(w) pt): \(s)")
            XCTAssertTrue(s.contains("8:55") && s.contains("1:16") && s.contains("5:09"), "the others stay (\(w) pt): \(s)")
        }
    }

    /// Equal sleeps (38 minutes each): the later one stays.
    func testEqualSleepsKeepTheLaterLabel() {
        let m = ring(lul103(t(11, 8)))
        for w in widths {
            let s = shown(m, w, .xxxLarge)
            XCTAssertTrue(s.contains("11:10"), "equal: the later stays (\(w) pt): \(s)")
            XCTAssertFalse(s.contains("10:30"), "equal: the earlier is hidden (\(w) pt): \(s)")
        }
    }

    /// When the earlier one is the longer, it stays (the rule is length, not recency).
    func testAnEarlierLongerSleepKeepsItsLabel() {
        let m = ring(lul103(t(11, 9)))   // 39 min against 38
        for w in widths {
            let s = shown(m, w, .xxxLarge)
            XCTAssertTrue(s.contains("10:30"), "(\(w) pt): \(s)")
            XCTAssertFalse(s.contains("11:10"), "(\(w) pt): \(s)")
        }
    }

    /// No regression: at the default text size both labels fit and both show (with 3/4 of a space between them), on every ring size
    /// and at the smaller sizes.
    func testAtTheDefaultTextSizeBothLabelsStillShow() {
        for fixture in [lul103(), lul103(t(11, 8))] {
            let m = ring(fixture)
            for w in widths {
                for size in [DynamicTypeSize.large, .medium, .small] {
                    let s = shown(m, w, size)
                    XCTAssertTrue(s.contains("10:30") && s.contains("11:10"), "both show at \(size) on the \(w) pt ring: \(s)")
                    assertNoOverprint(m, w, size)
                }
            }
        }
    }

    /// P&D's call: the gap is 3/4 of a space. On the 335 pt ring (iPhone SE) at the default size "10:30" and "11:10" are 35.34 pt apart along
    /// the ring and a label takes 35.71 pt with a whole space (11.33 pt text): a 2.7 pt gap, more than 3/4 of a space (2.3 pt), so both show.
    func testTheSEAtTheDefaultSizeShowsBothLabels() {
        let m = ring(lul103())
        for fixture in [m, ring(lul103(t(11, 8)))] {
            XCTAssertTrue(["10:30", "11:10"].allSatisfy(shown(fixture, 335, .large).contains), "\(shown(fixture, 335, .large))")
        }
    }

    /// The hidden time is hidden on the ring only: the sleep is on the ring and in the model's sleeps (Coming up, History and VoiceOver read those).
    func testTheHiddenSleepIsStillThere() {
        let m = ring(lul103())
        XCTAssertTrue(m.sleeps.contains { $0.id == "s1050" }, "its tube is still drawn")
        XCTAssertTrue(m.labels.contains { $0.text == "10:30" }, "its label is the model's; only the drawing hides it")
    }

    // MARK: Chains

    /// 10:30 (20 min), 11:10 (35 min), 11:50 (20 min), each 40 minutes from the next: the middle overlaps both, and is the longest, so it
    /// stays alone.
    func testAChainKeepsTheLongestAndHidesBothNeighbours() {
        let m = chainDay([("a", t(10, 30), t(10, 50)), ("b", t(11, 10), t(11, 45)), ("c", t(11, 50), t(12, 10))])
        for w in widths {
            let s = shown(m, w, .xxxLarge)
            XCTAssertTrue(s.contains("11:10"), "(\(w) pt): \(s)")
            XCTAssertFalse(s.contains("10:30") || s.contains("11:50"), "both neighbours hidden (\(w) pt): \(s)")
            assertNoOverprint(m, w, .xxxLarge)
        }
    }

    /// 10:30 (35 min), 11:10 (10 min), 11:50 (40 min): the short middle one overlaps both and goes; the two ends do not touch and stay.
    func testAChainWithAShortMiddleKeepsBothEnds() {
        let m = chainDay([("a", t(10, 30), t(11, 5)), ("b", t(11, 10), t(11, 20)), ("c", t(11, 50), t(12, 30))])
        for w in widths {
            let s = shown(m, w, .xxxLarge)
            XCTAssertTrue(s.contains("10:30") && s.contains("11:50"), "the ends stay (\(w) pt): \(s)")
            XCTAssertFalse(s.contains("11:10"), "the short middle goes (\(w) pt): \(s)")
            assertNoOverprint(m, w, .xxxLarge)
        }
    }

    /// A planned nap's label counts too, by its planned length: a 30 minute plan loses to the 38 minute sleep 40 minutes before it.
    func testAPlannedLabelAgainstASleepLabelIsSettledByLength() {
        let l = DayRingLayout(boxWidth: 362)
        let a = DayRingModel.Label(time: t(11, 10), text: "11:10", style: .past, length: 38 * 60)
        let b = DayRingModel.Label(time: t(11, 40), text: "~11:40", style: .planned, length: 30 * 60)
        var m = ring(lul103()); m.labels = [b, a]
        let s = m.placedLabels(layout: l, typeSize: .xxxLarge).map(\.label.text)
        XCTAssertEqual(s, ["11:10"], "\(s)")
    }

    // MARK: Review round 1

    /// The ring caps its own text size (a host that forgets the cap, as the iPad chat's did, still draws at xxxLarge at most): rendered in an
    /// accessibility size without the cap the ring is the same image as at xxxLarge, so what is drawn is what was measured.
    func testTheRingCapsItsOwnTextSizeWhateverItsHost() throws {
        let m = ring(lul103())
        func image(_ size: DynamicTypeSize) throws -> Data {
            let r = ImageRenderer(content: DayRing(model: m, palette: .day, boxWidth: 362).environment(\.dynamicTypeSize, size)); r.scale = 2
            return try XCTUnwrap(r.uiImage?.pngData())
        }
        let cap = try image(.xxxLarge)
        for size in [DynamicTypeSize.accessibility1, .accessibility3, .accessibility5] {
            XCTAssertTrue(try image(size) == cap, "\(size) draws as xxxLarge: the ring's labels stop growing there")
        }
        XCTAssertFalse(try image(.large) == cap, "the check can tell sizes apart")
    }

    /// Touching is overlapping: two labels need a clear gap of at least 3/4 of a space (at their own font size) along the ring. (P&D: 3/4 is
    /// the floor, below it long labels' boxes cross at their inner edge.)
    func testTouchingLabelsOverlapAndThreeQuartersOfASpaceOfGapIsClear() throws {
        let l = DayRingLayout(boxWidth: 362)
        let fonts = l.labelFonts(typeSize: .large)
        let space = ("0 0" as NSString).size(withAttributes: [.font: fonts.regular]).width - 2 * ("0" as NSString).size(withAttributes: [.font: fonts.regular]).width
        let w = ("00:00" as NSString).size(withAttributes: [.font: fonts.regular]).width
        func kept(centresApart d: CGFloat) -> Set<Int> {
            let a0 = 250.0, a1 = a0 + Double(d / l.labelRadius) * 180 / .pi
            return RingLabels.kept([
                .init(length: 10, time: t(9), box: l.labelBox(text: "10:30", style: .past, degrees: a0, typeSize: .large)),
                .init(length: 20, time: t(10), box: l.labelBox(text: "10:30", style: .past, degrees: a1, typeSize: .large))])
        }
        XCTAssertGreaterThan(space, 1)
        XCTAssertEqual(kept(centresApart: w), [1], "the boxes just touch: one hides")
        XCTAssertEqual(kept(centresApart: w + space * 0.7), [1], "less than 3/4 of a space of gap: one hides")
        XCTAssertEqual(kept(centresApart: w + space * 0.85), [0, 1], "more than 3/4 of a space of gap: both show")
    }

    /// Ties are in whole displayed minutes, as the app shows them (it floors: 38 min 40 s reads "38 min"): 38 min 20 s or 38 min 40 s
    /// against 38 min 00 s is a tie, and the later sleep's label wins.
    func testTiesAreInWholeMinutesTheLaterWins() {
        for extra in [20.0, 40.0] {   // 38 min 20 s, 38 min 40 s, against 11:10's 38 min 00 s
            let m = ring(lul103(t(11, 8)).map { e in
                var e = e
                if e.id == "s1050" { e.end = t(11, 8).addingTimeInterval(extra) }
                return e
            })
            for w in widths { XCTAssertEqual(shown(m, w, .xxxLarge).filter { ["10:30", "11:10"].contains($0) }, ["11:10"], "+\(extra) s, \(w) pt") }
        }
        // a full minute more is a real difference: the earlier, longer one stays
        let longer = ring(lul103(t(11, 9)))
        for w in widths { XCTAssertEqual(shown(longer, w, .xxxLarge).filter { ["10:30", "11:10"].contains($0) }, ["10:30"], "39 min, \(w) pt") }
    }

    /// Length order and time order disagree, at the default text size: 10:30 (45 min) against 10:50 (10 min), 20 minutes apart.
    func testTheLongerSleepWinsAtTheDefaultSizeToo() {
        let m = chainDay([("a", t(10, 30), t(11, 15)), ("b", t(10, 50), t(11, 0))])
        for w in widths {
            let s = shown(m, w, .large).filter { ["10:30", "10:50"].contains($0) }
            XCTAssertEqual(s, ["10:30"], "the earlier but longer sleep keeps its label (\(w) pt)")
        }
    }

    /// At the default text size a label is drawn at exactly its design size (12 u, 12.5 u for a planned time), as before this change:
    /// `UIFontMetrics` rounds a scaled size to a third of a point (11.17 pt became 11.33 pt on the 335 pt ring), so the size is the design
    /// size times the text size's factor.
    func testTheLabelFontIsTheDesignSizeAtTheDefaultTextSize() {
        for w in widths {
            let l = DayRingLayout(boxWidth: w), f = l.labelFonts(typeSize: .large)
            XCTAssertEqual(f.regular.pointSize, 12 * l.u, accuracy: 1e-6, "\(w) pt")
            XCTAssertEqual(f.planned.pointSize, 12.5 * l.u, accuracy: 1e-6, "\(w) pt")
        }
        let l = DayRingLayout(boxWidth: 362)
        XCTAssertGreaterThan(l.labelFonts(typeSize: .xxxLarge).regular.pointSize, l.labelFonts(typeSize: .large).regular.pointSize, "it still grows with the text")
    }
}
