import XCTest
@testable import Lull

/// The chat composer: the keyboard's return (shown as Send) sends instead of adding a line; a pasted or Shift+Return newline stays.
@MainActor final class ChatComposerTests: XCTestCase {
    func testAReturnTypedAtTheEndOrInTheMiddleIsASend() {
        XCTAssertEqual(ChatComposer.returnPressed(old: "hello", new: "hello\n"), "hello")
        XCTAssertEqual(ChatComposer.returnPressed(old: "hello", new: "hel\nlo"), "hello", "the cursor was in the middle")
        XCTAssertEqual(ChatComposer.returnPressed(old: "", new: "\n"), "", "an empty field: nothing to send, and no blank line")
    }

    /// Return applies a pending autocorrection and then types the new line: both can arrive as one change.
    func testAReturnThatAlsoAppliesAnAutocorrectionIsASend() {
        XCTAssertEqual(ChatComposer.returnPressed(old: "teh", new: "the\n"), "the")
        XCTAssertEqual(ChatComposer.returnPressed(old: "im", new: "I'm\n"), "I'm")
        XCTAssertEqual(ChatComposer.returnPressed(old: "is teh nap ok", new: "is the\n nap ok"), "is the nap ok", "in the middle")
        XCTAssertEqual(ChatComposer.returnPressed(old: "line one\nim", new: "line one\nI'm\n"), "line one\nI'm", "after a kept line")
    }

    func testOtherChangesAreNotASend() {
        XCTAssertNil(ChatComposer.returnPressed(old: "hello", new: "hello!"), "a letter")
        XCTAssertNil(ChatComposer.returnPressed(old: "hello", new: "hello\nthere"), "a paste of several characters")
        XCTAssertNil(ChatComposer.returnPressed(old: "hello\n", new: "hello"), "a deletion")
        XCTAssertNil(ChatComposer.returnPressed(old: "a", new: "ab"))
        XCTAssertNil(ChatComposer.returnPressed(old: "hi", new: "hi\nthere\nyou"), "a paste of several lines")
        XCTAssertNil(ChatComposer.returnPressed(old: "hi", new: "hi\n\n"), "two new lines at once")
        XCTAssertNil(ChatComposer.returnPressed(old: "teh", new: "the"), "an autocorrection alone")
        XCTAssertNil(ChatComposer.returnPressed(old: "hello", new: "hello world\n"), "a paste or dictation ending in a new line")
        XCTAssertNil(ChatComposer.returnPressed(old: "", new: "copied line\n"), "a pasted line into an empty field")
    }

    /// A hardware Shift+Return lets exactly one new line through; the next return sends again.
    func testShiftReturnLetsOneNewLineThroughOnce() {
        var gate = ChatComposer.ReturnGate()
        gate.allowNewline()
        XCTAssertNil(gate.change(old: "hello", new: "hello\n"), "kept as a line")
        XCTAssertEqual(gate.change(old: "hello\nthere", new: "hello\nthere\n"), "hello\nthere", "the next return sends")
        XCTAssertEqual(gate.change(old: "a", new: "a\n"), "a", "and the one after")
    }

    /// The allowance is for the next change only: a letter typed after Shift (with no new line) uses it up.
    func testTheShiftReturnAllowanceIsUsedByTheNextChange() {
        var gate = ChatComposer.ReturnGate()
        gate.allowNewline()
        XCTAssertNil(gate.change(old: "a", new: "ab"))
        XCTAssertEqual(gate.change(old: "ab", new: "ab\n"), "ab")
    }

    /// While an input method is composing (marked text), a hardware Return confirms the text and must not send.
    func testAHardwareReturnDoesNotSendWhileComposing() {
        XCTAssertEqual(ChatComposer.hardwareReturn(shift: false, composing: false), .send)
        XCTAssertEqual(ChatComposer.hardwareReturn(shift: true, composing: false), .newLine)
        XCTAssertEqual(ChatComposer.hardwareReturn(shift: false, composing: true), .passThrough)
        XCTAssertEqual(ChatComposer.hardwareReturn(shift: true, composing: true), .passThrough)
    }

    /// A text view with marked text (an input method composing) reads as composing.
    func testMarkedTextReadsAsComposing() {
        let tv = UITextView()
        XCTAssertFalse(ChatComposer.composing(tv))
        tv.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertTrue(ChatComposer.composing(tv))
        tv.unmarkText()
        XCTAssertFalse(ChatComposer.composing(tv))
        XCTAssertFalse(ChatComposer.composing(nil))
    }

