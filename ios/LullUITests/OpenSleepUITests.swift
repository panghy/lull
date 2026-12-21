import XCTest

/// LUL-112: starting a sleep while one is open asks (Still asleep / Woke earlier / Cancel), in LULL_MOCK.
final class OpenSleepUITests: LullUITestCase {
    @MainActor private func startSecondSleep(_ app: XCUIApplication) {
        tap(app, "logButton"); tap(app, "tile.sleep"); tap(app, "sleep.save")
    }
    @MainActor private func openSleepAndAsk(_ app: XCUIApplication) {
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep")
        startSecondSleep(app)
        XCTAssertTrue(app.staticTexts["open.title"].waitForExistence(timeout: 8), "the sheet asks")
    }

    @MainActor func testStillAsleepCancelsTheNewOne() {
        let app = launch()
        openSleepAndAsk(app)
        XCTAssertTrue(app.staticTexts["open.title"].label.hasSuffix("nap is still going."), app.staticTexts["open.title"].label)
        tap(app, "open.still")
        XCTAssertTrue(app.staticTexts["open.title"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep", "the open sleep goes on")
    }

    @MainActor func testWokeEarlierSavesTheEndThenStartsTheNewSleep() {
        let app = launch()
        openSleepAndAsk(app)
        tap(app, "open.woke")
        tap(app, "open.save")
        XCTAssertTrue(app.staticTexts["open.title"].waitForNonExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep", "the new sleep is open")
        tap(app, "tab.history")
        XCTAssertGreaterThanOrEqual(app.buttons.matching(identifier: "logRow.sleep").count + app.buttons.matching(identifier: "logRow.ongoing").count, 2)
    }

    @MainActor func testCancelLeavesEverythingAsItWas() {
        let app = launch()
        openSleepAndAsk(app)
        tap(app, "open.cancel")
        XCTAssertTrue(app.staticTexts["open.title"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep")
    }

    @MainActor func testAnotherCaregiversSleepNamesThem() {
        let app = launch(extra: ["LULL_IDEAL": "wake", "LULL_OPEN_SLEEP_BY": "sam"])
        startSecondSleep(app)
        XCTAssertTrue(app.staticTexts["open.title"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["open.title"].label.hasPrefix("Sam started a nap at"), app.staticTexts["open.title"].label)
    }

    @MainActor func testHistoryNotesASleepTheServerClosed() {
        let app = launch(extra: ["LULL_AUTO_ENDED": "1"])
        tap(app, "tab.history")
        XCTAssertTrue(app.staticTexts["history.autoEnded"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["history.autoEnded"].label, "Ended automatically when a new sleep started. Tap to fix the time.")
    }

    @MainActor func testHistoryHasNoNoteOtherwise() {
        let app = launch()
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'logRow.'")).firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["history.autoEnded"].exists)
    }

    /// History's own "+" presents the Log sheet from History: it closes first, so the ask always appears.
    @MainActor func testTheAskAppearsWhenStartedFromHistorysPlus() {
        let app = launch(extra: ["LULL_OPEN_SLEEP_OLD": "1"])
        tap(app, "tab.history")
        tap(app, "dayChip.2026-12-07")
        tap(app, "addForDay")
        tap(app, "tile.sleep")
        let still = app.switches["stillAsleep"]
        XCTAssertTrue(still.waitForExistence(timeout: 5))
        if (still.value as? String) != "1" { still.tap() }
        tap(app, "sleep.save")
        XCTAssertTrue(app.staticTexts["open.title"].waitForExistence(timeout: 8), "the sheet asks")
    }

    /// Another phone started a sleep (the server answers 409): Woke earlier ends it and starts this one.
    @MainActor func testARaceWithAnotherPhoneAsksAndWokeEarlierSaves() {
        let app = launch(extra: ["LULL_OPEN_SLEEP_RACE": "1"])
        startSecondSleep(app)
        XCTAssertTrue(app.staticTexts["open.title"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["open.title"].label.hasPrefix("Sam started a nap at"), app.staticTexts["open.title"].label)
        tap(app, "open.woke")
        tap(app, "open.save")
        XCTAssertTrue(app.staticTexts["open.title"].waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["open.failure"].exists)
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep", "the new sleep is open")
    }
}
