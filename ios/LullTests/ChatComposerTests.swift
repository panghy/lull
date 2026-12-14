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
}
