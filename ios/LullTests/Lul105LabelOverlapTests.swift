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

    /// No regression: at the default text size both labels fit and both show.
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
        let b = DayRingModel.Label(time: t(11, 50), text: "~11:50", style: .planned, length: 30 * 60)
        var m = ring(lul103()); m.labels = [b, a]
        let s = m.placedLabels(layout: l, typeSize: .xxxLarge).map(\.label.text)
        XCTAssertEqual(s, ["11:10"], "\(s)")
    }
}
