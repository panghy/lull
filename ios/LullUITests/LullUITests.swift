import XCTest

final class LullUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    @MainActor func launch(now: String = "2026-12-08T14:10", extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now].merging(extra) { $1 }
        app.launch()
        return app
    }

    @MainActor func tap(_ app: XCUIApplication, _ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let el = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(el.waitForExistence(timeout: 8), "\(id) not found", file: file, line: line)
        el.tap()
    }

    @MainActor func testLogCueAndSleepFlow() {
        let app = launch()
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Awake")
        // state buttons
        tap(app, "btn.asleep")
        XCTAssertTrue(app.staticTexts["Asleep"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["btn.stirring"].exists)
        tap(app, "btn.awake")
        XCTAssertTrue(app.staticTexts["Awake"].waitForExistence(timeout: 5))
        // cue chip: the model's one-line reply shows in the status card
        tap(app, "cue.yawning")
        let card = app.staticTexts["Yawning is a sleepy cue. I moved his nap up to around 1:40."]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        // log a diaper
        tap(app, "logButton")
        tap(app, "type.diaper")
        tap(app, "saveEvent")
        tap(app, "logListButton")
        XCTAssertTrue(app.buttons["logRow.diaper"].waitForExistence(timeout: 5))
    }

    @MainActor func testStirShowsCachedLadderStep() {
        let app = launch()
        tap(app, "btn.asleep")
        tap(app, "btn.stirring")
        let card = app.staticTexts["stirCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.label.contains("min in."))
    }

    @MainActor func testEditAcrossMidnight() {
        let app = launch(now: "2026-12-08T00:30")
        tap(app, "logButton")
        tap(app, "type.diaper")
        tap(app, "saveEvent")
        tap(app, "logListButton")
        // the new diaper is under Today
        let row = app.buttons["logRow.diaper"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["day.Today"].exists)
        row.tap()
        tap(app, "start.minus1h")
        tap(app, "saveEvent")
        // it now sits under Yesterday, 11:30 pm
        let yesterday = app.staticTexts["day.Yesterday"]
        XCTAssertTrue(yesterday.waitForExistence(timeout: 5))
        let moved = app.buttons.matching(identifier: "logRow.diaper").firstMatch
        XCTAssertTrue(moved.label.contains("11:30 pm"), moved.label)
        // the night sleep that crosses midnight is still listed
        XCTAssertTrue(app.buttons["logRow.sleep"].exists)
    }

    @MainActor func testChatLogsEventWithReceiptAndUndo() {
        let app = launch()
        tap(app, "askButton")
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("he fell asleep at 2:10")
        tap(app, "chatSend")
        XCTAssertTrue(app.descendants(matching: .any)["receipt"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Logged sleep from 2:10"].exists)
        tap(app, "undo")
        XCTAssertTrue(app.staticTexts["Undone"].waitForExistence(timeout: 5))
        tap(app, "closeChat")
        XCTAssertTrue(app.staticTexts["Awake"].waitForExistence(timeout: 5))
    }

    @MainActor func testDecisionBannerAndSettings() {
        let app = launch(extra: ["LULL_DECISION": "1"])
        XCTAssertTrue(app.descendants(matching: .any)["decisionBanner"].waitForExistence(timeout: 8))
        tap(app, "btn.asleep")
        tap(app, "decision.let_sleep")
        XCTAssertFalse(app.descendants(matching: .any)["decisionBanner"].waitForExistence(timeout: 2))
        tap(app, "settingsButton")
        XCTAssertTrue(app.staticTexts["todayCost"].waitForExistence(timeout: 5) || app.staticTexts["$0.083"].waitForExistence(timeout: 5))
    }
}
