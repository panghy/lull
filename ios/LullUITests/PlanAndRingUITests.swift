import XCTest

final class PlanAndRingUITests: LullUITestCase {
    @MainActor func testReturningWithAnOldPlanShowsThePlanningLightNotTheStaleMessageWhileItLoads() {
        let app = launch(extra: ["LULL_START_STALE": "1", "LULL_SLOW_PULL": "4"])
        XCTAssertTrue(app.descendants(matching: .any)["updating"].waitForExistence(timeout: 3), "the planning light while the first pull runs")
        XCTAssertFalse(app.staticTexts["planStale"].exists, "no 'plan not refreshed' while it loads")
        // then it settles: the light goes, and the pull worked, so there is no stale message either
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.descendants(matching: .any)["updating"].firstMatch)
        // the slow pull alone is 4 s; on a loaded machine (a load average in the hundreds) the settle took over 15 s
        waitForExpectations(timeout: 30)
        XCTAssertFalse(app.staticTexts["planStale"].exists)
    }

    @MainActor func testWhenTheBackendFailsThePlanningLightStaysAndThereIsNoMessage() {
        let app = launch(extra: ["LULL_START_STALE": "1", "LULL_OFFLINE": "1"])
        XCTAssertTrue(app.descendants(matching: .any)["updating"].waitForExistence(timeout: 8), "the light while the plan is old")
        sleep(4)
        XCTAssertTrue(app.descendants(matching: .any)["updating"].exists, "still there after the pull failed")
        XCTAssertFalse(app.staticTexts["planStale"].exists, "no 'plan not refreshed' message")
        XCTAssertFalse(app.buttons["planRetry"].exists)
    }

    @MainActor func testTappingABadgeEditsItAndAGroupListsItsEntriesInAPopover() {
        let app = launch(extra: ["LULL_RING_FEEDS": "1"])
        // one entry: its badge opens its editor directly
        let badge = app.descendants(matching: .any)["ring.entry"].firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout: 8))
        XCTAssertEqual(badge.label, "Bottle, 120 millilitres, 1:40 PM")
        badge.tap()
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5), "the bottle's own editor")
        app.buttons["Cancel"].firstMatch.tap()

        // a "…" group: a popover at the marker (not a sheet), one row per entry, no Add buttons; a row opens that entry's editor
        let group = app.descendants(matching: .any)["ring.entries"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        XCTAssertEqual(group.label, "4 entries, 10:40 to 11:05 AM: 2 bottles, a breast feed and a diaper")
        group.tap()
        let header = app.staticTexts["ringEntries.header"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertEqual(header.label, "4 entries · 10:40 AM – 11:05 AM")
        XCTAssertLessThan(header.frame.minY, app.buttons["btn.asleep"].frame.minY - 100, "a popover near the ring, not a sheet from the bottom")
        let rows = app.descendants(matching: .any).matching(identifier: "ringEntries.row")
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows.element(boundBy: 0).label.contains("Bottle"), rows.element(boundBy: 0).label)
        XCTAssertTrue(rows.element(boundBy: 0).label.contains("90 ml formula"))
        XCTAssertTrue(rows.element(boundBy: 1).label.contains("left, 15 min"), rows.element(boundBy: 1).label)
        XCTAssertTrue(rows.element(boundBy: 3).label.contains("wet and dirty"), rows.element(boundBy: 3).label)
        XCTAssertFalse(app.buttons["Add feed"].exists); XCTAssertFalse(app.buttons["Add diaper"].exists)
        rows.element(boundBy: 3).tap()
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5), "a row opens that entry's editor")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["ringEntries.header"].waitForNonExistence(timeout: 1), "back on Home")
        // the buttons under the ring still work: the tap areas take only their own spots
        tap(app, "btn.feeding")
        XCTAssertTrue(app.descendants(matching: .any)["feedKind"].waitForExistence(timeout: 5))
    }

    @MainActor func testTappingSleepsOnTheRingOpensTheEditorOrACard() {
        let app = launch()
        // a logged nap: its editor
        tap(app, "ring.sleep")
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
        // the planned nap: a read-only card with the plan's reason, and a message to edit in Chat
        let planned = app.descendants(matching: .any)["ring.planned"].firstMatch
        XCTAssertTrue(planned.waitForExistence(timeout: 5))
        XCTAssertEqual(planned.label, "Planned nap about 3:35 PM")
        planned.tap()
        // the ring cards' one look: the time and the length, no put-down window, the reason, Ask as a quiet link, no Done
        XCTAssertTrue(app.descendants(matching: .any)["card.planned"].firstMatch.waitForExistence(timeout: 5))
        let summary = app.staticTexts["ringCard.summary"]
        XCTAssertTrue(summary.label.hasPrefix("~3:35 pm for ~"), summary.label)
        XCTAssertFalse(summary.label.contains("–"), "no window: \(summary.label)")
        XCTAssertTrue(app.staticTexts["ringCard.why"].exists)
        XCTAssertFalse(app.buttons["ringCard.wakeUp"].exists, "a plan has no sleep actions")
        XCTAssertFalse(app.buttons["ringCard.done"].exists, "no Done: drag it down")
        tap(app, "ringCard.ask")
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        let text = (input.value as? String) ?? ""
        XCTAssertTrue(text.hasPrefix("About the nap at about 3:35 PM (about"), text)
        XCTAssertFalse(app.descendants(matching: .any)["card.planned"].exists)
    }

    @MainActor func testTheCurrentSleepsCardWakesUpAndEditsTheStart() {
        let app = launch()
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        tap(app, "ring.sleepNow")
        XCTAssertTrue(app.descendants(matching: .any)["card.sleepNow"].firstMatch.waitForExistence(timeout: 5), "the ring cards' one look")
        XCTAssertTrue(app.descendants(matching: .any)["ringCard.lines"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["ringCard.done"].exists)
        tap(app, "ringCard.editStart")
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5), "the sleep's editor, where the start can change")
        app.buttons["Cancel"].firstMatch.tap()
        tap(app, "ring.sleepNow")
        let wake = app.buttons["ringCard.wakeUp"]
        XCTAssertTrue(wake.waitForExistence(timeout: 5))
        XCTAssertTrue(NSPredicate(format: "isEnabled == true").evaluate(with: wake) || wake.waitForEnabled(timeout: 20))
        wake.tap()
        XCTAssertTrue(app.buttons["confirm.awake"].waitForExistence(timeout: 5), "the normal Awake sheet")
    }

    /// Screenshots of what a tap on the ring opens (set TEST_RUNNER_LULL_SHOTS_DIR); does nothing otherwise.
    @MainActor func testScreenshotsOfTheRingTaps() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) { try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        let app = launch(extra: ["LULL_RING_FEEDS": "1"])
        _ = app.descendants(matching: .any)["ring.entries"].firstMatch.waitForExistence(timeout: 8)
        shot(app, "ring-1-markers")
        tap(app, "ring.entries"); sleep(1)
        shot(app, "ring-2-group-popover")
        app.descendants(matching: .any).matching(identifier: "ringEntries.row").element(boundBy: 0).tap(); sleep(1)
        shot(app, "ring-2b-row-editor")
        app.buttons["Cancel"].firstMatch.tap(); sleep(1)
        tap(app, "ring.entry"); sleep(1)
        shot(app, "ring-3-entry-editor")
        app.buttons["Cancel"].firstMatch.tap(); sleep(1)
        tap(app, "ring.planned"); sleep(1)
        shot(app, "ring-4-planned-nap-card")
        app.descendants(matching: .any)["card.planned"].firstMatch.swipeDown(); sleep(1)
        tap(app, "ring.bedtime"); sleep(1)
        shot(app, "ring-5-bedtime-card")
        app.descendants(matching: .any)["card.planned"].firstMatch.swipeDown(); sleep(1)
        tap(app, "btn.asleep"); tap(app, "confirm.asleep"); sleep(2)
        tap(app, "ring.sleepNow"); sleep(1)
        shot(app, "ring-6-current-nap-card")
        tap(app, "ringCard.ask"); sleep(2)
        shot(app, "ring-7-ask-prefilled")
    }

    @MainActor func testThePlanningLightShowsOnHomeAndAgainAfterAnotherTab() {
        let app = launch(extra: ["LULL_SLOW_PULL": "90"])
        let light = app.descendants(matching: .any)["updating"].firstMatch
        XCTAssertTrue(light.waitForExistence(timeout: 8), "a pull is running: Home's ring shows the light")
        tap(app, "tab.chat")
        XCTAssertTrue(app.textFields["chatInput"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["updating"].exists, "not on the Chat page")
        tap(app, "tab.home")
        XCTAssertTrue(light.waitForExistence(timeout: 5), "back on Home it shows again")
    }

    /// Screenshots of the planning light: on Home while a pull runs, and the other tabs meanwhile (set TEST_RUNNER_LULL_SHOTS_DIR).
    @MainActor func testScreenshotsOfThePlanningLight() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) { try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        let app = launch(extra: ["LULL_SLOW_PULL": "90"])
        _ = app.descendants(matching: .any)["updating"].firstMatch.waitForExistence(timeout: 8)
        shot(app, "planning-1-home")
        for t in ["chat", "history", "settings"] { tap(app, "tab.\(t)"); usleep(600_000); shot(app, "planning-2-\(t)") }
        tap(app, "tab.home"); usleep(600_000); shot(app, "planning-3-home-again")
    }


    // MARK: Settings in glass
}
