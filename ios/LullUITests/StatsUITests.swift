import XCTest

/// Stats: Home's first page on the iPhone (a swipe right from the ring), Week first, Day and Month, the first days, and the day boundary
/// in Settings.
final class StatsUITests: XCTestCase {
    @MainActor func launch(_ extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-15T14:15", "LULL_LAST_NIGHT": "1", "LULL_BABIES": "2", "LULL_STATS_RESET": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @MainActor func testSwipingRightFromHomeShowsStatsWeekFirst() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "Stats is a rail item on the iPad")
        let app = launch(["LULL_STATS_HISTORY": "40"])
        XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 10), "Home opens on the ring")
        XCTAssertEqual(el(app, "pageDots").label, "Page 2 of 3, the ring")
        XCTAssertFalse(el(app, "statsView").isHittable, "Stats is off to the left")
        app.swipeRight()
        let stats = el(app, "statsView")
        XCTAssertTrue(stats.waitForExistence(timeout: 5))
        let average = el(app, "stats.sleep.average")
        XCTAssertTrue(average.waitForExistence(timeout: 5))
        XCTAssertTrue(average.isHittable, "on screen")
        XCTAssertEqual(el(app, "pageDots").label, "Page 1 of 3, stats")
        XCTAssertTrue(app.buttons["stats.range.week"].isSelected, "Week first")
        XCTAssertTrue(average.label.contains("average a day"), average.label)
        XCTAssertFalse(average.label.hasPrefix("–"), "a week of history has an average: \(average.label)")
        XCTAssertTrue(app.buttons["babyChip"].firstMatch.exists, "the header stays")
        // Day: today so far
        app.buttons["stats.range.day"].tap()
        XCTAssertTrue(el(app, "stats.sleep.total").waitForExistence(timeout: 3))
        XCTAssertTrue(el(app, "stats.title").label.contains("Today"), el(app, "stats.title").label)
        app.buttons["stats.prev"].tap()
        XCTAssertTrue(el(app, "stats.title").label.contains("Yesterday"), el(app, "stats.title").label)
        // Month: the last 30 days, and it is remembered
        app.buttons["stats.range.month"].tap()
        XCTAssertTrue(el(app, "stats.sleepChart").waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["stats.next"].isEnabled, "the latest period")
        app.swipeLeft()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["btn.asleep"].isHittable, "back on the ring")
        app.terminate()
        let again = launch(["LULL_STATS_HISTORY": "40", "LULL_STATS_RESET": "0"])
        XCTAssertTrue(el(again, "dayRing").waitForExistence(timeout: 10))
        again.swipeRight()
        XCTAssertTrue(again.buttons["stats.range.month"].waitForExistence(timeout: 5))
        XCTAssertTrue(again.buttons["stats.range.month"].isSelected, "the last range is remembered")
        again.buttons["stats.range.week"].tap()   // leave the default for the other tests
    }

    @MainActor func testTheFirstDaysSayStatsAreFillingIn() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "Stats is a rail item on the iPad")
        let app = launch(["LULL_STATS_HISTORY": "2", "LULL_LAST_NIGHT": "0", "LULL_BABIES": "0", "LULL_BABY": "1"])
        XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 10))
        app.swipeRight()
        XCTAssertTrue(el(app, "stats.fillingIn").waitForExistence(timeout: 5))
        let average = el(app, "stats.sleep.average")
        if !average.waitForExistence(timeout: 3) { el(app, "statsView").swipeUp() }
        XCTAssertTrue(average.waitForExistence(timeout: 3))
        XCTAssertTrue(average.label.contains("shows after 3 full days"), average.label)
    }

    @MainActor func testTheDayBoundaryIsASettingsOption() {
        let app = launch()
        let tab = el(app, "tab.settings")
        XCTAssertTrue(tab.waitForExistence(timeout: 10)); tab.tap()
        let picker = el(app, "stats.boundary")
        if !picker.waitForExistence(timeout: 5) { app.swipeUp() }
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(picker.label.contains("Midnight to midnight") || (picker.value as? String) == "Midnight to midnight"
                      || app.buttons["Midnight to midnight"].exists, "the default: \(picker.label)")
        picker.tap()
        let wake = app.buttons["Wake to wake"].exists ? app.buttons["Wake to wake"] : app.staticTexts["Wake to wake"]
        XCTAssertTrue(wake.waitForExistence(timeout: 3)); wake.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'A day runs from the morning wake-up'")).firstMatch.waitForExistence(timeout: 3))
        // back to the default for the other tests
        picker.tap()
        let midnight = app.buttons["Midnight to midnight"].exists ? app.buttons["Midnight to midnight"] : app.staticTexts["Midnight to midnight"]
        XCTAssertTrue(midnight.waitForExistence(timeout: 3)); midnight.tap()
    }

    /// The iPad: Stats is a rail item under Home; Sleep and Feeding side by side, with the week compared with the week before.
    @MainActor func testOnTheIPadStatsIsARailItem() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "the iPhone has Stats as Home's first page")
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(["LULL_STATS_HISTORY": "40"])
        let tab = app.buttons["tab.stats"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        XCTAssertLessThan(app.buttons["tab.home"].frame.minY, tab.frame.minY, "under Home")
        XCTAssertLessThan(tab.frame.minY, app.buttons["tab.chat"].frame.minY)
        tab.tap()
        let average = el(app, "stats.sleep.average"), milk = el(app, "stats.milkChart")
        XCTAssertTrue(average.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["babyChip"].firstMatch.exists, "the baby's chip on the page")
        XCTAssertLessThan(abs(average.frame.minY - milk.frame.minY), 120, "Sleep and Feeding side by side: \(average.frame) \(milk.frame)")
        XCTAssertGreaterThan(milk.frame.minX, average.frame.maxX - 40, "Feeding on the right")
        XCTAssertTrue(el(app, "stats.compare").waitForExistence(timeout: 3), "compared with the week before")
        XCTAssertFalse(el(app, "pageDots").exists, "no pager in the rail layout")
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor func testThePhonesBarHasNoStatsItem() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad)
        let app = launch()
        XCTAssertTrue(app.buttons["tab.home"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["tab.stats"].exists, "Stats is Home's first page on the phone")
    }
}
