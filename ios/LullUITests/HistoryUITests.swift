import XCTest

final class HistoryUITests: LullUITestCase {
    /// Chat and History show whose log and chat they are: the same name chip and switcher as Home.
    @MainActor func testChatAndHistoryHaveTheBabyChip() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        tap(app, "tab.chat")
        XCTAssertEqual(shownChip(app).label, "Theo")
        tap(app, "tab.history")
        XCTAssertEqual(shownChip(app).label, "Theo")
        XCTAssertTrue(app.buttons["logRow.feed_bottle"].waitForExistence(timeout: 5), "Theo's bottle")
        shownChip(app).tap()
        tap(app, "switchTo.Mia")
        XCTAssertTrue(app.staticTexts["babyToast"].waitForExistence(timeout: 5))
        XCTAssertEqual(shownChip(app).label, "Mia")
        XCTAssertFalse(app.buttons["logRow.feed_bottle"].waitForExistence(timeout: 3), "Mia's log has no bottle")
        tap(app, "tab.chat")
        XCTAssertEqual(shownChip(app).label, "Mia", "the same baby everywhere")
        shownChip(app).tap()
        tap(app, "manageBabies")
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Mia"].firstMatch.waitForExistence(timeout: 8), "Manage babies opens Settings")
    }

    // MARK: History's week row

    /// ‹ and › move a week (on the same weekday); › stops at this week.
    @MainActor func testTheArrowsMoveAWeek() {
        let app = launch()
        tap(app, "tab.history")
        let label = app.staticTexts["weekLabel"]
        XCTAssertTrue(label.waitForExistence(timeout: 8))
        XCTAssertEqual(label.label, "6 – 12 December")
        XCTAssertFalse(app.buttons["weekNext"].isEnabled)
        tap(app, "weekPrev")
        XCTAssertEqual(app.staticTexts["weekLabel"].label, "29 Nov – 5 Dec")
        XCTAssertEqual(app.staticTexts["dayTitle"].label, "Tuesday 1 December")
        XCTAssertTrue(app.buttons["weekNext"].isEnabled)
        tap(app, "weekNext")
        XCTAssertEqual(app.staticTexts["weekLabel"].label, "6 – 12 December")
        XCTAssertEqual(app.staticTexts["dayTitle"].label, "Tuesday 8 December")
        // a swipe on the row goes back too
        app.otherElements["weekRow"].firstMatch.swipeRight()
        XCTAssertTrue(app.staticTexts["weekLabel"].label == "29 Nov – 5 Dec", app.staticTexts["weekLabel"].label)
    }

    /// The calendar jumps to a day and its week; days to come cannot be picked.
    @MainActor func testTheCalendarJumpsToADay() {
        let app = launch()
        tap(app, "tab.history")
        tap(app, "weekCalendar")
        let today = app.buttons["calDay.2026-12-08"]
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertTrue(today.isSelected)
        XCTAssertTrue(today.label.contains("has entries"), today.label)
        XCTAssertFalse(app.buttons["calDay.2026-12-20"].isEnabled, "the future is dimmed")
        tap(app, "calPrev")
        XCTAssertEqual(app.staticTexts["calTitle"].label, "November 2026")
        tap(app, "calDay.2026-11-19")
        XCTAssertTrue(app.staticTexts["dayTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["dayTitle"].label, "Thursday 19 November")
        XCTAssertEqual(app.staticTexts["weekLabel"].label, "15 – 21 November")
        XCTAssertFalse(app.buttons["calDay.2026-11-19"].exists, "the calendar closed")
    }

    /// An empty day offers to add an entry on that day: the Log sheet opens there, and the entry lands on that day.
    @MainActor func testAnEmptyDayAddsAnEntryOnThatDay() {
        let started = Date()
        let app = launch()
        tap(app, "tab.history")
        tap(app, "dayChip.2026-12-07")
        let add = app.buttons["addForDay"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertEqual(add.label, "Add an entry for 7 December")
        add.tap()
        tap(app, "tile.diaper")
        tap(app, "diaper.dirty")
        let row = app.buttons["logRow.diaper"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the diaper is on Monday")
        // LUL-92: LULL_NOW starts the app's clock at 2:10 PM, and it keeps running (base + uptime). Under load the launch's wait for
        // idle alone took 60 s (TF44 full2: "2:11 PM"). So "now" is any minute from 2:10 to 2:10 plus the whole minutes this test has
        // run (the app started after `started`). This still catches an entry at midnight, noon or any time not "now".
        // (LULL_SCREENSHOT=1 would stop the clock, but it also stills the ambient motion and the horizon wave: a different app.)
        // \b before the hour: a plain "contains 2:10 PM" also matched "12:10 PM".
        let ran = Int(Date().timeIntervalSince(started) / 60)
        let now = (0...min(ran, 49)).map { "2:\(10 + $0) PM" }
        let atNow = "\\b(" + now.joined(separator: "|") + ")"
        XCTAssertNotNil(row.label.range(of: atNow, options: .regularExpression),
                        "at the time it is now (\(now.joined(separator: " – "))): \(row.label)")
        XCTAssertEqual(app.staticTexts["dayTitle"].label, "Monday 7 December")
        XCTAssertFalse(app.staticTexts["emptyDay"].exists)
        XCTAssertTrue(app.buttons["dayChip.2026-12-07"].label.contains("has entries"))
        tap(app, "dayChip.2026-12-08")
        XCTAssertFalse(app.buttons["logRow.diaper"].exists, "and not today")
    }

    // MARK: One card style (Asleep, Awake, Stirring, Feeding)

    /// On the iPhone, History's "Now showing" toast sits above the floating tab bar, so its Undo can be tapped.
    @MainActor func testTheHistoryToastIsAboveTheTabBarAndUndoWorks() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.sleep"].firstMatch.waitForExistence(timeout: 8))
        let chip = app.buttons.matching(identifier: "babyChip").allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertEqual(chip?.label, "Theo")
        chip?.tap()
        tap(app, "switchTo.Mia")
        let undo = app.buttons["babyToastUndo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        XCTAssertTrue(undo.isHittable, "Undo is not behind the tab bar")
        XCTAssertLessThanOrEqual(undo.frame.maxY, app.buttons["tab.history"].frame.minY, "the toast is above the bar")
        undo.tap()
        let back = app.buttons.matching(identifier: "babyChip").allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertEqual(back?.label, "Theo", "Undo went back to Theo")
    }
}
