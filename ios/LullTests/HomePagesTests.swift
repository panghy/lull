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
}
