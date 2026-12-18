import XCTest
import SwiftUI
@testable import Lull

/// LUL-42: the unfolded Duo in portrait reports a ~60 pt top safe area for its top-right status cluster only. The rail and the headers
/// reclaim it (16 pt from the edge) and trailing controls keep clear of the cluster.
@MainActor final class TopLeftCornerFlowTests: XCTestCase {
    private func flow(_ mode: LayoutMode, _ idiom: UIUserInterfaceIdiom, portrait: Bool = true, bar: Bool = false, top: CGFloat = 59) -> Bool {
        LayoutMode.usesTopLeftCornerFlow(mode: mode, idiom: idiom, isPortrait: portrait, usesVerticalBar: bar, safeTop: top)
    }

    func testOnlyTheUnfoldedDuoInPortraitUsesTheCornerFlow() {
        XCTAssertTrue(flow(.rail, .phone))
        XCTAssertFalse(flow(.compact, .phone), "an ordinary iPhone")
        XCTAssertFalse(flow(.compact, .phone, top: 62), "a 17 Pro")
        XCTAssertFalse(flow(.rail, .phone, portrait: false), "the Duo in landscape")
        XCTAssertFalse(flow(.rail, .phone, bar: true), "the vertical bar")
        XCTAssertFalse(flow(.rail, .phone, portrait: false, bar: true), "the Duo in landscape with the vertical bar")
        XCTAssertFalse(flow(.compact, .phone, bar: true), "the folded Duo")
        XCTAssertFalse(flow(.rail, .phone, top: 43), "no tall status area")
        XCTAssertTrue(flow(.rail, .phone, top: 44))
        for mode in [LayoutMode.rail, .wide] {
            for portrait in [true, false] { XCTAssertFalse(flow(mode, .pad, portrait: portrait, top: 24), "an iPad") }
            XCTAssertFalse(flow(mode, .pad, top: 62), "an iPad even with a tall safe area")
        }
        XCTAssertFalse(flow(.wide, .phone))
    }

    func testThePillSitsSixteenFromThePhysicalTopAndLeft() {
        let m = NavRailMetrics.of(safeLeading: 0, safeTop: 59, safeBottom: 20, cornerFlow: true)
        XCTAssertEqual(m.pillPhysicalTop, 16)
        XCTAssertEqual(m.pillPhysicalLeft, 16)
        XCTAssertEqual(m.pillPhysicalLeft + 30, 46, "the concentric outer radius")
    }

    func testTheRailMathIsUnchangedOutsideTheCornerFlow() {
        for t in [0.0, 20, 24, 59, 62] {
            let a = NavRailMetrics.of(safeLeading: 0, safeTop: CGFloat(t), safeBottom: 20)
            let b = NavRailMetrics.of(safeLeading: 0, safeTop: CGFloat(t), safeBottom: 20, cornerFlow: false)
            XCTAssertEqual(a, b)
            XCTAssertEqual(a.top, EdgeMargins.top(safeTop: CGFloat(t), mode: .rail))
        }
        XCTAssertEqual(NavRailMetrics.of(safeLeading: 0, safeTop: 24, safeBottom: 0).pillPhysicalTop, 32, "the iPad")
        XCTAssertEqual(NavRailMetrics.of(safeLeading: 0, safeTop: 0, safeBottom: 0).railWidth, LayoutMode.railWidth)
    }

    func testTheHeaderTopFollowsThePill() {
        XCTAssertEqual(EdgeMargins.top(safeTop: 59, mode: .rail, cornerFlow: true), 16)
        XCTAssertEqual(EdgeMargins.top(safeTop: 59, mode: .rail, cornerFlow: true),
                       NavRailMetrics.of(safeLeading: 0, safeTop: 59, safeBottom: 0, cornerFlow: true).pillPhysicalTop)
        XCTAssertEqual(EdgeMargins.top(safeTop: 59, mode: .rail, cornerFlow: false), 2, "unchanged off the flow")
        XCTAssertEqual(EdgeMargins.top(safeTop: 24, mode: .rail, cornerFlow: false), 8, "the iPad")
        XCTAssertEqual(EdgeMargins.top(safeTop: 62, mode: .compact, cornerFlow: false), 12, "an iPhone")
    }

    func testTheStatusClearanceIsOnlyOnTheDuoInPortrait() {
        let duo = LayoutMode.topRightStatusClearance(cornerFlow: true, safeTop: 59)
        XCTAssertGreaterThanOrEqual(duo.width, 150)
        XCTAssertLessThanOrEqual(duo.width, 170)
        XCTAssertEqual(duo.height, 59)
        XCTAssertEqual(LayoutMode.topRightStatusClearance(cornerFlow: false, safeTop: 59), .zero, "an iPhone or an iPad")
        XCTAssertEqual(EnvironmentValues().topRightStatusClearance, .zero, "the default")
    }
}
