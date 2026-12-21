import XCTest

/// The chat composer: the keyboard's Send key sends, the send button is as tall as a one-line field (and stays at the bottom as the
/// field grows), and the field keeps focus after a send.
final class ChatComposerUITests: XCTestCase {
    @MainActor func launch(trace: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_SHEET": "chat"]
        if trace { app.launchEnvironment["LULL_CHAT_TRACE"] = "1" }
        // the LUL-62 focus steps in the trace: only in a fold diagnosis (TEST_RUNNER_LULL_FOLD_DIAG=1), LUL-80
        if trace && Self.foldDiag { app.launchEnvironment["LULL_FOLD_DIAG"] = "1" }
        app.launch()
        return app
    }
    /// A fold diagnosis run (TEST_RUNNER_LULL_FOLD_DIAG=1): the iPad-on-27 tests run, and the app records the focus steps.
    static var foldDiag: Bool { ProcessInfo.processInfo.environment["LULL_FOLD_DIAG"] == "1" }
    /// The probe's result after "composerN:": (frames with the sent text, frames) when it is "<s>/<n>" with n >= 1, else nil.
    static func probeCounts(_ s: String) -> (stale: Int, frames: Int)? {
        let head = s.split(separator: " ", maxSplits: 1).first ?? ""
        let parts = head.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let stale = Int(parts[0]), let frames = Int(parts[1]), frames >= 1, stale >= 0 else { return nil }
        return (stale, frames)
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

    /// What the field shows, sampled as fast as XCUITest can for `seconds` from now (the placeholder when empty).
    @MainActor func samples(_ app: XCUIApplication, for seconds: TimeInterval) -> [String] {
        let end = Date().addingTimeInterval(seconds)
        var out: [String] = []
        while Date() < end { out.append((input(app).value as? String) ?? "") }
        return out
    }

    /// LUL-60: the instant a message is sent the box is empty, and it stays empty (the sent text never shows again, even for a frame),
    /// whether it went by the button or the keyboard's Send. Typed with the keyboard's autocorrection and predictions on; each message
    /// ends mid-word or misspelt, so a suggestion is pending at the send. The app's probe (`ComposerProbe`, LULL_CHAT_TRACE=1, debug
    /// builds) reads the text view on every frame for a second after the send and marks the result in the focus trace; the test also
    /// samples the field itself as fast as XCUITest can. Before the fix every keyboard Send failed the "early 0" check (the bubble's work ran
    /// first, the sent text held ~100-270 ms; 15/15 on the iOS 26.5 simulator).
    @MainActor func testTheFieldIsEmptyTheMomentAMessageIsSentAndStaysEmpty() throws {
        // typeText's key events count as a hardware keyboard on the iPad on iOS 27 and fold its keyboard mid-test (system UI), as in
        // testATapOnTheMessagesJustAfterAHardwareKeyboardSendPutsTheKeyboardAway
        let fold = UIDevice.current.userInterfaceIdiom == .pad && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        if fold && !Self.foldDiag {
            throw XCTSkip("typeText's hardware-keyboard events fold the iPad keyboard (system UI), see TF42 real-iPad check")
        }
        let app = launch(trace: true)
        XCTAssertTrue(input(app).waitForExistence(timeout: 10))
        input(app).tap()
        let trace = app.descendants(matching: .any)["chatFocusTrace"].firstMatch
        for (i, viaButton) in [true, false, true, false, true, false].enumerated() {
            let tag = "q\(i) is the"
            input(app).typeText("\(tag) \(["napp", "teh", "feedin", "wakign", "sleepi", "bedtiem"][i])")
            // the previous reply may still be on its way (Send is off until it lands)
            XCTAssertTrue(app.buttons["chatSend"].waitFor(enabled: true, timeout: 10), "send #\(i) can send")
            if viaButton { app.buttons["chatSend"].tap() } else { input(app).typeText("\n") }
            let how = viaButton ? "button" : "return"
            let seen = samples(app, for: 1.5)
            // either case: the field may capitalize the first letter (as in the tap-after-send test)
            let leaked = seen.filter { $0.range(of: tag, options: .caseInsensitive) != nil }
            XCTAssertTrue(leaked.isEmpty, "\(how) send #\(i): the sent text showed in \(leaked.count)/\(seen.count) samples: \(Set(leaked))")
            // and the field ends empty (its value is then the placeholder): nothing came back, not even a part of a word (a pending
            // autocorrection or prediction applied after the send)
            let left = (input(app).value as? String) ?? ""
            XCTAssertTrue(left.isEmpty || left == input(app).placeholderValue, "\(how) send #\(i): the field ended with \"\(left)\"")
            let bubble = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'parentText' AND label CONTAINS[c] %@", tag)).firstMatch
            XCTAssertTrue(bubble.waitForExistence(timeout: 8), "\(how) send #\(i) sent")
            // the probe's mark: "composer<n>:<frames with the sent text>/<frames> early <0|1> ...@<time>", or "composer<n>:failed 0/0 ..." /
            // "composer<n>:failed missed-commit <s>/<n> early - ..." when it could not judge (no frame, or a tick before the commit's frame)
            let key = "composer\(i + 1):"
            let end = Date().addingTimeInterval(5)
            var steps: [String] = []
            while Date() < end {
                steps = ((trace.value as? String) ?? "").split(separator: ",").map(String.init)
                if steps.contains(where: { $0.hasPrefix(key) }) { break }
                usleep(100_000)
            }
            let step = steps.first { $0.hasPrefix(key) }
            XCTAssertNotNil(step, "\(how) send #\(i): the probe reported (trace \(steps))")
            if let step {
                // "<frames with the sent text>/<frames>": none with it, out of at least one frame ("failed 0/0" or "0/0": the probe
                // counted nothing, which is not a pass; the same rule as ComposerProbe.Count.parse, LUL-80)
                let counts = Self.probeCounts(String(step.dropFirst(key.count)))
                XCTAssertNotNil(counts, "\(how) send #\(i): the probe could not judge (no frame, or the commit's frame missed): \(step)")
                if let counts {
                    XCTAssertEqual(counts.stale, 0, "\(how) send #\(i): frames still showing the sent text: \(step)")
                    // the empty box is on screen before the send's work: that work (the new bubble, the thread's layout) does not hold
                    // the screen with the sent text still showing. Before the fix the keyboard's Send ran it first, holding the text
                    // ~200 ms. Judged at the commit's frame only (an unjudged one failed above, never as "early 1").
                    XCTAssertTrue(step.contains(" early 0 "), "\(how) send #\(i): the bubble's work ran before the empty box was drawn (\(step))")
                }
            }
            print("LUL60 \(how) send #\(i): \(step ?? "-") samples \(leaked.count)/\(seen.count)")
        }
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
    /// real-iPad check. In a fold diagnosis (TEST_RUNNER_LULL_FOLD_DIAG=1, which runs it on the 27.3 iPad too) it records the focus
    /// trace (ChatTrace.mark) and prints it, for LUL-62; otherwise it traces nothing (LUL-80).
    @MainActor func testATapOnTheMessagesJustAfterAHardwareKeyboardSendPutsTheKeyboardAway() throws {
        let fold = UIDevice.current.userInterfaceIdiom == .pad && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        if fold && !Self.foldDiag {
            throw XCTSkip("typeText's hardware-keyboard events fold the iPad keyboard (system UI), see TF42 real-iPad check")
        }
        let app = launch(trace: Self.foldDiag)
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap(); field.typeText("first")
        input(app).typeText("\n")   // the return key on its own, as in testTheFieldKeepsFocusAfterASend
        XCTAssertTrue(sent(app, "first").waitForExistence(timeout: 8))
        XCTAssertTrue(focusSoon(app))
        tapTheMessagesAndCheckTheKeyboardStaysAway(app)
        // failures above do not stop the test (continueAfterFailure), so the trace is printed either way
        guard Self.foldDiag else { return }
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

private extension XCUIElement {
    /// Enabled (or not) within `timeout`.
    @MainActor func waitFor(enabled: Bool, timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if isEnabled == enabled { return true }; usleep(100_000) }
        return false
    }
}
