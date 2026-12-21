import XCTest

/// The one suggested follow-up above the composer: the default on an empty thread, the server's after a reply, hidden while typing and
/// while a reply streams, and a tap sends it.
final class ChatSuggestionUITests: XCTestCase {
    @MainActor func launch(_ extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_SHEET": "chat"].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func chip(_ app: XCUIApplication) -> XCUIElement { app.buttons["chatSuggestion"] }

    @MainActor func testTheDefaultThenTheServersSuggestionAndATapSendsIt() {
        let app = launch()
        let c = chip(app)
        XCTAssertTrue(c.waitForExistence(timeout: 10), "the default on an empty thread")
        XCTAssertEqual(c.label, "What can you do?", "the visible text, for Voice Control")
        XCTAssertFalse(app.buttons["chip.teething"].exists, "no fixed chips")
        XCTAssertFalse(app.buttons["chip.unwell"].exists)
        c.tap()
        // sent as the parent's message, then the reply brings the mock's first suggestion
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == 'parentText' AND label == 'What can you do?'")).firstMatch
            .waitForExistence(timeout: 8))
        let next = app.buttons.matching(NSPredicate(format: "identifier == 'chatSuggestion' AND label == 'When should bedtime be tonight?'")).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 10), "the reply's suggestion: \(chip(app).exists ? chip(app).label : "none")")
        next.tap()
        let third = app.buttons.matching(NSPredicate(format: "identifier == 'chatSuggestion' AND label == 'Is he getting enough day sleep?'")).firstMatch
        XCTAssertTrue(third.waitForExistence(timeout: 10), "varied: a different one after the next reply")
    }

    @MainActor func testHiddenWhileTheComposerHasText() {
        let app = launch()
        XCTAssertTrue(chip(app).waitForExistence(timeout: 10))
        let input = app.textFields["chatInput"]
        input.tap(); input.typeText("he")
        XCTAssertTrue(chip(app).waitForNonExistence(timeout: 3), "hidden while typing")
        input.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(chip(app).waitForExistence(timeout: 3), "back once the field is empty")
    }

    /// The row keeps the chip's height when it hides, at a large text size too: the composer does not move.
    @MainActor func testTheRowKeepsItsHeightAtALargeTextSize() {
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_SHEET": "chat"]
        app.launch()
        XCTAssertTrue(chip(app).waitForExistence(timeout: 10))
        let input = app.textFields["chatInput"]
        input.tap()
        sleep(1)
        let shown = input.frame.minY
        input.typeText("he")
        XCTAssertTrue(chip(app).waitForNonExistence(timeout: 3))
        sleep(1)
        XCTAssertEqual(input.frame.minY, shown, accuracy: 1, "the composer stays put as the chip hides")
    }

    @MainActor func testHiddenWhileAReplyStreams() {
        // the slow server: the dots hold for 12 s, a window a busy machine cannot miss (the stream's speed leaves them as they are;
        // LUL-84: only the words after them come faster)
        let app = launch(["LULL_CHAT_STREAM": "slow", "LULL_CHAT_STREAM_SPEED": "3"])
        XCTAssertTrue(chip(app).waitForExistence(timeout: 10))
        chip(app).tap()
        XCTAssertTrue(app.descendants(matching: .any)["chatReplyWaiting"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(chip(app).exists, "hidden while the reply streams")
        XCTAssertTrue(chip(app).waitForExistence(timeout: 60), "back with the reply")
    }

    /// An older server sends no suggestion: the default stays, and teething is still reached by typing.
    @MainActor func testAnOlderServerKeepsTheDefault() {
        let app = launch(["LULL_CHAT_SUGGESTIONS": "0"])
        XCTAssertTrue(chip(app).waitForExistence(timeout: 10))
        let input = app.textFields["chatInput"]
        input.tap(); input.typeText("I think he is teething")
        app.buttons["chatSend"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["chatQuestion"].firstMatch.waitForExistence(timeout: 8), "the teething question still comes")
        XCTAssertTrue(chip(app).waitForExistence(timeout: 5))
        XCTAssertEqual(chip(app).label, "What can you do?")
    }
}
