import XCTest

/// Chat: a reply that failed has Retry under it, which sends the message again and goes once the reply comes; a long-press copies one
/// message, the parent's or Lull's.
final class ChatRetryUITests: XCTestCase {
    @MainActor func launch(_ extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_SHEET": "chat"].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor func send(_ app: XCUIApplication, _ text: String) {
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 10)); input.tap(); input.typeText(text)
        app.buttons["chatSend"].tap()
    }

    /// What Copy put on the pasteboard, read by pasting it into the chat box (the app reading what it copied itself: the test runner
    /// reading the pasteboard waits on iOS's "Allow Paste" prompt, which hung this test), then the box is cleared.
    @MainActor func pasted(_ app: XCUIApplication) -> String {
        let input = app.textFields["chatInput"]
        let item = app.menuItems["Paste"], button = app.buttons["Paste"]
        // iOS offers Paste only once it sees text on the pasteboard, which on 27.3 can come a moment after the Copy: the first menu then
        // has only AutoFill (LUL-62). Close it and ask again, up to three times; what was pasted is checked as before.
        var pasted = false
        for _ in 0..<3 where !pasted {
            input.tap(); input.press(forDuration: 1.2)
            if item.waitForExistence(timeout: 2) { item.tap(); pasted = true } else if button.exists { button.tap(); pasted = true } else { input.tap() }
        }
        guard pasted else { XCTFail("no Paste in the menu"); return "" }
        let text = (input.value as? String) ?? ""
        input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count + 2))
        return text
    }

    /// Enabled, and the same frame twice 0.3 s apart (the page has stopped moving), within 3 s.
    @MainActor func settled(_ e: XCUIElement) -> Bool {
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            let before = e.frame
            usleep(300_000)
            if e.isEnabled && e.isHittable && e.frame == before { return true }
        }
        return false
    }

    @MainActor func check(_ mode: String, failure: String) {
        let app = launch(["LULL_CHAT_FAIL": mode])
        send(app, "how is the day going")
        let retry = app.buttons["chatRetry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10), "Retry under the failed reply")
        XCTAssertTrue(app.staticTexts[failure].exists || el(app, "modelText").label.contains(failure.prefix(20)), "the failure shows")
        XCTAssertGreaterThanOrEqual(retry.frame.height, 44, "a 44 pt target")
        // tapped once it is enabled and still: the faster waits (LUL-62 P2) found it while the page was still moving with the
        // keyboard after the send, and the tap landed where it had been (27.3, nothing was sent)
        XCTAssertTrue(settled(retry), "Retry enabled and in place: \(retry.frame)")
        retry.tap()
        let reply = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Today he is on track'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10) || el(app, "modelText").waitForExistence(timeout: 1), "the reply came")
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: retry)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed, "no Retry once the reply came")
        let parents = app.descendants(matching: .any).matching(identifier: "parentText")
        XCTAssertEqual(parents.count, mode == "offline" ? 1 : 2, "offline: the message once (the server never had the first)")
    }

    @MainActor func testRetryAfterTheServerWasUnreachable() { check("offline", failure: "I could not reach the server. Try again when you are online.") }
    @MainActor func testRetryAfterTheModelFailed() { check("model", failure: "I could not reach the model just now. Try again in a moment.") }

    @MainActor func testLongPressCopiesOneMessage() {
        let app = launch()
        send(app, "how is the day going")
        let reply = el(app, "modelText")
        XCTAssertTrue(reply.waitForExistence(timeout: 10)); sleep(1)
        // the parent's message
        let mine = el(app, "parentText")
        XCTAssertTrue(mine.exists)
        mine.press(forDuration: 1.0)
        let copy = app.buttons["Copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 3), "a Copy menu on the parent's message"); copy.tap()
        XCTAssertEqual(pasted(app), "how is the day going")
        // Lull's reply
        reply.press(forDuration: 1.0)
        XCTAssertTrue(copy.waitForExistence(timeout: 3), "a Copy menu on the reply"); copy.tap()
        XCTAssertEqual(pasted(app), "Today he is on track. His next nap is planned near 3:45, a little after his usual window.")
    }

    /// LUL-62: the page redrawing while a message's Copy menu is open (a busy phone; here every 100 ms) must leave the menu alone. It
    /// rebuilt the menu on every pass and UIKit swapped the open one each time, so the app never settled and Copy could not be tapped.
    @MainActor func testTheCopyMenuStaysUsableWhileThePageRedraws() {
        let app = launch(["LULL_CHAT_REDRAW_MS": "100"])
        send(app, "how is the day going")
        let reply = el(app, "modelText")
        XCTAssertTrue(reply.waitForExistence(timeout: 10)); sleep(3)   // past the two seconds the field keeps the focus after a send
        el(app, "parentText").press(forDuration: 1.0)
        let copy = app.buttons["Copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 3), "a Copy menu on the parent's message"); copy.tap()
        XCTAssertEqual(pasted(app), "how is the day going")
        reply.press(forDuration: 1.0)
        XCTAssertTrue(copy.waitForExistence(timeout: 3), "a Copy menu on the reply"); copy.tap()
        XCTAssertEqual(pasted(app), "Today he is on track. His next nap is planned near 3:45, a little after his usual window.")
    }

    @MainActor func testShotRetry() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"] else { throw XCTSkip("LULL_SHOT_DIR not set") }
        let app = launch(["LULL_CHAT_FAIL": "model"])
        send(app, "how is the day going")
        XCTAssertTrue(app.buttons["chatRetry"].waitForExistence(timeout: 10)); sleep(1)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/chat-retry.png"))
    }
}
