import XCTest

/// LUL-55 screenshots for design review (LULL_SHOT_DIR=/path; skipped otherwise): the editors' [ × ] [ 🗑 ]  Edit  [ Save ] bar,
/// the uncropped times, the form's clean end, the decision detail, the confirmation, and the wide History split.
final class Lul55ShotsUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }
    private var dir: String? { ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 } }

    @MainActor private func shot(_ name: String) {
        guard let dir else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/lul55-\(name).png"))
    }
    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor private func tap(_ app: XCUIApplication, _ id: String) {
        let e = el(app, id)
        XCTAssertTrue(e.waitForExistence(timeout: 10), id)
        let deadline = Date().addingTimeInterval(16)
        while !e.isEnabled && Date() < deadline { usleep(200_000) }
        e.tap()
    }
    @MainActor private func launch(_ now: String, _ extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now].merging(extra) { $1 }
        app.launch()
        return app
    }

    @MainActor func testPhoneShots() throws {
        try XCTSkipIf(dir == nil, "LULL_SHOT_DIR not set")
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone")
        XCUIDevice.shared.orientation = .portrait
        for (look, now) in [("day", "2026-12-08T14:10"), ("night", "2026-12-08T23:40")] {
            let app = launch(now)
            tap(app, "logButton"); tap(app, "tile.diaper"); tap(app, "diaper.wet")
            tap(app, "tab.history")
            tap(app, "logRow.diaper"); XCTAssertTrue(el(app, "saveEvent").waitForExistence(timeout: 5)); sleep(1)
            shot("iphone-diaper-\(look)")
            tap(app, "deleteEvent"); XCTAssertTrue(el(app, "confirmDelete").waitForExistence(timeout: 5)); sleep(1)
            shot("iphone-confirm-\(look)")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap(); sleep(1)   // a popover: a tap outside dismisses it
            XCTAssertFalse(el(app, "confirmDelete").exists, "dismissed without deleting")
            app.buttons["Cancel"].firstMatch.tap()
            XCTAssertFalse(el(app, "saveEvent").waitForExistence(timeout: 2), "the × closed the editor")
            let sleepRow = app.buttons.matching(identifier: "logRow.sleep").firstMatch
            if sleepRow.waitForExistence(timeout: 5) {
                sleepRow.tap(); XCTAssertTrue(el(app, "saveEvent").waitForExistence(timeout: 5)); sleep(1)
                shot("iphone-sleep-top-\(look)")
                for _ in 0..<3 { el(app, "eventForm").swipeUp() }
                sleep(1)
                shot("iphone-sleep-bottom-\(look)")
            }
            app.terminate()
        }
        let app = launch("2026-12-08T14:10", ["LULL_DECISION": "1"])
        tap(app, "decision.let_sleep")
        tap(app, "tab.history")
        tap(app, "logRow.decision"); XCTAssertTrue(el(app, "decisionDetail").waitForExistence(timeout: 5)); sleep(1)
        shot("iphone-decision-day")
        tap(app, "deleteEvent"); XCTAssertTrue(el(app, "confirmDelete").waitForExistence(timeout: 5)); sleep(1)
        shot("iphone-decision-confirm-day")
        app.terminate()
    }

    @MainActor func testWideShots() throws {
        try XCTSkipIf(dir == nil, "LULL_SHOT_DIR not set")
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad")
        XCUIDevice.shared.orientation = .landscapeLeft
        let cases: [(String, [String: String])] = [("ipad", [:]), ("duo-rail", ["LULL_WINDOW": "951x669"]),
                                                   ("duo-bar", ["LULL_WINDOW": "951x669", "LULL_SAFE_TRAILING": "100", "LULL_VERTICAL_BAR_EDGE": "2"])]
        for (name, extra) in cases {
            for (look, now) in [("day", "2026-12-08T14:10"), ("night", "2026-12-08T23:40")] {
                let app = launch(now, extra)
                XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 20))
                if extra["LULL_VERTICAL_BAR_EDGE"] != nil {
                    let tabs = app.buttons.matching(NSPredicate(format: "(label == 'History' OR label == 'Log') AND NOT (identifier BEGINSWITH 'shortcut.' OR identifier BEGINSWITH 'logButton')")).allElementsBoundByIndex.filter { $0.exists && !$0.frame.isEmpty }
                    try XCTUnwrap(tabs.first).tap()
                } else { tap(app, "tab.history") }
                let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'logRow.sleep'")).firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 8)); row.tap()
                XCTAssertTrue(el(app, "saveEvent").waitForExistence(timeout: 8)); sleep(1)
                shot("\(name)-editor-\(look)")
                if look == "day" {
                    tap(app, "deleteEvent"); XCTAssertTrue(el(app, "confirmDelete").waitForExistence(timeout: 5)); sleep(1)
                    shot("\(name)-confirm-\(look)")
                }
                app.terminate()
            }
        }
        XCUIDevice.shared.orientation = .portrait
    }
}
