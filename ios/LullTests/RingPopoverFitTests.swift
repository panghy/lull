import XCTest
import SwiftUI
@testable import Lull

/// An iPad ring popup is a popover only when its ideal size fits from the tapped target: under it (preferred), over it, or beside it (LUL-73);
/// otherwise it opens as a card (the sheet the iPhone uses). Decided from the window's space, not the device, so Split View is covered too.
/// The order and its three conditions in full: RingPopoverOrderTests.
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

    func testBesideWhenNeitherUnderNorOverFitsAndACardWhenNothingDoes() {
        // LUL-73: the 9:10 nap low on the left in landscape: 470 tall fits neither under (299 pt) nor over it (303 pt), but beside it
        XCTAssertEqual(RingPopover.placement(ideal: CGSize(width: 500, height: 470), anchor: target(158, 352), container: miniLandscape), .trailing)
        // a bottom-left badge in portrait: the editor fits neither under nor over it, but beside it
        XCTAssertEqual(RingPopover.placement(ideal: CGSize(width: 440, height: 700), anchor: target(106, 480), container: miniPortrait), .trailing)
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
        XCTAssertFalse(RingPopover.fits(.below, ideal: CGSize(width: 400, height: room + 1), anchor: a, container: c))
        // and where it fits neither beside it (the window too narrow for a second 400 pt column) nor over it: the card
        XCTAssertNil(RingPopover.placement(ideal: CGSize(width: 400, height: room + 1), anchor: a, container: CGRect(x: 0, y: a.minY - 10, width: 700, height: 1000 - (a.minY - 10))))
    }

    func testThePlacementSetsTheArrowsEdge() {
        XCTAssertEqual(RingPopover.Placement.below.arrowEdge, .top, "the arrow on the popover's top edge, the popover under the target")
        XCTAssertEqual(RingPopover.Placement.above.arrowEdge, .bottom)
    }

    // MARK: Clear of the ring's centre (the countdown)

    /// The iPad mini in landscape: the ring on the left (480 points), its centre text in the middle half.
    let ringBox = CGRect(x: 40, y: 110, width: 480, height: 480)
    var centre: CGRect { RingPopover.centre(ofRing: ringBox) }

    func testInLandscapeAPopoverBesideTheRingRatherThanOverItsCentre() {
        // a ghost at the ring's top right: under it, a 440 × 300 card would cover the countdown; to its right there is room
        let p = RingPopover.placement(ideal: CGSize(width: 440, height: 300), anchor: target(450, 170), container: miniLandscape, avoid: centre)
        XCTAssertEqual(p, .trailing)
        XCTAssertEqual(p?.arrowEdge, .leading, "the arrow on the side facing the target")
        // a target left of the centre with room on its left opens there
        let wide = CGRect(x: 0, y: 24, width: 1366, height: 1000)
        let ring = CGRect(x: 500, y: 200, width: 480, height: 480)
        XCTAssertEqual(RingPopover.placement(ideal: CGSize(width: 440, height: 300), anchor: target(520, 300), container: wide,
                                             avoid: RingPopover.centre(ofRing: ring)), .leading)
    }

    func testAPopoverThatMissesTheCentreKeepsItsPlace() {
        // a target over the ring's top: a short card under it ends before the centre, so it stays under it
        XCTAssertEqual(RingPopover.placement(ideal: CGSize(width: 440, height: 100), anchor: target(258, 60), container: miniLandscape, avoid: centre),
                       .below, "under it: the card ends before the centre")
        XCTAssertFalse(RingPopover.frame(.below, ideal: CGSize(width: 440, height: 100), anchor: target(258, 60), container: miniLandscape).intersects(centre))
    }

    /// The 210° dome (480 × 328): the centre is the readout's own footprint, the middle 56% across and 24%...84% down.
    func testTheDomesCentreIsTheReadoutsFootprintAndCardsOpenBesideIt() {
        let dome = CGRect(x: 40, y: 110, width: 480, height: 328)
        let c = RingPopover.centre(ofRing: dome)
        XCTAssertEqual(c.minX, 40 + 480 * 0.22, accuracy: 1e-9); XCTAssertEqual(c.minY, 110 + 328 * 0.24, accuracy: 1e-9)
        XCTAssertEqual(c.width, 480 * 0.56, accuracy: 1e-9); XCTAssertEqual(c.height, 328 * 0.60, accuracy: 1e-9)
        XCTAssertEqual(RingPopover.placement(ideal: CGSize(width: 440, height: 300), anchor: target(450, 150), container: miniLandscape, avoid: c), .trailing)
    }

    func testWithNoRoomBesideItTheOldRuleStands() {
        // portrait: the editor under a top badge covers the centre, but there is no room beside the ring: under it, as before
        let ring = CGRect(x: 132, y: 100, width: 480, height: 480)
        XCTAssertEqual(RingPopover.placement(ideal: CGSize(width: 440, height: 700), anchor: target(427, 130), container: miniPortrait,
                                             avoid: RingPopover.centre(ofRing: ring)), .below)
        // and with nothing to avoid, the rule is unchanged
        XCTAssertEqual(RingPopover.placement(ideal: CGSize(width: 440, height: 300), anchor: target(450, 170), container: miniLandscape), .below)
    }

    /// LUL-2: the iPad 13 inch in landscape with the ring riding high under the chip. A predicted feed at the dome's upper right has no room
    /// for its card above it, and under it the card would cover the countdown; beside it the card only grazes the centre's edge. With no
    /// placement fully clear, the one that covers the least of the centre wins, so the countdown stays readable.
    func testWithNoPlacementClearTheCardCoversTheLeastOfTheCentre() {
        let page = CGRect(x: 98, y: 0, width: 1278, height: 1032)
        let ring = CGRect(x: 173, y: 104, width: 760, height: 578)
        let avoid = RingPopover.centre(ofRing: ring)
        let ideal = CGSize(width: 420, height: 234.5), anchor = target(692, 248)
        XCTAssertFalse(RingPopover.fits(.above, ideal: ideal, anchor: anchor, container: page), "no room above")
        XCTAssertTrue(RingPopover.frame(.below, ideal: ideal, anchor: anchor, container: page).intersects(avoid), "under it covers the centre")
        let p = RingPopover.placement(ideal: ideal, anchor: anchor, container: page, avoid: avoid)
        XCTAssertEqual(p, .trailing)
        // the countdown itself (the readout's middle) stays clear
        let readout = CGRect(x: 486.5, y: 325.6, width: 133, height: 49)
        XCTAssertFalse(RingPopover.frame(p ?? .below, ideal: ideal, anchor: anchor, container: page).intersects(readout))
    }
}
