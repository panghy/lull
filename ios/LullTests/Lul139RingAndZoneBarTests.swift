import SwiftUI
import XCTest
@testable import Lull

/// LUL-139: DayRingCenter title-to-subtitle hierarchy across all Dynamic Type sizes and 2-line wrapping for ZoneBarView mark labels at AX sizes.
@MainActor final class Lul139RingAndZoneBarTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    var harness: LayoutHarness?

    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() async throws {
        Fmt.use24hOverride = nil
        if let h = harness { await h.close() }
        harness = nil
    }

    private func t(_ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))!
    }

    private func dayPlan() -> PlanDTO {
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 55), likely: t(14, 55), latest: t(15, 10),
                          gradient: Lull.Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), canWakeFrom: t(15, 40), shouldWakeBy: t(15, 45)))
        return PlanDTO(rows: [nap, PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))], dayStart: t(7, 5), createdAt: t(7))
    }

    // MARK: - 1. DayRingCenter Title vs Subtitle / Elapsed Ratio

    func testSubtitleAndElapsedPointSizeStaySubordinateToTitleAcrossAllDynamicTypeSizes() {
        XCTAssertEqual(DayRingCenter.maxSubtitleToTitleRatio, 0.9, accuracy: 1e-6)
        for side in [230.0, 300.0, 362.0, 760.0] {
            for size in DynamicTypeSize.allCases {
                let titlePt = DayRingCenter.renderedTitlePointSize(side: side, dynamicTypeSize: size)
                let subPt = DayRingCenter.renderedSubtitlePointSize(side: side, dynamicTypeSize: size)
                let ratio = subPt / titlePt
                XCTAssertLessThanOrEqual(ratio, DayRingCenter.maxSubtitleToTitleRatio,
                                         "side=\(side) \(size): subtitle (\(subPt)) must be <= 0.9x title (\(titlePt)), got ratio \(ratio)")
                // Even if title scales down by its 0.85 minimumScaleFactor, subtitle stays subordinate
                XCTAssertLessThanOrEqual(subPt / (titlePt * 0.85), DayRingCenter.maxSubtitleToTitleRatio,
                                         "side=\(side) \(size): subtitle stays <= 0.9x even at minimum title scale")
            }
        }
    }

    func testRenderedElapsedLabelIsShorterThanTitleAtAX5() async throws {
        // Nap now + "Awake for" (elapsedLabel) and Overdue + "overdue by" (header.subtitle)
        let s1 = EventDTO(id: "s1", type: EventKind.sleep, start: t(8, 56), end: t(9, 50), updatedAt: t(8, 56))
        let s2 = EventDTO(id: "s2", type: EventKind.sleep, start: t(11, 4), end: t(12, 38), updatedAt: t(11, 4))
        // "Put down within" / "Nap now" when inside window without mustDownBy or inside nap-now countdown
        let napNoEnd = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 35), likely: t(14, 55), latest: t(15, 10),
                               gradient: Lull.Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: nil, canWakeFrom: t(15, 40), shouldWakeBy: t(15, 45)))
        let planNoEnd = PlanDTO(rows: [napNoEnd, PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))], dayStart: t(7, 5), createdAt: t(7))

        for (label, plan, now, probe) in [
            ("elapsed", planNoEnd, t(14, 58), "stateElapsed"),
            ("overdue", dayPlan(), t(15, 32), "stateTitle.subtitle"),
        ] {
            let home = HomeModel.make(events: [s1, s2], plan: plan, now: now, calendar: cal)
            let ring = DayRingModel.make(events: [s1, s2], plan: plan, now: now, calendar: cal, home: home, feedPaused: false, planIsStale: false)
            let metrics = RingMetrics(side: 362)
            let view = DayRingCenter(home: home, ring: ring, palette: .day, now: now, stale: false, metrics: metrics, calendar: cal, plan: plan)
            let h = try LayoutHarness(view, device: .iPhone17Pro, typeSize: .accessibility5)
            harness = h
            let settled = await h.settle(["stateTitle.text", probe])
            XCTAssertTrue(settled, "\(label) settled at AX5: \(h.frames)")
            let titleRect = h.frame("stateTitle.text")
            let subRect = h.frame(probe)
            await h.close()
            harness = nil
            XCTAssertLessThanOrEqual(subRect.height, titleRect.height * DayRingCenter.maxSubtitleToTitleRatio + 1.0,
                                     "\(label) AX5: subtitle height \(subRect.height) must stay <= 0.9x title height \(titleRect.height)")
        }
    }

    // MARK: - 2. ZoneBarView 2-Line AX Wrapping & Non-Breaking Clock

    func testZoneBarLineLimitsAndRowHeightsScaleForAXSizes() {
        for size in DynamicTypeSize.allCases {
            if size.isAccessibilitySize {
                XCTAssertEqual(ZoneBarView.labelLineLimit(for: size), 2, "\(size) wraps mark labels up to 2 lines")
                XCTAssertEqual(ZoneBarView.minLabelRowHeight(for: size), 78, "\(size) reserves 2-line row height")
            } else {
                XCTAssertEqual(ZoneBarView.labelLineLimit(for: size), 1, "\(size) keeps 1-line mark labels")
                XCTAssertEqual(ZoneBarView.minLabelRowHeight(for: size), 40, "\(size) keeps 40 pt row height")
            }
        }
    }

    func testZoneBarWrapsSleepyCuesWithoutShorteningOrOverlappingAtAX5() async throws {
        let marks: [ZoneBarModel.Mark] = [
            ZoneBarModel.Mark(label: "sleepy cues", time: t(14, 35)),
            ZoneBarModel.Mark(label: "ideal", time: t(14, 55)),
            ZoneBarModel.Mark(label: "down by", time: t(15, 10)),
        ]
        let bar = ZoneBarModel(title: "Next nap window", start: t(14, 35), end: t(15, 10), marks: marks)
        XCTAssertEqual(bar.marks.first?.label, "sleepy cues", "never shorten 'sleepy cues' to 'cues'")

        // Measure on narrow phone (335 pt = iPhone SE inner width) at .large and .accessibility5
        func measure(_ typeSize: DynamicTypeSize) async throws -> (bar: CGRect, m0: CGRect, m1: CGRect, m2: CGRect, label0: CGRect) {
            let view = ZoneBarView(bar: bar, now: t(14, 40), calendar: cal)
                .frame(width: 335)
            let h = try LayoutHarness(view, device: .iPhoneSE, typeSize: typeSize)
            harness = h
            let ids = ["zoneBar", "zoneMark.0", "zoneMark.1", "zoneMark.2", "zoneMark.label.0"]
            let settled = await h.settle(ids)
            XCTAssertTrue(settled, "ZoneBarView settled at \(typeSize): \(h.frames)")
            let out = (h.frame("zoneBar"), h.frame("zoneMark.0"), h.frame("zoneMark.1"), h.frame("zoneMark.2"), h.frame("zoneMark.label.0"))
            await h.close()
            harness = nil
            return out
        }

        let def = try await measure(.large)
        let ax5 = try await measure(.accessibility5)

        // At AX5, "sleepy cues" wraps cleanly onto 2 lines (taller than 1-line default), with zero overlap between adjacent marks
        XCTAssertGreaterThan(ax5.label0.height, def.label0.height * 1.4,
                             "sleepy cues wraps to 2 lines at AX5 (\(ax5.label0) vs default \(def.label0))")
        XCTAssertGreaterThanOrEqual(ax5.bar.height, def.bar.height + 20, "AX5 zone bar expands vertically for 2-line labels")
        XCTAssertLessThanOrEqual(ax5.m0.maxX, ax5.m1.minX + 1.0, "mark 0 and mark 1 do not overlap at AX5")
        XCTAssertLessThanOrEqual(ax5.m1.maxX, ax5.m2.minX + 1.0, "mark 1 and mark 2 do not overlap at AX5")
        XCTAssertLessThanOrEqual(ax5.m0.maxY, ax5.bar.maxY + 1.0, "wrapped mark 0 stays inside zoneBar bounds")

        // Verify ZoneBarView joins AM/PM with a non-breaking space
        let root = #filePath.replacingOccurrences(of: "LullTests/Lul139RingAndZoneBarTests.swift", with: "")
        let source = try String(contentsOfFile: root + "Lull/Home/RingView.swift", encoding: .utf8)
        XCTAssertTrue(source.contains("\"\\u{00A0}\" + $0"), "ZoneBarView joins AM/PM suffix with non-breaking space")
    }
}
