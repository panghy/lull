import XCTest

/// The chat composer: the keyboard's Send key sends, the send button is as tall as a one-line field (and stays at the bottom as the
/// field grows), and the field keeps focus after a send.
final class ChatComposerUITests: XCTestCase {
    /// `focusSteps`: the app records the composer's focus steps whatever the run (LUL-85's tests read them; in the app LULL_FOLD_DIAG
    /// only turns that recording on). Only those tests ask for it.
    @MainActor func launch(trace: Bool = false, focusSteps: Bool = false, extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_SHEET": "chat"].merging(extra) { $1 }
        if trace { app.launchEnvironment["LULL_CHAT_TRACE"] = "1" }
        // the LUL-62 focus steps in the trace: only in a fold diagnosis (TEST_RUNNER_LULL_FOLD_DIAG=1), LUL-80, or when asked
        if trace && (Self.foldDiag || focusSteps) { app.launchEnvironment["LULL_FOLD_DIAG"] = "1" }
        app.launch()
        return app
    }
    /// A fold diagnosis run (TEST_RUNNER_LULL_FOLD_DIAG=1): the iPad-on-27 tests run, and the app records the focus steps.
    static var foldDiag: Bool { ProcessInfo.processInfo.environment["LULL_FOLD_DIAG"] == "1" }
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
        // the probe's marks count every send, retries included
        var probeIndex = 0
        for (i, viaButton) in [true, false, true, false, true, false].enumerated() {
            let how = viaButton ? "button" : "return"
            // LUL-80 (TF43): a send the probe could not judge (the commit's frame missed under load) is sent again, up to 3 attempts;
            // a judged send that fails, a skipped tick with the LUL-60 ordering, or 3 unjudged attempts fail the test. Never skipped.
            var tried: [ProbeVerdict] = []
            for attempt in 0..<ProbeVerdict.attempts {
                let tag = attempt == 0 ? "q\(i) is the" : "q\(i)r\(attempt) is the"
                let what = "\(how) send #\(i)" + (attempt == 0 ? "" : " (attempt \(attempt + 1))")
                input(app).typeText("\(tag) \(["napp", "teh", "feedin", "wakign", "sleepi", "bedtiem"][i])")
                // the previous reply may still be on its way (Send is off until it lands)
                XCTAssertTrue(app.buttons["chatSend"].waitFor(enabled: true, timeout: 10), "\(what) can send")
                if viaButton { app.buttons["chatSend"].tap() } else { input(app).typeText("\n") }
                probeIndex += 1
                let seen = samples(app, for: 1.5)
                // either case: the field may capitalize the first letter (as in the tap-after-send test)
                let leaked = seen.filter { $0.range(of: tag, options: .caseInsensitive) != nil }
                XCTAssertTrue(leaked.isEmpty, "\(what): the sent text showed in \(leaked.count)/\(seen.count) samples: \(Set(leaked))")
                // and the field ends empty (its value is then the placeholder): nothing came back, not even a part of a word (a
                // pending autocorrection or prediction applied after the send)
                let left = (input(app).value as? String) ?? ""
                XCTAssertTrue(left.isEmpty || left == input(app).placeholderValue, "\(what): the field ended with \"\(left)\"")
                let bubble = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'parentText' AND label CONTAINS[c] %@", tag)).firstMatch
                XCTAssertTrue(bubble.waitForExistence(timeout: 8), "\(what) sent")
                // the probe's mark: "composer<n>:<frames with the sent text>/<frames> early <0|1> ...@<time>", or, when it could not
                // judge, "composer<n>:failed missed-commit <s>/<n> early - ... skip <k> (sent <0|1> ran <0|1>)" / "composer<n>:failed 0/0 ..."
                let key = "composer\(probeIndex):"
                let end = Date().addingTimeInterval(5)
                var steps: [String] = []
                while Date() < end {
                    steps = ProbeVerdict.traceSteps((trace.value as? String) ?? "")
                    if steps.contains(where: { $0.hasPrefix(key) }) { break }
                    usleep(100_000)
                }
                let step = steps.first { $0.hasPrefix(key) }
                let verdict = step.map { ProbeVerdict.judge(String($0.dropFirst(key.count))) } ?? .fail("the probe did not report (trace \(steps))")
                tried.append(verdict)
                // every attempt is logged, the unjudged ones with what the skipped tick saw (sent x ran y), for the LUL-60 diagnosis
                print("LUL60 \(what): \(step ?? "-") samples \(leaked.count)/\(seen.count) -> \(verdict)")
                if !ProbeVerdict.step(tried).retrying { break }
            }
            if case .fail(let why) = ProbeVerdict.step(tried) { XCTFail("\(how) send #\(i): \(why)") }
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

    /// LUL-85 / LUL-125: just after a send (by the button, then by the keyboard's Send), the field resigns first responder without a tap
    /// on the thread (`chatTestDismissKeyboard`, exercising `FocusHold` cleanly on both iPhone and iPad). Both iPhone and iPad use
    /// `chatTestDismissKeyboard` rather than tapping iPadOS's physical "Hide keyboard" key for two reasons:
    /// 1. iPadOS's "Hide keyboard" key intentionally minimizes the software keyboard to the Shortcuts bar while keeping `chatInput` as
    ///    first responder, so `focus=false` never fires and `FocusHold` is never exercised.
    /// 2. Tapping "Hide keyboard" on iPadOS Simulator persistently sets `AutomaticMinimizationEnabled=true` in
    ///    `com.apple.keyboard.preferences`, poisoning subsequent on-screen keyboard tests on the same simulator.
    /// The keyboard stays down and the field stays unfocused for at least two seconds (the old hold's length: it brought the keyboard
    /// straight back), `focus=false@` fires and `takeBack@` never fires in `chatFocusTrace`, and a tap on the field brings the keyboard
    /// back. Typed with the on-screen keys (typeText folds the iPad's keyboard, see above).
    @MainActor func testAKeyboardDismissJustAfterASendKeepsTheKeyboardDown() {
        let app = launch(trace: true, focusSteps: true)
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        for (i, viaButton) in [true, false].enumerated() {
            let how = viaButton ? "button" : "return"
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "\(how): the on-screen keyboard is up")
            let word = ["first", "second"][i]
            for c in word { key(app, String(c)).tap() }
            // the previous reply may still be on its way (Send is off until it lands)
            XCTAssertTrue(app.buttons["chatSend"].waitFor(enabled: true, timeout: 10), "\(how): can send")
            if viaButton { app.buttons["chatSend"].tap() } else { sendKey(app).tap() }
            XCTAssertTrue(focusSoon(app), "\(how): focused after the send")
            // at once: well inside the two seconds the old hold kept the focus
            let traceBeforeDismiss = focusTraceSteps(app).count
            dismissKeyboard(app)
            checkTheKeyboardStaysDown(app, for: 2.5, how)
            let traceAfterDismiss = Array(focusTraceSteps(app).dropFirst(traceBeforeDismiss))
            XCTAssertTrue(traceAfterDismiss.contains(where: { $0.hasPrefix("focus=false@") }),
                          "\(how): resignFirstResponder fired focus=false@ (trace \(traceAfterDismiss))")
            XCTAssertFalse(traceAfterDismiss.contains(where: { $0.hasPrefix("takeBack@") }),
                           "\(how): FocusHold must not fire takeBack@ after dismiss (trace \(traceAfterDismiss))")
            let bubble = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'parentText' AND label CONTAINS[c] %@", word)).firstMatch
            XCTAssertTrue(bubble.waitForExistence(timeout: 8), "\(how): sent")
            // a tap on the field brings it back (and the next round types into it)
            input(app).tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "\(how): a tap on the field brings the keyboard back")
            XCTAssertTrue(focusSoon(app), "\(how): and the field has the focus")
        }
        let allSteps = focusTraceSteps(app)
        XCTAssertFalse(allSteps.contains(where: { $0.hasPrefix("takeBack@") }),
                       "FocusHold must never fire takeBack@ (trace \(allSteps))")
        print("LUL85-FOCUS-TRACE: \(allSteps.isEmpty ? "none" : allSteps.joined(separator: ","))")
    }

    /// LUL-85 coverage, not a regression test: the other way a person puts the keyboard away, a drag down from the messages into the
    /// keyboard (interactive dismiss). It passed before the fix too (the drag's scroll phase ends the hold); it guards that path. The
    /// thread has one message here, so the drag starts on the thread and ends inside the keyboard (an interactive dismiss follows the
    /// finger there whatever the content's height), not a swipe whose length depends on the screen. If no dismiss starts at all (the
    /// keyboard never goes), that is the gesture, not the app: skipped. A keyboard that goes and comes back fails.
    @MainActor func testADragDownJustAfterASendKeepsTheKeyboardDown() throws {
        let app = launch(trace: true, focusSteps: true)
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "the on-screen keyboard is up")
        for c in "first" { key(app, String(c)).tap() }
        app.buttons["chatSend"].tap()
        XCTAssertTrue(focusSoon(app))
        let scroll = app.descendants(matching: .any)["chatScroll"].firstMatch
        let from = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let to = keyboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
        let goneBy = Date().addingTimeInterval(1.5)
        while app.keyboards.count > 0 && Date() < goneBy { usleep(100_000) }
        if app.keyboards.count > 0 && hasFocus(input(app)) {
            // the keyboard looks never to have gone, but a take-back comes one main-queue turn after the loss: the keyboard may never
            // have left the tree, or left it for less than a poll. Skip only if the field never lost the focus after the send's frame
            // (the focus trace's steps after the last "settle@": a "focus=false@" or "takeBack@" is a loss the app undid)
            let steps = focusTraceSteps(app)
            // fail-safe: with no "settle@" the recording is off (or the send never settled), and an empty trace would always skip
            guard let from = steps.lastIndex(where: { $0.hasPrefix("settle@") }) else {
                XCTFail("drag: focus trace off (no settle@): cannot tell a gesture from a take-back; trace \(steps)")
                return
            }
            let after = Array(steps[(from + 1)...])
            let undone = after.filter { $0.hasPrefix("focus=false@") || $0.hasPrefix("takeBack@") }
            if !undone.isEmpty {
                XCTFail("drag: the field lost the focus and got it back after the send's frame (\(undone)); trace \(steps)")
                return
            }
            throw XCTSkip("the drag started no interactive dismiss on this device (no focus loss in the trace: the gesture, not the app)")
        }
        checkTheKeyboardStaysDown(app, for: 2.5, "drag")
        input(app).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "a tap on the field brings the keyboard back")
        XCTAssertTrue(focusSoon(app))
        let dragSteps = focusTraceSteps(app)
        print("LUL85-FOCUS-TRACE: \(dragSteps.isEmpty ? "none" : dragSteps.joined(separator: ","))")
    }

    /// Reads `chatFocusTrace`'s comma-separated entries recorded while `LULL_CHAT_TRACE=1` and `LULL_FOLD_DIAG=1`.
    @MainActor func focusTraceSteps(_ app: XCUIApplication) -> [String] {
        let raw = (app.descendants(matching: .any)["chatFocusTrace"].firstMatch.value as? String) ?? ""
        return raw.split(separator: ",").map(String.init)
    }

    /// Puts the keyboard away via the app's `resignFirstResponder()` test hook (`LULL_CHAT_TRACE=1`, debug builds) on both iPhone and
    /// iPad, firing `focus=false@` without tapping `chatScroll` or ending `FocusHold`. Avoids tapping iPadOS's physical "Hide keyboard"
    /// key, which minimizes to the Shortcuts bar without resigning first responder and persistently sets `AutomaticMinimizationEnabled=true`
    /// in `com.apple.keyboard.preferences` on iPadOS Simulator (LUL-125).
    @MainActor func dismissKeyboard(_ app: XCUIApplication) {
        let hook = app.descendants(matching: .any)["chatTestDismissKeyboard"].firstMatch
        XCTAssertTrue(hook.exists, "the dismiss hook is there (LULL_CHAT_TRACE=1)")
        hook.tap()
    }

    /// After a dismiss: the keyboard goes (up to 1 s for its animation), then stays down with the field unfocused until `seconds`
    /// from the call, sampled every 0.2 s.
    @MainActor func checkTheKeyboardStaysDown(_ app: XCUIApplication, for seconds: TimeInterval, _ how: String) {
        let start = Date(), end = start.addingTimeInterval(seconds)
        let goneBy = start.addingTimeInterval(1)
        while app.keyboards.count > 0 && Date() < goneBy { usleep(100_000) }
        while Date() < end {
            let t = String(format: "%.1f", Date().timeIntervalSince(start))
            if hasFocus(input(app)) { XCTFail("\(how): the field had the focus \(t) s after the dismiss"); return }
            if app.keyboards.count > 0 { XCTFail("\(how): the keyboard was up \(t) s after the dismiss"); return }
            usleep(200_000)
        }
    }

    /// All frames once two reads 0.3 s apart agree within 0.5 pt and none are empty (up to `timeout`; the last read after that).
    @MainActor private func settledFrames(_ elements: [XCUIElement], timeout: TimeInterval = 5) -> [CGRect] {
        func read() -> [CGRect] { elements.map(\.frame) }
        func close(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) <= 0.5 && abs(a.minY - b.minY) <= 0.5
                && abs(a.width - b.width) <= 0.5 && abs(a.height - b.height) <= 0.5
        }
        var last = read()
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            usleep(300_000)
            let now = read()
            if now.allSatisfy({ !$0.isEmpty }) && zip(now, last).allSatisfy(close) { return now }
            last = now
        }
        return last
    }

    /// LUL-155: on iPad landscape (especially iPad mini landscape, where keyboard-avoided height is ~320-330 pt), opening the
    /// software keyboard in Chat must keep the rail's Home item, the "Ask Lull" title, and the TodayGlance panel anchored in place
    /// below the status bar, keep the composer cleanly above the keyboard at unchanged width, keep at least one message visible
    /// inside `chatScroll`, and restore all frames when the keyboard is dismissed.
    @MainActor func testIPadLandscapeKeyboardKeepsHeaderRailAndInputVisible() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("iPad landscape only")
        }
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft

        let app = launch(trace: true, extra: ["LULL_SEED_CHAT": "1"])
        let home = app.buttons["tab.home"]
        let title = app.staticTexts["Ask Lull"].firstMatch
        let send = app.buttons["chatSend"]
        let scroll = app.descendants(matching: .any)["chatScroll"].firstMatch
        let glance = app.descendants(matching: .any)["chatGlance"].firstMatch
        let messages = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'modelText' OR identifier == 'parentText'"))

        XCTAssertTrue(home.waitForExistence(timeout: 10), "tab.home exists")
        XCTAssertTrue(title.waitForExistence(timeout: 8), "Ask Lull title exists")
        XCTAssertTrue(send.waitForExistence(timeout: 8), "chatSend exists")
        XCTAssertTrue(scroll.waitForExistence(timeout: 8), "chatScroll exists")
        XCTAssertTrue(glance.waitForExistence(timeout: 8), "chatGlance exists in landscape")
        XCTAssertTrue(messages.firstMatch.waitForExistence(timeout: 8), "seeded chat messages exist")

        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "chatInput exists")

        let orientEnd = Date().addingTimeInterval(5)
        while app.windows.firstMatch.frame.width <= app.windows.firstMatch.frame.height && Date() < orientEnd {
            usleep(100_000)
        }
        XCTAssertGreaterThan(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height, "iPad is in landscape")

        let before = settledFrames([home, title, send, field, glance])
        let (beforeHome, beforeTitle, beforeSend, beforeField, beforeGlance) = (before[0], before[1], before[2], before[3], before[4])
        print("LUL-155 before: home=\(beforeHome) title=\(beforeTitle) send=\(beforeSend) field=\(beforeField) glance=\(beforeGlance)")

        field.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "on-screen keyboard appears")

        let withKeyboard = settledFrames([keyboard, home, title, send, field, glance])
        let (kbFrame, kbHome, kbTitle, kbSend, kbField, kbGlance) = (withKeyboard[0], withKeyboard[1], withKeyboard[2], withKeyboard[3], withKeyboard[4], withKeyboard[5])
        let kbScroll = scroll.frame
        print("LUL-155 kb: keyboard=\(kbFrame) home=\(kbHome) title=\(kbTitle) send=\(kbSend) field=\(kbField) scroll=\(kbScroll) glance=\(kbGlance)")

        XCTAssertGreaterThanOrEqual(kbHome.minY, 24, "tab.home stays below the status bar: \(kbHome)")
        XCTAssertEqual(kbHome.minY, beforeHome.minY, accuracy: 2, "tab.home did not jump upward: \(kbHome) vs \(beforeHome)")

        // On iPad mini landscape, the tight header stack compresses ~4.75 pt (35.25 vs 40.0, still 11+ pt below the 24 pt status bar)
        // while Air/Pro hold 0 pt drift; on broken main this jumps to -34 pt.
        XCTAssertGreaterThanOrEqual(kbTitle.minY, 24, "Ask Lull stays below the status bar: \(kbTitle)")
        XCTAssertEqual(kbTitle.minY, beforeTitle.minY, accuracy: 6, "Ask Lull did not jump upward: \(kbTitle) vs \(beforeTitle)")

        XCTAssertLessThanOrEqual(kbSend.maxY, kbFrame.minY + 1, "chatSend sits above the keyboard: send=\(kbSend) keyboard=\(kbFrame)")
        // iPadOS places a ~55 pt Input Assistant / Shortcuts bar above `app.keyboards.firstMatch.frame`, so the measured gap from
        // `chatSend.maxY` to `keyboard.minY` is ~63 pt (~8 pt composer bottom padding + ~55 pt assistant bar).
        let composerGap = kbFrame.minY - kbSend.maxY
        XCTAssertTrue((2...75).contains(composerGap), "chatSend sits cleanly above keyboard + Shortcuts bar (gap=\(composerGap) pt, send=\(kbSend), keyboard=\(kbFrame))")
        XCTAssertTrue(send.isHittable, "chatSend is visible and hittable above the keyboard")
        XCTAssertTrue(field.isHittable, "chatInput is visible and hittable above the keyboard")

        XCTAssertEqual(kbField.width, beforeField.width, accuracy: 2, "chatInput width stayed unchanged (rail remained visible): \(kbField) vs \(beforeField)")

        let visibleMessages = messages.allElementsBoundByIndex.filter { el in
            guard el.exists && !el.frame.isEmpty else { return false }
            let f = el.frame
            let overlap = f.intersection(kbScroll)
            return !overlap.isNull && overlap.height > 8 && f.maxY <= kbSend.minY + 2
        }
        XCTAssertFalse(visibleMessages.isEmpty, "at least one chat message is visible inside chatScroll \(kbScroll) above chatSend \(kbSend)")

        XCTAssertEqual(kbGlance.minY, beforeGlance.minY, accuracy: 2, "chatGlance top edge stayed anchored: \(kbGlance) vs \(beforeGlance)")

        // Dismiss by tapping the messages (matching `tapTheMessagesAndCheckTheKeyboardStaysAway`) so `focused = false` resigns
        // first responder completely and closes both the keyboard and iPadOS's Shortcuts bar (tapping the keyboard's Hide key
        // leaves the 61 pt minimized Shortcuts bar up on iPadOS 27.3 simulators).
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 24)).tap()
        let dismissEnd = Date().addingTimeInterval(3)
        while (hasFocus(field) || app.keyboards.count > 0) && Date() < dismissEnd { usleep(100_000) }
        XCTAssertFalse(hasFocus(field), "field resigned focus after tapping chatScroll")
        XCTAssertEqual(app.keyboards.count, 0, "keyboard dismissed")

        let after = settledFrames([home, title, send, field, glance])
        let (afterHome, afterTitle, afterSend, afterField, afterGlance) = (after[0], after[1], after[2], after[3], after[4])
        print("LUL-155 after: home=\(afterHome) title=\(afterTitle) send=\(afterSend) field=\(afterField) glance=\(afterGlance)")

        XCTAssertEqual(afterHome.minY, beforeHome.minY, accuracy: 2, "tab.home restored: \(afterHome) vs \(beforeHome)")
        XCTAssertEqual(afterTitle.minY, beforeTitle.minY, accuracy: 2, "Ask Lull restored: \(afterTitle) vs \(beforeTitle)")
        XCTAssertEqual(afterSend.maxY, beforeSend.maxY, accuracy: 2, "chatSend restored: \(afterSend) vs \(beforeSend)")
        XCTAssertEqual(afterField.minY, beforeField.minY, accuracy: 2, "chatInput restored: \(afterField) vs \(beforeField)")
        XCTAssertEqual(afterField.width, beforeField.width, accuracy: 2, "chatInput width restored: \(afterField) vs \(beforeField)")
        XCTAssertEqual(afterGlance.minY, beforeGlance.minY, accuracy: 2, "chatGlance restored: \(afterGlance) vs \(beforeGlance)")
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
