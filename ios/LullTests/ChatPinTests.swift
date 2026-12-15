import XCTest
import SwiftUI
@testable import Lull

/// The thread follows the reply while it is pinned to the bottom: a send pins it, the reader's own scroll away from the bottom unpins
/// it, and scrolling back to the bottom pins it again. The keyboard and the growing reply (no scroll of the reader's) never change it.
@MainActor final class ChatPinTests: XCTestCase {
    func testASendPinsAndTheReplyGrowingKeepsItPinned() {
        var pin = ChatPin()
        pin.sent()
        XCTAssertTrue(pin.pinned)
        // the content grows and the keyboard comes and goes: geometry changes with no scroll of the reader's
        pin.geometry(atBottom: false)
        pin.geometry(atBottom: true)
        pin.geometry(atBottom: false)
        XCTAssertTrue(pin.pinned, "only the reader's own scroll unpins")
    }

    func testScrollingUpUnpinsAndBackToTheBottomPinsAgain() {
        var pin = ChatPin()
        pin.sent()
        pin.phase(.interacting); pin.geometry(atBottom: false); pin.phase(.decelerating); pin.phase(.idle)
        XCTAssertFalse(pin.pinned, "the reader scrolled up")
        pin.geometry(atBottom: false)
        XCTAssertFalse(pin.pinned, "and the reply growing does not pin it again")
        pin.phase(.interacting); pin.geometry(atBottom: true); pin.phase(.idle)
        XCTAssertTrue(pin.pinned, "back at the bottom: pinned")
    }

    func testAFlickThatEndsAtTheBottomPins() {
        var pin = ChatPin()
        pin.phase(.interacting); pin.geometry(atBottom: false)
        pin.phase(.decelerating); pin.geometry(atBottom: true); pin.phase(.idle)
        XCTAssertTrue(pin.pinned)
    }

    func testTheAppsOwnScrollDoesNotUnpin() {
        var pin = ChatPin()
        pin.sent()
        pin.phase(.animating); pin.geometry(atBottom: false); pin.phase(.idle)
        XCTAssertTrue(pin.pinned, "a scroll the app makes is not the reader's")
    }

    func testASendAfterScrollingUpPinsAgain() {
        var pin = ChatPin()
        pin.phase(.interacting); pin.geometry(atBottom: false); pin.phase(.idle)
        XCTAssertFalse(pin.pinned)
        pin.sent()
        XCTAssertTrue(pin.pinned)
    }
}
