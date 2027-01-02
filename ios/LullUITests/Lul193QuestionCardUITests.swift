import XCTest

/// LUL-193: UI regression tests for Home `QuestionCard` and Chat `ChatQuestion` answer layout,
/// footer `Skip` placement, multi-item step counter, and opt-in 12-shot P&D visual verification matrix.
final class Lul193QuestionCardUITests: LullUITestCase {
    private static let ax5Category = "UICTContentSizeCategoryAccessibilityXXXL"

    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor private func launchApp(
        now: String = "2026-12-08T14:10",
        extra: [String: String] = [:],
        size: String? = nil,
        landscape: Bool = false
    ) -> XCUIApplication {
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        }
        let app = XCUIApplication()
        if let size { app.launchArguments = ["-UIPreferredContentSizeCategoryName", size] }
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now, "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }

    private func assertNoOverlaps(_ frames: [CGRect], context: String, file: StaticString = #filePath, line: UInt = #line) {
        for i in frames.indices {
            for j in (i + 1)..<frames.count {
                let inter = frames[i].intersection(frames[j])
                let overlaps = !inter.isNull && inter.width > 0.5 && inter.height > 0.5
                XCTAssertFalse(
                    overlaps,
                    "\(context): options \(i) and \(j) overlap: \(frames[i]) vs \(frames[j])",
                    file: file,
                    line: line
                )
            }
        }
    }

    // MARK: - 1. Skip footer sits strictly below answers and meets 44 pt tap target

    @MainActor func testSkipSitsBelowAnswersAndIsAtLeast44PtTall() {
        let app = launchApp(extra: ["LULL_QUESTION": "1"])
        defer { app.terminate() }

        let card = el(app, "questionCard")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "questionCard visible")
        let options = ["Yes", "A little", "No"].map { app.buttons["question.option.\($0)"] }
        for opt in options {
            XCTAssertTrue(opt.waitForExistence(timeout: 5), "option \(opt.identifier) visible")
        }
        let skip = app.buttons["question.skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5), "question.skip visible")

        let frames = options.map { $0.waitForSettledFrame() }
        let skipFrame = skip.waitForSettledFrame()
        assertNoOverlaps(frames, context: "LULL_QUESTION=1")

        for (opt, frame) in zip(options, frames) {
            XCTAssertGreaterThanOrEqual(frame.height, 43.5, "\(opt.identifier) height >= 44 pt: \(frame)")
        }
        let answersMaxY = frames.map(\.maxY).max() ?? 0
        XCTAssertGreaterThan(skipFrame.minY, answersMaxY - 0.5, "Skip sits strictly below answers: skip=\(skipFrame), answersMaxY=\(answersMaxY)")
        XCTAssertGreaterThanOrEqual(skipFrame.height, 43.5, "Skip height >= 44 pt: \(skipFrame)")
    }

    // MARK: - 2. Multi-item question advances header from "1 of 2" to "2 of 2"

    @MainActor func testMultiItemQuestionHeaderAdvancesFrom1Of2To2Of2() {
        let app = launchApp(extra: ["LULL_QUESTION": "1"])
        defer { app.terminate() }

        let step = app.staticTexts["question.step"]
        XCTAssertTrue(step.waitForExistence(timeout: 10), "question.step visible for 2-item question")
        XCTAssertEqual(step.label, "1 of 2", "initial header shows lowercase '1 of 2'")

        tap(app, "question.option.Yes")
        XCTAssertTrue(
            app.waitUntil(timeout: 5) { step.exists && step.label == "2 of 2" },
            "tapping an answer advances header to '2 of 2', got '\(step.label)'"
        )
    }

    // MARK: - 3. Wet-diapers 4-answer question wraps cleanly with zero overlap and footer Skip

    @MainActor func testDiapersQuestionWrapsWithoutOverlapAndSkipBelow() {
        let app = launchApp(extra: ["LULL_QUESTION": "diapers"])
        defer { app.terminate() }

        let card = el(app, "questionCard")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "diapers questionCard visible")
        XCTAssertFalse(app.staticTexts["question.step"].exists, "single-item question omits step count")

