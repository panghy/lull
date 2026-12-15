import XCTest
@testable import Lull

/// Home on the iPhone and the iPad's portrait has two pages: the ring, and (swiping left) the day's feed. Wide landscape keeps its
/// right-hand column and has one page.
@MainActor final class HomePagesTests: XCTestCase {
    func testTheFeedIsAPageOnThePhoneAndOnThePadInPortraitOnly() {
        XCTAssertTrue(HomePages.usesPages(.compact))
        XCTAssertFalse(HomePages.usesPages(.rail), "the rail layouts never page")
        XCTAssertFalse(HomePages.usesPages(.wide), "the right column already shows the feed")
    }

    func testTwoPagesRingFirst() {
        XCTAssertEqual(HomePages.count, 2)
        XCTAssertEqual(HomePages.ring, 0)
        XCTAssertEqual(HomePages.feed, 1)
    }

    func testTheDotsSayWhichPageIsShown() {
        XCTAssertEqual(HomePages.dotLabel(page: 0), "Page 1 of 2, the ring")
        XCTAssertEqual(HomePages.dotLabel(page: 1), "Page 2 of 2, today's feed")
        XCTAssertEqual(HomePages.dotLabel(page: nil), "Page 1 of 2, the ring", "no position yet is the first page")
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
}
