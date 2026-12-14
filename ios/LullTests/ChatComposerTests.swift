import XCTest
@testable import Lull

/// The chat composer: the keyboard's return (shown as Send) sends instead of adding a line; a pasted or Shift+Return newline stays.
@MainActor final class ChatComposerTests: XCTestCase {
    func testAReturnTypedAtTheEndOrInTheMiddleIsASend() {
        XCTAssertEqual(ChatComposer.returnPressed(old: "hello", new: "hello\n"), "hello")
        XCTAssertEqual(ChatComposer.returnPressed(old: "hello", new: "hel\nlo"), "hello", "the cursor was in the middle")
        XCTAssertEqual(ChatComposer.returnPressed(old: "", new: "\n"), "", "an empty field: nothing to send, and no blank line")
    }

    func testOtherChangesAreNotASend() {
        XCTAssertNil(ChatComposer.returnPressed(old: "hello", new: "hello!"), "a letter")
        XCTAssertNil(ChatComposer.returnPressed(old: "hello", new: "hello\nthere"), "a paste of several characters")
        XCTAssertNil(ChatComposer.returnPressed(old: "hello\n", new: "hello"), "a deletion")
        XCTAssertNil(ChatComposer.returnPressed(old: "a", new: "ab"))
    }

    func testOnlyTextWithSomethingInItSends() {
        XCTAssertFalse(ChatComposer.canSend("   ", busy: false))
        XCTAssertFalse(ChatComposer.canSend(" \n \n", busy: false), "newlines are blank too")
        XCTAssertFalse(ChatComposer.canSend("hi", busy: true), "a reply is on its way")
        XCTAssertTrue(ChatComposer.canSend(" hi ", busy: false))
    }
}
