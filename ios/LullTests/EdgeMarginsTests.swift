import XCTest
@testable import Lull

/// One set of edge margins for every tab: the first line sits 12 pt below the safe area's top (the status bar, the Dynamic Island), and at
/// least 24 pt from the screen's edge where the safe area is thin (the folded Duo, whose status bar is in its side strip); the side margin is
/// 20 pt on the phone and 28 pt beside the rail.
@MainActor final class EdgeMarginsTests: XCTestCase {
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

    /// LUL-2: beside the rail (the unfolded Duo in portrait, the iPad) one tight top margin, shared by the rail's pill and the headers, never
    /// doubled on top of a tall safe area; the phone's (compact) margin is unchanged.
    func testTheRailAndWideLayoutsHaveOneTightTopMargin() {
        for t in [62.0, 20, 24, 0, 6] { XCTAssertEqual(EdgeMargins.top(safeTop: t, mode: .compact), EdgeMargins.top(safeTop: t), "compact unchanged at \(t)") }
        for mode in [LayoutMode.rail, .wide] {
            XCTAssertEqual(EdgeMargins.top(safeTop: 54, mode: mode), 2, "a tall iPhone status area: 2 pt under it")
            XCTAssertEqual(EdgeMargins.top(safeTop: 44, mode: mode), 2)
            XCTAssertEqual(EdgeMargins.top(safeTop: 43, mode: mode), 8)
            XCTAssertEqual(EdgeMargins.top(safeTop: 24, mode: mode), 8, "an iPad: 32 pt from the top")
            XCTAssertEqual(EdgeMargins.top(safeTop: 20, mode: mode), 8)
            XCTAssertEqual(EdgeMargins.top(safeTop: 0, mode: mode), 16, "no status bar: 16 pt, the pill's left margin")
            XCTAssertEqual(EdgeMargins.top(safeTop: 10, mode: mode), 6)
            XCTAssertEqual(EdgeMargins.top(safeTop: 19, mode: mode), 4)
            for t in [0.0, 10, 24, 54] {
                XCTAssertEqual(EdgeMargins.top(safeTop: t, mode: mode), NavRailMetrics.of(safeLeading: 0, safeTop: t, safeBottom: 0).top, "the pill and the chip on one baseline")
            }
        }
    }
}
