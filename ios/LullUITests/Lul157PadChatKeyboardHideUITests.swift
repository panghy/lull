import XCTest

/// LUL-157: on iPad (both portrait and landscape, iPad mini and iPad Pro 13"), hiding the software keyboard
/// via the iPad keyboard's Hide key must return the Chat composer within 2 pt of its closed bottom position
/// (0 pt gap instead of stuck ~61 pt up), keep title and TodayGlance unshifted, keep Send and input genuinely
/// interactive via real coordinate taps through iPadOS's invisible pass-through overlay, and lift cleanly back
/// above the keyboard on refocus.
///
/// Supports optional proof-shot capture via:
/// - `TEST_RUNNER_LULL_LUL157_SHOT_DIR=/abs/dir`
/// - `TEST_RUNNER_LULL_LUL157_SHOT_TAG=before|after`
final class Lul157PadChatKeyboardHideUITests: XCTestCase {
    @MainActor private var launchedApp: XCUIApplication?
    @MainActor private var didRotateOnPad = false

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() {
        nonisolated(unsafe) let test = self   // tearDown runs on the main thread (assumeIsolated checks it); XCTestCase is not Sendable
        MainActor.assumeIsolated {
            // Capture failure/fallback layout screenshot BEFORE terminating the app or resetting orientation
            // so failure attachments always show the live app screen instead of SpringBoard.
            test.keepLayoutShotUnlessSkipped()
            test.launchedApp?.terminate()
            test.launchedApp = nil
            if test.didRotateOnPad {
                XCUIDevice.shared.orientation = .portrait
                test.didRotateOnPad = false
            }
        }
        super.tearDown()
    }

    // MARK: - Helpers

