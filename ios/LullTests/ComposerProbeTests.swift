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
        count.committed(text: "", ran: false)
        XCTAssertTrue(count.tick(text: ""))
        XCTAssertEqual(count.frames, 2, "the commit's own frame and one tick")
        XCTAssertEqual(count.stale, 0, "the skipped tick is never a frame showing the sent text")
        // but a tick came before the commit observer: frame 0 was not seen at the commit, so the probe cannot judge (LUL-80, TF43)
        XCTAssertTrue(count.missedCommit)
        XCTAssertTrue(count.failed)
        XCTAssertNil(count.early, "never judged at a later frame")
    }

    /// After the commit a frame that still shows the sent text counts, as before (the LUL-60 bug stays caught).
    func testATickAfterTheCommitStillShowingTheSentTextCounts() {
        var count = ComposerProbe.Count(sent: "q1 is the teh")
        count.committed(text: "", ran: false)
        XCTAssertTrue(count.tick(text: "q1 is the teh"))
        XCTAssertTrue(count.tick(text: ""))
        XCTAssertEqual(count.frames, 3)
        XCTAssertEqual(count.stale, 1)
        XCTAssertEqual(count.skipped, 0)
    }

    /// An empty send never counts as stale (every text "contains" the empty string).
    func testAnEmptySentTextIsNeverStale() {
        var count = ComposerProbe.Count(sent: "  ")
        count.committed(text: "", ran: false)
        XCTAssertTrue(count.tick(text: "anything"))
        XCTAssertEqual(count.stale, 0)
    }

    /// The commit's own frame (C0, what the send's turn drew) counts as frame 0: a C0 still showing the sent text is caught.
    func testTheCommitsOwnFrameIsFrameZero() {
        var count = ComposerProbe.Count(sent: "q2 is the feedin")
        count.committed(text: "q2 is the feedin", ran: false)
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
        // a commit after those ticks still fails: its frame came after frames the probe did not judge
        count.committed(text: "", ran: false)
        XCTAssertTrue(count.failed)
        XCTAssertEqual(count.result, "failed missed-commit 0/1")
        var clean = ComposerProbe.Count(sent: "q3 is the wakign")
        clean.committed(text: "", ran: false)
        XCTAssertFalse(clean.failed)
        XCTAssertEqual(clean.result, "0/1")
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

    /// TF43 (iPad, 26.5, load 142): "composer4:0/20 early 1 first 244ms gap 169ms skip 1". A display-link tick came before the
    /// commit observer, which ran 244 ms in, after the send's work (which waits for one display-link tick) had run: "early" was judged
    /// at a late point, not at the commit's frame. Now "early" is judged only at the commit, and only when no tick came before it; a
    /// missed commit frame reports "failed missed-commit ..." with early "-", never "early 1".
    func testAMissedCommitFrameFailsAndNeverJudgesEarly() {
        var count = ComposerProbe.Count(sent: "q3 is the wakign")
        count.tick(text: "", ran: false)
        count.committed(text: "", ran: true)
        for _ in 0..<19 { count.tick(text: "", ran: true) }
        XCTAssertEqual(count.frames, 20)
        XCTAssertEqual(count.stale, 0)
        XCTAssertNil(count.early)
        XCTAssertEqual(count.earlyText, "-")
        XCTAssertTrue(count.failed)
        XCTAssertEqual(count.result, "failed missed-commit 0/20")
        XCTAssertNil(ComposerProbe.Count.parse(count.result), "a test reading it fails, with the reason in the mark")
        // what the skipped tick saw, for the diagnosis: the sent text in the view (1/0) and whether the send's work had run (1/0)
        XCTAssertEqual(count.skipText, "skip 1 (sent 0 ran 0 via -; commit ran 1)", "the work had not resumed at the skipped tick")
        count.resumed(byFrame: true)
        XCTAssertEqual(count.skipText, "skip 1 (sent 0 ran 0 via frame; commit ran 1)")
    }

    /// How OneFrame resumed the send's work (by a frame, or its 250 ms fallback) goes with the skipped tick's diagnosis: "ran 1" is
    /// the LUL-60 ordering unless the fallback resumed the work (ChatComposerUITests' ProbeVerdict).
    func testTheSkipDiagnosisSaysHowTheSendsWorkResumed() {
        var frame = ComposerProbe.Count(sent: "q5 is the bedtiem")
        frame.resumed(byFrame: true)
        frame.tick(text: "", ran: true)
        frame.committed(text: "", ran: true)
        XCTAssertEqual(frame.skipText, "skip 1 (sent 0 ran 1 via frame; commit ran 1)")
        var fallback = ComposerProbe.Count(sent: "q5 is the bedtiem")
        fallback.tick(text: "q5 is the bedtiem", ran: false)
        fallback.resumed(byFrame: false)
        fallback.tick(text: "", ran: true)
        XCTAssertEqual(fallback.skipText, "skip 2 (sent 1 ran 0 via fallback)", "the first skipped tick's, with how the work resumed; no commit yet")
        var judged = ComposerProbe.Count(sent: "q5 is the bedtiem")
        judged.committed(text: "", ran: false)
        judged.resumed(byFrame: true)
        XCTAssertEqual(judged.skipText, "skip 0", "nothing skipped: nothing to diagnose")
    }

    /// Judged at the commit's frame, when no tick came first: the send's work had run or not by then.
    func testEarlyIsJudgedAtTheCommitFrame() {
        var on = ComposerProbe.Count(sent: "q0 is the napp")
        on.committed(text: "", ran: false)
        on.tick(text: "", ran: true)
        XCTAssertEqual(on.early, false, "judged at the commit, not at the later tick where the work had run")
        XCTAssertEqual(on.earlyText, "0")
        XCTAssertEqual(on.result, "0/2")
        XCTAssertEqual(on.skipText, "skip 0")
        var late = ComposerProbe.Count(sent: "q0 is the napp")
        late.committed(text: "", ran: true)
        XCTAssertEqual(late.early, true, "the send's work ran before the commit: a real LUL-60 early")
        XCTAssertEqual(late.result, "0/1")
    }

    /// TF43 iPad button sends: the commit observer missed the commit, yet whether the send's work had run when the observer did
    /// fire ("commit ran") is still recorded: with ran 0 there, that commit (Core Animation's, just before the observer) held the empty
    /// box before the work.
    func testAMissedCommitStillRecordsWhetherTheWorkHadRunAtTheObserver() {
        var count = ComposerProbe.Count(sent: "q2 is the feedin")
        count.tick(text: "", ran: false)
        count.resumed(byFrame: true)
        count.committed(text: "", ran: false)
        XCTAssertTrue(count.missedCommit)
        XCTAssertEqual(count.ranAtCommit, false)
        XCTAssertNil(count.early, "still not judged as early: frame 0 was missed")
        XCTAssertEqual(count.skipText, "skip 1 (sent 0 ran 0 via frame; commit ran 0)")
    }

    /// TF43 rerun: a "," inside the mark ("via frame, commit ran 0") was cut by the trace, which joins its steps with ",", and the UI
    /// test read "(sent 0 ran 0 via frame" (unreadable). A full mark, every field set, goes through ChatTrace and back whole.
    func testAFullMarkRoundTripsThroughTheTrace() {
        var count = ComposerProbe.Count(sent: "q2 is the feedin")
        count.tick(text: "", ran: false)
        count.resumed(byFrame: true)
        count.committed(text: "", ran: false)
        for _ in 0..<5 { count.tick(text: "", ran: true) }
        let mark = count.mark(index: 3, firstMs: 61, maxGapMs: 165, armedBy: "aw")
        XCTAssertEqual(mark, "composer3:failed missed-commit 0/6 early - first 61ms gap 165ms skip 1 (sent 0 ran 0 via frame; commit ran 0) armed aw")
        XCTAssertFalse(mark.contains(","), "the trace's delimiter")
        let trace = ChatTrace(enabled: true, foldDiag: false)
        trace.probe(mark)
        trace.probe(mark)
        let steps = trace.focusText.split(separator: ",").map(String.init)
        XCTAssertEqual(steps.count, 2)
        XCTAssertTrue(steps.allSatisfy { $0.hasPrefix(mark + "@") }, "\(steps)")
    }

    /// The probe arms after the send's turn: not in the same turn, but once the main run loop has gone round (past its commit).
    func testItArmsAfterTheSendsTurnNotInIt() {
        var armed = false
        var how = ""
        ComposerProbe.afterCommit { activity in armed = true; how = activity }
        XCTAssertFalse(armed, "not in the send's own turn")
        let end = Date().addingTimeInterval(2)
        while !armed && Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(armed, "armed once the run loop went round")
        XCTAssertTrue(["bw", "aw"].contains(how), "before waiting, or after waiting when added during a before-waiting callout: \(how)")
    }

    /// TF43 button sends: a gesture's action runs inside UIKit's before-waiting observer (order ~0). A probe started there is not
    /// called in that pass; it arms after the wait ("aw"), ahead of the next frame's display-link callbacks, never a pass later.
    func testStartedInsideABeforeWaitingCalloutItArmsAfterTheWait() {
        var how: String?
        let gesture = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 0) { _, _ in
            MainActor.assumeIsolated { ComposerProbe.afterCommit { how = $0 } }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), gesture, .commonModes)
        let end = Date().addingTimeInterval(2)
        while how == nil && Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        CFRunLoopObserverInvalidate(gesture)
        XCTAssertEqual(how, "aw", "armed by the after-waiting that follows the callout's pass")
    }

    /// A tap can leave the main run loop in UIKit's tracking mode for the commit's pass: the observer is in the common modes, so it
    /// fires there too, and in a mode joined to the common set after it was added (LUL-80, TF43 button sends).
    func testItArmsInTheTrackingModeAndInAnyCommonMode() {
        for mode in [RunLoop.Mode.tracking, RunLoop.Mode("LullProbeTestMode")] {
            var armed = false
            ComposerProbe.afterCommit { _ in armed = true }
            if mode.rawValue == "LullProbeTestMode" { CFRunLoopAddCommonMode(CFRunLoopGetMain(), CFRunLoopMode(mode.rawValue as CFString)) }
            // a timer keeps the mode's run loop from returning at once for want of sources
            let keep = Timer(timeInterval: 0.01, repeats: true) { _ in }
            RunLoop.main.add(keep, forMode: mode)
            let end = Date().addingTimeInterval(2)
            while !armed && Date() < end { RunLoop.main.run(mode: mode, before: Date().addingTimeInterval(0.05)) }
            keep.invalidate()
            XCTAssertTrue(armed, "armed while the main run loop runs in \(mode.rawValue)")
        }
    }
}
#endif
