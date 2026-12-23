import XCTest

/// Settings → Babies → a baby's card: the Dream feed setting.
final class DreamFeedUITests: XCTestCase {
    @MainActor func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_BABIES": "2", "LULL_SHEET": "settings", "LULL_UITEST_NO_ANIM": "1"]
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor func tap(_ app: XCUIApplication, _ id: String) {
        let e = el(app, id)
        XCTAssertTrue(e.waitForExistence(timeout: 8), "\(id) not found")
        e.tap()
    }
    @MainActor func openTheoCard(_ app: XCUIApplication) {
        tap(app, "babyRow.Theo")
        XCTAssertTrue(el(app, "dreamFeedRow").waitForExistence(timeout: 8))
    }
    @MainActor func on(_ app: XCUIApplication) -> Bool { (app.switches["dreamFeedToggle"].value as? String) == "1" }
    /// The switch is at the right end of its row (a tap in the middle would hit the label).
    @MainActor func flip(_ app: XCUIApplication) {
        let sw = app.switches["dreamFeedToggle"]
        XCTAssertTrue(sw.waitForExistence(timeout: 8))
        sw.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }

    /// Save is a toolbar button; query it as a button (the any-element query can hit a glass wrapper).
    @MainActor private func saveEnabled(_ app: XCUIApplication) -> Bool {
        let b = app.buttons["babySave"]
        XCTAssertTrue(b.waitForExistence(timeout: 8), "Save not found")
        return b.isEnabled
    }

    @MainActor func testABabyWithNoneShowsOffAndOnSavesOpenAndOffSavesOff() {
        let app = launch()
        openTheoCard(app)
        XCTAssertFalse(on(app), "no setting shows off")
        XCTAssertFalse(saveEnabled(app), "Save is off until something changes")
        app.buttons["babySave"].tap()
        XCTAssertFalse(el(app, "dreamFeedRow").waitForNonExistence(timeout: 2), "Save on an unchanged card does nothing; the card stays open")
        flip(app)
        XCTAssertTrue(on(app))
        XCTAssertTrue(saveEnabled(app))
        app.buttons["babySave"].tap()
        XCTAssertTrue(el(app, "dreamFeedRow").waitForNonExistence(timeout: 3), "the card closed")
        XCTAssertFalse(el(app, "dreamFeedRow").waitForExistence(timeout: 1), "and it does not come back")
        openTheoCard(app)
        XCTAssertTrue(on(app), "saved as open")
        XCTAssertFalse(saveEnabled(app))
        flip(app); app.buttons["babySave"].tap()
        XCTAssertTrue(el(app, "dreamFeedRow").waitForNonExistence(timeout: 3))
        XCTAssertFalse(el(app, "dreamFeedRow").waitForExistence(timeout: 1), "and it does not come back")
        openTheoCard(app)
        XCTAssertFalse(on(app), "saved as off")
    }

    @MainActor func testTheSwitchLooksLikeTheBornEarlyRowAndThereAreNoChips() {
        let app = launch()
        openTheoCard(app)
        XCTAssertEqual(app.switches["dreamFeedToggle"].label, "Can dream feed him", "follows the pronoun, like born early")
        XCTAssertFalse(el(app, "dreamFeed.open").exists, "the three chips are gone")
        let early = app.switches["hasDueDate"], dream = app.switches["dreamFeedToggle"]
        XCTAssertEqual(early.frame.maxX, dream.frame.maxX, accuracy: 1, "the switch is at the same right edge as born early's")
        XCTAssertGreaterThan(dream.frame.minY, early.frame.maxY, "under 'born early' and the feeding chips")
        XCTAssertGreaterThan(dream.frame.minY, el(app, "feeding.solids").frame.maxY, "right after How is he fed?")
    }

    @MainActor func testTheInfoIconOpensTheHintCardAndGotItClosesIt() {
        let app = launch()
        openTheoCard(app)
        let info = el(app, "dreamFeedInfo")
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        XCTAssertEqual(info.label, "About dream feeds")
        info.tap()
        XCTAssertTrue(el(app, "card.dreamFeed").waitForExistence(timeout: 8), "the card opens")
        XCTAssertEqual(el(app, "card.title").label, "Dream feed", "the card keeps its title")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'while he stays asleep'")).firstMatch.exists, "with his pronoun")
        XCTAssertFalse(el(app, "dreamFeed.cancel").exists, "no Cancel")
        tap(app, "dreamFeedGotIt")
        XCTAssertTrue(el(app, "card.dreamFeed").waitForNonExistence(timeout: 3), "Got it closes it")
        XCTAssertTrue(el(app, "dreamFeedRow").exists, "the baby's card is still there")
        XCTAssertFalse(on(app), "and the switch was not touched")
    }

    @MainActor func testTheRowIsOnAddBabyOffByDefaultWithItsHintAndFollowsThePronoun() {
        let app = launch()
        tap(app, "addBaby")
        XCTAssertTrue(app.switches["dreamFeedToggle"].waitForExistence(timeout: 8), "the switch, after How is he fed?")
        XCTAssertFalse(on(app), "off by default on a screen that makes a baby")
        XCTAssertEqual(app.switches["dreamFeedToggle"].label, "Can dream feed them", "no pronoun chosen yet")
        tap(app, "pronoun.she")
        XCTAssertEqual(app.switches["dreamFeedToggle"].label, "Can dream feed her")
        tap(app, "dreamFeedInfo")
        XCTAssertTrue(el(app, "card.dreamFeed").waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'while she stays asleep'")).firstMatch.exists)
        tap(app, "dreamFeedGotIt")
        XCTAssertTrue(el(app, "card.dreamFeed").waitForNonExistence(timeout: 3))
    }

    @MainActor func testFirstRunOnboardingHasNoDreamFeedRow() {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_ONBOARDING": "1", "LULL_UITEST_NO_ANIM": "1"]
        app.launch()
        tap(app, "mockSignIn")
        XCTAssertTrue(app.textFields["babyName"].waitForExistence(timeout: 8))
        XCTAssertFalse(el(app, "dreamFeedToggle").exists, "the setup chat asks about dream feeds, not this screen")
        XCTAssertFalse(el(app, "dreamFeedInfo").exists)
    }

    /// Screenshots for the pull request (LULL_SHOT_DIR=/path); skipped otherwise.
    @MainActor func testShots() throws {
        let shotDir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(shotDir == nil, "LULL_SHOT_DIR not set")
        let dir = shotDir!
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) { sleep(1); try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .portrait }
        let app = launch()
        openTheoCard(app)
        for _ in 0..<3 where !el(app, "dreamFeedRow").isHittable { app.swipeUp() }
        shot(app, "1-off")
        flip(app); shot(app, "2-on")
        tap(app, "dreamFeedInfo"); XCTAssertTrue(el(app, "card.dreamFeed").waitForExistence(timeout: 8)); shot(app, "3-hint-card")
        tap(app, "dreamFeedGotIt"); tap(app, "babyCancel")
        tap(app, "addBaby"); XCTAssertTrue(app.switches["dreamFeedToggle"].waitForExistence(timeout: 8))
        tap(app, "pronoun.she"); tap(app, "feeding.breast")
        for _ in 0..<3 where !el(app, "dreamFeedRow").isHittable { app.swipeUp() }
        shot(app, "4-add-baby")
    }
}