    @MainActor private func launch(landscape: Bool, extra: [String: String] = [:]) throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        if landscape {
            didRotateOnPad = true
            XCUIDevice.shared.orientation = .landscapeLeft
        } else {
            XCUIDevice.shared.orientation = .portrait
        }
        let app = XCUIApplication()
        launchedApp = app
        app.launchEnvironment = [
            "LULL_MOCK": "1",
            "LULL_NOW": "2026-12-08T14:10",
            "LULL_SHEET": "chat",
            "LULL_SEED_CHAT": "1",
            "LULL_CHAT_TRACE": "1",
        ].merging(extra) { $1 }
        app.launch()
        XCTAssertTrue(
            app.waitForOrientation(landscape: landscape, timeout: 8),
            "iPad reached \(landscape ? "landscape" : "portrait") orientation"
        )
        app.windows.firstMatch.waitForSettledFrame()
        return app
    }

    @MainActor private func input(_ app: XCUIApplication) -> XCUIElement {
        let field = app.textFields["chatInput"]
        return field.exists ? field : app.textViews["chatInput"]
    }

    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor private func key(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.keyboards.firstMatch.keys.matching(NSPredicate(format: "label ==[c] %@", label)).firstMatch
    }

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

    @MainActor private func fullSoftwareKeyboardVisible(_ app: XCUIApplication) -> Bool {
        let kb = app.keyboards.firstMatch
        return kb.exists && kb.frame.height >= 150
    }

    @MainActor private func waitForFullSoftwareKeyboard(_ app: XCUIApplication, timeout: TimeInterval = 5) -> Bool {
        app.waitUntil(timeout: timeout, interval: 0.15) { self.fullSoftwareKeyboardVisible(app) }
    }

    @MainActor private func expandMinimizedKeyboardIfNeeded(_ app: XCUIApplication) -> Bool {
        let showPred = NSPredicate(
            format: "label ==[c] 'show keyboard' OR identifier ==[c] 'show keyboard' OR label ==[c] 'keyboard'"
        )
        for query in [app.keyboards.firstMatch.buttons, app.buttons] {
            let btn = query.matching(showPred).firstMatch
            if btn.exists && btn.isHittable {
                btn.tap()
                if waitForFullSoftwareKeyboard(app, timeout: 2.5) { return true }
                let menuShow = app.buttons.matching(NSPredicate(format: "label ==[c] 'show keyboard'")).firstMatch
                if menuShow.waitForExistence(timeout: 1.5) && menuShow.isHittable {
                    menuShow.tap()
                    if waitForFullSoftwareKeyboard(app, timeout: 2.5) { return true }
                }
            }
        }
        return fullSoftwareKeyboardVisible(app)
    }

    @MainActor private func focusAndEnsureFullKeyboard(_ app: XCUIApplication, field: XCUIElement) {
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if waitForFullSoftwareKeyboard(app, timeout: 3.5) { return }
        if expandMinimizedKeyboardIfNeeded(app) { return }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        _ = waitForFullSoftwareKeyboard(app, timeout: 3)
    }

    @MainActor private func refocusViaCoordinateTap(_ app: XCUIApplication, field: XCUIElement, scroll: XCUIElement) {
        // Coordinate-tap the center of `chatInput` so real touches pass straight through iPadOS's invisible 81 pt overlay.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if waitForFullSoftwareKeyboard(app, timeout: 2.5) { return }
        if expandMinimizedKeyboardIfNeeded(app) { return }
        // If `chatInput` kept first responder after Hide Keyboard + Send, blur via scroll tap then coordinate-tap `chatInput` again.
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 24)).tap()
        usleep(400_000)
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if waitForFullSoftwareKeyboard(app, timeout: 3.0) { return }
        _ = expandMinimizedKeyboardIfNeeded(app)
    }

    @MainActor private func typeOnScreen(_ app: XCUIApplication, field: XCUIElement, text: String) {
        // Tap on-screen keyboard letter keys (like ChatComposerUITests) so iPadOS 27 does not fold the keyboard as a hardware-keyboard event.
        var tappedAll = true
        for ch in text {
            let k = key(app, String(ch))
            if k.exists && k.isHittable {
                k.tap()
            } else {
                tappedAll = false
                break
            }
        }
        if !tappedAll {
            field.typeText(text)
        }
    }

    @MainActor private func hideKeyboardKey(_ app: XCUIApplication) -> XCUIElement? {
        let kb = app.keyboards.firstMatch
        let pred = NSPredicate(
            format: "label ==[c] 'hide keyboard' OR identifier ==[c] 'hide keyboard' OR label ==[c] 'dismiss keyboard' OR identifier ==[c] 'dismiss keyboard' OR label ==[c] 'dismiss'"
        )
        for query in [kb.buttons, kb.keys, app.buttons] {
            let match = query.matching(pred).firstMatch
            if match.exists && match.isHittable { return match }
        }
        return nil
    }

    @MainActor private func saveProofShotIfConfigured(app: XCUIApplication, landscape: Bool, stage: String) {
        guard let dir = ProcessInfo.processInfo.environment["LULL_LUL157_SHOT_DIR"], !dir.isEmpty else { return }
        let tag = ProcessInfo.processInfo.environment["LULL_LUL157_SHOT_TAG"] ?? "shot"
        let win = app.windows.firstMatch.frame
        let shortSide = min(win.width, win.height)
        let deviceTag = shortSide < 800 ? "ipad-mini" : (shortSide >= 1000 ? "ipad-pro-13" : "ipad")
        let orientTag = landscape ? "landscape" : "portrait"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let image = XCUIScreen.main.screenshot().image
        let upright = UIGraphicsImageRenderer(
            size: image.size,
            format: {
                let f = UIGraphicsImageRendererFormat()
                f.scale = image.scale
                return f
            }()
        ).image { _ in
            image.draw(at: .zero)
        }
        let path = "\(dir)/lul-157-\(tag)-\(deviceTag)-\(orientTag)-\(stage).png"
        try? upright.pngData()?.write(to: URL(fileURLWithPath: path))
    }

    @MainActor private func verifyHideKeyboardRestoresComposer(landscape: Bool) throws {
        let app = try launch(landscape: landscape)

        let orientTag = landscape ? "landscape" : "portrait"
        let window = app.windows.firstMatch.frame
        let send = app.buttons["chatSend"]
        let scroll = el(app, "chatScroll")
        let title = app.staticTexts["Ask Lull"].firstMatch
        let glance = el(app, "chatGlance")

        XCTAssertTrue(send.waitForExistence(timeout: 10), "\(orientTag): chatSend exists")
        XCTAssertTrue(scroll.waitForExistence(timeout: 8), "\(orientTag): chatScroll exists")
        XCTAssertTrue(title.waitForExistence(timeout: 8), "\(orientTag): Ask Lull title exists")
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 8), "\(orientTag): chatInput exists")
        if landscape {
            XCTAssertTrue(glance.waitForExistence(timeout: 8), "\(orientTag): chatGlance exists in landscape")
        }

        // 1. Measure closed baseline position.
        let closed = settledFrames(landscape ? [send, field, title, glance] : [send, field, title])
        let (closedSend, closedField, closedTitle) = (closed[0], closed[1], closed[2])
        let closedGlance = landscape ? closed[3] : .zero
        print("LUL-157 \(orientTag) closed: window=\(window) send=\(closedSend) field=\(closedField) title=\(closedTitle) glance=\(closedGlance)")
        saveProofShotIfConfigured(app: app, landscape: landscape, stage: "closed")

        // 2. Focus composer -> software keyboard rises cleanly above bottom with title and TodayGlance unshifted.
        focusAndEnsureFullKeyboard(app, field: field)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(
            fullSoftwareKeyboardVisible(app),
            "\(orientTag): full software keyboard appeared (exists=\(keyboard.exists), frame=\(keyboard.exists ? "\(keyboard.frame)" : "none"))"
        )

        let kbUp = settledFrames(landscape ? [keyboard, send, field, title, glance] : [keyboard, send, field, title])
        let (kbFrame, kbSend, kbField, kbTitle) = (kbUp[0], kbUp[1], kbUp[2], kbUp[3])
        let kbGlance = landscape ? kbUp[4] : .zero
        print("LUL-157 \(orientTag) kb-up: kb=\(kbFrame) send=\(kbSend) field=\(kbField) title=\(kbTitle) glance=\(kbGlance)")
        keepLayoutShot("\(orientTag)-keyboard-up")
        saveProofShotIfConfigured(app: app, landscape: landscape, stage: "keyboard-up")

        XCTAssertLessThanOrEqual(kbSend.maxY, kbFrame.minY + 1, "\(orientTag): chatSend sits above keyboard (send=\(kbSend), kb=\(kbFrame))")
        XCTAssertLessThan(kbSend.maxY, closedSend.maxY - 100, "\(orientTag): composer rose when keyboard appeared (kbSend=\(kbSend.maxY), closedSend=\(closedSend.maxY))")
        XCTAssertGreaterThan(kbTitle.minY, 0, "\(orientTag): Ask Lull title stays on screen (title=\(kbTitle))")
        if landscape {
            XCTAssertEqual(kbGlance.minY, 0, accuracy: 2, "\(orientTag): chatGlance top stays at window top (glance=\(kbGlance))")
            XCTAssertEqual(kbGlance.height, window.height, accuracy: 2, "\(orientTag): chatGlance height stays full window height (glance=\(kbGlance), window=\(window))")
        }

        // Type "hi" BEFORE hiding so we can prove real coordinate-tap Send works through iPadOS's pass-through overlay after Hide Keyboard.
        let parentBubbles = app.descendants(matching: .any).matching(identifier: "parentText")
        let parentCountBefore = parentBubbles.count
        typeOnScreen(app, field: field, text: "hi")
        XCTAssertTrue(send.waitForEnabled(timeout: 5), "\(orientTag): chatSend enabled after typing 'hi'")

        // 3. Tap iPad keyboard's Hide Keyboard key -> composer must return within 2 pt of closed maxY.
        guard let hideKey = hideKeyboardKey(app) else {
            let buttonLabels = keyboard.buttons.allElementsBoundByIndex.map(\.label)
            let keyLabels = keyboard.keys.allElementsBoundByIndex.map(\.label)
            XCTFail("\(orientTag): iPad keyboard Hide key not found (buttons=\(buttonLabels), keys=\(keyLabels))")
            return
        }
        hideKey.tap()

        let hid = app.waitUntil(timeout: 4, interval: 0.15) {
            !self.fullSoftwareKeyboardVisible(app)
        }
        XCTAssertTrue(
            hid,
            "\(orientTag): full software keyboard hid after tapping Hide key (exists=\(keyboard.exists), frame=\(keyboard.exists ? "\(keyboard.frame)" : "none"))"
        )

        let afterHide = settledFrames(landscape ? [send, field, title, glance] : [send, field, title])
        let (afterHideSend, afterHideField, afterHideTitle) = (afterHide[0], afterHide[1], afterHide[2])
        let afterHideGlance = landscape ? afterHide[3] : .zero
        let gap = closedSend.maxY - afterHideSend.maxY
        print("LUL-157 \(orientTag) after-hide: send=\(afterHideSend) field=\(afterHideField) title=\(afterHideTitle) glance=\(afterHideGlance) gap=\(gap) pt")

        // Capture after-hide proof shots BEFORE asserting so RED runs on unpatched main capture the ~61 pt gap.
        keepLayoutShot("\(orientTag)-after-hide")
        saveProofShotIfConfigured(app: app, landscape: landscape, stage: "after-hide")

        XCTAssertEqual(
            afterHideSend.maxY,
            closedSend.maxY,
            accuracy: 2.0,
            "\(orientTag): LUL-157 composer send button must return within 2 pt of closed maxY after Hide keyboard (closed=\(closedSend.maxY), afterHide=\(afterHideSend.maxY), stuck gap=\(gap) pt)"
        )
        XCTAssertEqual(
            afterHideField.maxY,
            closedField.maxY,
            accuracy: 2.0,
            "\(orientTag): LUL-157 composer input must return within 2 pt of closed maxY after Hide keyboard (closed=\(closedField.maxY), afterHide=\(afterHideField.maxY))"
        )
        XCTAssertGreaterThan(afterHideTitle.minY, 0, "\(orientTag): Ask Lull title stays on screen after hide (title=\(afterHideTitle))")
        if landscape {
            XCTAssertEqual(afterHideGlance.minY, closedGlance.minY, accuracy: 2, "\(orientTag): chatGlance top unchanged after hide")
            XCTAssertEqual(afterHideGlance.height, closedGlance.height, accuracy: 2, "\(orientTag): chatGlance height unchanged after hide")
        }

        // 4. Prove real touchability through iPadOS's invisible pass-through 81 pt overlay (do NOT rely on XCUI's fooled `isHittable`):
        //    coordinate-tap the center of `chatSend` and verify "hi" actually sends (input clears & message bubble appears).
        send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let hiBubble = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'parentText' AND label ==[c] 'hi'"))
            .firstMatch
        XCTAssertTrue(
            hiBubble.waitForExistence(timeout: 8),
            "\(orientTag): coordinate-tapping chatSend after Hide Keyboard actually sent 'hi'"
        )
        XCTAssertGreaterThan(
            parentBubbles.count,
            parentCountBefore,
            "\(orientTag): parent message count increased after coordinate-tapping chatSend"
        )
        let inputCleared = app.waitUntil(timeout: 5, interval: 0.15) {
            let v = (self.input(app).value as? String) ?? ""
            return v.isEmpty || v == self.input(app).placeholderValue
        }
        XCTAssertTrue(
            inputCleared,
            "\(orientTag): chatInput cleared back to placeholder after sending 'hi' (value=\((input(app).value as? String) ?? "nil"))"
        )

        // 5. Coordinate-tap center of `chatInput` to refocus -> software keyboard rises back cleanly with nothing shifted off-screen.
        refocusViaCoordinateTap(app, field: input(app), scroll: scroll)
        XCTAssertTrue(
            fullSoftwareKeyboardVisible(app),
            "\(orientTag): full software keyboard reappeared on coordinate-tap refocus (exists=\(keyboard.exists), frame=\(keyboard.exists ? "\(keyboard.frame)" : "none"))"
        )

        let refocused = settledFrames(landscape ? [keyboard, send, field, title, glance] : [keyboard, send, field, title])
        let (refocusKb, refocusSend, refocusField, refocusTitle) = (refocused[0], refocused[1], refocused[2], refocused[3])
        let refocusGlance = landscape ? refocused[4] : .zero
        print("LUL-157 \(orientTag) refocused: kb=\(refocusKb) send=\(refocusSend) field=\(refocusField) title=\(refocusTitle) glance=\(refocusGlance)")
        keepLayoutShot("\(orientTag)-refocused")
        saveProofShotIfConfigured(app: app, landscape: landscape, stage: "refocused")

        XCTAssertLessThanOrEqual(refocusSend.maxY, refocusKb.minY + 1, "\(orientTag): chatSend sits above keyboard after refocus")
        XCTAssertEqual(refocusSend.maxY, kbSend.maxY, accuracy: 4, "\(orientTag): chatSend returns to keyboard-up position on refocus")
        XCTAssertLessThan(refocusSend.maxY, closedSend.maxY - 100, "\(orientTag): composer rose back above closed position on refocus")
        XCTAssertGreaterThan(refocusTitle.minY, 0, "\(orientTag): Ask Lull title stays on screen on refocus (title=\(refocusTitle))")
        if landscape {
            XCTAssertEqual(refocusGlance.minY, 0, accuracy: 2, "\(orientTag): chatGlance top stays at window top on refocus")
            XCTAssertEqual(refocusGlance.height, window.height, accuracy: 2, "\(orientTag): chatGlance height stays full window height on refocus")
        }

        // Leave the simulator cleanly unfocused before tearDown terminates the app.
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 24)).tap()
    }

    // MARK: - Tests

    @MainActor func testPortraitHideKeyboardRestoresComposerAndRefocusLiftsIt() throws {
        try verifyHideKeyboardRestoresComposer(landscape: false)
    }

    @MainActor func testLandscapeHideKeyboardRestoresComposerAndRefocusLiftsIt() throws {
        try verifyHideKeyboardRestoresComposer(landscape: true)
    }
}
