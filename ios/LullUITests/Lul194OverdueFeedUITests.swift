import XCTest

/// LUL-194: UI regression tests for overdue feed time-since-last-feed pill on Home.
final class Lul194OverdueFeedUITests: LullUITestCase {
    @MainActor func testOverdueFeedRingPillShowsFedAgoInsteadOfWasDue() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "LULL_MOCK": "1",
            "LULL_NOW": "2026-12-08T14:21",
            "LULL_FEED_PREDICTIONS": "overdue",
            "LULL_UITEST_NO_ANIM": "1",
        ]
        app.launch()
        defer { app.terminate() }

        let title = app.staticTexts["stateTitle"]
        let timer = app.staticTexts["stateTimer"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "stateTitle visible for overdue feed")
        XCTAssertTrue(timer.waitForExistence(timeout: 10), "stateTimer visible for overdue feed")
        XCTAssertTrue(timer.label.contains("Last feed"),
                      "Expected overdue feed VoiceOver timer to announce time since last feed, got '\(timer.label)'")
    }
}
