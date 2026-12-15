import XCTest
@testable import Lull

/// One set of edge margins for every tab: the first line sits 12 pt below the safe area's top (the status bar, the Dynamic Island), and at
/// least 24 pt from the screen's edge where the safe area is thin (the folded Duo, whose status bar is in its side strip); the side margin is
/// 20 pt on the phone and 28 pt beside the rail.
final class EdgeMarginsTests: XCTestCase {
    func testTheTopMarginClearsTheStatusBar() {
        XCTAssertEqual(EdgeMargins.top(safeTop: 62), 12, "a 17 Pro: below the Dynamic Island")
        XCTAssertEqual(EdgeMargins.top(safeTop: 20), 12, "an SE: below the status bar")
        XCTAssertEqual(EdgeMargins.top(safeTop: 24), 12, "an iPad")
        XCTAssertEqual(EdgeMargins.top(safeTop: 0), 24, "no status bar on top (the folded Duo): 24 from the edge")
        XCTAssertEqual(EdgeMargins.top(safeTop: 6), 18)
    }

    func testTheSideMarginFollowsTheLayout() {
        XCTAssertEqual(EdgeMargins.side(.compact), 20)
        XCTAssertEqual(EdgeMargins.side(.rail), 28)
        XCTAssertEqual(EdgeMargins.side(.wide), 28)
    }
}
