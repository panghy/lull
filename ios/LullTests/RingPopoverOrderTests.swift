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

    func testWithTheCentreToAvoidOverBeatsBesideWhenUnderCoversIt() {
        // under fits but covers the ring's centre; over fits and is clear; beside (leading) fits and is clear too: over wins (the order
        // holds among the placements clear of the centre, LUL-2 only moves a popover that would cover it)
        let ring = CGRect(x: 72, y: 400, width: 600, height: 600), centre = RingPopover.centre(ofRing: ring)
        let b = badge(580, 420), ideal = CGSize(width: 300, height: 200)
        for p in [RingPopover.Placement.below, .above, .leading] {
            XCTAssertTrue(RingPopover.fits(p, ideal: ideal, anchor: b, container: miniPortrait), "\(p) fits")
        }
        XCTAssertTrue(RingPopover.frame(.below, ideal: ideal, anchor: b, container: miniPortrait).intersects(centre), "under covers the centre")
        XCTAssertFalse(RingPopover.frame(.above, ideal: ideal, anchor: b, container: miniPortrait).intersects(centre), "over is clear")
        XCTAssertFalse(RingPopover.frame(.leading, ideal: ideal, anchor: b, container: miniPortrait).intersects(centre), "beside is clear")
        XCTAssertEqual(RingPopover.placement(ideal: ideal, anchor: b, container: miniPortrait, avoid: centre), .above)
    }

    // MARK: Which side wins

    func testBesideWithoutTheCentreTakesTheSideWithMoreRoomAndAnExactTieGoesLeading() {
        // 300 × 700 fits neither under nor over a badge at y 480 in the mini's portrait page, and fits on both sides of one near the middle
        let ideal = CGSize(width: 300, height: 700)
        // the badge's middle on the page's middle (372): 325 pt each side, a tie: leading
        XCTAssertEqual(badge(350, 480).midX, miniPortrait.midX)
        XCTAssertEqual(RingPopover.placement(ideal: ideal, anchor: badge(350, 480), container: miniPortrait), .leading)
        // a point left of the middle: 326 pt to its right, 324 to its left: trailing
        XCTAssertEqual(RingPopover.placement(ideal: ideal, anchor: badge(349, 480), container: miniPortrait), .trailing)
        // a point right of it: leading
        XCTAssertEqual(RingPopover.placement(ideal: ideal, anchor: badge(351, 480), container: miniPortrait), .leading)
    }

    func testBesideWithTheCentreTakesTheSideAwayFromIt() {
        // 300 × 700 again; the centre's middle at x 372. A badge right of it opens to its right, one left of it to its left, even where the
        // other side has more room; a badge exactly over the centre's middle opens to its right (LUL-2's rule, unchanged)
        let ideal = CGSize(width: 300, height: 700)
        let centre = CGRect(x: 272, y: 950, width: 200, height: 100)   // below the beside frames (y 152…852): both clear of it
        XCTAssertEqual(RingPopover.placement(ideal: ideal, anchor: badge(355, 480), container: miniPortrait, avoid: centre), .trailing)
        XCTAssertEqual(RingPopover.placement(ideal: ideal, anchor: badge(345, 480), container: miniPortrait, avoid: centre), .leading)
        XCTAssertEqual(RingPopover.placement(ideal: ideal, anchor: badge(350, 480), container: miniPortrait, avoid: centre), .trailing)
    }

    // MARK: A hand-computed oracle per iPad (not from fits()): room = the page's edge − the badge − 13 (arrow) − 12 (margin)

    struct Oracle { let page: String; let container: CGRect; let badge: CGRect
        let below: CGFloat, above: CGFloat, leading: CGFloat, trailing: CGFloat
        let editor: RingPopover.Placement?, editorAX5: RingPopover.Placement? }
    static let oracles = [
        // mini portrait, page y 24…1113: below 1113 − 524 − 25, above 480 − 24 − 25, leading 106 − 0 − 25, trailing 744 − 150 − 25
        Oracle(page: "iPad mini portrait", container: CGRect(x: 0, y: 24, width: 744, height: 1089), badge: CGRect(x: 106, y: 480, width: 44, height: 44),
               below: 564, above: 431, leading: 81, trailing: 569, editor: .trailing, editorAX5: nil),
        // Air 11 portrait, page y 24…1160: below 1160 − 604 − 25, above 560 − 24 − 25, leading 300 − 25, trailing 820 − 344 − 25
        Oracle(page: "iPad Air 11-inch portrait", container: CGRect(x: 0, y: 24, width: 820, height: 1136), badge: CGRect(x: 300, y: 560, width: 44, height: 44),
               below: 531, above: 511, leading: 275, trailing: 451, editor: .trailing, editorAX5: nil),
        // Pro 13 landscape beside the rail, page x 98…1376, y 24…1012: below 1012 − 344 − 25, above 300 − 24 − 25, leading 400 − 98 − 25,
        // trailing 1376 − 444 − 25
        Oracle(page: "iPad Pro 13-inch landscape beside the rail", container: CGRect(x: 98, y: 24, width: 1278, height: 988),
               badge: CGRect(x: 400, y: 300, width: 44, height: 44), below: 643, above: 251, leading: 277, trailing: 907,
               editor: .trailing, editorAX5: .trailing),
    ]

    func testAHandComputedOracleRowPerIPad() {
        XCTAssertEqual(editor, CGSize(width: 440, height: 700)); XCTAssertEqual(editorAX5, CGSize(width: 600, height: 900))
        for o in Self.oracles {
            let thin: CGFloat = 100
            // exactly the room fits, a point more does not
            for (p, room, size) in [(RingPopover.Placement.below, o.below, { (r: CGFloat) in CGSize(width: thin, height: r) }),
                                    (.above, o.above, { CGSize(width: thin, height: $0) }),
                                    (.leading, o.leading, { CGSize(width: $0, height: thin) }),
                                    (.trailing, o.trailing, { CGSize(width: $0, height: thin) })] {
                XCTAssertTrue(RingPopover.fits(p, ideal: size(room), anchor: o.badge, container: o.container), "\(o.page): \(p) holds \(room)")
                XCTAssertFalse(RingPopover.fits(p, ideal: size(room + 1), anchor: o.badge, container: o.container), "\(o.page): \(p) not \(room + 1)")
            }
            XCTAssertEqual(RingPopover.placement(ideal: editor, anchor: o.badge, container: o.container), o.editor, "\(o.page): 440 × 700")
            XCTAssertEqual(RingPopover.placement(ideal: editorAX5, anchor: o.badge, container: o.container), o.editorAX5, "\(o.page): 600 × 900")
        }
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
                                if let avoid {
                                    // the app's case (HomeView always passes the centre): under → over → beside among the placements clear of
                                    // the centre; beside only where no fitting vertical is clear of it
                                    let clearVertical = fitting.filter {
                                        ($0 == .below || $0 == .above)
                                            && !RingPopover.frame($0, ideal: ideal, anchor: b, container: page).intersects(avoid)
                                    }
                                    if p == .below || p == .above {
                                        if !RingPopover.frame(p, ideal: ideal, anchor: b, container: page).intersects(avoid) {
                                            XCTAssertEqual(p, clearVertical.first, "under before over, among those clear of the centre: \(at)")
                                        }
                                    } else {
                                        XCTAssertTrue(clearVertical.isEmpty,
                                                      "beside only where every fitting vertical covers the centre: \(clearVertical), \(at)")
                                    }
                                } else {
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
