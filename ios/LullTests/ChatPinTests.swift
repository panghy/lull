import XCTest
import SwiftUI
@testable import Lull

/// The thread follows the reply while it is pinned to the bottom: a send pins it, any scroll away from the bottom that is not the content
/// growing or the visible area changing (the reader's drag, a VoiceOver scroll, the status bar's tap to the top) unpins it, and coming
/// back to the bottom pins it again. The keyboard and the growing reply never unpin it.
@MainActor final class ChatPinTests: XCTestCase {
    /// The thread's geometry by the bottom of what shows: scrolled to `bottom - container`, at most to `content - container`.
    func g(_ content: CGFloat, _ container: CGFloat = 600, bottom: CGFloat) -> ChatPin.Geo {
        ChatPin.Geo(contentHeight: content, containerHeight: container, offsetY: bottom - container, maxOffsetY: content - container)
    }

    /// Seen on the simulator: pinned at the bottom, the scroll view settles a few points up as an animation ends; that is not a scroll.
    func testTheScrollViewSettlingAFewPointsStaysPinned() {
        var pin = ChatPin()
        pin.sent()
        pin.geometry(from: g(1532, 275, bottom: 1470), to: g(1532, 275, bottom: 1464.7))   // beyond the bottom slack
        XCTAssertTrue(pin.pinned)
    }

    func testASendPinsAndTheReplyGrowingKeepsItPinned() {
        var pin = ChatPin()
        pin.sent()
        XCTAssertTrue(pin.pinned)
        // the reply grows (the bottom catches up a frame later), then the keyboard shrinks the visible area
        pin.geometry(from: g(2000, bottom: 2000), to: g(2060, bottom: 2000))
        pin.geometry(from: g(2060, bottom: 2000), to: g(2060, bottom: 2060))
        pin.geometry(from: g(2060, bottom: 2060), to: g(2060, 300, bottom: 1760))
        XCTAssertTrue(pin.pinned, "growth and the keyboard never unpin")
    }

    /// The review's case: the offset moves up while the content height stays the same (VoiceOver's three-finger swipe, focusing an
    /// earlier bubble, the status bar's tap to the top): no scroll phase, still the reader's own scroll.
    /// Seen on the simulator: the app's own scroll to the bottom settles 48 pt above the scroll view's inset end. That is the bottom.
    func testTheAppsOwnScrollToTheBottomStaysPinned() {
        var pin = ChatPin()
        pin.sent()
        pin.phase(.animating)
        pin.geometry(from: g(1532, 275, bottom: 1532), to: g(1532, 275, bottom: 1484))
        pin.phase(.idle)
        XCTAssertTrue(pin.pinned)
    }

    func testMovingUpWithTheSameContentUnpinsWithNoScrollPhase() {
        var pin = ChatPin()
        pin.sent()
        pin.geometry(from: g(2060, bottom: 2060), to: g(2060, bottom: 1400))
        XCTAssertFalse(pin.pinned)
        pin.geometry(from: g(2060, bottom: 1400), to: g(2120, bottom: 1400))
        XCTAssertFalse(pin.pinned, "the reply growing does not pin it again")
    }

    func testTheStatusBarTapToTheTopUnpins() {
        var pin = ChatPin()
        pin.sent()
        pin.geometry(from: g(2060, bottom: 2060), to: g(2060, bottom: 600))
        XCTAssertFalse(pin.pinned)
    }

    func testScrollingUpUnpinsAndBackToTheBottomPinsAgain() {
        var pin = ChatPin()
        pin.sent()
        pin.phase(.interacting); pin.geometry(from: g(2060, bottom: 2060), to: g(2060, bottom: 1800)); pin.phase(.idle)
        XCTAssertFalse(pin.pinned, "the reader scrolled up")
        pin.phase(.interacting); pin.geometry(from: g(2060, bottom: 1800), to: g(2060, bottom: 2060)); pin.phase(.idle)
        XCTAssertTrue(pin.pinned, "back at the bottom: pinned")
    }

    func testReachingTheBottomAnyWayPins() {
        var pin = ChatPin()
        pin.geometry(from: g(2060, bottom: 2060), to: g(2060, bottom: 1000))
        XCTAssertFalse(pin.pinned)
        pin.geometry(from: g(2060, bottom: 1000), to: g(2060, bottom: 2040))   // within the slack of the bottom (VoiceOver to the last row)
        XCTAssertTrue(pin.pinned)
    }

    func testAFlickThatEndsAtTheBottomPins() {
        var pin = ChatPin()
        pin.phase(.interacting); pin.geometry(from: g(2060, bottom: 2060), to: g(2060, bottom: 1500))
        pin.phase(.decelerating); pin.geometry(from: g(2060, bottom: 1500), to: g(2060, bottom: 2060)); pin.phase(.idle)
        XCTAssertTrue(pin.pinned)
    }

    func testAShrinkingReplyDoesNotUnpin() {
        var pin = ChatPin()
        pin.sent()
        // a reset withdraws the words: the content gets shorter and the bottom moves up with it
        pin.geometry(from: g(2060, bottom: 2060), to: g(1700, bottom: 1700))
        XCTAssertTrue(pin.pinned)
    }

    func testASendAfterScrollingUpPinsAgain() {
        var pin = ChatPin()
        pin.geometry(from: g(2060, bottom: 2060), to: g(2060, bottom: 1000))
        XCTAssertFalse(pin.pinned)
        pin.sent()
        XCTAssertTrue(pin.pinned)
    }
}
