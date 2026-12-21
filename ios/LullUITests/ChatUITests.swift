import XCTest

final class ChatUITests: LullUITestCase {
    /// LUL-84: keeps the animations (the LUL-63 freeze came with the thread's own animations).
    override class var withoutAnimations: Bool { false }

    @MainActor func testChatLogsEventWithReceiptAndUndo() {
        let app = launch()
        tap(app, "tab.chat")
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("he fell asleep at 2:10")
        tap(app, "chatSend")
        XCTAssertTrue(app.descendants(matching: .any)["receipt"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Logged sleep from 2:10 PM"].exists)
        // the Undo in the chat's own receipt (the iPad keeps Home's saved line in the tree too)
        let chatUndo = app.scrollViews["chatScroll"].buttons["undo"].firstMatch
        XCTAssertTrue(chatUndo.waitForExistence(timeout: 5)); chatUndo.tap()
        XCTAssertTrue(app.staticTexts["Undone"].waitForExistence(timeout: 5))
        app.staticTexts["Undone"].tap()   // a tap on the messages: the keyboard goes, and the bar comes back
        tap(app, "tab.home")
        XCTAssertTrue(app.staticTexts["Awake"].waitForExistence(timeout: 5))
    }

    /// The Ask page always shows the newest message: on open, after a send, and when the keyboard comes up.
    @MainActor func testChatAlwaysShowsTheNewestMessage() {
        let app = launch(extra: ["LULL_SEED_CHAT": "long"])
        tap(app, "tab.chat")
        let newest = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Answer 12:'")).firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 8))
        XCTAssertTrue(waitHittable(newest), "the page opens on the newest message")
        let oldest = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Question 1:'")).firstMatch
        XCTAssertFalse(oldest.exists && oldest.isHittable, "the oldest is scrolled away")
        let input = app.textFields["chatInput"]
        input.tap()
        // the keyboard is up and still before anything is checked against it: on a fresh simulator it can come up seconds after the field
        // has the focus, and Send rides up with it, so a tap aimed at Send mid-rise lands where it was (LUL-61)
        XCTAssertTrue(waitKeyboardSettled(app), "the keyboard came up")
        XCTAssertTrue(waitHittable(newest), "the keyboard does not cover the newest message")
        input.typeText("he fell asleep at 2:10")
        tap(app, "chatSend")
        let receipt = app.staticTexts["Logged sleep from 2:10 PM"]
        XCTAssertTrue(receipt.waitForExistence(timeout: 8))
        XCTAssertTrue(waitHittable(receipt), "a new message scrolls into view")
        // away and back: still at the newest
        receipt.tap()   // a tap on the messages puts the keyboard away
        tap(app, "tab.home"); tap(app, "tab.chat")
        XCTAssertTrue(waitHittable(app.staticTexts["Logged sleep from 2:10 PM"]))
        XCTAssertTrue(app.descendants(matching: .any)["chatStatePill"].firstMatch.label.hasPrefix("Asleep"), "the pill follows the logged sleep")
    }

    /// LUL-63: on iOS 26.5 a send with the keyboard up could set the thread's lazy stack and its bottom scroll anchor re-anchoring each
    /// other on every pass: the main thread at 100%, memory climbing, the page frozen as the sent message came in, and XCUITest timing
    /// out after 60 s waiting for the app to idle. It happened on about one run in three, so this sends several in a row with the
    /// keyboard up, each also moving the state pill to a new text, and checks each lands promptly.
    /// The clock starts before the tap on Send (LUL-67): XCUITest's tap waits for the app to idle after it, so a freeze the send sets
    /// off is spent inside the tap, and a clock started after it never sees it.
    @MainActor func testTheChatStaysResponsiveWhenEachSendChangesTheStatePill() {
        let app = launch(extra: ["LULL_SEED_CHAT": "long"])
        tap(app, "tab.chat")
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        XCTAssertTrue(waitKeyboardSettled(app), "the keyboard came up")
        let pill = app.descendants(matching: .any)["chatStatePill"].firstMatch
        var seen: [String] = [pill.label]
        for (time, shown) in [("11:15", "11:15 AM"), ("12:05", "12:05 PM"), ("12:40", "12:40 PM"), ("1:05", "1:05 PM"), ("1:50", "1:50 PM"), ("2:10", "2:10 PM")] {
            input.typeText("he fell asleep at \(time)")
            let start = Date()
            tap(app, "chatSend")
            let receipt = app.staticTexts["Logged sleep from \(shown)"]
            XCTAssertTrue(receipt.waitForExistence(timeout: 8), "the reply to \(time) arrives")
            // a hung app answers the tap (and this) only after XCUITest's 60 s wait for it to idle
            XCTAssertLessThan(Date().timeIntervalSince(start), 20, "the app answered promptly after sending \(time)")
            XCTAssertTrue(pill.label.hasPrefix("Asleep"), "the pill follows the logged sleep: \(pill.label)")
            // each sleep starts at a new time, so the pill shows a text it has not shown before
            XCTAssertFalse(seen.contains(pill.label), "the send of \(time) moved the pill to a new text: \(pill.label), after \(seen)")
            seen.append(pill.label)
            XCTAssertTrue(input.waitForExistence(timeout: 2))
        }
    }

    @MainActor func testChatKeepsItsDraftAndTheBarGoesWithTheKeyboard() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "phone only: not applicable on the iPad, where the keyboard and the bar behave differently (the draft is covered by IPadUITests)")
        let app = launch()
        tap(app, "tab.chat")
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        XCTAssertTrue(waitKeyboardSettled(app), "the keyboard came up")   // it can come up late on a simulator (LUL-61)
        input.typeText("a half written message")
        XCTAssertFalse(app.descendants(matching: .any)["logButton"].firstMatch.isHittable, "no tab bar between the keyboard and the input")
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Ask about'")).firstMatch.tap()
        tap(app, "tab.home")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 5))
        tap(app, "tab.chat")
        XCTAssertEqual(app.textFields["chatInput"].value as? String, "a half written message", "the draft survived the switch")
    }

    @MainActor func testDoctorLineShowsInChat() {
        let app = launch()
        tap(app, "tab.chat")
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        XCTAssertTrue(waitKeyboardSettled(app), "the keyboard came up")   // Send rides up with it: tap it once still (LUL-61)
        input.typeText("he has a fever")
        tap(app, "chatSend")
        XCTAssertTrue(exists(app, "doctorLine", timeout: 8))
        // LUL-86: a line a chat message triggered stays in the chat, with no Home banner. The iPad keeps the chat beside Home, so
        // the check is the banner's dismiss button, which the chat's line never has.
        XCTAssertFalse(app.buttons["doctorDismiss"].exists, "the chat's doctor line has no dismiss button")
        app.descendants(matching: .any)["doctorLine"].firstMatch.tap()   // a tap on the messages: the keyboard goes, the bar comes back
        tap(app, "tab.home")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["doctorDismiss"].exists, "no doctor banner on Home")
    }
}
