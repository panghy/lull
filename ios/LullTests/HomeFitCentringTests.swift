import XCTest
@testable import Lull

/// Home on the phone: the ring is centred between the top chip and the status card when there is no zone bar, shrinks to fit when there is
/// not room (230 pt at least), and only then scrolls, with a hint that there is more below.
@MainActor final class HomeFitCentringTests: XCTestCase {
    func testTheLeftoverSpaceSplitsEvenlyAboveAndBelowTheRing() {
        // a 17 Pro: 590 pt for the scrolling area, a 360 pt ring box
        XCTAssertEqual(HomeScroll.topGap(visible: 590, content: 360), 115)
        XCTAssertEqual(HomeScroll.minContentHeight(visible: 590, padding: 24), 566)
        XCTAssertEqual(HomeScroll.topGap(visible: 300, content: 360), 0, "it does not fit: no gap, the page scrolls")
    }

    func testWhenTheBarComesBackTheRingMovesUpByHalfItsHeight() {
        let without = HomeScroll.topGap(visible: 590, content: 360)
        let bar = 96.0 + HomeFit.pinnedSpacing
        let with = HomeScroll.topGap(visible: 590 - bar, content: 360)
        XCTAssertEqual(without - with, bar / 2, accuracy: 0.001)
    }

    func testTheRingShrinksToFitDownToTheMinimumThenTheBarScrolls() {
        XCTAssertEqual(HomeFit.minSide, 230)
        // a folded Duo: 466 wide, the page is short; the ring shrinks to fit the ring and the whole bar, no scrolling
        let duo = HomeFit.fit(widthSide: 426, pageHeight: 560, zoneBarHeight: 70, restHeight: 150)
        XCTAssertTrue(duo.zoneBarPinned)
        XCTAssertGreaterThanOrEqual(duo.side, HomeFit.minSide)
        XCTAssertLessThan(duo.side, 426)
        // large text: even a 230 pt ring does not fit with the bar: the ring stays at the minimum and the page scrolls
        let big = HomeFit.fit(widthSide: 350, pageHeight: 560, zoneBarHeight: 96, restHeight: 330)
        XCTAssertEqual(big.side, HomeFit.minSide)
        XCTAssertFalse(big.zoneBarPinned)
        XCTAssertEqual(HomeFit.fit(widthSide: 200, pageHeight: 300, zoneBarHeight: 96, restHeight: 200).side, 200, "never above the width")
    }

    /// TF31: the context pill is inside the dome, so the page keeps no row for it under the ring; the ring gets that 34 pt back.
    func testThePillKeepsNoRowUnderTheRingSoTheRingGetsItsRoomBack() {
        XCTAssertEqual(HomeFit.externalChipHeight, 0)
        // a 17 Pro with a two-line banner: the ring's box and the fixed parts fill the page exactly, no pill row
        let f = HomeFit.fit(widthSide: 362, pageHeight: 650, zoneBarHeight: 96, restHeight: 200)
        XCTAssertEqual(f.side / DayRingLayout.aspectRatio + HomeFit.overhead + 96 + HomeFit.pinnedSpacing + 200, 650, accuracy: 0.001)
        // the Duo's rail column: the ring is the whole room's worth, with nothing kept for a pill
        let visible = 760.0, status = 300.0
        let side = RailColumnFit.side(widthSide: 540, visible: visible, statusHeight: status)
        let room = RailColumnFit.heroMinHeight(visible: visible) - status - 3 * RailColumnFit.spacing - 2 * RailColumnFit.breathing
        XCTAssertEqual(side, room * DayRingLayout.aspectRatio, accuracy: 0.001)
    }

    func testOverflowIsDetectedAndTheChevronHidesAfterTheFirstScroll() {
        let fits = HomeScroll(content: 500, visible: 500, offset: 0)
        XCTAssertFalse(fits.overflows)
        XCTAssertFalse(fits.showsChevron(dismissed: false), "nothing below: no hint")
        let more = HomeScroll(content: 800, visible: 500, offset: 0)
        XCTAssertTrue(more.overflows)
        XCTAssertTrue(more.showsChevron(dismissed: false), "more below, not scrolled: the hint")
        XCTAssertFalse(more.showsChevron(dismissed: true))
        let scrolled = HomeScroll(content: 800, visible: 500, offset: 40)
        XCTAssertTrue(scrolled.dismissesChevron, "the first scroll dismisses it")
        XCTAssertFalse(scrolled.showsChevron(dismissed: false), "and it does not come back while scrolled")
        XCTAssertFalse(HomeScroll(content: 800, visible: 500, offset: 3).dismissesChevron, "a nudge is not a scroll")
        XCTAssertTrue(HomeScroll(content: 800, visible: 500, offset: 100).moreAbove)
        XCTAssertTrue(HomeScroll(content: 800, visible: 500, offset: 100).moreBelow)
        XCTAssertFalse(HomeScroll(content: 800, visible: 500, offset: 300).moreBelow, "at the bottom")
    }

