import XCTest

/// The reply streams: the dots, then the words as they arrive, then the final message (the mock streams by LULL_CHAT_STREAM).
final class ChatStreamUITests: XCTestCase {
    @MainActor func launch(_ mode: String, extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_SHEET": "chat", "LULL_CHAT_STREAM": mode].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor func send(_ app: XCUIApplication, _ text: String) {
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap(); input.typeText(text)
        app.buttons["chatSend"].tap()
        // the tap can land before the field has taken the last letters: once more if nothing was sent
        if !el(app, "parentText").waitForExistence(timeout: 4) { app.buttons["chatSend"].tap() }
    }
    @MainActor func streamedText(_ app: XCUIApplication) -> String? {
        let e = el(app, "chatReplyStreaming")
        return e.exists ? (e.value as? String) : nil
    }

    @MainActor func testDotsThenGrowingTextThenTheFinalMessage() {
        let app = launch("1")
        send(app, "how is the day going")
        XCTAssertTrue(el(app, "chatReplyWaiting").waitForExistence(timeout: 5), "the dots show first")
        XCTAssertTrue(el(app, "chatDots").exists)
        // the text appears and grows
        let deadline = Date().addingTimeInterval(20)
        var first: String?
        while first == nil && Date() < deadline { first = streamedText(app); usleep(80_000) }
        let a = try? XCTUnwrap(first, "words arrive")
        XCTAssertFalse((a ?? "").isEmpty)
        XCTAssertFalse(el(app, "chatReplyWaiting").exists, "the dots are gone once there are words")
        var grown = false
        let d2 = Date().addingTimeInterval(20)
        while !grown && Date() < d2 { if let t = streamedText(app), t.count > (a ?? "").count { grown = true }; usleep(80_000) }
        XCTAssertTrue(grown, "the text grows")
        // the final message replaces the streamed bubble
        XCTAssertTrue(app.staticTexts["modelText"].waitForExistence(timeout: 40), "the final reply")
        XCTAssertTrue((app.staticTexts["modelText"].label).hasPrefix("Today he is on track. His next nap"), "the server's own text, not the streamed words")
        XCTAssertFalse(el(app, "chatReplyStreaming").exists)
        XCTAssertFalse(el(app, "chatReplyWaiting").exists)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "modelText").count, 1, "one reply, not the streamed one and the final one")
    }

    @MainActor func testAResetGoesBackToTheDotsAndTheFinalReplyStillArrives() {
        let app = launch("reset")
        send(app, "how is the day going")
        let d1 = Date().addingTimeInterval(20)
        var sawFirst = false
        while !sawFirst && Date() < d1 { if (streamedText(app) ?? "").hasPrefix("Let me") { sawFirst = true }; usleep(60_000) }
        XCTAssertTrue(sawFirst, "the first words stream")
        // reset: the words are withdrawn and the dots are back
        XCTAssertTrue(el(app, "chatReplyWaiting").waitForExistence(timeout: 10), "back to the dots")
        XCTAssertFalse(el(app, "chatReplyStreaming").exists)
        XCTAssertTrue(app.staticTexts["modelText"].waitForExistence(timeout: 40))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Let me check'")).firstMatch.exists, "the withdrawn words are gone")
    }

    @MainActor func testADroppedConnectionStillEndsWithTheSavedReplyAndOneSentMessage() {
        let app = launch("drop")
        send(app, "how is the day going")
        XCTAssertTrue(app.staticTexts["modelText"].waitForExistence(timeout: 60), "the saved reply is pulled")
        if let d = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"] { try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true); try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: d + "/drop.png")) }
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "parentText").count, 1, "the message was sent once")
        XCTAssertFalse(el(app, "chatReplyWaiting").exists)
    }

    @MainActor func testTheDotsStayWhileTheServerIsSlow() {
        let app = launch("slow")
        send(app, "how is the day going")
        XCTAssertTrue(el(app, "chatReplyWaiting").waitForExistence(timeout: 5))
        sleep(2)
        XCTAssertTrue(el(app, "chatReplyWaiting").exists, "still the dots after two seconds")
        XCTAssertTrue(el(app, "chatReplyStreaming").waitForExistence(timeout: 25), "then the words")
    }

    @MainActor func testReduceMotionKeepsTheDotsStillButShown() {
        let app = XCUIApplication()
        app.launchArguments = ["-UIAccessibilityReduceMotionEnabled", "YES"]
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_SHEET": "chat", "LULL_CHAT_STREAM": "slow"]
        app.launch()
        send(app, "hello")
        XCTAssertTrue(el(app, "chatDots").waitForExistence(timeout: 5))
    }
}
