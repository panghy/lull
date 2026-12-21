import XCTest
@testable import Lull

#if DEBUG
/// LUL-80: the LUL-60 probe (`ComposerProbe`, debug builds, UI tests only) counts only frames drawn after the send's own run-loop turn
/// committed. In the TF42 gate a display-link tick at 0 ms (the send's own turn, before SwiftUI pushed "" into the text view) read the
/// sent text and failed the test ("composer5:1/43 early 0 first 0ms") although every drawn frame was empty.
@MainActor final class ComposerProbeTests: XCTestCase {
    /// A tick in the send's own turn (before the commit) is not a frame still showing the sent text: it is not counted at all.
    func testATickInTheSendsOwnTurnIsNotCounted() {
        var count = ComposerProbe.Count(sent: "q4 is the sleepi ")
        XCTAssertFalse(count.tick(text: "q4 is the sleepi"), "the send's own turn: the model is \"\" but the view not yet")
        XCTAssertEqual(count.frames, 0)
        XCTAssertEqual(count.stale, 0)
        XCTAssertEqual(count.skipped, 1)
        count.committed()
        XCTAssertTrue(count.tick(text: ""))
        XCTAssertTrue(count.tick(text: ""))
        XCTAssertEqual(count.frames, 2)
        XCTAssertEqual(count.stale, 0, "every drawn frame was empty")
    }

    /// After the commit a frame that still shows the sent text counts, as before (the LUL-60 bug stays caught).
    func testATickAfterTheCommitStillShowingTheSentTextCounts() {
        var count = ComposerProbe.Count(sent: "q1 is the teh")
        count.committed()
        XCTAssertTrue(count.tick(text: "q1 is the teh"))
        XCTAssertTrue(count.tick(text: ""))
        XCTAssertEqual(count.frames, 2)
        XCTAssertEqual(count.stale, 1)
        XCTAssertEqual(count.skipped, 0)
    }

    /// An empty send never counts as stale (every text "contains" the empty string).
    func testAnEmptySentTextIsNeverStale() {
        var count = ComposerProbe.Count(sent: "  ")
        count.committed()
        XCTAssertTrue(count.tick(text: "anything"))
        XCTAssertEqual(count.stale, 0)
    }

    /// The probe arms after the send's turn: not in the same turn, but once the main run loop has gone round (past its commit).
    func testItArmsAfterTheSendsTurnNotInIt() {
        var armed = false
        ComposerProbe.afterCommit { armed = true }
        XCTAssertFalse(armed, "not in the send's own turn")
        let end = Date().addingTimeInterval(2)
        while !armed && Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(armed, "armed once the run loop went round")
    }
}
#endif
