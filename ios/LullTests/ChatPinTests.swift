import XCTest
import SwiftUI
@testable import Lull

/// The thread follows the reply while it is pinned to the bottom: a send pins it, any scroll away from the bottom that is not the content
/// growing or the visible area changing (the reader's drag, a VoiceOver scroll, the status bar's tap to the top) unpins it, and coming
/// back to the bottom pins it again. The keyboard and the growing reply never unpin it.
@MainActor final class ChatPinTests: XCTestCase {
    /// The thread's geometry by the bottom of what shows (`bottom`, in content coordinates): scrolled to `bottom - container`, at most to
    /// `content + inset - container` (a bottom inset: an iPad keyboard bar, a hardware keyboard's bar, a taller input bar).
    func g(_ content: CGFloat, _ container: CGFloat = 600, bottom: CGFloat, inset: CGFloat = 0) -> ChatPin.Geo {
        ChatPin.Geo(contentHeight: content, containerHeight: container, offsetY: bottom - container, maxOffsetY: content + inset - container)
    }

    /// A pin with VoiceOver running: its scrolls (a three-finger swipe, focus moving to an earlier bubble) have no drag phase.
    func voPin() -> ChatPin { var p = ChatPin(); p.voiceOver = true; return p }

    /// Seen on the SE at the accessibility sizes: with a reply 10,000 pt tall, the scroll view itself jumped 7,300 pt up to the middle
    /// of the thread, with no drag and the same content. Without VoiceOver that is not the reader: it stays pinned.
    func testAJumpToTheMiddleWithNoDragKeepsItPinnedWithoutVoiceOver() {
        var pin = ChatPin()
        pin.sent()
        pin.geometry(from: ChatPin.Geo(contentHeight: 16730, containerHeight: 138, offsetY: 16587, maxOffsetY: 16592),
                     to: ChatPin.Geo(contentHeight: 16730, containerHeight: 138, offsetY: 9249.5, maxOffsetY: 16592))
        XCTAssertTrue(pin.pinned)
    }

    /// Seen on the simulator: pinned, the scroll view settles a few points up as an animation ends; that is not a scroll.
    func testTheScrollViewSettlingAFewPointsStaysPinned() {
        var pin = ChatPin()
        pin.sent()
        pin.geometry(from: g(1532, 275, bottom: 1470), to: g(1532, 275, bottom: 1464.7))   // beyond the bottom slack
        XCTAssertTrue(pin.pinned)
    }

    /// Seen on the simulator: the app's own animated scroll to the bottom passes 48 pt up on its way. Its frames never unpin; once it
    /// has ended, a scroll up does.
    func testTheAppsOwnAnimatedScrollNeverUnpins() {
        var pin = voPin()
        pin.sent()
        pin.appScrollStarted()
        pin.phase(.animating)
        pin.geometry(from: g(1532, 275, bottom: 1532), to: g(1532, 275, bottom: 1430))
        XCTAssertTrue(pin.pinned, "the app's own scroll")
        pin.geometry(from: g(1532, 275, bottom: 1430), to: g(1532, 275, bottom: 1532))
        pin.phase(.idle)
        pin.geometry(from: g(1532, 275, bottom: 1532), to: g(1532, 275, bottom: 900))
        XCTAssertFalse(pin.pinned, "afterwards, a scroll up unpins")
    }

    /// An app scroll that never moved (already at the bottom) does not hide a later scroll: its window ends.
    func testTheAppsScrollWindowEnds() {
        var pin = voPin()
        let t = Date()
        pin.appScrollStarted(at: t)
        pin.geometry(from: g(1532, 275, bottom: 1532), to: g(1532, 275, bottom: 900), now: t.addingTimeInterval(1))
        XCTAssertFalse(pin.pinned)
    }

    /// Any bottom inset: the bottom is the scroll view's real end, so resting there is the bottom, and scrolling back to it pins again.
    func testTheBottomFollowsTheInset() {
        for inset in [0, 34, 55, 120] as [CGFloat] {
            var pin = voPin()
            pin.sent()
            let end = 2000 + inset
            pin.geometry(from: g(2000, 400, bottom: end, inset: inset), to: g(2000, 400, bottom: end - 300, inset: inset))
            XCTAssertFalse(pin.pinned, "inset \(inset): scrolled up")
            pin.geometry(from: g(2000, 400, bottom: end - 300, inset: inset), to: g(2000, 400, bottom: end, inset: inset))
            XCTAssertTrue(pin.pinned, "inset \(inset): back at the real end")
            // a reader resting just short of the end with a big inset is still at the bottom
            pin.geometry(from: g(2000, 400, bottom: end, inset: inset), to: g(2000, 400, bottom: end - 30, inset: inset))
            XCTAssertTrue(pin.pinned, "inset \(inset): within the slack")
        }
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

    /// The review's case: with VoiceOver, the offset moves up while the content height stays the same (a three-finger swipe, focusing an
    /// earlier bubble): no scroll phase, still the reader's own scroll.
    func testMovingUpWithTheSameContentUnpinsWithNoScrollPhase() {
        var pin = voPin()
        pin.sent()
        pin.geometry(from: g(2060, bottom: 2060), to: g(2060, bottom: 1400))
        XCTAssertFalse(pin.pinned)
        pin.geometry(from: g(2060, bottom: 1400), to: g(2120, bottom: 1400))
        XCTAssertFalse(pin.pinned, "the reply growing does not pin it again")
    }

    /// The status bar's tap goes to the top: that unpins with or without VoiceOver.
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
        var pin = voPin()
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
        var pin = voPin()
        pin.geometry(from: g(2060, bottom: 2060), to: g(2060, bottom: 1000))
        XCTAssertFalse(pin.pinned)
        pin.sent()
        XCTAssertTrue(pin.pinned)
    }
}
