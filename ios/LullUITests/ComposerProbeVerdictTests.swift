import XCTest

/// How ChatComposerUITests reads the LUL-60 probe's mark (LUL-80, TF43). No app: the decision logic only.
final class ComposerProbeVerdictTests: XCTestCase {
    func testAJudgedSendThatStayedEmptyAndDrewFirstPasses() {
        XCTAssertEqual(ProbeVerdict.judge("0/20 early 0 first 16ms gap 17ms skip 0@3.21"), .pass)
    }

    func testAJudgedSendFailsOnAStaleFrameOrEarlyWork() {
        guard case .fail(let stale) = ProbeVerdict.judge("1/43 early 0 first 16ms gap 17ms skip 0") else { return XCTFail("stale") }
        XCTAssertTrue(stale.contains("still showing the sent text"), stale)
        guard case .fail(let early) = ProbeVerdict.judge("0/20 early 1 first 16ms gap 169ms skip 0") else { return XCTFail("early") }
        XCTAssertTrue(early.contains("ran before the empty box was drawn"), early)
    }

    /// TF43: the commit's frame missed: the probe could not judge, so that send is retried; what the skipped tick saw is kept.
    func testAMissedCommitIsInconclusive() {
        XCTAssertEqual(ProbeVerdict.judge("failed missed-commit 0/20 early - first 244ms gap 169ms skip 1 (sent 0 ran 0 via frame)@5.02"),
                       .retry("failed missed-commit 0/20 early - first 244ms gap 169ms skip 1 (sent 0 ran 0 via frame)"))
        // TF42's tick: the sent text still in the view before SwiftUI pushed "", the send's work not run yet: not the LUL-60 ordering
        guard case .retry = ProbeVerdict.judge("failed missed-commit 0/43 early - first 20ms gap 17ms skip 1 (sent 1 ran 0)") else {
            return XCTFail("sent 1 ran 0 is inconclusive")
        }
        guard case .retry = ProbeVerdict.judge("failed 0/0 early - first 0ms gap 0ms skip 3 (sent 0 ran 0 via -)") else {
            return XCTFail("no frame at all is inconclusive")
        }
    }

    /// "ran 1" at the first skipped tick: the send's work ran before any frame after the send, the LUL-60 ordering, whatever "sent"
    /// says. A failure, never a retry, unless the work was resumed by OneFrame's 250 ms fallback (no frame came in that time).
    func testASkippedTickAfterTheWorkFailsUnlessTheFallbackResumedIt() {
        for mark in ["failed missed-commit 0/20 early - first 244ms gap 169ms skip 1 (sent 1 ran 1 via frame)",
                     "failed missed-commit 0/20 early - first 244ms gap 169ms skip 1 (sent 0 ran 1 via frame)",
                     "failed missed-commit 0/20 early - first 244ms gap 169ms skip 1 (sent 0 ran 1 via -)",
                     "failed missed-commit 0/20 early - first 244ms gap 169ms skip 1 (sent 0 ran 1)"] {
            guard case .fail(let why) = ProbeVerdict.judge(mark) else { XCTFail("fails: \(mark)"); continue }
            XCTAssertTrue(why.contains("ran 1"), why)
        }
        guard case .retry = ProbeVerdict.judge("failed missed-commit 0/20 early - first 260ms gap 169ms skip 2 (sent 0 ran 1 via fallback)")
        else { return XCTFail("ran 1 via the fallback is inconclusive") }
        guard case .retry = ProbeVerdict.judge("failed missed-commit 0/43 early - first 20ms gap 17ms skip 1 (sent 1 ran 0 via frame)")
        else { return XCTFail("the TF42 tick (sent 1 ran 0) is inconclusive") }
    }

    /// Frames counted after the commit that still showed the sent text prove it, whether or not frame 0 was seen: a failure.
    func testAMissedCommitWithStaleFramesFails() {
        guard case .fail(let why) = ProbeVerdict.judge("failed missed-commit 3/20 early - first 244ms gap 169ms skip 1 (sent 0 ran 0)")
        else { return XCTFail("stale frames after a missed commit fail") }
        XCTAssertTrue(why.contains("3 of 20"), why)
    }

    func testAnUnreadableMarkFails() {
        guard case .fail = ProbeVerdict.judge("garbage") else { return XCTFail("unreadable") }
        guard case .fail = ProbeVerdict.judge("0/0 early 0 first 0ms gap 0ms skip 0") else { return XCTFail("0/0 without failed") }
    }

    /// A send step: up to 3 attempts; a pass or a failure ends it; 3 inconclusive attempts fail it.
    func testASendStepRetriesAnInconclusiveAttemptUpToThreeTimes() {
        let missed = ProbeVerdict.retry("failed missed-commit 0/20 early - skip 1 (sent 0 ran 0)")
        XCTAssertEqual(ProbeVerdict.step([missed]), missed, "try again")
        XCTAssertEqual(ProbeVerdict.step([missed, .pass]), .pass)
        XCTAssertEqual(ProbeVerdict.step([missed, missed, .pass]), .pass)
        guard case .fail(let three) = ProbeVerdict.step([missed, missed, missed]) else { return XCTFail("3 inconclusive fail") }
        XCTAssertTrue(three.contains("could not judge, 3 times"), three)
        XCTAssertEqual(ProbeVerdict.step([missed, .fail("stale")]), .fail("stale"))
        XCTAssertTrue(ProbeVerdict.step([missed]).retrying)
        XCTAssertFalse(ProbeVerdict.step([missed, missed, missed]).retrying)
    }
}