    func testOnlyTextWithSomethingInItSends() {
        XCTAssertFalse(ChatComposer.canSend("   ", busy: false))
        XCTAssertFalse(ChatComposer.canSend(" \n \n", busy: false), "newlines are blank too")
        XCTAssertFalse(ChatComposer.canSend("hi", busy: true), "a reply is on its way")
        XCTAssertTrue(ChatComposer.canSend(" hi ", busy: false))
    }

    /// LUL-62: the hold takes the focus back once. A second loss (a long-pressed message's Copy menu) ends it, so the field and the menu
    /// never fight over the keyboard (that froze the app on the iOS 26.5 simulator under load).
    func testTheFocusHoldTakesTheFocusBackOnceThenLetsGo() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        var hold = ChatComposer.FocusHold()
        XCTAssertFalse(hold.holds(at: t0), "no send yet")
        XCTAssertFalse(hold.takeBack(at: t0))
        hold.start(at: t0)
        XCTAssertTrue(hold.holds(at: t0.addingTimeInterval(1)))
        XCTAssertTrue(hold.takeBack(at: t0.addingTimeInterval(0.5)), "the first loss: the field takes the focus back")
        XCTAssertFalse(hold.takeBack(at: t0.addingTimeInterval(0.6)), "the second: it lets go")
        XCTAssertFalse(hold.holds(at: t0.addingTimeInterval(0.7)), "and the hold is over")
        XCTAssertFalse(hold.takeBack(at: t0.addingTimeInterval(0.8)), "for good")
    }

    func testTheFocusHoldLastsTwoSecondsAndEndsOnRequest() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        var hold = ChatComposer.FocusHold()
        hold.start(at: t0)
        XCTAssertFalse(hold.takeBack(at: t0.addingTimeInterval(2.01)), "after two seconds")
        hold.start(at: t0)
        XCTAssertTrue(hold.takeBack(at: t0.addingTimeInterval(1)), "a new send starts a new hold with its one take-back")
        hold.start(at: t0)
        hold.end()   // a tap or scroll on the messages
        XCTAssertFalse(hold.holds(at: t0.addingTimeInterval(0.1)))
        XCTAssertFalse(hold.takeBack(at: t0.addingTimeInterval(0.1)))
    }

    /// LUL-85: the hold covers the send's own frame, not the two seconds after it. Once that frame has passed (`settle`), a loss of
    /// the focus is the person's (the keyboard's hide key, a swipe down, the iPad's hardware-keyboard dismiss): it is never taken back.
    func testTheFocusHoldEndsWithTheSendsFrame() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        var hold = ChatComposer.FocusHold()
        hold.start(at: t0)
        XCTAssertTrue(hold.holds(at: t0), "the send's frame: held")
        hold.settle()
        XCTAssertFalse(hold.holds(at: t0.addingTimeInterval(0.05)), "the frame after the send: over, well inside the old two seconds")
        XCTAssertFalse(hold.lost(at: t0.addingTimeInterval(0.3)), "the hide key just after a send: not a loss to undo")
        XCTAssertFalse(hold.takeBack(at: t0.addingTimeInterval(0.3)), "and the keyboard stays down")
        XCTAssertFalse(hold.takeBack(at: t0.addingTimeInterval(1.5)))
    }

    /// LUL-85: a loss seen inside the send's frame (the send's own, transient) still comes back once, even when the take-back runs
    /// (on the next main-queue turn) after the frame has settled; and still only once (LUL-62).
    func testALossInTheSendsFrameComesBackOnceEvenAfterItSettles() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        var hold = ChatComposer.FocusHold()
        hold.start(at: t0)
        XCTAssertTrue(hold.lost(at: t0.addingTimeInterval(0.01)), "the send's own loss: to take back")
        hold.settle()
        XCTAssertTrue(hold.takeBack(at: t0.addingTimeInterval(0.02)), "taken back though the frame has passed")
        XCTAssertFalse(hold.lost(at: t0.addingTimeInterval(0.03)), "a second loss is never taken back")
        XCTAssertFalse(hold.takeBack(at: t0.addingTimeInterval(0.03)))
    }

    /// LUL-85: the keyboard went down and the field has no focus (the person put it away): a take-back still pending is dropped. A
    /// hardware keyboard attached on the iPad also hides the on-screen keyboard, but the field keeps the focus: that is no dismiss.
    func testTheKeyboardHidingWithTheFieldUnfocusedEndsTheHold() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        var hold = ChatComposer.FocusHold()
        hold.start(at: t0)
        hold.keyboardHid(fieldFocused: true)
        XCTAssertTrue(hold.holds(at: t0.addingTimeInterval(0.01)), "a hardware keyboard attached: the field is still focused, the hold goes on")
        XCTAssertTrue(hold.lost(at: t0.addingTimeInterval(0.01)))
        hold.keyboardHid(fieldFocused: false)
        XCTAssertFalse(hold.holds(at: t0.addingTimeInterval(0.02)))
        XCTAssertFalse(hold.takeBack(at: t0.addingTimeInterval(0.02)), "the pending take-back is dropped: the keyboard stays down")
    }

    /// LUL-85: end() (a tap or scroll on the messages, the page going) drops a pending take-back too.
    func testEndDropsAPendingTakeBack() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        var hold = ChatComposer.FocusHold()
        hold.start(at: t0)
        XCTAssertTrue(hold.lost(at: t0.addingTimeInterval(0.01)))
        hold.end()
        XCTAssertFalse(hold.takeBack(at: t0.addingTimeInterval(0.02)))
        hold.start(at: t0.addingTimeInterval(1))
        XCTAssertTrue(hold.lost(at: t0.addingTimeInterval(1.01)), "the next send starts a new hold")
        XCTAssertTrue(hold.takeBack(at: t0.addingTimeInterval(1.02)))
    }

    /// LUL-60: a send waits one frame (the emptied field drawn) before its work: the wait comes back, and not in the same turn (work
    /// queued on the main actor before the wait runs first).
    func testNextFrameComesBackAfterTheCurrentTurn() async {
        let steps = Steps()
        Task { steps.list.append("turn") }
        let start = Date()
        await ChatComposer.nextFrame()
        steps.list.append("frame")
        XCTAssertEqual(steps.list, ["turn", "frame"], "the current turn (and its drawing) finished first")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1, "one frame, not a stall")
    }

    /// LUL-60: with no frame coming (no display link: the app in the background, the screen off) the wait still ends, at its fallback
    /// (the default, 250 ms).
    func testNextFrameNeverHangs() async {
        let start = Date()
        let byFrame = await ChatComposer.nextFrame(linked: false)
        let waited = Date().timeIntervalSince(start)
        XCTAssertFalse(byFrame, "no frame was asked for: the fallback ended it")
        XCTAssertGreaterThanOrEqual(waited, 0.2, "it waited for the fallback, long enough for a frame to win over a stall")
        // 1 s, not the fallback's own 250 ms, so a loaded Mac does not flake: a hang is what this catches
        XCTAssertLessThan(waited, 1, "and came back, not stuck waiting for a frame")
    }

    /// LUL-60 (Mac run under load): a main thread blocked past the old 50 ms fallback made the fallback and the frame due together, and
    /// the fallback ran first: the send's work ran before the emptied box was drawn. With a display there, the frame ends the wait.
    func testABlockedMainThreadStillWaitsForTheFrame() async {
        // runs once the wait is armed (its link and its fallback set up, synchronously in nextFrame) and the test has suspended. 80 ms:
        // past the old 50 ms fallback (that code fails here), ~170 ms short of the 250 ms one, so a loaded Mac does not flake
        DispatchQueue.main.async { Thread.sleep(forTimeInterval: 0.08) }
        let byFrame = await ChatComposer.nextFrame()
        XCTAssertTrue(byFrame, "an 80 ms stall: the display link's frame, not the fallback, ended the wait")
    }

    /// LUL-60: the send's work starts a frame after the tap, before the store's chatBusy is set. A second tap (or the suggestion chip) in
    /// that frame sends nothing; once the store has the first send, its own busy flag takes over.
    func testADoubleTapSendsOnce() {
        var gate = ChatComposer.SendGate()
        XCTAssertTrue(gate.open)
        XCTAssertTrue(gate.start(epoch: 3), "the first tap sends")
        XCTAssertFalse(gate.open, "Send and the chip are off until the frame")
        XCTAssertFalse(gate.start(epoch: 3), "a second tap in the same frame sends nothing")
        XCTAssertTrue(gate.finish(epoch: 3), "the frame passed: the first send goes ahead")
        XCTAssertTrue(gate.open)
        XCTAssertTrue(gate.start(epoch: 3), "the next message can be sent")
    }

    /// LUL-60: a switch to another baby (or a sign-out) during that frame: the message is not sent to the baby now on screen.
    func testASendStartedBeforeABabySwitchIsDropped() {
        var gate = ChatComposer.SendGate()
        XCTAssertTrue(gate.start(epoch: 3))
        XCTAssertFalse(gate.finish(epoch: 4), "the epoch moved on: dropped")
        XCTAssertTrue(gate.open, "and the gate is open for the new baby")
        XCTAssertTrue(gate.start(epoch: 4))
    }
}

/// Order of steps on the main actor (testNextFrameComesBackAfterTheCurrentTurn).
@MainActor private final class Steps {
    var list: [String] = []
}
