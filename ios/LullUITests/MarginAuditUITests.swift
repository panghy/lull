import XCTest

/// The edge margins: on every device and layout, the first line of each tab (Home's chip, Chat's "Ask Lull", History's and Settings'
/// titles) sits a clear gap below the status bar or Dynamic Island, the content keeps the same side margin as its neighbours, and the last
/// line clears the tab bar and the home indicator.
final class MarginAuditUITests: XCTestCase {
    @MainActor func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_BABIES": "2", "LULL_SAFE_AREA_PROBE": "1", "LULL_UITEST_NO_ANIM": "1"]
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    override func tearDown() {
        // fallback screenshot if no explicit shot was taken, or the screen the test failed on (LUL-80)
        nonisolated(unsafe) let test = self   // tearDown runs on the main thread (assumeIsolated checks it); XCTestCase is not Sendable
        MainActor.assumeIsolated { test.keepLayoutShotUnlessSkipped(); XCUIDevice.shared.orientation = .portrait }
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

    /// Home's chip and Chat's title clear the status bar at the same side margin: on the phone 12 pt at least below the safe area's top and
    /// 24 pt from the screen's edge (checked in LullTests now); beside the rail one tight margin (`EdgeMargins.top(safeTop:mode:)`) shared with the rail's pill.
    @MainActor func testHomeAndChatStartClearOfTheStatusBarAtOneSideMargin() throws {
        // the phone's run is HomeLayoutTests.testOnThePhoneHomeAndChatStartClearOfTheStatusBarAtOneSideMargin (LUL-84 step 6b): rendered,
        // no launch. Here: the iPad's, beside the rail, in both orientations
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .phone, "the phone: HomeLayoutTests")
        let orientations: [UIDeviceOrientation] = UIDevice.current.userInterfaceIdiom == .pad ? [.portrait, .landscapeLeft] : [.portrait]
        for o in orientations {
            XCUIDevice.shared.orientation = o
            let app = launch()
            let chip = app.buttons["babyChip"].firstMatch
            XCTAssertTrue(chip.waitForExistence(timeout: 10))
            XCTAssertTrue(el(app, "safeAreaProbe").waitForExistence(timeout: 5))
            chip.waitForSettledFrame()
            let safe = try XCTUnwrap(safeArea(app), "the debug probe shows the safe area")
            let home = chip.frame
            // the phone (compact): 12 pt under the safe area, 24 pt from the edge. Beside the rail (the iPad, LUL-2): one tight margin shared
            // with the rail's pill, 8 pt under the iPad's status bar (2 under a tall one, 16 from the edge with none), never doubled
            let pad = UIDevice.current.userInterfaceIdiom == .pad
            let gap = home.minY - safe.minY
            if pad {
                XCTAssertGreaterThanOrEqual(gap, 1.5, "\(o.rawValue): the chip clears the status bar: \(home) vs \(safe)")
                XCTAssertLessThanOrEqual(gap, 16.5, "\(o.rawValue): and is not pushed a second margin down: \(home) vs \(safe)")
                XCTAssertGreaterThanOrEqual(home.minY, 15.5, "and the screen's edge")
                let pill = app.buttons["tab.home"]
                if pill.exists && pill.isHittable { XCTAssertEqual(pill.frame.minY - 6, home.minY, accuracy: 2, "\(o.rawValue): the rail's pill and the chip on one baseline") }
            } else {
                XCTAssertGreaterThanOrEqual(gap, 11.5, "\(o.rawValue): the chip clears the status bar: \(home) vs \(safe)")
                XCTAssertGreaterThanOrEqual(home.minY, 23.5, "and the screen's edge")
            }
            // one column (the phone, the rail column): the chip, the status card and the buttons share one left edge; the wide layout
            // puts them in their own pane
            let orientation = o == .portrait ? "portrait" : "landscape"
            let buttons = app.buttons["btn.asleep"].firstMatch
            XCTAssertTrue(buttons.waitForExistence(timeout: 5))
            if buttons.frame.minX < app.windows.firstMatch.frame.midX {
                XCTAssertEqual(buttons.frame.minX, home.minX, accuracy: 1, "\(o.rawValue): the status card and buttons start where the chip does")
            }
            keepLayoutShot("\(orientation) home")
            openTab(app, "chat", title: "Chat")
            let title = app.staticTexts["Ask Lull"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            title.waitForSettledFrame()
            XCTAssertGreaterThanOrEqual(title.frame.minY - safe.minY, pad ? 1.5 : 11.5, "\(o.rawValue): Ask Lull clears the status bar: \(title.frame)")
            if pad { XCTAssertEqual(title.frame.minY, home.minY, accuracy: 14, "\(o.rawValue): Ask Lull's row on the chip's baseline") }
            XCTAssertEqual(title.frame.minX, home.minX, accuracy: 1, "the same side margin as Home's chip")
            keepLayoutShot("\(orientation) chat")
            app.terminate()
        }
    }
}