        let labels = ["Yes, as usual", "Fewer than usual", "None since waking", "Not sure"]
        let buttons = labels.map { app.buttons["question.option.\($0)"] }
        for b in buttons {
            XCTAssertTrue(b.waitForExistence(timeout: 5), "diapers option \(b.identifier) exists")
        }
        let skip = app.buttons["question.skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5), "question.skip exists")

        let cardFrame = card.waitForSettledFrame()
        let frames = buttons.map { $0.waitForSettledFrame() }
        let skipFrame = skip.waitForSettledFrame()

        assertNoOverlaps(frames, context: "LULL_QUESTION=diapers")
        for (label, frame) in zip(labels, frames) {
            XCTAssertGreaterThanOrEqual(frame.height, 43.5, "diapers '\(label)' >= 44 pt tall: \(frame)")
            XCTAssertLessThanOrEqual(frame.maxX, cardFrame.maxX + 0.5, "diapers '\(label)' stays inside card: \(frame) vs \(cardFrame)")
        }
        let answersMaxY = frames.map(\.maxY).max() ?? 0
        XCTAssertGreaterThan(skipFrame.minY, answersMaxY - 0.5, "Skip sits below diapers answers: skip=\(skipFrame), maxY=\(answersMaxY)")
        XCTAssertGreaterThanOrEqual(skipFrame.height, 43.5, "Skip >= 44 pt tall")
    }

    // MARK: - 4. Long-label temperature question stacks full-width vertically with Skip below

    @MainActor func testTemperatureQuestionStacksFullWidthWithSkipBelow() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        defer {
            if isPad { XCUIDevice.shared.orientation = .portrait }
        }
        // On iPad, rotate to landscape so QuestionCard renders in the ~340 pt right column where long labels stack
        // (portrait's ~600+ pt column legitimately wraps them).
        let app = launchApp(extra: ["LULL_QUESTION": "temp"], landscape: isPad)
        defer { app.terminate() }
        if isPad {
            XCTAssertTrue(app.waitForOrientation(landscape: true, timeout: 8), "iPad rotated to landscape right column")
        }

