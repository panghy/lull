import XCTest

/// The edge margins: on every device and layout, the first line of each tab (Home's chip, Chat's "Ask Lull", History's and Settings'
/// titles) sits a clear gap below the status bar or Dynamic Island, the content keeps the same side margin as its neighbours, and the last
/// line clears the tab bar and the home indicator.
final class MarginAuditUITests: XCTestCase {
    @MainActor func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_BABIES": "2", "LULL_SAFE_AREA_PROBE": "1"]
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    override func tearDown() {
        MainActor.assumeIsolated { XCUIDevice.shared.orientation = .portrait }
        super.tearDown()
    }

    /// The tab's button: by id (the floating bar, the rail), else by its title (the system's vertical bar on the folded Duo).
    @MainActor func openTab(_ app: XCUIApplication, _ tab: String, title: String) {
        let byID = app.buttons["tab.\(tab)"]
        if byID.waitForExistence(timeout: 3) && !byID.frame.isEmpty && byID.frame.minX.isFinite && byID.isHittable { byID.tap(); return }
        // the system's tab buttons carry no identifier (VerticalBarUITests); the hidden rail copies carry one and are off screen
        let byTitle = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == ''", title)).firstMatch
        if byTitle.waitForExistence(timeout: 3) { byTitle.tap() }
    }

    /// The safe area as the app sees it (a debug probe in the mock), or nil before the probe exists.
    @MainActor func safeArea(_ app: XCUIApplication) -> CGRect? {
        let probe = el(app, "safeAreaProbe")
        return probe.exists ? probe.frame : nil
    }

    /// The first line of each tab.
    @MainActor func firstLine(_ app: XCUIApplication, _ tab: String) -> XCUIElement {
        switch tab {
        case "home": return app.buttons["babyChip"].firstMatch
        case "chat": return app.staticTexts["Ask Lull"].firstMatch
        case "history": return app.descendants(matching: .any).matching(NSPredicate(format: "label == 'History'")).element(boundBy: 0)
        default: return app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Settings' AND elementType != %d",
                                                                                     XCUIElement.ElementType.button.rawValue)).element(boundBy: 0)
        }
    }

    /// Shots and a measurement log (LULL_SHOT_DIR, LULL_SHOT_TAG); skipped otherwise.
    @MainActor func testShots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["LULL_SHOT_DIR"], !dir.isEmpty else { throw XCTSkip("LULL_SHOT_DIR not set") }
        let tag = env["LULL_SHOT_TAG"] ?? "shot"
        let orientations: [UIDeviceOrientation] = UIDevice.current.userInterfaceIdiom == .pad ? [.portrait, .landscapeLeft] : [.portrait]
        var log = ""
        for o in orientations {
            XCUIDevice.shared.orientation = o
            let app = launch()
            XCTAssertTrue(app.buttons["babyChip"].firstMatch.waitForExistence(timeout: 10))
            sleep(2)
            let name = o == .portrait ? "p" : "l"
            for (tab, title) in [("home", "Home"), ("chat", "Chat"), ("history", "Log"), ("settings", "Settings")] {
                openTab(app, tab, title: title)
                sleep(2)
                let first = firstLine(app, tab)
                let w = app.windows.firstMatch.frame
                log += "\(tag)-\(name) \(tab): window \(w) first \(first.exists ? "\(first.frame)" : "none") safe \(safeArea(app).map { "\($0)" } ?? "?")\n"
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(tag)-\(name)-\(tab).png"))
            }
            app.terminate()
        }
        try? log.write(toFile: "\(dir)/\(tag).txt", atomically: true, encoding: .utf8)
    }

    /// Home's chip and Chat's title: 12 pt at least below the safe area's top and 24 pt from the screen's edge, at the same side margin.
    @MainActor func testHomeAndChatStartClearOfTheStatusBarAtOneSideMargin() throws {
        let orientations: [UIDeviceOrientation] = UIDevice.current.userInterfaceIdiom == .pad ? [.portrait, .landscapeLeft] : [.portrait]
        for o in orientations {
            XCUIDevice.shared.orientation = o
            let app = launch()
            let chip = app.buttons["babyChip"].firstMatch
            XCTAssertTrue(chip.waitForExistence(timeout: 10))
            sleep(1)
            let safe = try XCTUnwrap(safeArea(app), "the debug probe shows the safe area")
            let home = chip.frame
            XCTAssertGreaterThanOrEqual(home.minY - safe.minY, 11.5, "\(o.rawValue): the chip clears the status bar: \(home) vs \(safe)")
            XCTAssertGreaterThanOrEqual(home.minY, 23.5, "and the screen's edge")
            // one column (the phone, the rail column): the chip, the status card and the buttons share one left edge; the wide layout
            // puts them in their own pane
            let buttons = app.buttons["btn.asleep"].firstMatch
            XCTAssertTrue(buttons.waitForExistence(timeout: 5))
            if buttons.frame.minX < app.windows.firstMatch.frame.midX {
                XCTAssertEqual(buttons.frame.minX, home.minX, accuracy: 1, "\(o.rawValue): the status card and buttons start where the chip does")
            }
            openTab(app, "chat", title: "Chat")
            let title = app.staticTexts["Ask Lull"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            sleep(1)
            XCTAssertGreaterThanOrEqual(title.frame.minY - safe.minY, 11.5, "\(o.rawValue): Ask Lull clears the status bar: \(title.frame)")
            XCTAssertEqual(title.frame.minX, home.minX, accuracy: 1, "the same side margin as Home's chip")
            app.terminate()
        }
    }
}
