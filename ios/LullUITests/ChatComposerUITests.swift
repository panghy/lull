import XCTest

/// The chat composer: the keyboard's Send key sends, the send button is as tall as a one-line field (and stays at the bottom as the
/// field grows), and the field keeps focus after a send.
final class ChatComposerUITests: XCTestCase {
    @MainActor func launch(trace: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_SHEET": "chat"]
        if trace { app.launchEnvironment["LULL_CHAT_TRACE"] = "1" }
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
    /// An on-screen keyboard letter key by its label, either case (a letter key shows a capital after the shift). Keys only, so a
    /// word in the suggestion bar never matches.
    @MainActor func key(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.keyboards.firstMatch.keys.matching(NSPredicate(format: "label ==[c] %@", label)).firstMatch
    }
    /// The on-screen keyboard's return key, shown as Send (a button of the keyboard, not a letter key).
    @MainActor func sendKey(_ app: XCUIApplication) -> XCUIElement {
        app.keyboards.firstMatch.buttons.matching(NSPredicate(format: "label ==[c] 'send'")).firstMatch
    }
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
        // three lines or more (a hardware Shift+Return is not available here: long text wraps). Eight repeats reach the field's
        // four-line cap on any width: on the 13 inch iPad's wide field two, and on 27.3 even four, wrapped to only two lines (69 vs 70, LUL-62).
        // The height is read once the field has grown (up to 3 s), not after a fixed second
        input(app).tap(); input(app).typeText(String(repeating: "Is a long nap after a short night fine for him today? ", count: 8))
        var grown = input(app).frame.insetBy(dx: 0, dy: -fieldPadding)
        let growEnd = Date().addingTimeInterval(3)
        while grown.height <= box.height + 20 && Date() < growEnd { usleep(100_000); grown = input(app).frame.insetBy(dx: 0, dy: -fieldPadding) }
        // and settled: the field and the button are read together once neither has moved for 0.3 s. Read one after the other, on
        // the 27.3 iPad the keyboard came up between the two reads (the field at maxY 1277 without it, the button 1.6 s later at 955
        // above it; LUL-62 full5), so the test compared two layouts. The 2 pt bounds are unchanged
        let (field, button) = settledFrames(input(app), send)
        grown = field.insetBy(dx: 0, dy: -fieldPadding)
        XCTAssertGreaterThan(grown.height, box.height + 20, "the field grew")
        XCTAssertEqual(button.height, box.height, accuracy: 2, "the button keeps the one-line height")
        XCTAssertEqual(button.maxY, grown.maxY, accuracy: 2, "and stays at the bottom: send \(button) field \(grown)")
    }

    /// Both frames once two reads 0.3 s apart agree (up to 5 s; the last read after that).
    private func settledFrames(_ a: XCUIElement, _ b: XCUIElement) -> (CGRect, CGRect) {
        var last = (a.frame, b.frame)
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            usleep(300_000)
            let now = (a.frame, b.frame)
            if now == last { return now }
            last = now
        }
        return last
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
        // typed and sent with the on-screen keyboard's keys, as a person does. typeText's key events count as a hardware keyboard on
        // the iPad: iPadOS folded the keyboard to its small bar and back while the test went on (outside the app), so a Send-button tap
        // missed the moving button (full6) and a typed return's fold brought the keyboard back after the tap on the messages (full7),
        // on the 27.3 iPad. The Send button's own tap is testTheFieldKeepsFocusAfterASend's
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the on-screen keyboard is up")
        for c in "first" { key(app, String(c)).tap() }
        sendKey(app).tap()
        // either case: the field may capitalize the first letter under the keys, or not (26.5 sent "first" in full9, 27.3 "First").
        // Only here: the shared sent() stays case-exact
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'parentText' AND label CONTAINS[c] 'first'")).firstMatch
        // 8 s as in testTheFieldKeepsFocusAfterASend: under load (a 78 s launch on 27.3, LUL-62 full run) the bubble took longer than 5
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        XCTAssertTrue(focusSoon(app))
        tapTheMessagesAndCheckTheKeyboardStaysAway(app)
    }

    /// The same with typeText, whose key events count as a hardware keyboard: the path a person with a keyboard attached takes. On the
    /// iPad on iOS 27 they fold the on-screen keyboard to its small bar and back mid-test (system UI): skipped there, see the TF42
    /// real-iPad check. It records the focus trace (ChatTrace.mark) and prints it, for the LUL-62 diagnosis
    /// (TEST_RUNNER_LULL_FOLD_DIAG=1 runs it on the 27.3 iPad too).
    @MainActor func testATapOnTheMessagesJustAfterAHardwareKeyboardSendPutsTheKeyboardAway() throws {
        let fold = UIDevice.current.userInterfaceIdiom == .pad && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        if fold && ProcessInfo.processInfo.environment["LULL_FOLD_DIAG"] != "1" {
            throw XCTSkip("typeText's hardware-keyboard events fold the iPad keyboard (system UI), see TF42 real-iPad check")
        }
        let app = launch(trace: true)
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap(); field.typeText("first")
        input(app).typeText("\n")   // the return key on its own, as in testTheFieldKeepsFocusAfterASend
        XCTAssertTrue(sent(app, "first").waitForExistence(timeout: 8))
        XCTAssertTrue(focusSoon(app))
        tapTheMessagesAndCheckTheKeyboardStaysAway(app)
        // failures above do not stop the test (continueAfterFailure), so the trace is printed either way
        print("LUL62-FOCUS-TRACE: \((app.descendants(matching: .any)["chatFocusTrace"].firstMatch.value as? String) ?? "none")")
    }

    /// Within the two seconds of the hold, a tap near the top of the thread (its centre may hold a message): the keyboard goes away and
    /// the hold does not bring it back.
    @MainActor func tapTheMessagesAndCheckTheKeyboardStaysAway(_ app: XCUIApplication) {
        app.descendants(matching: .any)["chatScroll"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 24)).tap()
        sleep(3)
        XCTAssertFalse(hasFocus(input(app)), "the tap put the keyboard away, and the hold did not bring it back")
        XCTAssertEqual(app.keyboards.count, 0)
    }
}