        let card = el(app, "questionCard")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "temp questionCard visible")

        let labels = ["No fever", "Under 38 °C / 100.4 °F", "38 °C / 100.4 °F or higher", "Not checked"]
        let buttons = labels.map { app.buttons["question.option.\($0)"] }
        for b in buttons {
            XCTAssertTrue(b.waitForExistence(timeout: 5), "temp option \(b.identifier) exists")
        }
        let skip = app.buttons["question.skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5), "question.skip exists")

        let frames = buttons.map { $0.waitForSettledFrame() }
        let skipFrame = skip.waitForSettledFrame()
        assertNoOverlaps(frames, context: "LULL_QUESTION=temp")

        let firstWidth = frames[0].width
        for (i, frame) in frames.enumerated() {
            XCTAssertGreaterThanOrEqual(frame.height, 43.5, "temp pill \(i) >= 44 pt tall: \(frame)")
            XCTAssertEqual(frame.width, firstWidth, accuracy: 2.0, "stacked temp pills share full width: \(frame) vs \(firstWidth)")
            if i > 0 {
                XCTAssertGreaterThan(frame.minY, frames[i - 1].maxY - 0.5, "temp pill \(i) sits on its own row below pill \(i - 1)")
            }
        }
        let answersMaxY = frames.map(\.maxY).max() ?? 0
        XCTAssertGreaterThan(skipFrame.minY, answersMaxY - 0.5, "Skip sits strictly below stacked temp answers")
        XCTAssertGreaterThanOrEqual(skipFrame.height, 43.5, "Skip >= 44 pt tall")
    }

    // MARK: - 5. Opt-in 12-shot P&D Verification Matrix (LULL_LUL193_SHOTS)

    /// Opt-in visual verification strip gated on `LULL_LUL193_SHOTS` (pre-skipped in default gate runs).
    /// Pass `TEST_RUNNER_LULL_LUL193_SHOTS=/path/to/dir` and optional `TEST_RUNNER_LULL_LUL193_SHOT_PREFIX=<device>-`
    /// across iPad Pro 13", iPad mini, iPhone SE, and iPhone 17 Pro to capture all 12 spec verification shots.
    @MainActor func testVisualShots() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LULL_LUL193_SHOTS"] != nil, "LULL_LUL193_SHOTS not set")
        let raw = ProcessInfo.processInfo.environment["LULL_LUL193_SHOTS"] ?? ""
        let prefix = ProcessInfo.processInfo.environment["LULL_LUL193_SHOT_PREFIX"] ?? ""
        let dir: String? = raw.hasPrefix("/") ? raw : nil
        if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }

        func shot(_ app: XCUIApplication, _ name: String) {
            usleep(600_000)
            let fullName = "\(prefix)\(name)"
            let png = (UIDevice.current.userInterfaceIdiom == .pad ? XCUIScreen.main.screenshot() : app.screenshot()).pngRepresentation
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = fullName
            attachment.lifetime = .keepAlways
            add(attachment)
            if let dir { try? png.write(to: URL(fileURLWithPath: "\(dir)/\(fullName).png")) }
        }

        if UIDevice.current.userInterfaceIdiom == .pad {
            defer { XCUIDevice.shared.orientation = .portrait }

            // Shots 1 & 3: iPad landscape (right column) — wet diapers, 4 answers
            XCUIDevice.shared.orientation = .landscapeLeft
            var app = XCUIApplication()
            app.launchEnvironment = [
                "LULL_MOCK": "1",
                "LULL_NOW": "2026-12-08T14:10",
                "LULL_UITEST_NO_ANIM": "1",
                "LULL_SCREENSHOT": "1",
                "LULL_QUESTION": "diapers",
            ]
            app.launch()
            XCTAssertTrue(app.waitForOrientation(landscape: true, timeout: 8))
            XCTAssertTrue(el(app, "questionCard").waitForExistence(timeout: 10))
            shot(app, "ipad-landscape-diapers")
            app.terminate()

            // Shot 2: iPad portrait — wet diapers
            XCUIDevice.shared.orientation = .portrait
            app = XCUIApplication()
            app.launchEnvironment = [
                "LULL_MOCK": "1",
                "LULL_NOW": "2026-12-08T14:10",
                "LULL_UITEST_NO_ANIM": "1",
                "LULL_SCREENSHOT": "1",
                "LULL_QUESTION": "diapers",
            ]
            app.launch()
            XCTAssertTrue(app.waitForOrientation(landscape: false, timeout: 8))
            XCTAssertTrue(el(app, "questionCard").waitForExistence(timeout: 10))
            shot(app, "ipad-portrait-diapers")
            app.terminate()

            // Shot 10a: iPhone Duo folded (466x678 + 100 pt vertical bar) — wet diapers
            XCUIDevice.shared.orientation = .portrait
            app = XCUIApplication()
            app.launchEnvironment = [
                "LULL_MOCK": "1",
                "LULL_NOW": "2026-12-08T14:10",
                "LULL_UITEST_NO_ANIM": "1",
                "LULL_SCREENSHOT": "1",
                "LULL_WINDOW": "466x678",
                "LULL_SAFE_TRAILING": "100",
                "LULL_VERTICAL_BAR_EDGE": "2",
                "LULL_QUESTION": "diapers",
            ]
            app.launch()
            XCTAssertTrue(el(app, "questionCard").waitForExistence(timeout: 10))
            shot(app, "duo-folded-diapers")
            app.terminate()

            // Shot 10b: iPhone Duo unfolded portrait (669x951) — wet diapers
            app = XCUIApplication()
            app.launchEnvironment = [
                "LULL_MOCK": "1",
                "LULL_NOW": "2026-12-08T14:10",
                "LULL_UITEST_NO_ANIM": "1",
                "LULL_SCREENSHOT": "1",
                "LULL_WINDOW": "669x951",
                "LULL_QUESTION": "diapers",
            ]
            app.launch()
            XCTAssertTrue(el(app, "questionCard").waitForExistence(timeout: 10))
            shot(app, "duo-unfolded-portrait-diapers")
            app.terminate()

            // Shot 10c: iPhone Duo unfolded landscape (951x669) — wet diapers
            XCUIDevice.shared.orientation = .landscapeLeft
            app = XCUIApplication()
            app.launchEnvironment = [
                "LULL_MOCK": "1",
                "LULL_NOW": "2026-12-08T14:10",
                "LULL_UITEST_NO_ANIM": "1",
                "LULL_SCREENSHOT": "1",
                "LULL_WINDOW": "951x669",
                "LULL_QUESTION": "diapers",
            ]
            app.launch()
            XCTAssertTrue(app.waitForOrientation(landscape: true, timeout: 8))
            XCTAssertTrue(el(app, "questionCard").waitForExistence(timeout: 10))
            shot(app, "duo-unfolded-landscape-diapers")
            app.terminate()
        } else {
            defer { XCUIDevice.shared.orientation = .portrait }

            // Shot 4: iPhone portrait — wet diapers (4 answers)
            var app = launchApp(extra: ["LULL_SCREENSHOT": "1", "LULL_QUESTION": "diapers"])
            XCTAssertTrue(el(app, "questionCard").waitForExistence(timeout: 10))
            shot(app, "iphone-portrait-diapers")
            app.terminate()

            // Shot 5: iPhone portrait — long labels (temperature stack)
            app = launchApp(extra: ["LULL_SCREENSHOT": "1", "LULL_QUESTION": "temp"])
            XCTAssertTrue(el(app, "questionCard").waitForExistence(timeout: 10))
            shot(app, "iphone-portrait-temp")
            app.terminate()

            // Shot 6: iPhone portrait — 2 answers
            app = launchApp(extra: ["LULL_SCREENSHOT": "1", "LULL_QUESTION": "two"])
            XCTAssertTrue(el(app, "questionCard").waitForExistence(timeout: 10))
            shot(app, "iphone-portrait-two")
            app.terminate()

            // Shot 7: iPhone landscape — wet diapers.
            // iPhone is portrait-locked in Info.plist (UISupportedInterfaceOrientations = [Portrait]), so omitting
            // waitForOrientation here is intentional and confirms the layout remains intact under a rotation attempt.
            XCUIDevice.shared.orientation = .landscapeLeft
            app = launchApp(extra: ["LULL_SCREENSHOT": "1", "LULL_QUESTION": "diapers"])
            XCTAssertTrue(el(app, "questionCard").waitForExistence(timeout: 10))
            shot(app, "iphone-landscape-diapers")
            app.terminate()
            XCUIDevice.shared.orientation = .portrait

            // Shot 8: iPhone portrait — AX5 wet diapers (two frames: header + top pills, then bottom pills + footer Skip)
            app = launchApp(extra: ["LULL_SCREENSHOT": "1", "LULL_QUESTION": "diapers"], size: Self.ax5Category)
            let axCard = el(app, "questionCard")
            XCTAssertTrue(axCard.waitForExistence(timeout: 10))
            let axScroll = el(app, "homeScroll")
            let screenH = app.windows.firstMatch.frame.height
            let babyChip = app.buttons["babyChip"].firstMatch
            let topBarMaxY = max(axScroll.frame.minY, (babyChip.exists && !babyChip.frame.isEmpty) ? babyChip.frame.maxY : 0)
            let clearTopY = topBarMaxY + 14
            // 8a: zero-inertia small drags (~13% of scrollH) until the card header sits cleanly below the top bar
            for _ in 0..<12 where axCard.frame.minY > screenH * 0.42 {
                let start = axScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60))
                let end = axScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.47))
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
                usleep(200_000)
            }
            // If a drag crept into the top fade, nudge gently back down so the rounded top corners & progress bar stay clear
            for _ in 0..<8 where axCard.frame.minY < clearTopY {
                let start = axScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                let end = axScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.53))
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
                usleep(200_000)
            }
            shot(app, "iphone-portrait-ax5-diapers-top")

            // 8b: continue scrolling until the lower stacked pills and footer Skip are cleanly visible
            let axSkip = app.buttons["question.skip"]
            for _ in 0..<6 where !axSkip.isHittable {
                axScroll.swipeUp(velocity: .slow)
            }
            shot(app, "iphone-portrait-ax5-diapers-bottom")
            app.terminate()

            // Shot 9: iPhone portrait — 2-item question ("1 of 2")
            app = launchApp(extra: ["LULL_SCREENSHOT": "1", "LULL_QUESTION": "1"])
            XCTAssertTrue(el(app, "questionCard").waitForExistence(timeout: 10))
            shot(app, "iphone-portrait-two-item-1of2")
            app.terminate()

            // Shot 11: iPhone portrait — Chat question with text field + Send + footer Skip
            app = launchApp(extra: ["LULL_SCREENSHOT": "1", "LULL_SEED_CHAT": "question"])
            tap(app, "tab.chat")
            XCTAssertTrue(el(app, "chatQuestion").waitForExistence(timeout: 10))
            shot(app, "iphone-portrait-chat-question")
            app.terminate()

            // Shot 12: iPhone portrait — Light system appearance (the app forces dark; confirm no visual change)
            do {
                let priorAppearance = XCUIDevice.shared.appearance
                XCUIDevice.shared.appearance = .light
                defer { XCUIDevice.shared.appearance = priorAppearance }
                let lightApp = launchApp(extra: ["LULL_SCREENSHOT": "1", "LULL_QUESTION": "diapers"])
                XCTAssertTrue(el(lightApp, "questionCard").waitForExistence(timeout: 10))
                XCTAssertTrue(lightApp.buttons["question.skip"].waitForExistence(timeout: 5))
                shot(lightApp, "iphone-portrait-light-diapers")
                lightApp.terminate()
            }
        }
    }
}
