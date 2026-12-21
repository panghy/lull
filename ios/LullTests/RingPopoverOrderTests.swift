import XCTest
import SwiftUI
@testable import Lull

/// LUL-73 (a P&D decision): an iPad ring badge's popup opens under the badge if it fits, else over it, else beside it, else as the card.
/// Whatever it picks, the popover 1. never covers its badge, 2. is whole on the screen, and 3. at the largest text size (accessibility5)
/// falls back to the card where beside does not fit. The geometry is the real iPads' (points), portrait and landscape.
@MainActor final class RingPopoverOrderTests: XCTestCase {
    /// An iPad's window less its 24 pt status bar and 20 pt home indicator (the page's safe area), and, in landscape, the same less the
    /// 98 pt rail on its left (the page beside the rail).
    struct Pad { let name: String; let portrait: CGSize }
    static let pads = [Pad(name: "iPad mini", portrait: CGSize(width: 744, height: 1133)),
                       Pad(name: "iPad Air 11-inch", portrait: CGSize(width: 820, height: 1180)),
                       Pad(name: "iPad Pro 13-inch", portrait: CGSize(width: 1032, height: 1376))]
    static func pages(_ p: Pad) -> [(String, CGRect)] {
        let w = p.portrait.width, h = p.portrait.height
        return [("\(p.name) portrait", CGRect(x: 0, y: 24, width: w, height: h - 44)),
                ("\(p.name) landscape", CGRect(x: 0, y: 24, width: h, height: w - 44)),
                ("\(p.name) landscape beside the rail", CGRect(x: 98, y: 24, width: h - 98, height: w - 44))]
    }
    let miniPortrait = CGRect(x: 0, y: 24, width: 744, height: 1133 - 44)
    let miniLandscape = CGRect(x: 0, y: 24, width: 1133, height: 744 - 44)
    let badge = { (x: CGFloat, y: CGFloat) in CGRect(x: x, y: y, width: 44, height: 44) }
    let editor = RingPopover.editorIdealSize(.large)
    let editorAX5 = RingPopover.editorIdealSize(.accessibility5)

    // MARK: The four outcomes, in order

    func testUnderWhenItFits() {
        // a badge near the top in portrait: the 440 × 700 editor fits under it (and beside it too: under wins)
        let b = badge(80, 130)
        XCTAssertTrue(RingPopover.fits(.trailing, ideal: editor, anchor: b, container: miniPortrait))
        XCTAssertEqual(RingPopover.placement(ideal: editor, anchor: b, container: miniPortrait), .below)
    }

    func testOverWhenUnderDoesNotFit() {
        // a badge low in portrait: no room under it, room over it (and beside it: over wins)
        let b = badge(80, 900)
        XCTAssertFalse(RingPopover.fits(.below, ideal: editor, anchor: b, container: miniPortrait))
        XCTAssertTrue(RingPopover.fits(.trailing, ideal: editor, anchor: b, container: miniPortrait))
        XCTAssertEqual(RingPopover.placement(ideal: editor, anchor: b, container: miniPortrait), .above)
    }

    func testBesideWhenItFitsNeitherUnderNorOver() {
        // the 7:20 bottle low on the left in portrait: 564 pt under it and 431 over it hold no 700 pt editor; to its right there is room
        let b = badge(106, 480)
        XCTAssertFalse(RingPopover.fits(.below, ideal: editor, anchor: b, container: miniPortrait))
        XCTAssertFalse(RingPopover.fits(.above, ideal: editor, anchor: b, container: miniPortrait))
        XCTAssertEqual(RingPopover.placement(ideal: editor, anchor: b, container: miniPortrait), .trailing)
        // landscape: the 9:10 nap's 470 pt card low on the left fits neither under (299 pt) nor over it (303 pt): beside it
        XCTAssertEqual(RingPopover.placement(ideal: CGSize(width: 500, height: 470), anchor: badge(158, 352), container: miniLandscape), .trailing)
        // a badge on the right opens to its left, where the room is
        XCTAssertEqual(RingPopover.placement(ideal: editor, anchor: badge(600, 480), container: miniPortrait), .leading)
        XCTAssertEqual(RingPopover.Placement.trailing.arrowEdge, .leading, "the arrow on the side facing the badge")
        XCTAssertEqual(RingPopover.Placement.leading.arrowEdge, .trailing)
    }

    func testBesideWithTheRingsCentreToAvoidToo() {
        // the app always passes the ring's centre: the same badge still opens beside it, on the side away from the centre where it fits
        let ring = CGRect(x: 132, y: 100, width: 480, height: 480)
        XCTAssertEqual(RingPopover.placement(ideal: editor, anchor: badge(106, 480), container: miniPortrait, avoid: RingPopover.centre(ofRing: ring)),
                       .trailing)
    }

    func testTheCardWhenNothingFits() {
        // landscape: the 700 pt editor is taller than the mini's page less its margins, so it fits nowhere
        XCTAssertNil(RingPopover.placement(ideal: editor, anchor: badge(158, 352), container: miniLandscape))
        // a badge in the middle of a narrow window: no room under, over or beside it
        let split = CGRect(x: 0, y: 24, width: 507, height: 1089)
        XCTAssertNil(RingPopover.placement(ideal: CGSize(width: 440, height: 700), anchor: badge(230, 480), container: split))
    }

