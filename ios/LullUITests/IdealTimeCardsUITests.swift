import XCTest

/// Home's own decision cards at the ideal time (option A): the big buttons are hidden while one shows; Putting down / Wake now open the log
/// card; 10 more hides it; Skip / Let him sleep close it; the server's decision wins.
final class IdealTimeCardsUITests: LullUITestCase {
    private func banner(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["decisionBanner"].firstMatch }

    @MainActor func testThePutDownCardShowsAtTheIdealTimeInPlaceOfTheButtons() {
        let app = launch(extra: ["LULL_IDEAL": "down"])
        XCTAssertTrue(banner(app).waitForExistence(timeout: 8), "the put-down card at the ideal time")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Time for'")).firstMatch.exists)
        for id in ["decision.putting_down", "decision.ten_more", "decision.skip"] { XCTAssertTrue(app.buttons[id].exists, id) }
        XCTAssertEqual(app.buttons["decision.ten_more"].label, "10 more minutes", "VoiceOver hears the full words")
        XCTAssertFalse(app.buttons["btn.asleep"].exists, "the big buttons are hidden while it asks")
        XCTAssertFalse(app.buttons["btn.feeding"].exists)
        XCTAssertGreaterThanOrEqual(app.buttons["decision.putting_down"].frame.height, 44)

        // 10 more: gone for 10 minutes, the buttons are back
        tap(app, "decision.ten_more")
        XCTAssertTrue(banner(app).waitForNonExistence(timeout: 2))
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5))
    }

    @MainActor func testPuttingDownOpensTheAsleepCardAndLogsOnlyOnConfirm() {
        let app = launch(extra: ["LULL_IDEAL": "down"])
        tap(app, "decision.putting_down")
        XCTAssertTrue(app.buttons["confirm.asleep"].waitForExistence(timeout: 5), "the Asleep card, to set the time")
        tap(app, "confirm.asleep")
        XCTAssertTrue(app.buttons["btn.stirring"].waitForExistence(timeout: 8), "asleep")
        XCTAssertFalse(banner(app).exists, "and the card is gone")
    }

    @MainActor func testSkipClosesThePutDownCard() {
        let app = launch(extra: ["LULL_IDEAL": "down"])
        tap(app, "decision.skip")
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5))
        XCTAssertFalse(banner(app).exists)
        XCTAssertTrue(app.buttons["btn.feeding"].exists, "still awake: Skip logs no sleep")
    }

    @MainActor func testTheWakeCardOpensTheAwakeCardOrLetsHimSleep() {
        var app = launch(extra: ["LULL_IDEAL": "wake"])
        XCTAssertTrue(banner(app).waitForExistence(timeout: 8), "the wake card at the ideal wake time")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Time to wake'")).firstMatch.exists)
        XCTAssertFalse(app.buttons["btn.stirring"].exists, "the big buttons are hidden")
        tap(app, "decision.waking_now")
        XCTAssertTrue(app.buttons["confirm.awake"].waitForExistence(timeout: 5), "the Awake card")
        tap(app, "confirm.awake")
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 8), "awake")
        XCTAssertFalse(banner(app).exists)
        app.terminate()

        app = launch(extra: ["LULL_IDEAL": "wake"])
        tap(app, "decision.let_sleep")
        XCTAssertTrue(app.buttons["btn.stirring"].waitForExistence(timeout: 5), "still asleep, the buttons back")
        XCTAssertFalse(banner(app).exists)
    }

    @MainActor func testTheServersDecisionWinsOverHomesOwnCard() {
        let app = launch(extra: ["LULL_IDEAL": "down", "LULL_DECISION": "putdown"])
        XCTAssertTrue(banner(app).waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'overdue'")).firstMatch.exists, "the server's words")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "decisionBanner").count, 1, "one card")
    }
}
