import XCTest

final class SleepCardsUITests: LullUITestCase {
    @MainActor func testLogCueAndSleepFlow() {
        let app = launch()
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Awake")
        // state buttons
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        XCTAssertTrue(app.staticTexts["Asleep"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["btn.stirring"].exists)
        tap(app, "btn.awake"); tap(app, "confirm.awake")
        XCTAssertTrue(app.staticTexts["Awake"].waitForExistence(timeout: 5))
        // log a diaper
        tap(app, "logButton")
        tap(app, "tile.diaper")
        tap(app, "diaper.wet")
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.diaper"].waitForExistence(timeout: 5))
    }

    /// After a stir Home shows the model's own line, not a fixed ladder text written by the app.
    @MainActor func testAStirShowsTheModelsLineNotALadder() {
        let app = launch()
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        tap(app, "btn.stirring")
        tap(app, "stir.log")
        let line = app.staticTexts["statusCard"]
        XCTAssertTrue(line.waitForExistence(timeout: 8))
        let deadline = Date().addingTimeInterval(8)
        while !line.label.contains("normal") && Date() < deadline { usleep(200_000) }
        XCTAssertEqual(line.label, "A short stir mid-nap is normal. Give him a few minutes to settle.")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'min in.'")).firstMatch.exists, "no ladder text")
    }

    /// Stirring opens the same modal as Feeding, Awake and Asleep, with the time control: −5 then Log records a stir 5 minutes ago.
    @MainActor func testStirringCanBeLoggedAtAPastTime() {
        let app = launch()   // 2:10 pm
        tap(app, "btn.asleep")
        tap(app, "start.minus5"); tap(app, "start.minus5")   // asleep since 2:00
        tap(app, "confirm.asleep")
        tap(app, "btn.stirring")
        XCTAssertTrue(app.otherElements["card.stir"].waitForExistence(timeout: 5), "the shared card, as the others")
        XCTAssertFalse(app.buttons["stir.cancel"].exists, "no Cancel: a swipe down closes it")
        tap(app, "start.minus5")
        tap(app, "stir.log")
        tap(app, "tab.history")
        let row = app.buttons.matching(identifier: "logRow.stir").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("2:05 pm"), row.label)
    }

    /// Stirring opens a card first: details, then Log stirring. Cancel logs nothing; the Log row says the details in plain words.
    @MainActor func testStirringAsksForDetailsBeforeItLogs() {
        let app = launch()
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        XCTAssertTrue(app.staticTexts["Asleep"].waitForExistence(timeout: 5))
        tap(app, "btn.stirring")
        XCTAssertTrue(app.staticTexts["stir.question"].waitForExistence(timeout: 5))
        tap(app, "stirDetail.crying")
        closeCard(app)
        XCTAssertFalse(app.staticTexts["savedLine"].waitForExistence(timeout: 2), "Cancel logs nothing")
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep")
        tap(app, "btn.stirring")
        XCTAssertTrue(app.buttons["stirDetail.crying"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["stirDetail.crying"].isSelected, "a new card starts empty")
        tap(app, "stirDetail.crying"); tap(app, "stirDetail.eyes_open")
        XCTAssertTrue(app.buttons["stirDetail.crying"].isSelected)
        tap(app, "stir.log")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForExistence(timeout: 5), "the stir is logged")
        tap(app, "tab.history")
        let row = app.buttons.matching(identifier: "logRow.stir").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Crying · eyes open"), row.label)   // Crying is the level
        XCTAssertFalse(row.label.contains("_"), row.label)
    }

