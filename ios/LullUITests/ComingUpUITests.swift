import XCTest

/// "Coming up" on the day's feed: collapsed to the next of each kind, "Show all N" in the header expands it (remembered through the day),
/// and at accessibility sizes the toggle is a footer row.
final class ComingUpUITests: XCTestCase {
    @MainActor func launch(_ extra: [String: String] = [:], size: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        if let size { app.launchArguments = ["-UIPreferredContentSizeCategoryName", size] }
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_FEED_PREDICTIONS": "1", "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor func feedPage(_ app: XCUIApplication) {
        XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 10))
        app.swipeLeft()
        XCTAssertTrue(el(app, "timeline.heading.comingUp").waitForExistence(timeout: 5))
    }
    @MainActor func breastRow(_ app: XCUIApplication) -> XCUIElement {
        el(app, "timeline.section.comingUp").descendants(matching: .any)["timeline.predicted-feed-2"].firstMatch
    }

    @MainActor func testCollapsedThenShowAllThenRememberedThroughTheDay() {
        let app = launch(["LULL_COMING_UP_RESET": "1"])
        feedPage(app)
        let toggle = app.buttons["comingUp.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.label, "Show all 4 planned events")
        XCTAssertGreaterThanOrEqual(toggle.frame.height, 44, "a 44 pt target: \(toggle.frame)")
        XCTAssertFalse(breastRow(app).exists, "the later feed is hidden: the next feed is the bottle")
        // a tap near the target's top edge, above the text, still counts
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(breastRow(app).waitForExistence(timeout: 3), "every planned event")
        XCTAssertEqual(app.buttons["comingUp.toggle"].label, "Show fewer planned events")
        app.terminate()
        let again = launch()
        feedPage(again)
        XCTAssertTrue(breastRow(again).waitForExistence(timeout: 3), "still open the same day")
        again.buttons["comingUp.toggle"].tap()
        XCTAssertTrue(breastRow(again).waitForNonExistence(timeout: 3), "short again")
    }

    @MainActor func testAtAnAccessibilitySizeTheToggleIsAFooterRow() {
        let app = launch(["LULL_COMING_UP_RESET": "1"], size: "UICTContentSizeCategoryAccessibilityL")
        feedPage(app)
        let toggle = app.buttons["comingUp.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(toggle.frame.minY, el(app, "timeline.heading.comingUp").frame.maxY + 40, "below the rows, not in the header")
    }
}
