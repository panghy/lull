import XCTest

/// The app at big text sizes (-UIPreferredContentSizeCategoryName): nothing key is clipped off the screen or overlapping, and the main
/// buttons stay reachable. Run on the iPhone 17 Pro and the iPhone SE.
final class DynamicTypeUITests: XCTestCase {
    static let xxxLarge = "UICTContentSizeCategoryXXXL"
    static let ax3 = "UICTContentSizeCategoryAccessibilityXL"

    @MainActor func launch(_ category: String, extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", category]
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor func tap(_ app: XCUIApplication, _ id: String) {
        let e = el(app, id)
        XCTAssertTrue(e.waitForExistence(timeout: 8), "\(id) not found")
        e.tap()
    }

    /// No text that starts on the screen runs off its sides (texts on the pages beside the one shown start off the screen and are left out).
    @MainActor func assertTextInsideTheScreen(_ app: XCUIApplication, _ where_: String, file: StaticString = #filePath, line: UInt = #line) {
        let w = app.windows.firstMatch.frame
        var off: [String] = []
        // one snapshot (LUL-62 P5); element by element only if the snapshot fails
        let texts: [(frame: CGRect, label: String)] = app.scan([.staticText])?.map { ($0.frame, $0.label) }
            ?? app.staticTexts.allElementsBoundByIndex.filter(\.exists).map { ($0.frame, $0.label) }
        for t in texts where !t.frame.isEmpty {
            let f = t.frame
            guard f.minX >= w.minX - 1, f.minX < w.maxX else { continue }
            if f.maxX > w.maxX + 1 { off.append("\"\(t.label.prefix(40))\" ends at \(Int(f.maxX)) of \(Int(w.maxX))") }
        }
        XCTAssertTrue(off.isEmpty, "\(where_): text runs off the right edge: \(off.joined(separator: "; "))", file: file, line: line)
    }

    @MainActor func ringIsShown(_ app: XCUIApplication) -> Bool { el(app, "dayRing").frame.minY >= 0 }

    // MARK: Home

    @MainActor func homeChecks(_ category: String) {
        let app = launch(category)
        let asleep = app.buttons["btn.asleep"], feeding = app.buttons["btn.feeding"]
        XCTAssertTrue(asleep.waitForExistence(timeout: 10))
        XCTAssertTrue(asleep.isHittable, "Asleep is reachable")
        XCTAssertTrue(feeding.isHittable, "Feeding is reachable")
        XCTAssertFalse(asleep.frame.intersects(feeding.frame), "the two buttons do not overlap")
        // the status (headline and planner's line), found the same way whether its text is cut (one button) or not
        let status = el(app, "statusText")
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertFalse(status.frame.isEmpty, "the status has a frame")
        // at the accessibility sizes the status scrolls with the ring: it can be scrolled to, clear of the pinned buttons
        let scroll = el(app, "homeScroll")
        let buttonsTop = min(asleep.frame.minY, feeding.frame.minY)
        for _ in 0..<6 where status.frame.maxY > buttonsTop { scroll.swipeUp() }
        XCTAssertLessThanOrEqual(status.frame.maxY, buttonsTop + 1, "the status line, scrolled into view, ends above the pinned buttons")
        for _ in 0..<5 where !ringIsShown(app) { scroll.swipeDown() }
        let ring = el(app, "dayRing")
        XCTAssertTrue(ring.exists)
        XCTAssertGreaterThan(ring.frame.width, 150, "the ring stays a ring, not a dot")
        assertTextInsideTheScreen(app, "Home")
        // the buttons still work
        asleep.tap()
        XCTAssertTrue(el(app, "confirm.asleep").waitForExistence(timeout: 8), "the Asleep card opens")
        XCTAssertTrue(el(app, "confirm.asleep").isHittable, "its button is reachable")
        assertTextInsideTheScreen(app, "the Asleep card")
    }
    @MainActor func testHomeAtExtraExtraExtraLarge() { homeChecks(Self.xxxLarge) }
    @MainActor func testHomeAtAccessibility3() { homeChecks(Self.ax3) }

    // MARK: History and Settings

    @MainActor func listChecks(_ category: String) {
        let app = launch(category, extra: ["LULL_SHEET": "list"])
        XCTAssertTrue(el(app, "logList").waitForExistence(timeout: 10) || app.buttons["tab.history"].waitForExistence(timeout: 5))
        assertTextInsideTheScreen(app, "History")
        let settings = launch(category, extra: ["LULL_SHEET": "settings"])
        XCTAssertTrue(el(settings, "settingsSection.babies").waitForExistence(timeout: 10))
        assertTextInsideTheScreen(settings, "Settings")
        let signOut = el(settings, "signOut")
        for _ in 0..<12 where !(signOut.exists && signOut.isHittable) { settings.swipeUp() }
        XCTAssertTrue(signOut.exists && signOut.isHittable, "Sign out can be reached by scrolling")
        assertTextInsideTheScreen(settings, "Settings, scrolled")
    }
    @MainActor func testHistoryAndSettingsAtExtraExtraExtraLarge() { listChecks(Self.xxxLarge) }
    @MainActor func testHistoryAndSettingsAtAccessibility3() { listChecks(Self.ax3) }
}

extension DynamicTypeUITests {
    /// Screenshots for the pull request (LULL_SHOT_DIR=/path); skipped otherwise.
    @MainActor func testShots() throws {
        let shotDir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(shotDir == nil, "LULL_SHOT_DIR not set")
        let dir = shotDir!
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) { sleep(1); try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        let only = (ProcessInfo.processInfo.environment["LULL_SHOT_CATEGORIES"] ?? "default,xxxl,ax3").split(separator: ",").map(String.init)
        for (tag, cat) in [("default", "UICTContentSizeCategoryL"), ("xxxl", Self.xxxLarge), ("ax3", Self.ax3)] where only.contains(tag) {
            var app = launch(cat)
            XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 10))
            shot(app, "\(tag)-1-home")
            app.buttons["btn.asleep"].tap(); XCTAssertTrue(el(app, "confirm.asleep").waitForExistence(timeout: 8)); shot(app, "\(tag)-2-card")
            app.terminate()
            app = launch(cat, extra: ["LULL_SHEET": "list"]); sleep(2); shot(app, "\(tag)-3-history")
            app.terminate()
            app = launch(cat, extra: ["LULL_SHEET": "settings"]); XCTAssertTrue(el(app, "settingsSection.babies").waitForExistence(timeout: 10)); shot(app, "\(tag)-4-settings")
            app.terminate()
            // the Log sheet's tiles, and the first onboarding step
            app = launch(cat); tap(app, "logButton"); sleep(2); shot(app, "\(tag)-5-log-tiles")
            app.terminate()
            app = launch(cat, extra: ["LULL_ONBOARDING": "1"]); tap(app, "mockSignIn"); XCTAssertTrue(app.textFields["babyName"].waitForExistence(timeout: 10)); shot(app, "\(tag)-6-onboarding")
            app.terminate()
            // LUL-70: the ring's elapsed pill in the nap's last hour (2:40, the nap at 3:35): "☀ Awake 1h 15m", "☀ 1h 15m" when it does not fit
            app = XCUIApplication()
            app.launchArguments = ["-UIPreferredContentSizeCategoryName", cat]
            app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:40"]
            app.launch()
            XCTAssertTrue(el(app, "stateTitle").waitForExistence(timeout: 10)); shot(app, "\(tag)-7-elapsed-pill")
            app.terminate()
        }
    }
}