    /// A stir logged 5 minutes ago can be undone like any other.
    @MainActor func testAPastTimeStirCanBeUndone() {
        let app = launch()
        tap(app, "btn.asleep")
        tap(app, "start.minus5"); tap(app, "start.minus5")
        tap(app, "confirm.asleep")
        waitEnabled(app.buttons["btn.stirring"]); app.buttons["btn.stirring"].tap()
        tap(app, "start.minus5")
        tap(app, "stir.log")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForExistence(timeout: 5))
        tap(app, "undo")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForNonExistence(timeout: 2))
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.sleep"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["logRow.stir"].exists, "undone")
    }

    /// Asleep, Awake and Stirring open the same card: the eyebrow with the time, the title, Cancel and the main action side by side.
    /// Cancel logs nothing; the main button logs at the time picked.
    @MainActor func testTheSleepCardsAreOneCardAndLogAtThePickedTime() {
        let app = launch()   // 2:10 pm
        tap(app, "btn.asleep")
        XCTAssertTrue(app.otherElements["card.asleep"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["card.eyebrow"].label.hasPrefix("ASLEEP · "), app.staticTexts["card.eyebrow"].label)
        let card = app.otherElements["card.asleep"]
        XCTAssertFalse(app.buttons["confirm.cancel"].exists, "no Cancel")
        XCTAssertGreaterThan(app.buttons["confirm.asleep"].frame.width, card.frame.width * 0.8, "one full-width main action")
        closeCard(app)
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5), "Cancel logs nothing: still awake")
        tap(app, "btn.asleep")
        tap(app, "start.minus5"); tap(app, "start.minus5")
        XCTAssertEqual(app.staticTexts["card.eyebrow"].label, "ASLEEP · 2:00")
        tap(app, "confirm.asleep")
        // Stirring, the same card
        waitEnabled(app.buttons["btn.stirring"]); app.buttons["btn.stirring"].tap()
        XCTAssertTrue(app.otherElements["card.stir"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["card.eyebrow"].label.hasPrefix("STIRRING · "))
        // as tall as its content: well under half the screen on an iPhone 17 Pro, and at most half on the shorter SE (667 pt, the
        // same content)
        let stirCard = app.otherElements["card.stir"].frame, screen = app.windows.firstMatch.frame
        let share: CGFloat = screen.height >= 812 ? 0.45 : 0.5
        XCTAssertLessThan(stirCard.height, screen.height * share, "the Stirring card is \(stirCard.height) of \(screen.height)")
        XCTAssertGreaterThan(stirCard.minY, screen.height * 0.5, "it rises from the bottom")
        closeCard(app)
        // Awake, the same card, in sun
        waitEnabled(app.buttons["btn.awake"]); app.buttons["btn.awake"].tap()
        XCTAssertTrue(app.otherElements["card.awake"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["card.eyebrow"].label.hasPrefix("AWAKE · "))
        tap(app, "start.minus5")
        tap(app, "confirm.awake")
        tap(app, "tab.history")
        let sleep = app.buttons.matching(identifier: "logRow.sleep").firstMatch
        XCTAssertTrue(sleep.waitForExistence(timeout: 5))
        XCTAssertTrue(sleep.label.contains("2:00 pm – 2:05 pm"), sleep.label)
        XCTAssertFalse(app.buttons["logRow.stir"].exists, "the cancelled stir was not logged")
    }

    @MainActor func testPuttingDownOpensTheSleepSheetFirstAndCancelKeepsTheBanner() {
        let app = launch(extra: ["LULL_DECISION": "putdown"])
        XCTAssertTrue(app.descendants(matching: .any)["decisionBanner"].waitForExistence(timeout: 8))
        tap(app, "decision.putting_down")
        XCTAssertTrue(app.buttons["confirm.asleep"].waitForExistence(timeout: 5), "the normal sleep sheet opens, nothing is logged yet")
        XCTAssertTrue(app.staticTexts["Awake"].exists || app.buttons["btn.asleep"].exists, "still awake behind the sheet")
        closeCard(app)
        XCTAssertTrue(app.descendants(matching: .any)["decisionBanner"].waitForExistence(timeout: 5), "cancel leaves the banner")
        tap(app, "decision.putting_down"); tap(app, "confirm.asleep")
        XCTAssertTrue(app.descendants(matching: .any)["decisionBanner"].waitForNonExistence(timeout: 2), "answered once the sleep is confirmed")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 5)); XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep")
        // the sleep it logged shows in History; the decision row would only repeat it
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.sleep"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["logRow.decision"].exists, "an action-logged decision is hidden")
    }

    @MainActor func testAsleepAndAwakeConfirmSheetsLogNothingUntilConfirmed() {
        let app = launch()
        tap(app, "btn.asleep")
        XCTAssertTrue(app.buttons["confirm.asleep"].waitForExistence(timeout: 5))
        closeCard(app)
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Awake", "cancel logs nothing")
        tap(app, "btn.asleep")
        tap(app, "start.minus5")
        tap(app, "confirm.asleep")
        XCTAssertTrue(app.staticTexts["Asleep"].waitForExistence(timeout: 5))
        tap(app, "btn.awake")
        closeCard(app)
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep", "cancel logs nothing")
        tap(app, "btn.awake")
        tap(app, "confirm.awake")
        XCTAssertTrue(app.staticTexts["Awake"].waitForExistence(timeout: 5))
    }

    @MainActor func testStirringLogsFromTheCardWithUndo() {
        let app = launch()
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        tap(app, "btn.stirring")
        tap(app, "stir.log")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["savedLine"].label, "Stirring saved")
        tap(app, "undo")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForNonExistence(timeout: 2))
    }

    // MARK: Pronoun
}
