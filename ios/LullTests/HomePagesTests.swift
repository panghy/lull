import SwiftUI
import XCTest
@testable import Lull

/// Home on the iPhone has three pages: Stats (swiping right), the ring, and (swiping left) the day's feed; the iPad's portrait has the
/// ring and the feed. Wide landscape keeps its right-hand column and has one page.
@MainActor final class HomePagesTests: XCTestCase {
    func testTheFeedIsAPageOnThePhoneAndOnThePadInPortraitOnly() {
        XCTAssertTrue(HomePages.usesPages(.compact))
        XCTAssertFalse(HomePages.usesPages(.rail), "the rail layouts never page")
        XCTAssertFalse(HomePages.usesPages(.wide), "the right column already shows the feed")
    }

    /// The iPhone: Stats, the ring, the feed (Stats is a swipe right from the ring). The iPad's portrait: the ring and the feed (Stats is
    /// a rail item there).
    func testThePagesStatsFirstOnThePhone() {
        XCTAssertEqual(HomePages.pages(.compact), [HomePages.stats, HomePages.ring, HomePages.feed])
        XCTAssertEqual(HomePages.initial, HomePages.ring, "Home opens on the ring")
    }

    func testTheDotsSayWhichPageIsShown() {
        XCTAssertEqual(HomePages.dotLabel(page: HomePages.stats, mode: .compact), "Page 1 of 3, stats")
        XCTAssertEqual(HomePages.dotLabel(page: HomePages.ring, mode: .compact), "Page 2 of 3, the ring")
        XCTAssertEqual(HomePages.dotLabel(page: HomePages.feed, mode: .compact), "Page 3 of 3, today's feed")
        XCTAssertEqual(HomePages.dotLabel(page: nil, mode: .compact), "Page 2 of 3, the ring", "no position yet is the ring")
    }

