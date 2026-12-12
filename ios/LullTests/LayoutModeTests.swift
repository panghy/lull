import XCTest
import SwiftUI
@testable import Lull

/// iPad: one layout decision, made from the window's size (not the device), so Split View and Stage Manager windows work too.
@MainActor final class LayoutModeTests: XCTestCase {
    func mode(_ w: Double, _ h: Double) -> LayoutMode { LayoutMode.pick(size: CGSize(width: w, height: h)) }

    func testUnder600PointsIsTheIPhoneLayout() {
        XCTAssertEqual(mode(375, 812), .compact)
        XCTAssertEqual(mode(430, 932), .compact)
        XCTAssertEqual(mode(590, 820), .compact, "a narrow Split View / Stage Manager window")
        XCTAssertEqual(mode(320, 568), .compact)
    }

    func testPortraitAndNarrowWindowsGetThePortraitLayout() {
        XCTAssertEqual(mode(600, 800), .portrait)
        XCTAssertEqual(mode(683, 1024), .portrait, "13 inch at half width")
        XCTAssertEqual(mode(834, 1194), .portrait, "11 inch portrait")
        XCTAssertEqual(mode(1024, 1366), .portrait, "13 inch portrait: wide enough but not wider than tall")
        XCTAssertEqual(mode(981, 700), .portrait, "landscape, but under 1000")
        XCTAssertEqual(mode(1000, 1200), .portrait)
    }

    func testWideLandscapeWindowsGetTheWideLayout() {
        XCTAssertEqual(mode(1194, 834), .wide, "11 inch landscape")
        XCTAssertEqual(mode(1376, 1032), .wide, "13 inch landscape")
        XCTAssertEqual(mode(1000, 800), .wide)
        XCTAssertEqual(mode(1032, 834), .wide)
    }

    func testTheNavigationFollowsTheLayout() {
        XCTAssertFalse(LayoutMode.compact.usesRail)
        XCTAssertFalse(LayoutMode.portrait.usesRail)
        XCTAssertTrue(LayoutMode.wide.usesRail)
        XCTAssertEqual(LayoutMode.compact.contentWidth, nil, "the iPhone layout fills the screen")
        XCTAssertEqual(LayoutMode.portrait.contentWidth, 680)
        XCTAssertEqual(LayoutMode.portrait.barWidth, 500)
    }

    // MARK: ring size

    func testOnTheIPhoneTheRingIsTheScreenLess20PointsEachSideAtMost380() {
        XCTAssertEqual(RingMetrics.side(mode: .compact, columnWidth: 390, availableHeight: 700), 350)
        XCTAssertEqual(RingMetrics.side(mode: .compact, columnWidth: 430, availableHeight: 700), 380)
        XCTAssertEqual(RingMetrics.side(mode: .compact, columnWidth: 320, availableHeight: 700), 280)
    }

    func testOnTheIPadTheRingIsAsLargeAsTheColumnAndTheHeightAllowUpTo620() {
        // S = min(column, height x 360 / 340, 620)
        XCTAssertEqual(RingMetrics.side(mode: .portrait, columnWidth: 680, availableHeight: 800), 620)
        XCTAssertEqual(RingMetrics.side(mode: .wide, columnWidth: 700, availableHeight: 760), 620)
        XCTAssertEqual(RingMetrics.side(mode: .wide, columnWidth: 700, availableHeight: 500), 500 * 360 / 340, accuracy: 0.001)
        XCTAssertEqual(RingMetrics.side(mode: .portrait, columnWidth: 560, availableHeight: 900), 560)
    }

    func testTheCentreTextScalesWithTheRingBox() {
        // u = S / 360 already scales everything: the box is S wide and 340/360 of that tall
        let big = RingMetrics(side: 620), small = RingMetrics(side: 350)
        XCTAssertEqual(big.layout.boxSize.width, 620)
        XCTAssertEqual(Double(big.layout.boxSize.height), 620 * 340 / 360, accuracy: 0.5)
        XCTAssertGreaterThan(big.innerWidth, small.innerWidth)
    }

    // MARK: the rail

    func testTheRailHasHomeChatLogAndSettingsWithTheirNames() {
        XCTAssertEqual(NavRail.items.map(\.tab), [.home, .chat, .history, .settings])
        XCTAssertEqual(NavRail.items.map(\.title), ["Home", "Chat", "Log", "Settings"])
    }
}
