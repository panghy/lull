import CoreGraphics
import XCTest
@testable import Lull

/// LUL-157: pure unit tests for `PadMinimizedKeyboard.isMinimized(...)` covering iPad mini & iPad Pro 13"
/// minimized 61–95 pt residual strips, exact height boundaries (0.5 / 0.6 / 120.0 / 120.5 pt), full docked
/// software keyboards, `.willHide`, off-screen/empty/null geometry, floating keyboards, and partial bottom overlap.
final class Lul157PadKeyboardOverlapTests: XCTestCase {
    private static let miniPortrait = CGRect(x: 0, y: 0, width: 744, height: 1133)
    private static let miniLandscape = CGRect(x: 0, y: 0, width: 1133, height: 744)
    private static let pro13Portrait = CGRect(x: 0, y: 0, width: 1032, height: 1376)
    private static let pro13Landscape = CGRect(x: 0, y: 0, width: 1376, height: 1032)

    // MARK: - iPad mini & iPad Pro 13" minimized strips

    func testIPadMiniLandscapeAndPortrait81PtMinimizedStripsReturnTrue() {
        let landscapeStrip = CGRect(x: 0, y: 663, width: 1133, height: 81)
        let portraitStrip = CGRect(x: 0, y: 1052, width: 744, height: 81)

        for event in [PadMinimizedKeyboard.Event.willChangeFrame, .willShow] {
            XCTAssertTrue(
                PadMinimizedKeyboard.isMinimized(
                    keyboardFrameInWindow: landscapeStrip,
                    windowBounds: Self.miniLandscape,
                    event: event
                ),
                "iPad mini landscape 81 pt residual strip (\(event)) must classify as minimized"
            )
            XCTAssertTrue(
                PadMinimizedKeyboard.isMinimized(
                    keyboardFrameInWindow: portraitStrip,
                    windowBounds: Self.miniPortrait,
                    event: event
                ),
                "iPad mini portrait 81 pt residual strip (\(event)) must classify as minimized"
            )
        }
    }

    func testIPadPro13MinimizedStrips61To95PtReturnTrue() {
        for height in [CGFloat(61), CGFloat(75), CGFloat(81), CGFloat(95)] {
            let portraitStrip = CGRect(x: 0, y: Self.pro13Portrait.maxY - height, width: Self.pro13Portrait.width, height: height)
            let landscapeStrip = CGRect(x: 0, y: Self.pro13Landscape.maxY - height, width: Self.pro13Landscape.width, height: height)

            for event in [PadMinimizedKeyboard.Event.willChangeFrame, .willShow] {
                XCTAssertTrue(
                    PadMinimizedKeyboard.isMinimized(
                        keyboardFrameInWindow: portraitStrip,
                        windowBounds: Self.pro13Portrait,
                        event: event
                    ),
                    "iPad Pro 13 portrait \(height) pt strip (\(event)) must classify as minimized"
                )
                XCTAssertTrue(
                    PadMinimizedKeyboard.isMinimized(
                        keyboardFrameInWindow: landscapeStrip,
                        windowBounds: Self.pro13Landscape,
                        event: event
                    ),
                    "iPad Pro 13 landscape \(height) pt strip (\(event)) must classify as minimized"
                )
            }
        }
    }

    // MARK: - Exact threshold boundaries

    func testExactHeightThresholdBoundaries() {
        let win = Self.miniLandscape

        func strip(_ height: CGFloat) -> CGRect {
            CGRect(x: 0, y: win.maxY - height, width: win.width, height: height)
        }

        XCTAssertEqual(PadMinimizedKeyboard.minVisibleHeight, 0.5, accuracy: 0.0001)
        XCTAssertEqual(PadMinimizedKeyboard.maxMinimizedHeight, 120.0, accuracy: 0.0001)

        XCTAssertFalse(
            PadMinimizedKeyboard.isMinimized(keyboardFrameInWindow: strip(0.5), windowBounds: win, event: .willChangeFrame),
            "0.5 pt overlap is not strictly greater than minVisibleHeight"
        )
        XCTAssertTrue(
            PadMinimizedKeyboard.isMinimized(keyboardFrameInWindow: strip(0.6), windowBounds: win, event: .willChangeFrame),
            "0.6 pt overlap is strictly greater than 0.5 pt and <= 120 pt"
        )
        XCTAssertTrue(
            PadMinimizedKeyboard.isMinimized(keyboardFrameInWindow: strip(120.0), windowBounds: win, event: .willChangeFrame),
            "120.0 pt overlap is at maxMinimizedHeight inclusive boundary"
        )
        XCTAssertFalse(
            PadMinimizedKeyboard.isMinimized(keyboardFrameInWindow: strip(120.5), windowBounds: win, event: .willChangeFrame),
            "120.5 pt overlap exceeds maxMinimizedHeight"
        )
    }

    // MARK: - Docked software keyboards

