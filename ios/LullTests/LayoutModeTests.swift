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

    /// The one width rule covers the iPad too: its portrait windows use the rail, with no Home paging and no per-screen caps.
    func testTheIPadInPortraitGetsTheRailLayout() {
        XCTAssertEqual(mode(744, 1133), .rail, "iPad mini portrait")
        XCTAssertEqual(mode(834, 1194), .rail, "11 inch portrait")
        XCTAssertEqual(mode(1024, 1366), .rail, "13 inch portrait: wide enough but not wider than tall")
        XCTAssertEqual(mode(1000, 1200), .rail)
        XCTAssertEqual(mode(797, 1194), .rail, "11 inch at two thirds")
        XCTAssertEqual(mode(1133, 744), .wide, "iPad mini landscape")
    }

    /// The unfolded iPhone Duo's inner display (regular width, regular height) and windows like it: the side rail, no paging.
    func testTheUnfoldedDuoAndWindowsLikeItGetTheRailLayout() {
        XCTAssertEqual(mode(669, 951), .rail, "Duo unfolded, portrait")
        XCTAssertEqual(mode(951, 669), .rail, "Duo unfolded, landscape")
        XCTAssertEqual(mode(683, 1024), .rail, "13 inch at half width: a window like the Duo's (was the portrait layout)")
        XCTAssertEqual(mode(600, 800), .rail)
        XCTAssertEqual(mode(743, 1000), .rail)
        XCTAssertEqual(mode(981, 700), .rail, "landscape, but under 1000")
        XCTAssertEqual(mode(999, 700), .rail)
    }

    func testTheFoldedDuoIsTheIPhoneLayout() {
        XCTAssertEqual(mode(466, 1020), .compact, "Duo folded, the outer display")
    }

    func testWideLandscapeWindowsGetTheWideLayout() {
        XCTAssertEqual(mode(1194, 834), .wide, "11 inch landscape")
        XCTAssertEqual(mode(1376, 1032), .wide, "13 inch landscape")
        XCTAssertEqual(mode(1000, 800), .wide)
        XCTAssertEqual(mode(1032, 834), .wide)
    }

    func testTheNavigationFollowsTheLayout() {
        XCTAssertFalse(LayoutMode.compact.usesRail)
        XCTAssertTrue(LayoutMode.wide.usesRail)
        XCTAssertTrue(LayoutMode.rail.usesRail)
    }

    /// Home has its own threshold: two panes only when the ring's column is a real ring (at least 420 pt), else one scrolling column.
    func testHomeShowsTwoPanesOnlyWhenTheRingColumnIsAtLeast420() {
        XCTAssertEqual(LayoutMode.homeRingColumn(contentWidth: 742), 742 - 340 - LayoutMode.homePanePadding, "11 inch portrait")
        XCTAssertFalse(LayoutMode.homeHasSecondPane(.rail, contentWidth: 742), "11 inch portrait: one column, a full width ring")
        XCTAssertTrue(LayoutMode.homeHasSecondPane(.rail, contentWidth: 859), "the Duo in landscape (859): the ring column is 435")
        XCTAssertEqual(LayoutMode.homeSecondPaneMinContent, 844)
        XCTAssertFalse(LayoutMode.homeHasSecondPane(.rail, contentWidth: LayoutMode.homeSecondPaneMinContent - 1))
        XCTAssertTrue(LayoutMode.homeHasSecondPane(.rail, contentWidth: LayoutMode.homeSecondPaneMinContent))
        XCTAssertGreaterThanOrEqual(LayoutMode.homeRingColumn(contentWidth: LayoutMode.homeSecondPaneMinContent), 420)
        XCTAssertTrue(LayoutMode.homeHasSecondPane(.rail, contentWidth: 1032 - 92), "an iPad in landscape at 1032 wide, still a rail window")
        XCTAssertTrue(LayoutMode.homeHasSecondPane(.wide, contentWidth: 1100))
        XCTAssertFalse(LayoutMode.homeHasSecondPane(.compact, contentWidth: 2000))
        // History and Settings keep 720
        XCTAssertTrue(LayoutMode.hasSecondPane(.rail, contentWidth: 720)); XCTAssertFalse(LayoutMode.hasSecondPane(.rail, contentWidth: 719))
    }

    func testChatLinesStayReadableOnALargeIPad() {
        XCTAssertEqual(ChatLayout.textMeasure, 640)
        XCTAssertEqual(ChatLayout.columnWidth, 640 + 32, "the measure and the 16 pt margins")
    }

    func testTheRailLayoutFillsItsContentAreaWithNoPerScreenCaps() {
        let r = LayoutMode.rail
        XCTAssertEqual(PadChat.layout(r), .plain, "Chat fills it too (no 760 column)")
        XCTAssertFalse(HomePages.usesPages(r), "no Home paging beside a rail")
        XCTAssertTrue(HomePages.usesPages(.compact), "paging stays on the compact phone layout only")
        XCTAssertFalse(HomePages.usesPages(.wide))
    }

    func testASecondPaneNeedsAContentAreaOf720PointsOrMore() {
        XCTAssertFalse(LayoutMode.hasSecondPane(.rail, contentWidth: 719))
        XCTAssertTrue(LayoutMode.hasSecondPane(.rail, contentWidth: 720))
        XCTAssertTrue(LayoutMode.hasSecondPane(.rail, contentWidth: 951 - LayoutMode.railWidth), "the Duo in landscape: 859 pt")
        XCTAssertFalse(LayoutMode.hasSecondPane(.rail, contentWidth: 669 - LayoutMode.railWidth), "the Duo in portrait: one column")
        XCTAssertTrue(LayoutMode.hasSecondPane(.wide, contentWidth: 1000), "wide always has it")
        XCTAssertFalse(LayoutMode.hasSecondPane(.compact, contentWidth: 400))
        XCTAssertEqual(LayoutMode.secondaryPaneWidth, 340)
    }

    func testSettingsAndTheLogSplitWhereTheSecondPaneFits() {
        XCTAssertTrue(SettingsPart.usesSplit(.rail, contentWidth: 859)); XCTAssertFalse(SettingsPart.usesSplit(.rail, contentWidth: 559))
        XCTAssertTrue(SettingsPart.usesSplit(.wide, contentWidth: 1000));
        XCTAssertTrue(LogDetail.usesSplit(.rail, contentWidth: 859)); XCTAssertFalse(LogDetail.usesSplit(.rail, contentWidth: 559))
        XCTAssertTrue(LogDetail.usesSplit(.wide, contentWidth: 1000)); XCTAssertFalse(LogDetail.usesSplit(.compact, contentWidth: 400))
    }

    func testTheRingBesideTheRailIsSizedLikeTheIPads() {
        XCTAssertEqual(RingMetrics.side(mode: .rail, columnWidth: 520, availableHeight: 900), 520)
        XCTAssertEqual(RingMetrics.side(mode: .rail, columnWidth: 700, availableHeight: 400), 400 * DayRingLayout.aspectRatio, accuracy: 0.001)
    }

    func testTheIPad13PortraitHomeIsOneColumnAndLandscapeLayoutsKeepTwo() {
        XCTAssertFalse(LayoutMode.homeHasSecondPane(.rail, contentWidth: 940, isLandscape: false), "iPad 13 inch portrait: one column")
        XCTAssertTrue(LayoutMode.homeHasSecondPane(.rail, contentWidth: 859, isLandscape: true), "the Duo in landscape: two panes")
        XCTAssertTrue(LayoutMode.homeHasSecondPane(.rail, contentWidth: 1100, isLandscape: true))
        XCTAssertFalse(LayoutMode.homeHasSecondPane(.rail, contentWidth: 700, isLandscape: true), "too narrow either way")
        XCTAssertTrue(LayoutMode.homeHasSecondPane(.wide, contentWidth: 940, isLandscape: false))
        XCTAssertFalse(LayoutMode.homeHasSecondPane(.compact, contentWidth: 940, isLandscape: true))
    }

    // MARK: ring size

    func testOnTheIPhoneTheRingIsTheScreenLess20PointsEachSideAtMost380() {
        XCTAssertEqual(RingMetrics.side(mode: .compact, columnWidth: 390, availableHeight: 700), 350)
        XCTAssertEqual(RingMetrics.side(mode: .compact, columnWidth: 430, availableHeight: 700), 380)
        XCTAssertEqual(RingMetrics.side(mode: .compact, columnWidth: 320, availableHeight: 700), 280)
    }

    func testOnTheIPadTheRingIsAsLargeAsTheColumnAndTheHeightAllowUpTo620() {
        // S = min(column, height x 360 / 274, 760)
        XCTAssertEqual(RingMetrics.side(mode: .rail, columnWidth: 900, availableHeight: 1000), 760)
        XCTAssertEqual(RingMetrics.side(mode: .wide, columnWidth: 700, availableHeight: 760), 700)
        XCTAssertEqual(RingMetrics.padMaxSide, 760)
        XCTAssertEqual(RingMetrics.side(mode: .wide, columnWidth: 860, availableHeight: 822), 760, "iPad 13 inch landscape: the larger dome")
        XCTAssertEqual(RingMetrics.side(mode: .wide, columnWidth: 700, availableHeight: 400), 400 * DayRingLayout.aspectRatio, accuracy: 0.001)
        XCTAssertEqual(RingMetrics.side(mode: .rail, columnWidth: 560, availableHeight: 900), 560)
    }

    func testTheCentreTextScalesWithTheRingBox() {
        // u = S / 360 already scales everything: the box is S wide and 274/360 of that tall
        let big = RingMetrics(side: 620), small = RingMetrics(side: 350)
        XCTAssertEqual(big.layout.boxSize.width, 620)
        XCTAssertEqual(Double(big.layout.boxSize.height), 620 * DayRingLayout.designHeight / DayRingLayout.designWidth, accuracy: 0.5)
        XCTAssertGreaterThan(big.innerWidth, small.innerWidth)
    }

    // MARK: the rail

    func testTheRailHasHomeStatsChatLogAndSettingsWithTheirNames() {
        XCTAssertEqual(NavRail.items.map(\.tab), [.home, .stats, .chat, .history, .settings])
        XCTAssertEqual(NavRail.items.map(\.title), ["Home", "Stats", "Chat", "Log", "Settings"])
        XCTAssertEqual(TabBarView.icons(.stats).on, "chart.bar.fill")
    }

    /// Stats is a rail destination: when the window narrows to the phone's layout (no rail, Stats is Home's first page), Home shows.
    func testStatsFallsBackToHomeWithoutTheRail() {
        var tabs = TabState()
        tabs.select(.stats)
        tabs.fit(.rail); XCTAssertEqual(tabs.current, .stats)
        tabs.fit(.wide); XCTAssertEqual(tabs.current, .stats)
        let handoff = tabs.statsHandoff
        tabs.fit(.compact); XCTAssertEqual(tabs.current, .home)
        XCTAssertEqual(tabs.statsHandoff, handoff + 1, "Home is asked to show its Stats page, not the ring")
        tabs.select(.chat); tabs.fit(.compact); XCTAssertEqual(tabs.current, .chat, "other tabs stay")
        XCTAssertEqual(tabs.statsHandoff, handoff + 1, "only leaving Stats asks for it")
    }
}
