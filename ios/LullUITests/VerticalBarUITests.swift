import XCTest

/// The folded iPhone Duo's outer display has a system vertical bar: the tabs and the + live there, and the floating bar is gone. A regular
/// iPhone keeps the floating bar at the bottom. Run on the iPhone Duo simulator (folded) and on an ordinary iPhone.
final class VerticalBarUITests: XCTestCase {
    @MainActor func launch() throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "phones only")
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10"]
        app.launch()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 20))
        sleep(2)
        return app
    }
    static let titles = ["home": "Home", "chat": "Chat", "history": "Log", "settings": "Settings"]
    /// A tab's button: our floating bar's (identified), or the system tab bar's in the vertical bar (found by its title, on screen).
    @MainActor func tab(_ app: XCUIApplication, _ t: String) -> XCUIElement {
        let own = app.buttons["tab.\(t)"]
        if own.exists { return own }
        // (the hidden keyboard-shortcut buttons have "shortcut." identifiers, so only the system bar's are unidentified)
        return app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == ''", Self.titles[t]!)).firstMatch
    }
    /// Whether this simulator has the strip: the clock and the bar at the right edge (the folded Duo's outer display is narrow and tall).
    @MainActor func hasStrip(_ app: XCUIApplication) -> Bool { tab(app, "home").frame.minX > app.frame.width * 0.8 }

    @MainActor func testTheTabsAreInTheVerticalBarOnTheFoldedDuoAndAtTheBottomElsewhere() throws {
        let app = try launch()
        let home = tab(app, "home"), plus = app.buttons["logButton"]
        XCTAssertTrue(plus.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "logButton").count, 1, "one +, not one per tab")
        if hasStrip(app) {
            // the strip: tabs stacked at the right edge, the + above them, nothing floating at the bottom
            for id in ["chat", "history", "settings"] {
                XCTAssertTrue(tab(app, id).exists, id)
                XCTAssertGreaterThan(tab(app, id).frame.minX, app.frame.width * 0.8, "\(id) is in the strip")
            }
            XCTAssertGreaterThan(tab(app, "chat").frame.minY, home.frame.minY, "stacked downward")
            // the Today feed page is off screen at the right, not peeking in beside the strip
            let feed = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'timeline.'")).firstMatch
            if feed.exists { XCTAssertGreaterThanOrEqual(feed.frame.minX, app.frame.width, "no peek of the feed page") }
            XCTAssertGreaterThan(plus.frame.minX, app.frame.width * 0.8, "the + is in the strip too")
            // Home has the full height: the buttons sit near the bottom of the screen
            XCTAssertGreaterThan(app.buttons["btn.asleep"].frame.maxY, app.frame.height * 0.85)
        } else {
            XCTAssertGreaterThan(home.frame.minY, app.frame.height * 0.8, "the floating bar at the bottom")
        }
    }

    @MainActor func testEveryTabOpensFromTheBarAndThePlusOpensTheLogSheet() throws {
        let app = try launch()
        // Settings' probe is its first section: Model & key is below the fold since #197
        for (id, probe) in [("chat", "chatInput"), ("history", "dayTitle"), ("settings", "addBaby")] {
            tab(app, id).tap()
            let found = app.descendants(matching: .any)[probe].firstMatch.waitForExistence(timeout: 8)
            XCTAssertTrue(found, "\(id) shows its page")
        }
        tab(app, "home").tap()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 8), "back on Home")
        app.buttons["logButton"].tap()
        XCTAssertTrue(app.buttons["tile.diaper"].waitForExistence(timeout: 8), "the + opens the Log sheet")
    }

    /// In the strip layout Log and Settings keep their top areas: the baby chip and "History", and the large "Settings" title.
    @MainActor func testLogAndSettingsKeepTheirTopAreasInTheStripLayout() throws {
        let app = try launch()
        tab(app, "history").tap()
        XCTAssertTrue(app.staticTexts["History"].waitForExistence(timeout: 8), "the History title")
        XCTAssertTrue(app.buttons["babyChip"].exists, "and the baby chip")
        tab(app, "settings").tap()
        XCTAssertTrue(app.staticTexts["Settings"].waitForExistence(timeout: 8), "the large Settings title")
    }

    /// LUL-30: every + the system's vertical bar holds, on screen: our + buttons ("logButton", or "logButton.<tab>" for a hidden tab's),
    /// not the History tab (it is labelled "Log" but has no identifier).
    @MainActor func plusButtons(_ app: XCUIApplication) -> [XCUIElement] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'logButton'")).allElementsBoundByIndex
            .filter { $0.exists && !$0.frame.isEmpty && app.frame.intersects($0.frame) }
    }
    @MainActor func assertOnePlus(_ app: XCUIApplication, _ when: String, file: StaticString = #filePath, line: UInt = #line) {
        sleep(1)
        let found = plusButtons(app)
        XCTAssertEqual(found.count, 1, "exactly one + after \(when): \(found.map { "\($0.identifier)@\($0.frame)" })", file: file, line: line)
    }

    /// LUL-30: the vertical bar never accumulates a second +, whatever the tab switches, Home page swipes or log sheet dismissals before.
    @MainActor func testTheVerticalBarKeepsExactlyOnePlus() throws {
        let app = try launch()
        assertOnePlus(app, "launch")
        // one round of every switch (LUL-62 P9: it was two; the repeat was a LUL-30 stress loop, LayoutModeTests covers the tabs' rule)
        for id in ["history", "settings", "chat", "home", "settings", "history", "home"] { tab(app, id).tap(); assertOnePlus(app, "switching to \(id)") }
        // rapid switching, no settling
        for id in ["history", "settings", "home", "chat", "settings", "home"] { tab(app, id).tap() }
        assertOnePlus(app, "rapid switching")
        // Home's pages (Stats at the left)
        let page = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.15))
        let far = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.15))
        page.press(forDuration: 0.05, thenDragTo: far); assertOnePlus(app, "paging right")
        far.press(forDuration: 0.05, thenDragTo: page); assertOnePlus(app, "paging back")
        page.press(forDuration: 0.05, thenDragTo: far); page.press(forDuration: 0.05, thenDragTo: far); assertOnePlus(app, "paging right twice")
        far.press(forDuration: 0.05, thenDragTo: page); far.press(forDuration: 0.05, thenDragTo: page); assertOnePlus(app, "paging left twice")
        // the log sheet, dismissed, then with a tab switch right after
        openAndDismissLogSheet(app, whileUp: { if hasStrip(app) { assertOnePlus(app, "the log sheet is up") } })
        assertOnePlus(app, "dismissing the log sheet")
        for id in ["history", "settings", "home"] {
            openAndDismissLogSheet(app)
            tab(app, id).tap(); assertOnePlus(app, "log sheet then \(id)")
        }
    }

    /// Opens the + Log sheet and dismisses it by swiping it down, confirming it is gone.
    @MainActor func openAndDismissLogSheet(_ app: XCUIApplication, whileUp: () -> Void = {}, file: StaticString = #filePath, line: UInt = #line) {
        app.buttons["logButton"].tap()
        let tile = app.buttons["tile.diaper"]
        XCTAssertTrue(tile.waitForExistence(timeout: 8), "the + opens the Log sheet", file: file, line: line)
        whileUp()
        func gone(_ t: TimeInterval) -> Bool {
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: tile)], timeout: t) == .completed
        }
        // the sheet's own top (its grabber area), then a tap outside it as the fallback
        let menu = app.descendants(matching: .any)["logMenu"].firstMatch
        (menu.exists ? menu : tile).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        if !gone(3) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.02)).tap() }
        XCTAssertTrue(gone(5), "the Log sheet is dismissed", file: file, line: line)
    }

    /// LUL-30: folding and unfolding the Duo changes the layout (four tabs, five tabs) and builds the bar's pages again; a rotation stands in
    /// for it on the simulator. Whatever the layout, the bar holds one + each time.
    @MainActor func testTheVerticalBarKeepsExactlyOnePlusWhenTheLayoutChanges() throws {
        let app = try launch()
        defer { XCUIDevice.shared.orientation = .portrait }
        // one round: landscape, a tab, portrait, Home (LUL-62 P9: it was three; LayoutModeTests covers the layout rule)
        for round in 1...1 {
            XCUIDevice.shared.orientation = .landscapeLeft; sleep(2)
            assertOnePlus(app, "rotating to landscape (\(round))")
            tab(app, round % 2 == 0 ? "settings" : "history").tap(); assertOnePlus(app, "a tab in landscape (\(round))")
            XCUIDevice.shared.orientation = .portrait; sleep(2)
            assertOnePlus(app, "rotating back to portrait (\(round))")
            tab(app, "home").tap(); assertOnePlus(app, "Home again (\(round))")
        }
    }

    /// Screenshots (LULL_SHOT_DIR, LULL_SHOT_TAG); skipped otherwise.
    @MainActor func testShots() throws {
        let env = ProcessInfo.processInfo.environment
        let shotDir = env["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(shotDir == nil, "LULL_SHOT_DIR not set")
        let dir = shotDir!
        let tag = env["LULL_SHOT_TAG"] ?? "bar"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let app = try launch()
        func shot(_ n: String) { sleep(1); try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(tag)-\(n).png")) }
        shot("1-home")
        for (id, n) in [("chat", "2-chat"), ("history", "3-history"), ("settings", "4-settings")] { tab(app, id).tap(); sleep(1); shot(n) }
        tab(app, "home").tap(); sleep(1)
        app.buttons["logButton"].tap(); sleep(2); shot("5-plus")
    }
}
