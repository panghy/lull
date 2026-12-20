import XCTest

/// The one time picker (option B) in every log form, and the Liquid Glass log sheets.
final class LogGlassUITests: LullUITestCase {
    /// The picker's parts: the time (opens the wheel, large), the line, and the whole nudge row with Now, which shows even at now.
    @MainActor private func assertPicker(_ app: XCUIApplication, _ id: String, _ form: String, file: StaticString = #filePath, line: UInt = #line) {
        let open = app.buttons["\(id).open"]
        XCTAssertTrue(open.waitForExistence(timeout: 8), "\(form): the time", file: file, line: line)
        XCTAssertGreaterThanOrEqual(open.frame.height, 44, "\(form): the large time", file: file, line: line)
        XCTAssertTrue(app.staticTexts["\(id).hint"].exists, "\(form): the line", file: file, line: line)
        for part in ["minus5", "minus1", "now", "plus1", "plus5"] {
            XCTAssertTrue(app.buttons["\(id).\(part)"].exists, "\(form): \(part)", file: file, line: line)
        }
        XCTAssertLessThan(open.frame.minY, app.buttons["\(id).now"].frame.minY, "\(form): the nudges under the time", file: file, line: line)
    }

    @MainActor func testEveryLogFormHasTheOneTimePicker() {
        var app = launch()
        tap(app, "btn.asleep"); assertPicker(app, "start", "Asleep"); closeCard(app)
        tap(app, "btn.feeding"); assertPicker(app, "start", "Breast")
        app.segmentedControls["feedKind"].buttons["Bottle"].tap(); assertPicker(app, "when", "Bottle")
        app.segmentedControls["feedKind"].buttons["Breast"].tap(); tap(app, "feed.past")
        assertPicker(app, "pastStart", "Past feed: started"); assertPicker(app, "pastEnd", "Past feed: ended")
        closeCard(app)
        tap(app, "logButton"); tap(app, "tile.sleep"); assertPicker(app, "start", "Sleep entry")
        // the iPhone goes back to the menu; on the iPad the menu was a popover, so the entry is its own sheet with no Back
        if app.buttons["card.back"].exists { tap(app, "card.back") } else { closeCard(app); tap(app, "logButton") }
        tap(app, "tile.diaper"); assertPicker(app, "start", "Diaper")
        app.terminate()
        app = launch(now: "2026-12-08T02:50", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        tap(app, "btn.awake"); assertPicker(app, "start", "Awake"); closeCard(app)
        tap(app, "btn.stirring"); assertPicker(app, "start", "Stirring")
    }

    @MainActor func testAtNowPlusIsDimmedAndTheLineSaysItCantBeLater() {
        let app = launch()
        tap(app, "btn.asleep")
        XCTAssertTrue(app.buttons["start.now"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["start.now"].value as? String, "Selected", "Now is picked at now")
        XCTAssertFalse(app.buttons["start.plus1"].isEnabled); XCTAssertFalse(app.buttons["start.plus5"].isEnabled)
        tap(app, "start.minus1")
        XCTAssertNotEqual(app.buttons["start.now"].value as? String, "Selected")
        XCTAssertEqual(app.staticTexts["start.hint"].label, "1 min ago")
        tap(app, "start.plus5")   // past now: it stops there
        XCTAssertEqual(app.staticTexts["start.hint"].label, "now · can't be later")
        XCTAssertFalse(app.buttons["start.plus1"].isEnabled)
    }

    @MainActor func testTheTimeOpensTheWheelInAPopoverOverTheCard() {
        let app = launch()
        tap(app, "btn.asleep"); tap(app, "start.minus5")
        tap(app, "start.open")
        XCTAssertTrue(app.datePickers["start.wheel"].waitForExistence(timeout: 5) || app.pickerWheels.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Only up to now (2:10 PM)"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["card.asleep"].exists, "the card stays under it")
        tap(app, "start.wheelDone")
        XCTAssertTrue(app.buttons["start.wheelDone"].waitForNonExistence(timeout: 2))
        XCTAssertEqual(app.staticTexts["start.hint"].label, "5 min ago", "Done keeps the time")
    }

    @MainActor func testTheSleepEntryIsACardThatLogsWithItsLength() {
        let app = launch()
        tap(app, "logButton"); tap(app, "tile.sleep")
        XCTAssertTrue(app.descendants(matching: .any)["card.sleep"].waitForExistence(timeout: 8), "the shared card")
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(app.buttons["card.back"].exists, "a round Back to the menu")
        } else {
            XCTAssertFalse(app.buttons["card.back"].exists, "the iPad's menu was a popover: nothing to go back to")
        }
        XCTAssertEqual(app.buttons["sleep.save"].label, "Log sleep")
        for _ in 0..<4 { tap(app, "start.minus5") }   // asleep 20 min ago
        app.switches["stillAsleep"].switches.firstMatch.tap()   // it ended: now
        XCTAssertTrue(app.buttons["end.open"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["sleep.save"].label, "Log sleep · 20 min")
        tap(app, "sleep.save")
        XCTAssertTrue(app.descendants(matching: .any)["card.sleep"].waitForNonExistence(timeout: 3), "logged and closed")
    }

    @MainActor func testTheBottleSaysWhatItLogs() {
        let app = launch()
        tap(app, "btn.feeding"); app.segmentedControls["feedKind"].buttons["Bottle"].tap()
        tap(app, "ml.90")
        XCTAssertEqual(app.buttons["bottle.save"].label, "Log bottle · 90 ml")
    }

    @MainActor func testOnTheIPadTheFeedSheetIsA560By720FormSheet() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("the iPad's form sheet") }
        let app = launch()
        tap(app, "btn.feeding")
        let card = app.otherElements["card.feed"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        // the card's frame is its children's (its 20 pt side margins are outside it); its content reaches the 720 pt sheet's bottom
        XCTAssertEqual(card.frame.width + 40, 560, accuracy: 4, "\(card.frame)")
        XCTAssertGreaterThan(card.frame.height, 660, "the full 720 pt, not fitted to the content: \(card.frame)")
        XCTAssertLessThanOrEqual(card.frame.height, 720, "\(card.frame)")
    }
}
