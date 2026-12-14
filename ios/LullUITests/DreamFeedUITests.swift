import XCTest

/// Settings → Babies → a baby's card: the Dream feed setting.
final class DreamFeedUITests: XCTestCase {
    @MainActor func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_BABIES": "2", "LULL_SHEET": "settings"]
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor func tap(_ app: XCUIApplication, _ id: String) {
        let e = el(app, id)
        XCTAssertTrue(e.waitForExistence(timeout: 8), "\(id) not found")
        e.tap()
    }
    @MainActor func openTheoCard(_ app: XCUIApplication) {
        tap(app, "babyRow.Theo")
        XCTAssertTrue(el(app, "dreamFeedRow").waitForExistence(timeout: 8))
    }
    @MainActor func isSelected(_ app: XCUIApplication, _ key: String) -> Bool { el(app, "dreamFeed.\(key)").isSelected }

    @MainActor func testOpenToItIsChosenSavedAndStillThereWhenTheCardOpensAgain() {
        let app = launch()
        openTheoCard(app)
        XCTAssertTrue(isSelected(app, "unset"), "nothing is chosen at first")
        XCTAssertEqual(el(app, "dreamFeedDetail").label, "Lull decides by itself.")
        XCTAssertFalse(el(app, "babySave").isEnabled, "Save is off until something changes")
        tap(app, "dreamFeed.open")
        XCTAssertTrue(isSelected(app, "open"))
        XCTAssertEqual(el(app, "dreamFeedDetail").label, "Lull may plan one if it helps.")
        XCTAssertTrue(el(app, "babySave").isEnabled)
        tap(app, "babySave")
        // saved: the card closes, and reopening shows the choice
        XCTAssertFalse(el(app, "dreamFeedRow").waitForExistence(timeout: 3), "the card closed")
        openTheoCard(app)
        XCTAssertTrue(isSelected(app, "open"), "the saved choice")
        XCTAssertFalse(el(app, "babySave").isEnabled)
        // and Not set clears it
        tap(app, "dreamFeed.unset"); tap(app, "babySave")
        XCTAssertFalse(el(app, "dreamFeedRow").waitForExistence(timeout: 3))
        openTheoCard(app)
        XCTAssertTrue(isSelected(app, "unset"))
    }

    @MainActor func testNoDreamFeedIsKept() {
        let app = launch()
        openTheoCard(app)
        tap(app, "dreamFeed.off"); tap(app, "babySave")
        XCTAssertFalse(el(app, "dreamFeedRow").waitForExistence(timeout: 3))
        openTheoCard(app)
        XCTAssertTrue(isSelected(app, "off"))
    }

    /// Screenshots for the pull request (LULL_SHOT_DIR=/path); skipped otherwise.
    @MainActor func testShots() throws {
        let shotDir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(shotDir == nil, "LULL_SHOT_DIR not set")
        let dir = shotDir!
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) { sleep(1); try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        let app = launch()
        openTheoCard(app)
        for _ in 0..<3 where !el(app, "dreamFeedRow").isHittable { app.swipeUp() }
        shot(app, "1-not-set")
        tap(app, "dreamFeed.open"); shot(app, "2-open-to-it")
        tap(app, "dreamFeed.off"); shot(app, "3-no-dream-feed")
    }
}
