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
}
