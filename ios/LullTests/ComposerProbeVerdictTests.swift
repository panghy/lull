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

    /// TF43 iPad button sends ("failed missed-commit 0/38 ... skip 1 (sent 0 ran 0 via frame)" x3, deterministic): the first tick after
    /// the send found the field already empty and the work not run. That alone does not prove the empty box was committed before the
    /// work (the work can resume at that very tick, before a commit). With "commit ran 0" it is proven: the observer runs right after
    /// Core Animation's commit, and the work had not run by then. That is a pass; anything less stays inconclusive.
    func testAMissedCommitPassesOnlyWhenTheWorkHadNotRunAtTheCommit() {
        XCTAssertEqual(ProbeVerdict.judge("failed missed-commit 0/38 early - first 65ms gap 250ms skip 1 (sent 0 ran 0 via frame; commit ran 0) armed aw@7.1"), .pass)
        for mark in ["failed missed-commit 0/38 early - first 65ms gap 250ms skip 1 (sent 0 ran 0 via frame; commit ran 1) armed bw",
                     "failed missed-commit 0/38 early - first 65ms gap 250ms skip 1 (sent 0 ran 0 via frame)",
                     "failed missed-commit 0/38 early - first 65ms gap 250ms skip 1 (sent 1 ran 0 via frame; commit ran 0)"] {
            guard case .retry = ProbeVerdict.judge(mark) else { XCTFail("inconclusive: \(mark)"); continue }
        }
        // "commit ran 1" is not the skipped tick's "ran 1": it does not fail on its own
        guard case .retry = ProbeVerdict.judge("failed missed-commit 0/20 early - first 65ms gap 20ms skip 1 (sent 0 ran 0 via fallback; commit ran 1)")
        else { return XCTFail("commit ran 1 alone is inconclusive") }
        // stale frames after the commit fail first
        guard case .fail = ProbeVerdict.judge("failed missed-commit 2/38 early - first 65ms gap 250ms skip 1 (sent 0 ran 0 via frame; commit ran 0)")
        else { return XCTFail("stale frames fail") }
        // and the LUL-60 ordering at the skipped tick fails, with any commit
        guard case .fail = ProbeVerdict.judge("failed missed-commit 0/38 early - first 65ms gap 250ms skip 1 (sent 0 ran 1 via frame; commit ran 1)")
        else { return XCTFail("ran 1 via frame fails") }
    }

    /// Frames counted after the commit that still showed the sent text prove it, whether or not frame 0 was seen: a failure.
    func testAMissedCommitWithStaleFramesFails() {
        guard case .fail(let why) = ProbeVerdict.judge("failed missed-commit 3/20 early - first 244ms gap 169ms skip 1 (sent 0 ran 0)")
        else { return XCTFail("stale frames after a missed commit fail") }
        XCTAssertTrue(why.contains("3 of 20"), why)
    }

    /// A skip diagnosis that is there but cannot be read fails closed, never a retry (it could hide "ran 1").
    func testAnUnreadableSkipDiagnosisFails() {
        guard case .fail(let why) = ProbeVerdict.judge("failed missed-commit 0/20 early - first 40ms gap 90ms skip 1 (sent 0 ran 1 via weird; commit ran 1) armed bw")
        else { return XCTFail("an unreadable diagnosis fails") }
        XCTAssertTrue(why.contains("unreadable probe diagnosis"), why)
    }

    /// TF43 rerun: the UI test splits the trace on "," (ChatTrace joins its steps with it), so a mark must come back whole: full marks
    /// in the app's format, joined as the trace joins them, split as the UI test splits them, then judged.
    func testFullMarksRoundTripThroughTheTraceSplit() {
        let marks = [
            "composer1:0/22 early 0 first 18ms gap 33ms skip 0 armed bw",
            "composer2:failed missed-commit 0/38 early - first 65ms gap 250ms skip 1 (sent 0 ran 0 via frame; commit ran 0) armed aw",
            "composer3:failed missed-commit 0/17 early - first 423ms gap 82ms skip 2 (sent 0 ran 0 via frame; commit ran 1) armed bw",
            "composer4:failed missed-commit 0/20 early - first 40ms gap 90ms skip 1 (sent 0 ran 1 via frame; commit ran 1) armed bw",
        ]
        let trace = (["send@1.00", "kb-show@1.10"] + marks.enumerated().map { "\($1)@\(2 + $0).00" }).joined(separator: ",")
        let steps = ProbeVerdict.traceSteps(trace)
        for (i, mark) in marks.enumerated() {
            let key = "composer\(i + 1):"
            let step = steps.first { $0.hasPrefix(key) }
            XCTAssertEqual(step, "\(mark)@\(2 + i).00", "the mark came back whole")
        }
        func judged(_ i: Int) -> ProbeVerdict {
            let key = "composer\(i):"
            return ProbeVerdict.judge(String(steps.first { $0.hasPrefix(key) }!.dropFirst(key.count)))
        }
        XCTAssertEqual(judged(1), .pass)
        XCTAssertEqual(judged(2), .pass, "a missed commit with the order proven")
        XCTAssertTrue(judged(3).retrying, "commit ran 1: inconclusive")
        guard case .fail = judged(4) else { return XCTFail("ran 1 via frame fails") }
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
