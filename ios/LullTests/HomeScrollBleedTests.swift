import XCTest
@testable import Lull

/// LUL-44: beside the ring (the wide layout) and beside the rail (one column), Home's scroll runs down to the screen's bottom edge, with the
/// room under the last row inside it, while the ring's column keeps sizing itself to the safe height.
@MainActor final class HomeScrollBleedTests: XCTestCase {
    func testTheWideColumnKeepsAtLeast24PointsAndClearsTheHomeIndicator() {
        for safeBottom in [0.0, 5, 10, 20, 21, 24, 34, 40, 60] {
            let pad = HomeScrollBleed.wideBottomPadding(safeBottom: safeBottom)
            XCTAssertGreaterThanOrEqual(pad, 24, "safeBottom \(safeBottom)")
            XCTAssertGreaterThanOrEqual(pad, safeBottom + 14, "safeBottom \(safeBottom)")
        }
        XCTAssertEqual(HomeScrollBleed.wideBottomPadding(safeBottom: 0), 24, "no home indicator: the resting 24 pt")
        XCTAssertEqual(HomeScrollBleed.wideBottomPadding(safeBottom: 20), 34, "an iPad's home indicator: 14 pt above it")
        XCTAssertEqual(HomeScrollBleed.wideBottomPadding(safeBottom: 21), 35, "the unfolded Duo in landscape")
        XCTAssertEqual(HomeScrollBleed.wideBottomPadding(safeBottom: -5), 24, "a negative inset counts as none")
    }

    func testTheRailColumnKeepsAtLeast24PointsAndClearsTheHomeIndicator() {
        for safeBottom in [0.0, 10, 20, 21, 34] {
            let pad = HomeScrollBleed.railBottomPadding(safeBottom: safeBottom)
            XCTAssertGreaterThanOrEqual(pad, 24)
            XCTAssertGreaterThanOrEqual(pad, safeBottom + 12)
        }
        XCTAssertEqual(HomeScrollBleed.railBottomPadding(safeBottom: 0), 24, "as before LUL-44 with no home indicator")
        XCTAssertEqual(HomeScrollBleed.railBottomPadding(safeBottom: 20), 32)
    }

    func testTheRailColumnStillMeasuresOnlyItsSafeHeight() {
        // the bleeding scroll is 20 pt taller under the home indicator: the hero is sized as before, to the safe 860
        XCTAssertEqual(HomeScrollBleed.safeVisible(height: 880, bottomBleed: 20), 860)
        XCTAssertEqual(HomeScrollBleed.safeVisible(height: 860, bottomBleed: 0), 860, "no bleed: unchanged")
        XCTAssertEqual(HomeScrollBleed.safeVisible(height: 860.4, bottomBleed: 0), 860, "rounded to the point")
        XCTAssertEqual(HomeScrollBleed.safeVisible(height: 10, bottomBleed: 20), 0, "never negative")
        let visible = HomeScrollBleed.safeVisible(height: 880, bottomBleed: 20)
        XCTAssertEqual(RailColumnFit.heroMinHeight(visible: visible), RailColumnFit.heroMinHeight(visible: 860))
        XCTAssertEqual(RailColumnFit.side(widthSide: 540, visible: visible, statusHeight: 300),
                       RailColumnFit.side(widthSide: 540, visible: 860, statusHeight: 300))
    }

    /// The rail column's scroll bleeds by the page's safe bottom (its own inset reads 0 inside `.ignoresSafeArea`): taking that bleed off
    /// gives back the safe visible height, so the hero is sized as before on the iPad in portrait (20) and the unfolded Duo (21 to 34).
    func testTheRailColumnTakesThePagesSafeBottomOffItsBleedingHeight() {
        for (safe, safeBottom) in [(1090.0, 20.0), (860, 21), (860, 34), (580, 0)] {
            let measured = safe + safeBottom   // the scroll's frame once it bleeds under the home indicator
            XCTAssertEqual(HomeScrollBleed.safeVisible(height: measured, bottomBleed: safeBottom), safe, "safeBottom \(safeBottom)")
            XCTAssertEqual(RailColumnFit.heroMinHeight(visible: HomeScrollBleed.safeVisible(height: measured, bottomBleed: safeBottom)),
                           RailColumnFit.heroMinHeight(visible: safe))
        }
        XCTAssertEqual(HomeScrollBleed.safeVisible(height: 880, bottomBleed: 0), 880, "a zeroed inset would inflate it by the bleed")
    }

    func testTheWideRingStillFitsTheSafeHeight() {
        // unchanged by LUL-44: the GeometryReader's (safe) height less the chip row, the margins and the zone bar
        XCTAssertEqual(WideRingFit.baseOverhead, 112)
        XCTAssertEqual(WideRingFit.zoneBarOverhead, 156)
        // the iPad Pro 11" in landscape: 834 tall, 24 top and 20 bottom insets
        XCTAssertEqual(WideRingFit.availableHeight(sizeHeight: 834 - 24 - 20, hasZoneBar: false), 678)
        XCTAssertEqual(WideRingFit.availableHeight(sizeHeight: 834 - 24 - 20, hasZoneBar: true), 634)
        XCTAssertEqual(WideRingFit.availableHeight(sizeHeight: 100, hasZoneBar: true), 0, "never negative")
        // the bleed is the scroll's alone: the ring never takes the home indicator's room
        XCTAssertLessThan(WideRingFit.availableHeight(sizeHeight: 790, hasZoneBar: false),
                          WideRingFit.availableHeight(sizeHeight: 810, hasZoneBar: false))
    }

    func testTheRailColumnFitIsUnchanged() {
        XCTAssertEqual(RailColumnFit.topPadding, 6)
        XCTAssertEqual(RailColumnFit.bottomMargin, 12)
        XCTAssertEqual(RailColumnFit.spacing, 14)
        XCTAssertEqual(RailColumnFit.heroMinHeight(visible: 580), 562)
    }
}
