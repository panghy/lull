import XCTest

/// Stats: Home's first page on the iPhone (a swipe right from the ring), Week first, Day and Month, the first days, and the day boundary
/// in Settings.
final class StatsUITests: XCTestCase {
    @MainActor func launch(_ extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-15T14:15", "LULL_LAST_NIGHT": "1", "LULL_BABIES": "2", "LULL_STATS_RESET": "1", "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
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
        // Diapers under Sleep, on the left
        let diapers = el(app, "stats.diaperChart")
        for _ in 0..<4 where !(diapers.exists && diapers.isHittable) { el(app, "statsView").swipeUp() }
        XCTAssertTrue(diapers.waitForExistence(timeout: 3))
        XCTAssertLessThan(abs(diapers.frame.minX - average.frame.minX), 40, "Diapers in the left column, under Sleep: \(diapers.frame) \(average.frame)")
        XCTAssertFalse(el(app, "pageDots").exists, "no pager in the rail layout")
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor func testThePhonesBarHasNoStatsItem() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad)
        let app = launch()
        XCTAssertTrue(app.buttons["tab.home"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["tab.stats"].exists, "Stats is Home's first page on the phone")
    }

    // MARK: A touched bar

    /// A tap on a day's column in a Week chart: the column's centre, low enough to hit a bar (the y axis is on the right).
    @MainActor func tapDay(_ chart: XCUIElement, column: Int, of count: Int = 7) {
        chart.coordinate(withNormalizedOffset: CGVector(dx: (Double(column) + 0.5) / Double(count) * 0.88, dy: 0.85)).tap()
    }

    @MainActor func scrollUntilHittable(_ app: XCUIApplication, _ e: XCUIElement) {
        for _ in 0..<6 where !(e.exists && e.isHittable) { el(app, "statsView").swipeUp() }
    }

