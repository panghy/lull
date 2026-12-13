import XCTest
@testable import Lull

/// Home on the iPhone and the iPad's portrait has two pages: the ring, and (swiping left) the day's feed. Wide landscape keeps its
/// right-hand column and has one page.
@MainActor final class HomePagesTests: XCTestCase {
    func testTheFeedIsAPageOnThePhoneAndOnThePadInPortraitOnly() {
        XCTAssertTrue(HomePages.usesPages(.compact))
        XCTAssertTrue(HomePages.usesPages(.portrait))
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
}
