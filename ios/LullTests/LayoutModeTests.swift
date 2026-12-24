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
        XCTAssertTrue(LayoutMode.hasSecondPane(.rail, contentWidth: 951 - LayoutMode.railWidth), "the Duo in landscape: 853 pt")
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
        XCTAssertEqual(VerticalBar.tabs(for: .compact), [.home, .chat, .history, .settings], "phone compact bar excludes Stats")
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

    // MARK: LUL-2: the rail's pill and + follow the display's rounded corners

    /// 98 pt beside the window's edge (16 + the 76 pt pill + 6), and the unfolded Duo in landscape still has a two-pane Home beside it.
    func testTheRailIs98PointsAndTheDuoLandscapeKeepsTwoPanes() {
        XCTAssertEqual(LayoutMode.railWidth, 98.0)
        XCTAssertEqual(NavRailMetrics.of(safeLeading: 0, safeTop: 0, safeBottom: 0).railWidth, LayoutMode.railWidth)
        XCTAssertEqual(LayoutMode.homeRingColumn(contentWidth: 951 - LayoutMode.railWidth), 429)
        XCTAssertTrue(LayoutMode.homeHasSecondPane(.rail, contentWidth: 951 - LayoutMode.railWidth, isLandscape: true))
        XCTAssertEqual(NavRailMetrics.pillWidth, 76)
        XCTAssertEqual(NavRailMetrics.plusDiameter, 64, "the + glass circle: the 56 pt label and 4 pt of padding (plusButtonGlass)")
        XCTAssertEqual(NavRailMetrics.plusInset, 6, "centred under the pill")
        XCTAssertEqual(NavRailMetrics.targetPillLeading, 16); XCTAssertEqual(NavRailMetrics.trailing, 6); XCTAssertEqual(NavRailMetrics.targetPlusBottom, 22)
    }

    /// The unfolded Duo in portrait (a tall iPhone status area, home indicator 21): the pill 16 pt from the left and 2 pt under the safe
    /// area, the + (its 64 pt glass circle) 22 pt from the left and 23 pt from the bottom.
    func testOnTheDuoInPortraitThePlusIsAsFarFromTheLeftAsFromTheBottom() {
        let m = NavRailMetrics.of(safeLeading: 0, safeTop: 54, safeBottom: 21)
        XCTAssertEqual(m.leading, 16); XCTAssertEqual(m.trailing, 6); XCTAssertEqual(m.bottom, 2); XCTAssertEqual(m.top, 2)
        XCTAssertEqual(m.pillPhysicalLeft, 16)
        XCTAssertEqual(m.pillPhysicalTop, 54 + 2)
        XCTAssertEqual(m.plusPhysicalLeft, 22)
        XCTAssertEqual(m.plusPhysicalBottom, 23)
        XCTAssertEqual(m.railWidth, 98)
        XCTAssertEqual(m.top, EdgeMargins.top(safeTop: 54, mode: .rail), "on one baseline with the chip")
        // the pill, the + and the gaps fit the Duo's height with room to spare
        XCTAssertLessThanOrEqual(338 + NavRailMetrics.plusDiameter + m.top + m.bottom + 14, 951 - 54 - 21)
    }

    /// The iPad (status bar 24, home indicator 20): 22 x 22, the pill 32 pt from the top. A window with no safe area (the simulator's
    /// LULL_WINDOW): 22 x 22, and the pill 16 x 16 from the top-left corner.
    func testThePlusIsEquidistantOnTheIPadAndInASimulatorWindow() {
        let pad = NavRailMetrics.of(safeLeading: 0, safeTop: 24, safeBottom: 20)
        XCTAssertEqual(pad.bottom, 2)
        XCTAssertEqual(pad.plusPhysicalLeft, 22); XCTAssertEqual(pad.plusPhysicalBottom, 22)
        XCTAssertEqual(pad.pillPhysicalTop, 32)
        let sim = NavRailMetrics.of(safeLeading: 0, safeTop: 0, safeBottom: 0)
        XCTAssertEqual(sim.bottom, 22); XCTAssertEqual(sim.top, 16)
        XCTAssertEqual(sim.plusPhysicalLeft, 22); XCTAssertEqual(sim.plusPhysicalBottom, 22)
        XCTAssertEqual(sim.pillPhysicalLeft, 16); XCTAssertEqual(sim.pillPhysicalTop, 16, "16 x 16 from the corner")
        XCTAssertEqual(NavRailMetrics.of(safeInsets: EdgeInsets(top: 24, leading: 0, bottom: 21, trailing: 0)), NavRailMetrics.of(safeLeading: 0, safeTop: 24, safeBottom: 21))
    }

    /// A safe area on the left (a notch in landscape): the rail does not add its 16 pt on top of it, nor clip against it.
    func testALeftSafeAreaIsNotInsetTwice() {
        let m = NavRailMetrics.of(safeLeading: 16, safeTop: 0, safeBottom: 21)
        XCTAssertEqual(m.leading, 6, "at least 6 pt inside the safe area")
        XCTAssertEqual(m.pillPhysicalLeft, 22)
        XCTAssertEqual(m.railWidth, 6 + 76 + 6)
        XCTAssertEqual(m.physicalRight, 16 + m.railWidth)
        let deep = NavRailMetrics.of(safeLeading: 62, safeTop: 0, safeBottom: 0)
        XCTAssertEqual(deep.leading, 6); XCTAssertEqual(deep.pillPhysicalLeft, 68)
        XCTAssertEqual(NavRailMetrics.of(safeLeading: 0, safeTop: 59, safeBottom: 34).bottom, 2, "never closer than 2 pt to the home indicator's area")
    }

    // MARK: LUL-2: the iPhone Duo's vertical bar (iOS 27.1 HIG)

    /// The system gives the folded Duo and the unfolded Duo in landscape a vertical bar; the app uses it whatever its layout.
    func testTheVerticalBarIsUsedWheneverTheSystemGivesAnEdge() {
        XCTAssertTrue(VerticalBar.isAvailable(layout: .compact, edge: 2), "the folded Duo")
        XCTAssertTrue(VerticalBar.isAvailable(layout: .rail, edge: 2), "the unfolded Duo in landscape")
        XCTAssertTrue(VerticalBar.isAvailable(layout: .wide, edge: 1))
        XCTAssertFalse(VerticalBar.isAvailable(layout: .compact, edge: 0))
        XCTAssertFalse(VerticalBar.isAvailable(layout: .rail, edge: 0), "the unfolded Duo in portrait, an iPad: the rail")
    }

    /// Folded: the floating bar's four places (Stats is Home's first page). Unfolded in landscape (no paging): Stats too, one tap away.
    func testTheVerticalBarsTabsFollowTheLayout() {
        XCTAssertEqual(VerticalBar.tabs(for: .compact), [.home, .chat, .history, .settings])
        XCTAssertEqual(VerticalBar.tabs(for: .rail), [.home, .stats, .chat, .history, .settings])
        XCTAssertEqual(VerticalBar.tabs(for: .wide), [.home, .stats, .chat, .history, .settings])
        XCTAssertEqual(VerticalBar.shown(.stats, mode: .compact), .home, "a Stats selection shows Home's pages on the folded Duo")
        XCTAssertEqual(VerticalBar.shown(.stats, mode: .rail), .stats)
        XCTAssertEqual(VerticalBar.shown(.chat, mode: .compact), .chat)
    }

    /// The rail shows only where neither the vertical bar nor the phone's dock takes the navigation; the content then has the rail's room.
    func testTheLeftRailOnlyShowsWithoutAVerticalBarOrADock() {
        XCTAssertTrue(LayoutMode.showsLeftRail(.rail, usesVerticalBar: false, usesDock: false))
        XCTAssertTrue(LayoutMode.showsLeftRail(.wide, usesVerticalBar: false, usesDock: false))
        XCTAssertFalse(LayoutMode.showsLeftRail(.rail, usesVerticalBar: true, usesDock: false), "the unfolded Duo in landscape")
        XCTAssertFalse(LayoutMode.showsLeftRail(.rail, usesVerticalBar: false, usesDock: true))
        XCTAssertFalse(LayoutMode.showsLeftRail(.compact, usesVerticalBar: false, usesDock: false))
        // the unfolded Duo in landscape, its 100 pt bar at the right: 851 pt of content, a two-pane Home
        let content = LayoutMode.contentWidth(windowWidth: 951 - 100, showsLeftRail: false, railWidth: LayoutMode.railWidth)
        XCTAssertEqual(content, 851)
        XCTAssertGreaterThanOrEqual(content, LayoutMode.homeSecondPaneMinContent)
        XCTAssertTrue(LayoutMode.homeHasSecondPane(.rail, contentWidth: content, isLandscape: true))
        XCTAssertEqual(LayoutMode.contentWidth(windowWidth: 669, showsLeftRail: true, railWidth: 98), 571, "the Duo in portrait, beside the rail")
    }

    /// A phone in a rail layout in landscape with no vertical bar (a fallback: the Duo always has one there) docks its navigation at the
    /// bottom right; never on the iPad, in portrait, folded, or with the vertical bar.
    func testTheBottomRightDockIsAPhoneOnlyFallback() {
        XCTAssertTrue(LayoutMode.usesBottomRightPhoneDock(mode: .rail, idiom: .phone, isLandscape: true, usesVerticalBar: false))
        XCTAssertTrue(LayoutMode.usesBottomRightPhoneDock(mode: .wide, idiom: .phone, isLandscape: true, usesVerticalBar: false))
        XCTAssertFalse(LayoutMode.usesBottomRightPhoneDock(mode: .rail, idiom: .pad, isLandscape: true, usesVerticalBar: false), "never on the iPad")
        XCTAssertFalse(LayoutMode.usesBottomRightPhoneDock(mode: .wide, idiom: .pad, isLandscape: true, usesVerticalBar: false))
        XCTAssertFalse(LayoutMode.usesBottomRightPhoneDock(mode: .rail, idiom: .phone, isLandscape: false, usesVerticalBar: false), "portrait: the rail")
        XCTAssertFalse(LayoutMode.usesBottomRightPhoneDock(mode: .compact, idiom: .phone, isLandscape: true, usesVerticalBar: false))
        XCTAssertFalse(LayoutMode.usesBottomRightPhoneDock(mode: .rail, idiom: .phone, isLandscape: true, usesVerticalBar: true))
        // the dock's + sits 22 x 22 from the bottom-right corner
        XCTAssertEqual(PhoneDockMetrics.of(safeTrailing: 0, safeBottom: 21).plusPhysicalRight, 22)
        XCTAssertEqual(PhoneDockMetrics.of(safeTrailing: 0, safeBottom: 21).plusPhysicalBottom, 23)
        XCTAssertEqual(PhoneDockMetrics.of(safeTrailing: 0, safeBottom: 0).plusPhysicalBottom, 22)
    }

    /// PR review: the dock's + must open the Log. Beside the rail the Log is a popover from the +, so the dock hosts that popover too (it is
    /// the only navigation shown), and a debug switch can force the dock where a phone simulator cannot show it (a rail window is 600 pt
    /// or more and phones are portrait only).
    func testTheDockHostsTheLogPopover() {
        var shown = false
        let binding = Binding(get: { shown }, set: { shown = $0 })
        let dock = PhoneDockView(selection: .constant(.home), openLog: { shown = true }, logPopover: binding, logPanel: { AnyView(EmptyView()) })
        dock.openLog()
        XCTAssertTrue(dock.logPopover.wrappedValue, "the + presents the popover the dock hosts")
        XCTAssertTrue(RingPopover.usesPopover(.rail), "beside the rail the Log is a popover")
        XCTAssertTrue(LayoutMode.usesBottomRightPhoneDock(mode: .rail, idiom: .pad, isLandscape: true, usesVerticalBar: false, forced: true), "the debug switch")
        XCTAssertFalse(LayoutMode.usesBottomRightPhoneDock(mode: .compact, idiom: .pad, isLandscape: true, usesVerticalBar: false, forced: true), "never in the phone layout")
        XCTAssertFalse(LayoutMode.usesBottomRightPhoneDock(mode: .rail, idiom: .pad, isLandscape: true, usesVerticalBar: true, forced: true), "never with the vertical bar")
    }

    // MARK: LUL-144: WindowGeometryFreeze & VerticalBar.resolvedEdge

    /// Exact folded Duo app-switch trace: `(382, 644)` -> `.inactive` -> `.background` -> snapshot `(867, 635)` -> `(382, 644)` -> `.inactive` -> `.active`.
    /// The settled active size and layout mode remain locked at `(382, 644)` (`.compact`) throughout the entire background snapshot cycle.
    func testWindowGeometryFreezeIgnoresDuoBackgroundSnapshotResize() {
        var freeze = WindowGeometryFreeze()
        let folded = CGSize(width: 382, height: 644)
        let unfolded = CGSize(width: 867, height: 635)
        let foldedInsets = EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: 84)
        let unfoldedInsets = EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: 100)

        freeze.receiveSize(folded)
        freeze.receiveSafeInsets(foldedInsets)
        XCTAssertEqual(freeze.activeSize, folded)
        XCTAssertEqual(freeze.activeSafeInsets, foldedInsets)
        XCTAssertEqual(LayoutMode.pick(size: freeze.activeSize), .compact)

        freeze.scenePhaseChanged(.inactive)
        XCTAssertFalse(freeze.inBackground)
        freeze.scenePhaseChanged(.background)
        XCTAssertTrue(freeze.inBackground)

        // iOS takes an unfolded/landscape snapshot while backgrounded
        freeze.receiveSize(unfolded)
        freeze.receiveSafeInsets(unfoldedInsets)
        XCTAssertEqual(freeze.latestSize, unfolded)
        XCTAssertEqual(freeze.activeSize, folded, "activeSize stays frozen in background")
        XCTAssertEqual(freeze.activeSafeInsets, foldedInsets, "activeSafeInsets stays frozen in background")
        XCTAssertEqual(LayoutMode.pick(size: freeze.activeSize), .compact, "layoutMode never flips during snapshot")

        // iOS restores folded geometry before foregrounding
        freeze.receiveSize(folded)
        freeze.receiveSafeInsets(foldedInsets)
        XCTAssertEqual(freeze.activeSize, folded)

        // Trailing .inactive stays frozen until .active
        freeze.scenePhaseChanged(.inactive)
        XCTAssertTrue(freeze.inBackground, ".inactive does not clear inBackground")
        freeze.receiveSize(unfolded)
        XCTAssertEqual(freeze.activeSize, folded, "spurious resize during trailing .inactive stays frozen")
        freeze.receiveSize(folded)

        freeze.scenePhaseChanged(.active)
        XCTAssertFalse(freeze.inBackground)
        XCTAssertEqual(freeze.activeSize, folded)
        XCTAssertEqual(freeze.activeSafeInsets, foldedInsets)
        XCTAssertEqual(LayoutMode.pick(size: freeze.activeSize), .compact)
    }

    /// P&D guard (a): fold -> background -> unfold -> return (`.active`) syncs to the unfolded/wide layout immediately on `.active`.
    func testWindowGeometryFreezeSyncsFoldToUnfoldOnActive() {
        let folded = CGSize(width: 382, height: 644)
        let foldedInsets = EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: 84)

        // Folded (.compact) -> unfolded Duo (.rail)
        var railFreeze = WindowGeometryFreeze()
        let duoUnfolded = CGSize(width: 867, height: 635)
        let duoUnfoldedInsets = EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: 100)
        railFreeze.receiveSize(folded)
        railFreeze.receiveSafeInsets(foldedInsets)
        railFreeze.scenePhaseChanged(.background)
        railFreeze.receiveSize(duoUnfolded)
        railFreeze.receiveSafeInsets(duoUnfoldedInsets)
        railFreeze.scenePhaseChanged(.inactive)
        XCTAssertEqual(railFreeze.activeSize, folded, "still frozen during trailing .inactive")
        XCTAssertEqual(LayoutMode.pick(size: railFreeze.activeSize), .compact)
        railFreeze.scenePhaseChanged(.active)
        XCTAssertEqual(railFreeze.activeSize, duoUnfolded, "syncs cleanly on .active")
        XCTAssertEqual(railFreeze.activeSafeInsets, duoUnfoldedInsets)
        XCTAssertEqual(LayoutMode.pick(size: railFreeze.activeSize), .rail)

        // Folded (.compact) -> wide landscape (.wide)
        var wideFreeze = WindowGeometryFreeze()
        let wide = CGSize(width: 1194, height: 834)
        let wideInsets = EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0)
        wideFreeze.receiveSize(folded)
        wideFreeze.receiveSafeInsets(foldedInsets)
        wideFreeze.scenePhaseChanged(.background)
        wideFreeze.receiveSize(wide)
        wideFreeze.receiveSafeInsets(wideInsets)
        wideFreeze.scenePhaseChanged(.inactive)
        XCTAssertEqual(LayoutMode.pick(size: wideFreeze.activeSize), .compact, "still compact until .active")
        wideFreeze.scenePhaseChanged(.active)
        XCTAssertEqual(wideFreeze.activeSize, wide)
        XCTAssertEqual(wideFreeze.activeSafeInsets, wideInsets)
        XCTAssertEqual(LayoutMode.pick(size: wideFreeze.activeSize), .wide)
    }

    /// P&D guard (b): unfold -> background -> fold -> return (`.active`) syncs back to `.compact` immediately on `.active`.
    func testWindowGeometryFreezeSyncsUnfoldToFoldOnActive() {
        let folded = CGSize(width: 382, height: 644)
        let foldedInsets = EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: 84)

        // Unfolded Duo (.rail) -> folded (.compact)
        var fromRail = WindowGeometryFreeze()
        let duoUnfolded = CGSize(width: 867, height: 635)
        let duoUnfoldedInsets = EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: 100)
        fromRail.receiveSize(duoUnfolded)
        fromRail.receiveSafeInsets(duoUnfoldedInsets)
        XCTAssertEqual(LayoutMode.pick(size: fromRail.activeSize), .rail)
        fromRail.scenePhaseChanged(.background)
        fromRail.receiveSize(folded)
        fromRail.receiveSafeInsets(foldedInsets)
        fromRail.scenePhaseChanged(.inactive)
        XCTAssertEqual(fromRail.activeSize, duoUnfolded, "stays unfolded until .active")
        XCTAssertEqual(LayoutMode.pick(size: fromRail.activeSize), .rail)
        fromRail.scenePhaseChanged(.active)
        XCTAssertEqual(fromRail.activeSize, folded)
        XCTAssertEqual(fromRail.activeSafeInsets, foldedInsets)
        XCTAssertEqual(LayoutMode.pick(size: fromRail.activeSize), .compact)

        // Wide (.wide) -> folded (.compact)
        var fromWide = WindowGeometryFreeze()
        let wide = CGSize(width: 1194, height: 834)
        fromWide.receiveSize(wide)
        XCTAssertEqual(LayoutMode.pick(size: fromWide.activeSize), .wide)
        fromWide.scenePhaseChanged(.background)
        fromWide.receiveSize(folded)
        fromWide.scenePhaseChanged(.inactive)
        XCTAssertEqual(LayoutMode.pick(size: fromWide.activeSize), .wide)
        fromWide.scenePhaseChanged(.active)
        XCTAssertEqual(fromWide.activeSize, folded)
        XCTAssertEqual(LayoutMode.pick(size: fromWide.activeSize), .compact)
    }

    /// Live `.active -> .inactive -> .active` Split View drag (never entering `.background`) updates geometry immediately.
    func testWindowGeometryFreezeUpdatesLiveDuringSplitViewDrag() {
        var freeze = WindowGeometryFreeze()
        let wide = CGSize(width: 1194, height: 834)
        let mid = CGSize(width: 720, height: 834)
        let narrow = CGSize(width: 480, height: 834)
        let narrowInsets = EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0)

        freeze.receiveSize(wide)
        freeze.scenePhaseChanged(.inactive)
        freeze.receiveSize(mid)
        XCTAssertEqual(freeze.activeSize, mid)
        XCTAssertEqual(LayoutMode.pick(size: freeze.activeSize), .rail)

        freeze.receiveSize(narrow)
        freeze.receiveSafeInsets(narrowInsets)
        XCTAssertEqual(freeze.activeSize, narrow)
        XCTAssertEqual(freeze.activeSafeInsets, narrowInsets)
        XCTAssertEqual(LayoutMode.pick(size: freeze.activeSize), .compact)

        freeze.scenePhaseChanged(.active)
        XCTAssertEqual(freeze.activeSize, narrow)
    }

    /// Zero and negative sizes are ignored after launch; the initial non-zero size always applies even if already backgrounded.
    func testWindowGeometryFreezeIgnoresNonPositiveSizesAndAppliesInitialSize() {
        var freeze = WindowGeometryFreeze()
        let folded = CGSize(width: 382, height: 644)
        freeze.scenePhaseChanged(.background)
        freeze.receiveSize(folded)
        XCTAssertEqual(freeze.activeSize, folded, "initial non-zero size applies even if backgrounded")

        freeze.scenePhaseChanged(.active)
        freeze.receiveSize(.zero)
        freeze.receiveSize(CGSize(width: -10, height: 644))
        freeze.receiveSize(CGSize(width: 382, height: 0))
        freeze.receiveSize(CGSize(width: 0, height: -5))
        XCTAssertEqual(freeze.activeSize, folded)
        XCTAssertEqual(freeze.latestSize, folded)
    }

    /// `VerticalBar.resolvedEdge`: keeps the last non-zero edge while detached or not foreground-active; accepts `0` when attached and active;
    /// always accepts non-zero edges.
    func testVerticalBarResolvedEdgeKeepsLastEdgeWhenDetachedOrInactive() {
        // Transient 0 while detached or not foreground-active: keep current edge
        XCTAssertEqual(VerticalBar.resolvedEdge(current: 2, reported: 0, hasWindow: false, isActive: true), 2)
        XCTAssertEqual(VerticalBar.resolvedEdge(current: 2, reported: 0, hasWindow: true, isActive: false), 2)
        XCTAssertEqual(VerticalBar.resolvedEdge(current: 1, reported: 0, hasWindow: false, isActive: false), 1)
        // Genuinely lost vertical bar while attached and foreground-active (e.g. unfolded to portrait)
        XCTAssertEqual(VerticalBar.resolvedEdge(current: 2, reported: 0, hasWindow: true, isActive: true), 0)
        // Already 0: stays 0
        XCTAssertEqual(VerticalBar.resolvedEdge(current: 0, reported: 0, hasWindow: false, isActive: false), 0)
        XCTAssertEqual(VerticalBar.resolvedEdge(current: 0, reported: 0, hasWindow: true, isActive: true), 0)
        // Non-zero reported edge is always accepted
        XCTAssertEqual(VerticalBar.resolvedEdge(current: 0, reported: 2, hasWindow: false, isActive: false), 2)
        XCTAssertEqual(VerticalBar.resolvedEdge(current: 2, reported: 1, hasWindow: true, isActive: false), 1)
        XCTAssertEqual(VerticalBar.resolvedEdge(current: 0, reported: 2, hasWindow: true, isActive: true), 2)
    }

    // MARK: LUL-148: RootLaunchGate & VerticalBar.initialEdge

    /// `RootLaunchGate` stays closed until both a positive window size and a resolved vertical-bar edge arrive.
    /// A detached `reported == 0` callback never prematurely opens the gate; a non-zero edge or window-attached report resolves immediately.
    func testRootLaunchGateDefersUntilWindowAndEdgeResolve() {
        var duo = RootLaunchGate(initialEdge: 0, hasDebugEdge: false, platformSupportsVerticalBar: true, isLayoutHarness: false)
        XCTAssertFalse(duo.hasWindowSize)
        XCTAssertFalse(duo.edgeResolved)
        XCTAssertFalse(duo.isReady)
        XCTAssertTrue(duo.needsFallbackTimer)

        // Zero / negative sizes do not satisfy window geometry
        duo.receiveWindowSize(.zero)
        duo.receiveWindowSize(CGSize(width: -10, height: 644))
        duo.receiveWindowSize(CGSize(width: 382, height: 0))
        XCTAssertFalse(duo.hasWindowSize)
        XCTAssertFalse(duo.isReady)

        // Valid folded Duo size arrives before edge resolves: stays gated on Backdrop()
        duo.receiveWindowSize(CGSize(width: 382, height: 644))
        XCTAssertTrue(duo.hasWindowSize)
        XCTAssertFalse(duo.isReady)

        // Detached zero report from pre-window updateUIView must not open the gate
        duo.receiveEdgeReport(reported: 0, hasWindow: false)
        XCTAssertFalse(duo.edgeResolved)
        XCTAssertFalse(duo.isReady)

        // Non-zero edge (e.g. Duo trailing bar = 2) opens immediately even before isActive
        duo.receiveEdgeReport(reported: 2, hasWindow: false)
        XCTAssertTrue(duo.edgeResolved)
        XCTAssertTrue(duo.isReady)
        XCTAssertFalse(duo.needsFallbackTimer)

        // Ordinary iPhone on iOS 27.1+: first window-attached report with edge 0 opens immediately (no 300 ms wait)
        var phone = RootLaunchGate(initialEdge: 0, hasDebugEdge: false, platformSupportsVerticalBar: true)
        phone.receiveWindowSize(CGSize(width: 402, height: 874))
        XCTAssertFalse(phone.isReady)
        phone.receiveEdgeReport(reported: 0, hasWindow: true)
        XCTAssertTrue(phone.edgeResolved)
        XCTAssertTrue(phone.isReady)
        XCTAssertFalse(phone.needsFallbackTimer)
    }

    /// Synchronous `initialEdge != 0`, `debugEdge`, older OS (`< iOS 27.1`), and the layout harness resolve the edge immediately at init.
    func testRootLaunchGateResolvesImmediatelyForInitialEdgeDebugOlderOSAndHarness() {
        var fromInitial = RootLaunchGate(initialEdge: 2, hasDebugEdge: false, platformSupportsVerticalBar: true)
        XCTAssertTrue(fromInitial.edgeResolved)
        XCTAssertFalse(fromInitial.needsFallbackTimer)
        XCTAssertFalse(fromInitial.isReady, "still waits for non-zero window size")
        fromInitial.receiveWindowSize(CGSize(width: 382, height: 644))
        XCTAssertTrue(fromInitial.isReady)

        let fromDebug = RootLaunchGate(initialEdge: 0, hasDebugEdge: true, platformSupportsVerticalBar: true, hasWindowSize: true)
        XCTAssertTrue(fromDebug.edgeResolved)
        XCTAssertTrue(fromDebug.isReady)
        XCTAssertFalse(fromDebug.needsFallbackTimer)

        let olderOS = RootLaunchGate(initialEdge: 0, hasDebugEdge: false, platformSupportsVerticalBar: false, hasWindowSize: true)
        XCTAssertTrue(olderOS.edgeResolved)
        XCTAssertTrue(olderOS.isReady)
        XCTAssertFalse(olderOS.needsFallbackTimer)

        let harness = RootLaunchGate(initialEdge: 0, hasDebugEdge: false, platformSupportsVerticalBar: true, isLayoutHarness: true, hasWindowSize: true)
        XCTAssertTrue(harness.edgeResolved)
        XCTAssertTrue(harness.isReady)
        XCTAssertFalse(harness.needsFallbackTimer)

        var manual = RootLaunchGate(initialEdge: 0, hasDebugEdge: false, platformSupportsVerticalBar: true, hasWindowSize: true)
        XCTAssertFalse(manual.isReady)
        manual.markEdgeResolved()
        XCTAssertTrue(manual.isReady)
    }

    /// Bounded 300 ms fallback deadline unblocks launch once window size is known, without revealing at `.zero`.
    func testRootLaunchGate300msTimeoutFallbackUnblocksLaunch() {
        XCTAssertEqual(RootLaunchGate.fallbackTimeout, .milliseconds(300))

        var gate = RootLaunchGate(initialEdge: 0, hasDebugEdge: false, platformSupportsVerticalBar: true)
        XCTAssertTrue(gate.needsFallbackTimer)
        XCTAssertFalse(gate.timedOut)

        gate.markTimedOut()
        XCTAssertTrue(gate.timedOut)
        XCTAssertFalse(gate.needsFallbackTimer)
        XCTAssertFalse(gate.isReady, "never reveals before windowSize is non-zero")

        gate.receiveWindowSize(CGSize(width: 382, height: 644))
        XCTAssertTrue(gate.isReady, "timeout fallback opens once window size is known")
    }

    /// `VerticalBar.initialEdge()` runs synchronously on `@MainActor` and returns a valid non-negative edge value.
    func testVerticalBarInitialEdgeReadsSynchronouslyOnMainActor() {
        let edge = VerticalBar.initialEdge()
        XCTAssertGreaterThanOrEqual(edge, 0)
        XCTAssertLessThanOrEqual(edge, 2)
        if #available(iOS 27.1, *) {
            XCTAssertTrue(VerticalBar.platformSupportsVerticalBar)
        } else {
            XCTAssertFalse(VerticalBar.platformSupportsVerticalBar)
            XCTAssertEqual(edge, 0)
        }
    }
}
