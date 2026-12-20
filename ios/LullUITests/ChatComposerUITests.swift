import XCTest

/// The chat composer: the keyboard's Send key sends, the send button is as tall as a one-line field (and stays at the bottom as the
/// field grows), and the field keeps focus after a send.
final class ChatComposerUITests: XCTestCase {
    @MainActor func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_SHEET": "chat"]
        app.launch()
        return app
    }
    @MainActor func input(_ app: XCUIApplication) -> XCUIElement {
        let f = app.textFields["chatInput"]
        return f.exists ? f : app.textViews["chatInput"]
    }
    @MainActor func sent(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'parentText' AND label CONTAINS %@", text)).firstMatch
    }
    @MainActor func hasFocus(_ e: XCUIElement) -> Bool { (e.value(forKey: "hasKeyboardFocus") as? Bool) ?? false }
    /// Focus within a few seconds (the first launch after an install can be slow to settle the keyboard).
    @MainActor func focusSoon(_ app: XCUIApplication) -> Bool {
        let end = Date().addingTimeInterval(3)
        while Date() < end { if hasFocus(input(app)) { return true }; usleep(100_000) }
        return false
    }

    @MainActor func testTheKeyboardsSendKeySends() {
        let app = launch()
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap(); field.typeText("how was the nap")
        field.typeText("\n")   // the keyboard's return key, shown as Send
        XCTAssertTrue(sent(app, "how was the nap").waitForExistence(timeout: 5), "sent")
        XCTAssertFalse(((input(app).value as? String) ?? "").contains("how was the nap"), "the field is empty again, with no new line")
        // an empty field: return sends nothing
        input(app).typeText("\n")
        sleep(1)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "parentText").count, 1)
    }

    /// The field's box is the text with 15 pt above and below (ChatView's padding): one line makes a 52 pt box.
    let fieldPadding: CGFloat = 15

    @MainActor func testTheSendButtonIsAsTallAsAOneLineFieldAndStaysAtTheBottom() {
        let app = launch()
        let send = app.buttons["chatSend"]
        XCTAssertTrue(input(app).waitForExistence(timeout: 10))
        let text = input(app).frame
        let box = text.insetBy(dx: 0, dy: -fieldPadding)
        // 52 pt against a 50 pt measured box: exactly at the 2 pt edge, so a float's rounding (52.0000015, the disabled look) tipped it over
        XCTAssertEqual(send.frame.height, box.height, accuracy: 2.5, "send \(send.frame) one-line field \(box)")
        XCTAssertEqual(send.frame.maxY, box.maxY, accuracy: 2, "bottom aligned")
        // three lines or more (a hardware Shift+Return is not available here: long text wraps). Four repeats: on the
        // iPad's wider field two repeats wrap to only two lines, so the field grew 19 pt, not 20 (LUL-62 baseline, 69 vs 70)
        input(app).tap(); input(app).typeText(String(repeating: "Is a long nap after a short night fine for him today? ", count: 4))
        sleep(1)
        let grown = input(app).frame.insetBy(dx: 0, dy: -fieldPadding)
        XCTAssertGreaterThan(grown.height, box.height + 20, "the field grew")
        XCTAssertEqual(send.frame.height, box.height, accuracy: 2, "the button keeps the one-line height")
        XCTAssertEqual(send.frame.maxY, grown.maxY, accuracy: 2, "and stays at the bottom")
    }

    @MainActor func testTheFieldKeepsFocusAfterASend() {
        let app = launch()
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap(); field.typeText("first")
        app.buttons["chatSend"].tap()
        XCTAssertTrue(sent(app, "first").waitForExistence(timeout: 5))
        XCTAssertTrue(focusSoon(app), "still focused after the button")
        input(app).typeText("second")
        input(app).typeText("\n")   // the return key on its own, as on a keyboard (one call can arrive as a paste of "d\n")
        XCTAssertTrue(sent(app, "second").waitForExistence(timeout: 8))
        XCTAssertTrue(focusSoon(app), "still focused after the keyboard's Send")
    }

    /// The two seconds of kept focus after a send end at once on a tap on the messages: the keyboard goes away and stays away.
    @MainActor func testATapOnTheMessagesJustAfterASendPutsTheKeyboardAway() {
        let app = launch()
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap(); field.typeText("first")
        app.buttons["chatSend"].tap()
        XCTAssertTrue(sent(app, "first").waitForExistence(timeout: 5))
        XCTAssertTrue(focusSoon(app))
        // within the two seconds, near the top of the thread (its centre may hold a message)
        app.descendants(matching: .any)["chatScroll"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 24)).tap()
        sleep(3)
        XCTAssertFalse(hasFocus(input(app)), "the tap put the keyboard away, and the hold did not bring it back")
        XCTAssertEqual(app.keyboards.count, 0)
    }
}
