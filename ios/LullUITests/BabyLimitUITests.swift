import XCTest

/// Settings → Babies: up to 4 babies; at the limit Add baby is off with a short note.
final class BabyLimitUITests: XCTestCase {
    @MainActor func testAddBabyIsOffAtFourWithANote() {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-15T14:15", "LULL_BABIES": "4", "LULL_SHEET": "settings"]
        app.launch()
        let add = app.buttons["addBaby"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertFalse(add.isEnabled, "four babies: the limit")
        XCTAssertEqual(app.staticTexts["babiesFootnote"].label, "Up to 4 babies.")
    }

    @MainActor func testTheServersLimitWins() {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-15T14:15", "LULL_BABIES": "4", "LULL_MAX_BABIES": "6", "LULL_SHEET": "settings"]
        app.launch()
        let add = app.buttons["addBaby"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        let deadline = Date().addingTimeInterval(5)
        while !add.isEnabled && Date() < deadline { usleep(200_000) }
        XCTAssertTrue(add.isEnabled, "4 of the server's 6")
        XCTAssertFalse(app.staticTexts["babiesFootnote"].exists)
    }
}
