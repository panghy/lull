import XCTest

/// LUL-112: starting a sleep while one is open asks (Still asleep / Woke earlier / Cancel), in LULL_MOCK.
final class OpenSleepUITests: LullUITestCase {
    @MainActor private func startSecondSleep(_ app: XCUIApplication) {
        tap(app, "logButton"); tap(app, "tile.sleep"); tap(app, "sleep.save")
    }
    @MainActor private func openSleepAndAsk(_ app: XCUIApplication) {
        tap(app, "btn.asleep"); tap(app, "start.minus5"); tap(app, "confirm.asleep")   // 5 min ago: a second start right away would be a double tap
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep")
        startSecondSleep(app)
        XCTAssertTrue(app.staticTexts["open.title"].waitForExistence(timeout: 8), "the sheet asks")
    }

    @MainActor func testStillAsleepCancelsTheNewOne() {
        let app = launch()
        openSleepAndAsk(app)
        XCTAssertTrue(app.staticTexts["open.title"].label.contains("nap is still going."), app.staticTexts["open.title"].label)
        tap(app, "open.still")
        XCTAssertTrue(app.staticTexts["open.title"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep", "the open sleep goes on")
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

    /// History's own "+" presents the Log sheet from History. The open sleep began the evening before last; the new start (yesterday, an
    /// empty day) is AFTER it, so Save is enabled and the ask must appear (the parent must never see the sheet close with nothing saved).
    @MainActor func testTheAskAppearsWhenStartedFromHistorysPlus() {
        let app = launch(extra: ["LULL_OPEN_SLEEP_OLD": "1"])
        tap(app, "tab.history")
        tap(app, "dayChip.2026-12-07")
        tap(app, "addForDay")
        tap(app, "tile.sleep")
        let still = app.switches["stillAsleep"]
        XCTAssertTrue(still.waitForExistence(timeout: 5))
        if (still.value as? String) != "1" { still.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        XCTAssertEqual(still.value as? String, "1", "Still asleep is on")
        XCTAssertTrue(app.buttons["sleep.save"].isEnabled, "no overlap: the new start is after the open sleep's start")
        tap(app, "sleep.save")
        XCTAssertTrue(app.staticTexts["open.title"].waitForExistence(timeout: 10), "the ask appears")
        // the open sleep is about 44 h old: the stale question, not Still asleep
        XCTAssertFalse(app.buttons["open.still"].exists)
        XCTAssertTrue(app.buttons["open.save"].exists)
    }

    /// A sleep left open about 44 h ago: the title has the day, there is no Still asleep, and Save ends it and starts the new one.
    @MainActor func testAStaleOpenSleepAsksWhenTheyWokeAndSaves() {
        let app = launch(extra: ["LULL_OPEN_SLEEP_OLD": "1"])
        tap(app, "tab.history")
        tap(app, "dayChip.2026-12-07")
        tap(app, "addForDay")
        tap(app, "tile.sleep")
        let still = app.switches["stillAsleep"]
        XCTAssertTrue(still.waitForExistence(timeout: 5))
        if (still.value as? String) != "1" { still.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        tap(app, "sleep.save")
        let title = app.staticTexts["open.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(title.label.hasPrefix("A nap from ") || title.label.hasPrefix("A night sleep from "), title.label)
        XCTAssertTrue(title.label.hasSuffix(" was never ended."), title.label)
        XCTAssertTrue(title.label.contains(" at "), "the day is in the title: \(title.label)")
        XCTAssertTrue(app.staticTexts["open.subline"].exists)
        XCTAssertFalse(app.buttons["open.still"].exists, "no Still asleep")
        XCTAssertFalse(app.buttons["open.woke"].exists, "it goes straight to the picker")
        tap(app, "open.save")
        XCTAssertTrue(title.waitForNonExistence(timeout: 10), "Save closes the sheet")
        XCTAssertFalse(app.staticTexts["open.failure"].exists)
    }

    /// A second Asleep right after the first is a double tap: no question, the open sleep stays.
    @MainActor func testADoubleTapOnAsleepDoesNotAsk() {
        let app = launch()
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep")
        tap(app, "logButton"); tap(app, "tile.sleep"); tap(app, "sleep.save")
        XCTAssertFalse(app.staticTexts["open.title"].waitForExistence(timeout: 3), "no question for a double tap")
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep")
    }
}