    @MainActor func openStats(_ app: XCUIApplication) {
        if UIDevice.current.userInterfaceIdiom == .pad {
            let tab = app.buttons["tab.stats"]; XCTAssertTrue(tab.waitForExistence(timeout: 10)); tab.tap()
        } else {
            XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 10)); app.swipeRight()
        }
        XCTAssertTrue(el(app, "stats.sleepChart").waitForExistence(timeout: 5))
    }

    /// Week: a tap on a sleep bar shows that day's date, total, night and naps in the legend; a second tap clears it; switching the range
    /// clears it too; and the page still scrolls and pages.
    @MainActor func testATouchedSleepBarShowsItsDayInTheLegend() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPad side-by-side has its own test")
        let app = launch(["LULL_STATS_HISTORY": "40"])
        openStats(app)
        let chart = el(app, "stats.sleepChart"), legend = el(app, "stats.sleepChart.selection")
        XCTAssertFalse(legend.exists, "nothing touched yet")
        tapDay(chart, column: 5)
        XCTAssertTrue(legend.waitForExistence(timeout: 3), "the legend shows the touched day")
        XCTAssertNotNil(legend.label.range(of: #"^\w{3} \d{1,2} \w{3} · \d+ h"#, options: .regularExpression), legend.label)
        XCTAssertTrue(legend.label.contains("Night ") && legend.label.contains("Naps "), legend.label)
        let first = legend.label
        tapDay(chart, column: 2)
        XCTAssertTrue(legend.waitForExistence(timeout: 2))
        XCTAssertNotEqual(legend.label, first, "another day moves the selection")
        tapDay(chart, column: 2)
        XCTAssertTrue(legend.waitForNonExistence(timeout: 1), "a second tap on the same day clears it")
        XCTAssertFalse(legend.waitForExistence(timeout: 1), "and it does not come back")
        // the range clears it
        tapDay(chart, column: 4)
        XCTAssertTrue(legend.waitForExistence(timeout: 2))
        app.buttons["stats.range.month"].tap(); app.buttons["stats.range.week"].tap()
        XCTAssertTrue(chart.waitForExistence(timeout: 3))
        XCTAssertTrue(legend.waitForNonExistence(timeout: 1), "a new range starts with nothing touched")
        XCTAssertFalse(legend.waitForExistence(timeout: 1), "and it does not come back")
        // still scrolls and still pages
        tapDay(chart, column: 4)
        let milk = el(app, "stats.milkChart")
        scrollUntilHittable(app, milk)
        XCTAssertTrue(milk.isHittable, "the page scrolls up past the charts")
        for _ in 0..<6 { el(app, "statsView").swipeDown() }
        app.swipeLeft()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["btn.asleep"].isHittable, "Home still pages back to the ring")
    }

    @MainActor func testATouchedMilkBarShowsItsDayInTheLegend() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad)
        let app = launch(["LULL_STATS_HISTORY": "40"])
        openStats(app)
        let chart = el(app, "stats.milkChart"), legend = el(app, "stats.milkChart.selection")
        scrollUntilHittable(app, chart)
        tapDay(chart, column: 5)
        XCTAssertTrue(legend.waitForExistence(timeout: 3))
        XCTAssertNotNil(legend.label.range(of: #"^\w{3} \d{1,2} \w{3} · (\d+ ml|\d+ min breast|Nothing logged)"#, options: .regularExpression), legend.label)
        tapDay(chart, column: 5)
        XCTAssertTrue(legend.waitForNonExistence(timeout: 1), "a second tap clears it")
        XCTAssertFalse(legend.waitForExistence(timeout: 1), "and it does not come back")
    }

    /// Day: a tap on the sleep meter shows the total with night and naps; another hides it. The milk bar shows its total the same way.
    @MainActor func testTheDayMeterAndMilkBarShowTheirTotals() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad)
        let app = launch(["LULL_STATS_HISTORY": "40"])
        openStats(app)
        app.buttons["stats.range.day"].tap()
        let meter = el(app, "stats.dayMeter"), legend = el(app, "stats.dayMeter.selection")
        XCTAssertTrue(meter.waitForExistence(timeout: 3))
        meter.tap()
        XCTAssertTrue(legend.waitForExistence(timeout: 2))
        XCTAssertTrue(legend.label.hasPrefix("Total "), legend.label)
        XCTAssertTrue(legend.label.contains("Night ") && legend.label.contains("Naps "), legend.label)
        meter.tap()
        XCTAssertTrue(legend.waitForNonExistence(timeout: 1), "a second tap hides it")
        XCTAssertFalse(legend.waitForExistence(timeout: 1), "and it does not come back")
        let bar = el(app, "stats.milkBar"), milk = el(app, "stats.milkBar.selection")
        scrollUntilHittable(app, bar)
        XCTAssertGreaterThanOrEqual(bar.frame.height, 43.5, "the milk bar is a 44 pt tap target: \(bar.frame)")
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()   // near the top edge, above the 16 pt bar
        XCTAssertTrue(milk.waitForExistence(timeout: 2))
        XCTAssertTrue(milk.label.hasPrefix("Total "), milk.label)
        bar.tap()
        XCTAssertTrue(milk.waitForNonExistence(timeout: 1))
        XCTAssertFalse(milk.waitForExistence(timeout: 1), "and it does not come back")
    }

    /// Diapers have their own section: a stacked chart a day in Week and Month, and the day's count with a bar by kind in Day; the Feeding
    /// card has no Diapers tile any more.
    @MainActor func testDiapersHaveTheirOwnSection() throws {
        let app = launch(["LULL_STATS_HISTORY": "40"])
        openStats(app)
        let chart = el(app, "stats.diaperChart")
        scrollClear(app, chart)
        XCTAssertTrue(chart.exists, "Week: the diapers chart")
        XCTAssertTrue(app.staticTexts["Diapers"].exists || app.staticTexts["DIAPERS"].exists, "its heading")
        tapDay(chart, column: 6)
        XCTAssertTrue(el(app, "stats.diaperChart.selection").waitForExistence(timeout: 2), "a touched day shows its diapers")
        rangeTap(app, "month")
        let month = el(app, "stats.diaperChart")
        scrollClear(app, month)
        XCTAssertTrue(month.exists, "Month: the diapers chart")
        rangeTap(app, "day")
        app.buttons["stats.prev"].tap()   // yesterday: a full day of diapers
        let total = el(app, "stats.diapers.total")
        scrollClear(app, total)
        XCTAssertTrue(total.exists, "Day: the diapers count")
        XCTAssertTrue(el(app, "stats.diaperBar").exists, "and its bar")
        XCTAssertTrue(el(app, "stats.diaperBar.chart").exists, "by kind, on a day with diapers")
        shot(app, "day-diapers")
    }

    /// Scrolls until `e` is on screen and clear of the floating tab bar (its bottom at least 150 pt above the window's).
    @MainActor func scrollClear(_ app: XCUIApplication, _ e: XCUIElement) {
        let h = app.windows.firstMatch.frame.height
        for _ in 0..<8 where !(e.exists && e.isHittable && e.frame.maxY < h - 150) { el(app, "statsView").swipeUp() }
    }

    /// The range picker, after scrolling back to the top of the page.
    @MainActor func rangeTap(_ app: XCUIApplication, _ range: String) {
        let b = app.buttons["stats.range.\(range)"]
        for _ in 0..<6 where !(b.exists && b.isHittable) { el(app, "statsView").swipeDown() }
        b.tap()
    }

    /// Screenshots (LULL_SHOT_DIR, LULL_SHOT_TAG); skipped otherwise.
    @MainActor func shot(_ app: XCUIApplication, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"], !dir.isEmpty else { return }
        let tag = ProcessInfo.processInfo.environment["LULL_SHOT_TAG"] ?? "shot"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(tag)-\(name).png"))
    }

    @MainActor func testShotsOfTheDiapers() throws {
        guard ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].map({ !$0.isEmpty }) ?? false else { throw XCTSkip("LULL_SHOT_DIR not set") }
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        if pad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = launch(["LULL_STATS_HISTORY": "40"])
        openStats(app)
        let chart = el(app, "stats.diaperChart")
        scrollClear(app, chart)
        sleep(1)
        shot(app, "week-diapers")
        if !pad {
            rangeTap(app, "day")
            app.buttons["stats.prev"].tap()
            let total = el(app, "stats.diapers.total")
            scrollClear(app, total)
            sleep(1)
            shot(app, "day-diapers")
        }
        if pad { XCUIDevice.shared.orientation = .portrait }
    }
}
