import XCTest

/// "Today so far" never says today was already saved: it shows its form, or passes straight on.
final class BackfillUITests: XCTestCase {
    @MainActor func launch(_ extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor func tap(_ app: XCUIApplication, _ id: String) {
        let e = el(app, id)
        XCTAssertTrue(e.waitForExistence(timeout: 8), "\(id) not found")
        e.tap()
    }

    /// The add-a-baby flow up to its Today step, on an account that finished its own onboarding.
    @MainActor func reachTodayWhileAddingABaby(_ app: XCUIApplication) {
        tap(app, "tab.settings")
        tap(app, "addBaby")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Ava\n")
        tap(app, "pronoun.she"); tap(app, "birthDateChoose"); tap(app, "feeding.breast")
        tap(app, "addBabyNext")
        XCTAssertTrue(app.buttons["q.skip"].waitForExistence(timeout: 10))
        while app.buttons["q.skip"].waitForExistence(timeout: 3) { app.buttons["q.skip"].tap() }
        XCTAssertTrue(el(app, "backfillTitle").waitForExistence(timeout: 8))
    }

    @MainActor func testAddingABabyOnAFinishedAccountShowsTheFormNotAMessage() {
        let app = launch(["LULL_BABIES": "2", "LULL_BACKFILL_DONE": "1"])
        reachTodayWhileAddingABaby(app)
        XCTAssertTrue(el(app, "addNap").waitForExistence(timeout: 5), "the form for the new baby's day")
        XCTAssertFalse(el(app, "backfillDone").exists, "no 'already saved' message")
        tap(app, "addNap")
        tap(app, "backfillContinue")
        // straight on, and never the message in between
        XCTAssertFalse(el(app, "backfillDone").waitForExistence(timeout: 1))
        XCTAssertTrue(el(app, "planContinue").waitForExistence(timeout: 15), "the plan step follows")
        XCTAssertFalse(el(app, "backfillDone").exists)
    }

    @MainActor func testFirstRunWritesTodayAndGoesStraightToThePlan() {
        let app = launch(["LULL_ONBOARDING": "1", "LULL_TIER": "byok"])
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika\n")
        tap(app, "pronoun.she"); tap(app, "birthDateChoose"); tap(app, "feeding.breast")
        tap(app, "babyContinue")
        XCTAssertTrue(app.buttons["connectOpenRouter"].waitForExistence(timeout: 8))
        tap(app, "connectOpenRouter")
        XCTAssertTrue(el(app, "modelStep").waitForExistence(timeout: 8))
        tap(app, "modelContinue")
        var guardCount = 0
        while !el(app, "backfillTitle").exists && guardCount < 8 {
            let option = app.descendants(matching: .any)["q.option.0"].firstMatch
            if option.waitForExistence(timeout: 4) { option.tap() }
            guardCount += 1
        }
        XCTAssertTrue(el(app, "addNap").waitForExistence(timeout: 8))
        XCTAssertFalse(el(app, "backfillDone").exists)
        tap(app, "addNap")
        tap(app, "backfillContinue")
        XCTAssertFalse(el(app, "backfillDone").waitForExistence(timeout: 1), "no message between Today and the plan")
        XCTAssertTrue(el(app, "planReady").waitForExistence(timeout: 20))
    }

    /// Screenshots for the pull request (LULL_SHOT_DIR=/path); skipped otherwise.
    @MainActor func testShots() throws {
        let shotDir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(shotDir == nil, "LULL_SHOT_DIR not set")
        let dir = shotDir!
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) { sleep(1); try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        let app = launch(["LULL_BABIES": "2", "LULL_BACKFILL_DONE": "1"])
        reachTodayWhileAddingABaby(app)
        XCTAssertTrue(el(app, "addNap").waitForExistence(timeout: 5)); shot(app, "1-add-baby-today")
        tap(app, "addNap"); shot(app, "2-add-baby-today-with-a-nap")
        tap(app, "backfillContinue")
        XCTAssertTrue(el(app, "planContinue").waitForExistence(timeout: 15)); shot(app, "3-add-baby-plan-step")
    }
}