    /// Home reads only a small signal from the scroll, so ordinary scroll frames do not redraw it: the offset moving within a threshold
    /// gives the same signal.
    func testTheScrollSignalChangesOnlyAtItsThresholds() {
        let a = HomeScroll(content: 800, visible: 500.2, offset: 0).signal
        XCTAssertEqual(a, HomeScroll(content: 800, visible: 499.9, offset: 1).signal, "a nudge and a sub-point height change: the same")
        XCTAssertEqual(a.visible, 500)
        XCTAssertTrue(a.showsChevron(dismissed: false))
        let scrolled = HomeScroll(content: 800, visible: 500, offset: 5).signal
        XCTAssertNotEqual(a, scrolled)
        XCTAssertFalse(scrolled.showsChevron(dismissed: false))
        XCTAssertFalse(scrolled.dismisses)
        XCTAssertEqual(HomeScroll(content: 800, visible: 500, offset: 40).signal, HomeScroll(content: 800, visible: 500, offset: 120).signal,
                       "past the last threshold every frame is the same signal")
        XCTAssertTrue(HomeScroll(content: 800, visible: 500, offset: 40).signal.dismisses)
        XCTAssertFalse(HomeScroll(content: 500, visible: 500, offset: 0).signal.showsChevron(dismissed: false))
    }

    // MARK: Beside the rail, one column (the unfolded Duo in portrait, a one-column iPad)

    /// The ring, the zone bar and the status card fill the first screenful: the status card ends it, and the ring is centred above it.
    func testTheRailColumnsFirstScreenfulEndsWithTheStatusCard() {
        XCTAssertEqual(RailColumnFit.heroMinHeight(visible: 860), 860 - RailColumnFit.topPadding - RailColumnFit.bottomMargin)
        XCTAssertEqual(RailColumnFit.heroMinHeight(visible: 10), 0, "never negative")
    }

    /// The ring leaves real room above and below it on the Duo's 669 x 951 (about 860 pt of scroll beside the rail, a 540 pt column).
    func testTheRailColumnsRingLeavesRoomAboveAndBelowIt() {
        let visible = 760.0, status = 300.0
        let side = RailColumnFit.side(widthSide: 540, visible: visible, statusHeight: status)
        XCTAssertLessThan(side, 540, "the width alone would fill the screen")
        let ringBox = side * DayRingLayout.designHeight / DayRingLayout.designWidth
        let leftover = visible - RailColumnFit.topPadding - RailColumnFit.bottomMargin - status - 3 * RailColumnFit.spacing - ringBox - HomeFit.externalChipHeight
        XCTAssertGreaterThanOrEqual(leftover / 2, RailColumnFit.breathing - 0.5, "at least \(RailColumnFit.breathing) pt above and below the ring")
        XCTAssertEqual(RailColumnFit.side(widthSide: 620, visible: 1100, statusHeight: 300), 620, "a tall iPad keeps the full ring")
        XCTAssertEqual(RailColumnFit.side(widthSide: 540, visible: 500, statusHeight: 300), HomeFit.minSide, "a short window: 230 pt, then it scrolls")
        XCTAssertEqual(RailColumnFit.side(widthSide: 200, visible: 500, statusHeight: 300), 200, "never wider than the column")
        XCTAssertEqual(RailColumnFit.side(widthSide: 540, visible: 0, statusHeight: 0), 540, "not measured yet: the width")
        XCTAssertEqual(RailColumnFit.side(widthSide: 540, visible: 860, statusHeight: 0),
                       RailColumnFit.side(widthSide: 540, visible: 860, statusHeight: RailColumnFit.statusEstimate), "an estimate until the status is measured")
    }

    // MARK: Tall portrait (iPad): the hero rides up under the top bar

    /// The unfolded Duo in portrait (669 x 951, ~860 pt beside the rail) keeps its centred first screenful; the iPads in portrait (mini
    /// ~1045 pt, 13 inch ~1285 pt) anchor the dome near the top bar so Coming Up and the start of the day's feed show above the fold.
    func testOnlyShorterRailColumnsCentreTheHero() {
        XCTAssertEqual(RailColumnFit.tallPortraitMinVisible, 960)
        XCTAssertEqual(RailColumnFit.tallTopPadding, 8); XCTAssertEqual(RailColumnFit.tallTimelineGap, 20)
        XCTAssertGreaterThan(RailColumnFit.tallTimelineGap, RailColumnFit.spacing)
        XCTAssertTrue(RailColumnFit.centresHero(visible: 860), "the unfolded Duo in portrait")
        XCTAssertTrue(RailColumnFit.centresHero(visible: 760))
        XCTAssertTrue(RailColumnFit.centresHero(visible: 959))
        XCTAssertFalse(RailColumnFit.centresHero(visible: 0), "not measured yet")
        XCTAssertFalse(RailColumnFit.centresHero(visible: 960))
        XCTAssertFalse(RailColumnFit.centresHero(visible: 1045), "iPad mini in portrait")
        XCTAssertFalse(RailColumnFit.centresHero(visible: 1120), "iPad 11 inch in portrait")
        XCTAssertFalse(RailColumnFit.centresHero(visible: 1285), "iPad 13 inch in portrait")
        XCTAssertEqual(RailColumnFit.side(widthSide: 760, visible: 1285, statusHeight: 300), 760, "the 13 inch keeps its full ring")
    }
}