    func testDockedSoftwareKeyboardsReturnFalse() {
        let cases: [(name: String, window: CGRect, kbHeight: CGFloat)] = [
            ("iPad mini portrait 340 pt", Self.miniPortrait, 340),
            ("iPad mini landscape 428 pt", Self.miniLandscape, 428),
            ("iPad Pro 13 portrait 416 pt", Self.pro13Portrait, 416),
            ("iPad Pro 13 landscape 476 pt", Self.pro13Landscape, 476),
        ]

        for c in cases {
            let kb = CGRect(x: 0, y: c.window.maxY - c.kbHeight, width: c.window.width, height: c.kbHeight)
            for event in [PadMinimizedKeyboard.Event.willShow, .willChangeFrame] {
                XCTAssertFalse(
                    PadMinimizedKeyboard.isMinimized(keyboardFrameInWindow: kb, windowBounds: c.window, event: event),
                    "\(c.name) (\(event)) is a real docked software keyboard, not minimized"
                )
            }
        }
    }

    // MARK: - willHide, off-screen / empty / null, floating, and partial bottom overlap

    func testWillHideAlwaysReturnsFalseEvenWith81PtFrame() {
        let landscapeStrip = CGRect(x: 0, y: 663, width: 1133, height: 81)
        let portraitStrip = CGRect(x: 0, y: 1052, width: 744, height: 81)

        XCTAssertFalse(
            PadMinimizedKeyboard.isMinimized(
                keyboardFrameInWindow: landscapeStrip,
                windowBounds: Self.miniLandscape,
                event: .willHide
            ),
            "willHide must return false even with an 81 pt frame"
        )
        XCTAssertFalse(
            PadMinimizedKeyboard.isMinimized(
                keyboardFrameInWindow: portraitStrip,
                windowBounds: Self.miniPortrait,
                event: .willHide
            ),
            "willHide must return false in portrait too"
        )
    }

    func testOffScreenZeroNullKeyboardOrEmptyWindowReturnFalse() {
        let win = Self.miniLandscape
        let offscreenTouchingBottom = CGRect(x: 0, y: win.maxY, width: win.width, height: 81)
        let offscreenBelow = CGRect(x: 0, y: win.maxY + 40, width: win.width, height: 81)
        let zeroHeight = CGRect(x: 0, y: win.maxY - 10, width: win.width, height: 0)
        let validStrip = CGRect(x: 0, y: 663, width: 1133, height: 81)

        for frame in [offscreenTouchingBottom, offscreenBelow, zeroHeight, CGRect.zero, CGRect.null] {
            XCTAssertFalse(
                PadMinimizedKeyboard.isMinimized(keyboardFrameInWindow: frame, windowBounds: win, event: .willChangeFrame),
                "frame \(frame) must return false"
            )
        }

        for emptyWin in [CGRect.zero, CGRect.null, CGRect(x: 0, y: 0, width: 0, height: 744)] {
            XCTAssertFalse(
                PadMinimizedKeyboard.isMinimized(keyboardFrameInWindow: validStrip, windowBounds: emptyWin, event: .willChangeFrame),
                "empty/null window \(emptyWin) must return false"
            )
        }
    }

    func testFloatingMidScreenKeyboardReturnsFalse() {
        let floatingLandscape = CGRect(x: 400, y: 300, width: 320, height: 240)
        let floatingPortrait = CGRect(x: 212, y: 500, width: 320, height: 240)

        XCTAssertFalse(
            PadMinimizedKeyboard.isMinimized(
                keyboardFrameInWindow: floatingLandscape,
                windowBounds: Self.miniLandscape,
                event: .willChangeFrame
            ),
            "240 pt tall floating keyboard in landscape is not a minimized strip"
        )
        XCTAssertFalse(
            PadMinimizedKeyboard.isMinimized(
                keyboardFrameInWindow: floatingPortrait,
                windowBounds: Self.miniPortrait,
                event: .willShow
            ),
            "240 pt tall floating keyboard in portrait is not a minimized strip"
        )
    }

    func testPartialBottomOverlapUsesVisibleIntersectionHeight() {
        let win = Self.miniLandscape // maxY = 744

        // Frame extends off bottom edge with exact 81 pt visible intersection (663..744) -> true.
        let partial81 = CGRect(x: 0, y: 663, width: win.width, height: 300)
        XCTAssertTrue(
            PadMinimizedKeyboard.isMinimized(keyboardFrameInWindow: partial81, windowBounds: win, event: .willChangeFrame),
            "partial bottom overlap of 81 pt must classify as minimized"
        )

        // Frame extends off bottom edge with 200 pt visible intersection (544..744) -> false.
        let partial200 = CGRect(x: 0, y: 544, width: win.width, height: 428)
        XCTAssertFalse(
            PadMinimizedKeyboard.isMinimized(keyboardFrameInWindow: partial200, windowBounds: win, event: .willChangeFrame),
            "partial bottom overlap of 200 pt exceeds 120 pt and must return false"
        )
    }
}
