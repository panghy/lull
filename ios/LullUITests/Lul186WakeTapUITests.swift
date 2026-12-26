import XCTest

/// LUL-186: the Home timeline's Woke up row opens the Woke up card (a form sheet on the iPhone and the iPad, never a popover). Save
/// moves the wake-up, the row shows the new time at once and "Wake-up saved" offers Undo, which puts the old time back. At night a
/// wake-up only the plan knows (case c) is a plain row: no Button trait, nothing opens. Its VoiceOver hint is pinned in
/// Lul186WakeTapTests (XCUIElement does not expose hints).
final class Lul186WakeTapUITests: LullUITestCase {
    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor private func launchApp(now: String = "2026-12-08T14:10", extra: [String: String] = [:], size: String? = nil) -> XCUIApplication {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        if let size { app.launchArguments = ["-UIPreferredContentSizeCategoryName", size] }
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now, "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }

    /// The iPhone's second Home page.
    @MainActor private func swipeToTimeline(_ app: XCUIApplication) {
        XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 10))
        app.swipeLeft()
        XCTAssertTrue(el(app, "todayTimeline").waitForExistence(timeout: 5))
    }

    /// Scrolls `scroll` until the Woke up row (the last row) can be tapped.
    @MainActor private func reveal(_ row: XCUIElement, in app: XCUIApplication, scroll: String) {
        XCTAssertTrue(row.waitForExistence(timeout: 8), "the Woke up row")
        for _ in 0..<6 where !row.isHittable { el(app, scroll).swipeUp() }
        XCTAssertTrue(row.isHittable, "the Woke up row is on screen")
    }

    /// Open the card from the row, move the wake-up 10 minutes earlier, Save; the row moves and Undo puts it back.
    @MainActor private func moveTenMinutesEarlierThenUndo(_ app: XCUIApplication, scroll: String) {
        let wake = app.buttons["timeline.wake"]
        reveal(wake, in: app, scroll: scroll)
        XCTAssertEqual(wake.label, "Woke up, 6:50 AM")
        XCTAssertEqual(wake.elementType, .button, "a button: VoiceOver says Button")

        wake.tap()
        let card = el(app, "card.wakeUp")
        XCTAssertTrue(card.waitForExistence(timeout: 5), "the Woke up card opens")
        XCTAssertFalse(app.popovers.firstMatch.exists, "a form sheet, not a popover")
        XCTAssertEqual(app.staticTexts["card.title"].label, "When did they wake up?")
        XCTAssertEqual(app.staticTexts["card.eyebrow"].label, "WOKE UP · 6:50")
        XCTAssertEqual(app.staticTexts["card.hint"].label, "Lull re-plans the day from this time.")
        XCTAssertTrue(app.buttons["card.close"].exists, "Close is ×")
        XCTAssertFalse(app.buttons["deleteEvent"].exists, "no delete here")
        tap(app, "wakeUp.minus5"); tap(app, "wakeUp.minus5")
        let save = app.buttons["wakeUp.save"]
        XCTAssertTrue(app.waitUntil(timeout: 3) { save.label == "Save · 6:40 AM" }, save.label)
        save.tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 5), "Save closes the card")

        XCTAssertTrue(app.waitUntil(timeout: 5) { wake.exists && wake.label == "Woke up, 6:40 AM" }, "the row moves at once: \(wake.label)")
        let line = app.staticTexts["savedLine"]
        XCTAssertTrue(line.waitForExistence(timeout: 3)); XCTAssertEqual(line.label, "Wake-up saved")
        let undo = app.buttons["undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 3), "Undo")
        undo.tap()
        XCTAssertTrue(app.waitUntil(timeout: 5) { wake.exists && wake.label == "Woke up, 6:50 AM" }, "Undo puts the old time back: \(wake.label)")
    }

    // MARK: iPhone

    @MainActor func testIPhoneByDayTheWokeUpRowMovesTheWakeUpAndUndoPutsItBack() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPhone's feed page")
        let app = launchApp()
        swipeToTimeline(app)
        moveTenMinutesEarlierThenUndo(app, scroll: "feedScroll")
        // Close (×) closes it and saves nothing
        let wake = app.buttons["timeline.wake"]
        wake.tap()
        XCTAssertTrue(el(app, "card.wakeUp").waitForExistence(timeout: 5))
        tap(app, "wakeUp.minus5")
        tap(app, "card.close")
        XCTAssertTrue(el(app, "card.wakeUp").waitForNonExistence(timeout: 5))
        XCTAssertEqual(wake.label, "Woke up, 6:50 AM", "Close saves nothing")
    }

    @MainActor func testIPhoneAtNightAPlanOnlyWakeUpIsAPlainRowAndALoggedOneOpensTheCard() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPhone's feed page")
        // case c at night: nothing logged behind the 6:50 wake-up, only the plan's day start
        var app = launchApp(now: "2026-12-08T21:30", extra: ["LULL_EVENING": "1", "LULL_NO_LAST_NIGHT": "1"])
        swipeToTimeline(app)
        let plain = el(app, "timeline.wake")
        reveal(plain, in: app, scroll: "feedScroll")
        XCTAssertTrue(el(app, "timeline.heading.day").exists, "the day section under Earlier tonight")
        XCTAssertEqual(plain.label, "Woke up, 6:50 AM")
        XCTAssertNotEqual(plain.elementType, .button, "no Button trait")
        XCTAssertFalse(app.buttons["timeline.wake"].exists, "not a button")
        plain.tap()
        XCTAssertFalse(el(app, "card.wakeUp").waitForExistence(timeout: 2), "nothing opens: never a dead button")
        app.terminate()

        // case a at night: the morning's Up for the day pair still opens the card
        app = launchApp(now: "2026-12-08T21:30", extra: ["LULL_EVENING": "1", "LULL_DAY_START": "1"])
        swipeToTimeline(app)
        let button = app.buttons["timeline.wake"]
        reveal(button, in: app, scroll: "feedScroll")
        XCTAssertEqual(button.label, "Woke up, 6:50 AM")
        button.tap()
        XCTAssertTrue(el(app, "card.wakeUp").waitForExistence(timeout: 5), "the Woke up card opens at night for logged events")
        tap(app, "card.close")
        XCTAssertTrue(el(app, "card.wakeUp").waitForNonExistence(timeout: 5))
    }

    // MARK: iPad

    @MainActor func testIPadTheWokeUpRowInTheRightColumnOpensAFormSheetAndSaveAndUndoWork() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad simulator only")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1"]
        app.launch()
        XCTAssertTrue(app.waitForOrientation(landscape: true, timeout: 5))
        XCTAssertTrue(el(app, "todayTimeline").waitForExistence(timeout: 8))
        let wake = app.buttons["timeline.wake"]
        reveal(wake, in: app, scroll: "homeScroll")
        XCTAssertGreaterThan(wake.frame.midX, app.frame.width / 2, "in the right-hand column")
        moveTenMinutesEarlierThenUndo(app, scroll: "homeScroll")
    }

    // MARK: The visual strip (P&D)

    /// Opt-in P&D visual strip (LULL_LUL186_SHOTS=1, or a directory to write the PNGs to); pre-skipped in every normal gate run. Each
    /// shot is also attached to the result bundle.
    @MainActor func testVisualShots() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LULL_LUL186_SHOTS"] != nil, "LULL_LUL186_SHOTS not set")
        let raw = ProcessInfo.processInfo.environment["LULL_LUL186_SHOTS"] ?? ""
        let dir: String? = raw.hasPrefix("/") ? raw : nil
        if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
        func shot(_ app: XCUIApplication, _ name: String) {
            usleep(600_000)
            // the iPad (landscape): the whole screen, so the frame is neither rotated nor cropped as app.screenshot() leaves it
            let png = (UIDevice.current.userInterfaceIdiom == .pad ? XCUIScreen.main.screenshot() : app.screenshot()).pngRepresentation
            let a = XCTAttachment(data: png, uniformTypeIdentifier: "public.png"); a.name = name; a.lifetime = .keepAlways; add(a)
            if let dir { try? png.write(to: URL(fileURLWithPath: "\(dir)/\(name).png")) }
        }
        func openCard(_ app: XCUIApplication, scroll: String) {
            let wake = app.buttons["timeline.wake"]
            reveal(wake, in: app, scroll: scroll)
            wake.tap()
            XCTAssertTrue(el(app, "card.wakeUp").waitForExistence(timeout: 5))
        }

        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
            defer { XCUIDevice.shared.orientation = .portrait }
            // iPad Air: the card over the right column
            var app = XCUIApplication()
            app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1", "LULL_SCREENSHOT": "1"]
            app.launch()
            XCTAssertTrue(el(app, "todayTimeline").waitForExistence(timeout: 8))
            openCard(app, scroll: "homeScroll")
            shot(app, "ipad-air-card")
            app.terminate()
            // the unfolded Duo (951 x 669)
            app = XCUIApplication()
            app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1", "LULL_SCREENSHOT": "1",
                                     "LULL_WINDOW": "951x669"]
            app.launch()
            XCTAssertTrue(el(app, "todayTimeline").waitForExistence(timeout: 8))
            openCard(app, scroll: "homeScroll")
            shot(app, "duo-unfolded-card")
            app.terminate()
        } else {
            // iPhone by day: the list, the card, after Save with the Undo toast (the day palette)
            var app = launchApp(extra: ["LULL_SCREENSHOT": "1"])
            swipeToTimeline(app)
            reveal(app.buttons["timeline.wake"], in: app, scroll: "feedScroll")
            shot(app, "iphone-day-list")
            openCard(app, scroll: "feedScroll")
            shot(app, "iphone-day-card")
            tap(app, "wakeUp.minus5"); tap(app, "wakeUp.minus5"); tap(app, "wakeUp.save")
            XCTAssertTrue(app.buttons["undo"].waitForExistence(timeout: 3))
            shot(app, "iphone-day-saved-undo")
            app.terminate()

            // iPhone at night (the night palette): case a tappable in Yesterday, case c plain in Earlier today
            app = launchApp(now: "2026-12-09T01:30", extra: ["LULL_EVENING": "1", "LULL_DAY_START": "1", "LULL_SCREENSHOT": "1"])
            swipeToTimeline(app)
            reveal(app.buttons["timeline.wake"], in: app, scroll: "feedScroll")
            shot(app, "iphone-night-yesterday-case-a")
            openCard(app, scroll: "feedScroll")
            shot(app, "iphone-night-card")
            app.terminate()
            app = launchApp(now: "2026-12-08T21:30", extra: ["LULL_EVENING": "1", "LULL_NO_LAST_NIGHT": "1", "LULL_SCREENSHOT": "1"])
            swipeToTimeline(app)
            reveal(el(app, "timeline.wake"), in: app, scroll: "feedScroll")
            shot(app, "iphone-night-case-c-plain")
            app.terminate()

            // iPhone AX5: the card
            app = launchApp(extra: ["LULL_SCREENSHOT": "1"], size: "UICTContentSizeCategoryAccessibilityXXXL")
            swipeToTimeline(app)
            openCard(app, scroll: "feedScroll")
            shot(app, "iphone-ax5-card")
            app.terminate()
        }
    }
}