    func testOnePanPerPagerHoweverManyCardsRegister() {
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        scroll.contentSize = CGSize(width: 600, height: 400)
        let a = PagerSwipe.shared(for: scroll), b = PagerSwipe.shared(for: scroll)
        XCTAssertTrue(a === b, "the same object for the same pager")
        let c1 = CardSwipe.AnchorView(), c2 = CardSwipe.AnchorView()
        a.register(c1); a.register(c2); a.register(c1)
        XCTAssertEqual(a.cardCount, 2)
        let pans = scroll.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer } ?? []
        XCTAssertEqual(pans.count, 2, "the scroll view's own pan and the one shared pan")
        a.unregister(c1)
        XCTAssertEqual(a.cardCount, 1)
    }

    func testTheGapAboveABelowTheFoldZoneBarIsNotTiedToTheOverhead() {
        XCTAssertEqual(HomeFit.belowFoldGap, 26)
    }

    /// Stats left the rail for Home: the pager turns to Stats now if it shows, else when it next appears; and nothing is left waiting.
    func testTheStatsHandoffNeverLingers() {
        var h = StatsHandoff()
        XCTAssertEqual(h.handoff(pagerShown: true), .turnNow, "the pager already shows: at once, nothing kept")
        XCTAssertFalse(h.pending)
        XCTAssertEqual(h.handoff(pagerShown: false), .wait)
        XCTAssertTrue(h.pending)
        XCTAssertTrue(h.pagerAppeared(), "turns on its next appearance")
        XCTAssertFalse(h.pending, "used once")
        XCTAssertFalse(h.pagerAppeared(), "a later appearance stays on the ring")
        _ = h.handoff(pagerShown: false)
        h.railShown()
        XCTAssertFalse(h.pending, "back to the rail before the pager showed: dropped")
        XCTAssertFalse(h.pagerAppeared())
    }

    /// LUL-144: the pager's initial scroll anchor maps Stats, Ring, and Feed directly for 3-page (`.compact`) and 2-page (`.rail`) modes.
    func testInitialAnchorMapsPagesForThreePageAndTwoPageModes() {
        // 3 pages: [.stats, .ring, .feed]
        XCTAssertEqual(HomePages.initialAnchor(page: HomePages.stats, mode: .compact), .leading)
        XCTAssertEqual(HomePages.initialAnchor(page: HomePages.ring, mode: .compact), .center)
        XCTAssertEqual(HomePages.initialAnchor(page: HomePages.feed, mode: .compact), .trailing)
        XCTAssertEqual(HomePages.initialAnchor(page: nil, mode: .compact), .center)
        // 2 pages: [.ring, .feed]
        XCTAssertEqual(HomePages.initialAnchor(page: HomePages.ring, mode: .rail), .leading)
        XCTAssertEqual(HomePages.initialAnchor(page: HomePages.feed, mode: .rail), .trailing)
        XCTAssertEqual(HomePages.initialAnchor(page: HomePages.stats, mode: .rail), .leading)
        XCTAssertEqual(HomePages.initialAnchor(page: nil, mode: .rail), .leading)
    }

    /// LUL-144: expected pager offsets and resnap detection for 3-page (`.compact`) and 2-page (`.rail`) modes, including the exact
    /// folded Duo drift (`466 -> 867 -> 466` snapping `contentOffset.x` to `932` while `homePage == .ring`).
    func testExpectedAndResnapOffsetX() {
        // 3 pages (.compact): Stats (0), Ring (466), Feed (932)
        XCTAssertEqual(HomePages.expectedOffsetX(page: HomePages.stats, mode: .compact, pageWidth: 466), 0)
        XCTAssertEqual(HomePages.expectedOffsetX(page: HomePages.ring, mode: .compact, pageWidth: 466), 466)
        XCTAssertEqual(HomePages.expectedOffsetX(page: HomePages.feed, mode: .compact, pageWidth: 466), 932)
        XCTAssertEqual(HomePages.expectedOffsetX(page: nil, mode: .compact, pageWidth: 466), 466)

        // 2 pages (.rail): Ring (0), Feed (744); Stats is not in 2-page mode
        XCTAssertEqual(HomePages.expectedOffsetX(page: HomePages.ring, mode: .rail, pageWidth: 744), 0)
        XCTAssertEqual(HomePages.expectedOffsetX(page: HomePages.feed, mode: .rail, pageWidth: 744), 744)
        XCTAssertNil(HomePages.expectedOffsetX(page: HomePages.stats, mode: .rail, pageWidth: 744))

        // Invalid pageWidth -> nil
        XCTAssertNil(HomePages.expectedOffsetX(page: HomePages.ring, mode: .compact, pageWidth: 0))
        XCTAssertNil(HomePages.expectedOffsetX(page: HomePages.ring, mode: .compact, pageWidth: -10))
        XCTAssertNil(HomePages.expectedOffsetX(page: HomePages.ring, mode: .compact, pageWidth: .nan))
        XCTAssertNil(HomePages.expectedOffsetX(page: HomePages.ring, mode: .compact, pageWidth: .infinity))

        // Exact folded Duo failure: UIScrollView drifted to Feed (932) while Ring (466) is selected
        XCTAssertEqual(HomePages.resnapOffsetX(page: HomePages.ring, mode: .compact, pageWidth: 466, currentOffsetX: 932), 466)
        XCTAssertEqual(HomePages.resnapOffsetX(page: HomePages.stats, mode: .compact, pageWidth: 466, currentOffsetX: 466), 0)
        XCTAssertEqual(HomePages.resnapOffsetX(page: HomePages.feed, mode: .compact, pageWidth: 466, currentOffsetX: 466), 932)
        XCTAssertEqual(HomePages.resnapOffsetX(page: HomePages.feed, mode: .rail, pageWidth: 744, currentOffsetX: 0), 744)

        // Tolerance within 1 pt -> nil (no resnap)
        XCTAssertNil(HomePages.resnapOffsetX(page: HomePages.ring, mode: .compact, pageWidth: 466, currentOffsetX: 466))
        XCTAssertNil(HomePages.resnapOffsetX(page: HomePages.ring, mode: .compact, pageWidth: 466, currentOffsetX: 467))
        XCTAssertNil(HomePages.resnapOffsetX(page: HomePages.ring, mode: .compact, pageWidth: 466, currentOffsetX: 465))
        XCTAssertEqual(HomePages.resnapOffsetX(page: HomePages.ring, mode: .compact, pageWidth: 466, currentOffsetX: 467.5), 466)

        // Non-positive width or non-finite offset -> nil
        XCTAssertNil(HomePages.resnapOffsetX(page: HomePages.ring, mode: .compact, pageWidth: 0, currentOffsetX: 932))
        XCTAssertNil(HomePages.resnapOffsetX(page: HomePages.ring, mode: .compact, pageWidth: -466, currentOffsetX: 932))
        XCTAssertNil(HomePages.resnapOffsetX(page: HomePages.ring, mode: .compact, pageWidth: 466, currentOffsetX: .nan))
        XCTAssertNil(HomePages.resnapOffsetX(page: HomePages.ring, mode: .compact, pageWidth: 466, currentOffsetX: .infinity))
    }

    // MARK: LUL-148: HomeLaunchReadiness, cold-launch pager resnap, and non-negative RingMetrics / HomeFit

    /// Compact pinned Home stays hidden until all five frame-1 measurements settle: `fit.measured`, `hasPageInsets`, `homeScroll.visible > 0`,
    /// `(!hasZoneBar || zoneBarHeight > 0)`, and `pagerAligned`. Non-pinned layouts are immediately ready.
    func testHomeLaunchReadinessRequiresAllFiveConditionsBeforeReveal() {
        var r = HomeLaunchReadiness()
        XCTAssertFalse(r.pagerAligned)
        XCTAssertFalse(r.hasSettled)
        XCTAssertFalse(r.timedOut)
        XCTAssertTrue(r.needsFallbackTimer)

        // Non-pinned layouts (rail/wide) never block on phone-only measurements
        XCTAssertTrue(r.isReady(pinned: false, fitMeasured: false, hasPageInsets: false, scrollVisible: 0, hasZoneBar: true, zoneBarHeight: 0))

        // Missing pagerAligned
        XCTAssertFalse(r.isReady(pinned: true, fitMeasured: true, hasPageInsets: true, scrollVisible: 420, hasZoneBar: false, zoneBarHeight: 0))

        r.markPagerAligned()
        XCTAssertTrue(r.pagerAligned)

        // Missing each individual condition blocks readiness
        XCTAssertFalse(r.isReady(pinned: true, fitMeasured: false, hasPageInsets: true, scrollVisible: 420, hasZoneBar: false, zoneBarHeight: 0), "requires fit.measured")
        XCTAssertFalse(r.isReady(pinned: true, fitMeasured: true, hasPageInsets: false, scrollVisible: 420, hasZoneBar: false, zoneBarHeight: 0), "requires hasPageInsets")
        XCTAssertFalse(r.isReady(pinned: true, fitMeasured: true, hasPageInsets: true, scrollVisible: 0, hasZoneBar: false, zoneBarHeight: 0), "requires homeScroll.visible > 0")
        XCTAssertFalse(r.isReady(pinned: true, fitMeasured: true, hasPageInsets: true, scrollVisible: 420, hasZoneBar: true, zoneBarHeight: 0), "requires zoneBarHeight > 0 when hasBar")

        // All conditions met without zone bar
        XCTAssertTrue(r.isReady(pinned: true, fitMeasured: true, hasPageInsets: true, scrollVisible: 420, hasZoneBar: false, zoneBarHeight: 0))
        // All conditions met with zone bar measured
        XCTAssertTrue(r.isReady(pinned: true, fitMeasured: true, hasPageInsets: true, scrollVisible: 420, hasZoneBar: true, zoneBarHeight: 68))
    }

    /// Once settled or timed out (300 ms), Home never re-hides; zone-bar animations stay off during launch and whenever Reduce Motion is on.
    func testHomeLaunchReadinessLatchesSettledTimeoutFallbackAndZoneBarAnimation() {
        XCTAssertEqual(HomeLaunchReadiness.fallbackTimeout, .milliseconds(300))

        var r = HomeLaunchReadiness()
        XCTAssertFalse(r.allowsZoneBarAnimation(reduceMotion: false), "no zone-bar animation during launch")
        XCTAssertFalse(r.allowsZoneBarAnimation(reduceMotion: true), "no zone-bar animation with Reduce Motion")

        r.markSettled()
        XCTAssertTrue(r.hasSettled)
        XCTAssertFalse(r.needsFallbackTimer)
        XCTAssertTrue(r.allowsZoneBarAnimation(reduceMotion: false), "normal post-launch animation resumes")
        XCTAssertFalse(r.allowsZoneBarAnimation(reduceMotion: true), "Reduce Motion always suppresses animation")
        XCTAssertTrue(r.isReady(pinned: true, fitMeasured: false, hasPageInsets: false, scrollVisible: 0, hasZoneBar: true, zoneBarHeight: 0),
                      "latched settled state never re-hides Home on live updates")

        var timed = HomeLaunchReadiness()
        timed.markTimedOut()
        XCTAssertTrue(timed.timedOut)
        XCTAssertTrue(timed.hasSettled)
        XCTAssertFalse(timed.needsFallbackTimer)
        XCTAssertTrue(timed.isReady(pinned: true, fitMeasured: false, hasPageInsets: false, scrollVisible: 0, hasZoneBar: true, zoneBarHeight: 0),
                      "300 ms fallback guarantees Home reveals")
    }

    /// LUL-148 cold-launch `old.width == 0` pager resnap catches folded Duo `x: 340 -> 466` on mount while preserving LUL-144 resume guards.
    func testShouldResnapCoversColdLaunchOldWidthZeroAndPreservesLul144() {
        // Cold launch (`pagerAligned == false`): runs even when `oldWidth == 0` so Duo `x: 340 -> 466` snaps immediately before reveal
        XCTAssertTrue(HomePages.shouldResnap(pagerAligned: false, isActive: true, oldWidth: 0, newWidth: 466))
        XCTAssertEqual(HomePages.resnapOffsetX(page: HomePages.ring, mode: .compact, pageWidth: 466, currentOffsetX: 340), 466,
                       "exact folded Duo initial wipe: (3*382 - 466)/2 = 340 snaps to 466")
        XCTAssertNil(HomePages.resnapOffsetX(page: HomePages.ring, mode: .compact, pageWidth: 466, currentOffsetX: 466),
                     "once at 466, resnapOffsetX returns nil so pagerAligned latches true")

        // Non-positive or non-finite container widths never trigger resnap
        XCTAssertFalse(HomePages.shouldResnap(pagerAligned: false, isActive: true, oldWidth: 0, newWidth: 0))
        XCTAssertFalse(HomePages.shouldResnap(pagerAligned: false, isActive: true, oldWidth: 0, newWidth: -10))
        XCTAssertFalse(HomePages.shouldResnap(pagerAligned: false, isActive: true, oldWidth: 0, newWidth: .nan))
        XCTAssertFalse(HomePages.shouldResnap(pagerAligned: false, isActive: true, oldWidth: 0, newWidth: .infinity))

        // Post-launch (`pagerAligned == true`): normal user swipe at steady width does NOT resnap
        XCTAssertFalse(HomePages.shouldResnap(pagerAligned: true, isActive: true, oldWidth: 466, newWidth: 466))
        XCTAssertFalse(HomePages.shouldResnap(pagerAligned: true, isActive: true, oldWidth: 0, newWidth: 466))

        // Post-launch LUL-144: inactive/background or width change still triggers resnap
        XCTAssertTrue(HomePages.shouldResnap(pagerAligned: true, isActive: false, oldWidth: 466, newWidth: 466))
        XCTAssertTrue(HomePages.shouldResnap(pagerAligned: true, isActive: true, oldWidth: 466, newWidth: 867))
        XCTAssertTrue(HomePages.shouldResnap(pagerAligned: true, isActive: true, oldWidth: 867, newWidth: 466))
    }

    /// LUL-148 SHOULD 1: `isPagerGeometryAligned` refuses to latch `pagerAligned` while folded Duo pages are still measured at safe width
    /// (`contentWidth = 3 * 382 = 1146`), and passes only once `.containerRelativeFrame(.horizontal)` widens them to `1398` (`3 * 466`).
    func testIsPagerGeometryAlignedRequiresFullMultiPageContentWidth() {
        // Folded Duo: 3 pages still at safe width 382 (contentWidth = 1146) -> NOT aligned even if offsetX is already 466
        XCTAssertFalse(HomePages.isPagerGeometryAligned(page: HomePages.ring, mode: .compact, pageWidth: 466, contentWidth: 1146, offsetX: 466))
        XCTAssertFalse(HomePages.isPagerGeometryAligned(page: HomePages.ring, mode: .compact, pageWidth: 466, contentWidth: 1146, offsetX: 340))

        // Folded Duo: 3 pages widened to full 466 each (contentWidth = 1398), offsetX still drifted at 340 -> NOT aligned
        XCTAssertFalse(HomePages.isPagerGeometryAligned(page: HomePages.ring, mode: .compact, pageWidth: 466, contentWidth: 1398, offsetX: 340))

        // Folded Duo: full contentWidth (1398, or within 1 pt tolerance) AND offsetX aligned at 466 -> aligned
        XCTAssertTrue(HomePages.isPagerGeometryAligned(page: HomePages.ring, mode: .compact, pageWidth: 466, contentWidth: 1398, offsetX: 466))
        XCTAssertTrue(HomePages.isPagerGeometryAligned(page: HomePages.ring, mode: .compact, pageWidth: 466, contentWidth: 1397, offsetX: 466))

        // Ordinary iPhone (402 pt wide, 3 pages = 1206)
        XCTAssertTrue(HomePages.isPagerGeometryAligned(page: HomePages.ring, mode: .compact, pageWidth: 402, contentWidth: 1206, offsetX: 402))
        XCTAssertFalse(HomePages.isPagerGeometryAligned(page: HomePages.ring, mode: .compact, pageWidth: 402, contentWidth: 0, offsetX: 402))

        // Invalid / non-finite values never latch aligned
        XCTAssertFalse(HomePages.isPagerGeometryAligned(page: HomePages.ring, mode: .compact, pageWidth: 0, contentWidth: 1398, offsetX: 0))
        XCTAssertFalse(HomePages.isPagerGeometryAligned(page: HomePages.ring, mode: .compact, pageWidth: 466, contentWidth: .nan, offsetX: 466))
        XCTAssertFalse(HomePages.isPagerGeometryAligned(page: HomePages.ring, mode: .compact, pageWidth: 466, contentWidth: 1398, offsetX: .nan))
    }

    /// LUL-148: `RingMetrics` and `HomeFit.fit` guard against zero/negative widths so `side` never reports `-40`.
    func testRingMetricsAndHomeFitNeverProduceNegativeSide() {
        XCTAssertEqual(RingMetrics(width: 0).side, 0)
        XCTAssertEqual(RingMetrics(width: -10).side, 0)
        XCTAssertEqual(RingMetrics(width: 20).side, 0, "narrower than 40 pt side margins clamps to 0")
        XCTAssertEqual(RingMetrics.side(mode: .compact, columnWidth: 0, availableHeight: 644), 0)
        XCTAssertEqual(RingMetrics.side(mode: .wide, columnWidth: 0, availableHeight: 644), 0)
        XCTAssertEqual(RingMetrics.side(mode: .wide, columnWidth: 600, availableHeight: 0), 0)

        let zeroFit = HomeFit.fit(widthSide: 0, pageHeight: 644, zoneBarHeight: 0, restHeight: 150)
        XCTAssertEqual(zeroFit.side, 0)
        XCTAssertFalse(zeroFit.measured)

        let negFit = HomeFit.fit(widthSide: -40, pageHeight: 644, zoneBarHeight: 0, restHeight: 150)
        XCTAssertEqual(negFit.side, 0)
        XCTAssertFalse(negFit.measured)
    }
}
