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
        count.committed(text: "")
        XCTAssertTrue(count.tick(text: ""))
        XCTAssertEqual(count.frames, 2, "the commit's own frame and one tick")
        XCTAssertEqual(count.stale, 0, "every drawn frame was empty")
    }

    /// After the commit a frame that still shows the sent text counts, as before (the LUL-60 bug stays caught).
    func testATickAfterTheCommitStillShowingTheSentTextCounts() {
        var count = ComposerProbe.Count(sent: "q1 is the teh")
        count.committed(text: "")
        XCTAssertTrue(count.tick(text: "q1 is the teh"))
        XCTAssertTrue(count.tick(text: ""))
        XCTAssertEqual(count.frames, 3)
        XCTAssertEqual(count.stale, 1)
        XCTAssertEqual(count.skipped, 0)
    }

    /// An empty send never counts as stale (every text "contains" the empty string).
    func testAnEmptySentTextIsNeverStale() {
        var count = ComposerProbe.Count(sent: "  ")
        count.committed(text: "")
        XCTAssertTrue(count.tick(text: "anything"))
        XCTAssertEqual(count.stale, 0)
    }

    /// The commit's own frame (C0, what the send's turn drew) counts as frame 0: a C0 still showing the sent text is caught.
    func testTheCommitsOwnFrameIsFrameZero() {
        var count = ComposerProbe.Count(sent: "q2 is the feedin")
        count.committed(text: "q2 is the feedin")
        XCTAssertEqual(count.frames, 1)
        XCTAssertEqual(count.stale, 1, "the commit drew the sent text")
        XCTAssertEqual(count.result, "1/1")
        XCTAssertTrue(count.tick(text: ""))
        XCTAssertEqual(count.result, "1/2")
    }

    /// No frame counted in the window (the commit never came, or no tick after it) is a failure, never "0/0", which reads as a pass.
    func testNoCountedFrameIsAFailure() {
        var count = ComposerProbe.Count(sent: "q3 is the wakign")
        count.tick(text: "")
        count.tick(text: "")
        XCTAssertEqual(count.frames, 0)
        XCTAssertTrue(count.failed)
        XCTAssertEqual(count.result, "failed 0/0")
        XCTAssertNil(ComposerProbe.Count.parse(count.result), "a test reading it fails")
        count.committed(text: "")
        XCTAssertFalse(count.failed)
        XCTAssertEqual(count.result, "0/1")
    }

    /// What ChatComposerUITests reads from the mark: frames with the sent text and frames, only with at least one frame.
    func testTheResultParsesOnlyWithAFrame() {
        XCTAssertEqual(ComposerProbe.Count.parse("0/60 early 0 first 16ms gap 17ms skip 1")?.stale, 0)
        XCTAssertEqual(ComposerProbe.Count.parse("0/60 early 0 first 16ms gap 17ms skip 1")?.frames, 60)
        XCTAssertEqual(ComposerProbe.Count.parse("1/43 early 0")?.stale, 1)
        XCTAssertNil(ComposerProbe.Count.parse("0/0 early 0"))
        XCTAssertNil(ComposerProbe.Count.parse("failed 0/0 early 0"))
        XCTAssertNil(ComposerProbe.Count.parse("x/3"))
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
