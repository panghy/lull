import XCTest
import SwiftUI
@testable import Lull

/// An iPad ring popup is a popover only when its ideal size fits from the tapped target, below it (preferred) or above it; otherwise it opens
/// as a card (the sheet the iPhone uses). Decided from the window's space, not the device, so Split View is covered too.
@MainActor final class RingPopoverFitTests: XCTestCase {
    // iPad mini (6th generation): 744 × 1133 points, 24 pt status bar and 20 pt home indicator
    let miniPortrait = CGRect(x: 0, y: 24, width: 744, height: 1133 - 24 - 20)
    let miniLandscape = CGRect(x: 0, y: 24, width: 1133, height: 744 - 24 - 20)
    let target = { (x: CGFloat, y: CGFloat) in CGRect(x: x, y: y, width: 44, height: 44) }

    func testBelowWhenThereIsRoomBelow() {
        // a badge near the top: a 440 × 700 editor fits under it
        XCTAssertEqual(RingPopover.placement(ideal: CGSize(width: 440, height: 700), anchor: target(427, 130), container: miniPortrait), .below)
    }

    func testAboveWhenOnlyAboveHasRoom() {
        // low on the screen, room above it
        XCTAssertEqual(RingPopover.placement(ideal: CGSize(width: 500, height: 377), anchor: target(300, 900), container: miniPortrait), .above)
    }

    func testACardWhenNeitherFits() {
        // the 9:10 nap low on the left in landscape: 470 tall fits neither under (299 pt) nor over it (303 pt)
        XCTAssertNil(RingPopover.placement(ideal: CGSize(width: 500, height: 470), anchor: target(158, 352), container: miniLandscape))
        // a bottom-left badge in portrait: the editor fits neither under nor over it
        XCTAssertNil(RingPopover.placement(ideal: CGSize(width: 440, height: 700), anchor: target(106, 480), container: miniPortrait))
        // taller than the window: never a popover
        XCTAssertNil(RingPopover.placement(ideal: CGSize(width: 440, height: 700), anchor: target(400, 200), container: miniLandscape))
    }

    func testANarrowWindowGetsACardWhateverTheHeight() {
        // Split View: a 438-point window cannot hold a 500-point popover beside its margins
        let split = CGRect(x: 0, y: 24, width: 438, height: 1089)
        XCTAssertNil(RingPopover.placement(ideal: CGSize(width: 500, height: 300), anchor: target(200, 150), container: split))
        XCTAssertEqual(RingPopover.placement(ideal: CGSize(width: 380, height: 300), anchor: target(200, 150), container: split), .below)
    }

    func testTheMarginsAndTheArrowCount() {
        // exactly the room under it, less the arrow and the margin: fits; a point more does not
        let c = CGRect(x: 0, y: 0, width: 800, height: 1000)
        let a = target(300, 100)
        let room = c.maxY - RingPopover.margin - (a.maxY + RingPopover.arrow)
        XCTAssertEqual(RingPopover.placement(ideal: CGSize(width: 400, height: room), anchor: a, container: c), .below)
        XCTAssertNil(RingPopover.placement(ideal: CGSize(width: 400, height: room + 1), anchor: a, container: CGRect(x: 0, y: a.minY - 10, width: 800, height: 1000 - (a.minY - 10))))
    }

    func testThePlacementSetsTheArrowsEdge() {
        XCTAssertEqual(RingPopover.Placement.below.arrowEdge, .top, "the arrow on the popover's top edge, the popover under the target")
        XCTAssertEqual(RingPopover.Placement.above.arrowEdge, .bottom)
    }
}