    // MARK: 3. The largest text size

    func testAtAccessibility5TheEditorIsSizedForItsText() {
        XCTAssertEqual(editor, CGSize(width: 440, height: 700), "the default sizes: the 440 × 700 editor")
        XCTAssertEqual(RingPopover.editorIdealSize(.xxxLarge), editor, "up to xxxLarge the same")
        XCTAssertGreaterThan(editorAX5.width, editor.width, "accessibility5: wider, for its larger text")
        XCTAssertGreaterThan(editorAX5.height, editor.height, "and taller (its rows stack)")
    }

    func testAtAccessibility5TheMiniFallsBackToTheCardWhereBesideDoesNotFit() {
        // the 7:20 bottle: beside it at the default size, the card at accessibility5, in portrait and in landscape
        XCTAssertEqual(RingPopover.placement(ideal: editor, anchor: badge(106, 480), container: miniPortrait), .trailing)
        for (page, b) in [(miniPortrait, badge(106, 480)), (miniLandscape, badge(158, 352))] {
            for p in [RingPopover.Placement.below, .above, .leading, .trailing] {
                XCTAssertFalse(RingPopover.fits(p, ideal: editorAX5, anchor: b, container: page), "\(p) does not fit at accessibility5")
            }
            XCTAssertNil(RingPopover.placement(ideal: editorAX5, anchor: b, container: page), "the card")
        }
    }

    func testAtAccessibility5BesideStillWinsWhereItFits() {
        // the 13 inch in portrait: the larger editor fits neither under nor over a badge in the middle, but beside it
        let page = CGRect(x: 0, y: 24, width: 1032, height: 1376 - 44)
        let b = badge(100, 640)
        XCTAssertFalse(RingPopover.fits(.below, ideal: editorAX5, anchor: b, container: page))
        XCTAssertFalse(RingPopover.fits(.above, ideal: editorAX5, anchor: b, container: page))
        XCTAssertEqual(RingPopover.placement(ideal: editorAX5, anchor: b, container: page), .trailing)
    }

    // MARK: Every badge on every iPad: the order, 1. never over its badge, 2. whole on the screen

    func testOnEveryIPadEveryBadgeFollowsTheOrderAndItsPopoverIsClearOfItAndOnScreen() {
        let ideals = [editor, editorAX5, CGSize(width: 480, height: 470), CGSize(width: 420, height: 234.5), CGSize(width: 360, height: 300)]
        var outcomes: [String: Int] = [:]
        for pad in Self.pads {
            for (name, page) in Self.pages(pad) {
                let ring = CGRect(x: page.minX + 40, y: page.minY + 80, width: min(page.width - 80, 620), height: min(page.width - 80, 620))
                for x in stride(from: page.minX, through: page.maxX - 44, by: 37) {
                    for y in stride(from: page.minY, through: page.maxY - 44, by: 41) {
                        let b = badge(x, y)
                        for ideal in ideals {
                            for avoid in [nil, RingPopover.centre(ofRing: ring)] {
                                let p = RingPopover.placement(ideal: ideal, anchor: b, container: page, avoid: avoid)
                                let side: [RingPopover.Placement] = b.midX < page.midX ? [.trailing, .leading] : [.leading, .trailing]
                                let fitting = ([.below, .above] + side).filter { RingPopover.fits($0, ideal: ideal, anchor: b, container: page) }
                                let at = "\(name), badge \(b.origin), \(ideal), avoid \(avoid != nil)"
                                guard let p else {
                                    XCTAssertTrue(fitting.isEmpty, "the card only where nothing fits: \(at)"); outcomes["card", default: 0] += 1; continue
                                }
                                outcomes["\(p)", default: 0] += 1
                                XCTAssertTrue(fitting.contains(p), "only a placement that fits: \(p), \(at)")
                                // the order (the ring's centre may move a popover that would cover it beside the badge: LUL-2)
                                if avoid == nil {
                                    if p == .leading || p == .trailing {
                                        XCTAssertFalse(fitting.contains(.below) || fitting.contains(.above), "beside only where under and over do not fit: \(at)")
                                    } else {
                                        XCTAssertEqual(p, fitting.first, "under before over: \(at)")
                                    }
                                }
                                let f = RingPopover.frame(p, ideal: ideal, anchor: b, container: page)
                                // 1. never over its badge
                                XCTAssertFalse(f.intersects(b), "the popover covers its badge: \(p) \(f), \(at)")
                                // 2. whole on the screen, its margins clear of the edges
                                XCTAssertTrue(page.insetBy(dx: RingPopover.margin - 0.001, dy: RingPopover.margin - 0.001).contains(f),
                                              "the popover runs off the screen: \(p) \(f), \(at)")
                            }
                        }
                    }
                }
            }
        }
        // the grid reaches all four outcomes, beside on both sides
        for o in ["below", "above", "leading", "trailing", "card"] { XCTAssertGreaterThan(outcomes[o, default: 0], 0, "\(o): \(outcomes)") }
    }
}
