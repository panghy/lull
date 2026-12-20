import XCTest

final class TimeSelectorUITests: LullUITestCase {
    /// Holding a nudge button repeats it (it is one of the things the selector is for).
    @MainActor func testHoldingANudgeButtonRepeats() {
        let app = launch()
        tap(app, "logButton")
        tap(app, "tile.diaper")
        let hint = app.staticTexts["start.hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        app.descendants(matching: .any)["start.minus1"].firstMatch.press(forDuration: 2.5)
        let minutes = Int(hint.label.split(separator: " ").first ?? "") ?? 0
        XCTAssertGreaterThanOrEqual(minutes, 4, "a 2.5 s hold gave several steps: \(hint.label)")
        // and it stopped when the finger lifted
        let after = hint.label
        sleep(1)
        XCTAssertEqual(hint.label, after)
    }

    /// A hold ends when the touch is taken away too (dragged off the button, as a scroll would): no steps after that.
    @MainActor func testADragThatLeavesTheButtonStopsTheRepeat() {
        let app = launch()
        tap(app, "logButton")
        tap(app, "tile.diaper")
        let hint = app.staticTexts["start.hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        let button = app.descendants(matching: .any)["start.minus1"].firstMatch
        let away = app.staticTexts["start.hint"]
        button.press(forDuration: 1.6, thenDragTo: away)
        let after = hint.label
        sleep(2)
        XCTAssertEqual(hint.label, after, "the repeat stopped when the finger left: \(hint.label)")
    }

    /// The selector in the Log sheet: nudges, the wheel, the cap at now.
    @MainActor func testTimeSelectorNudgesAndStopsAtNow() {
        let app = launch()
        tap(app, "logButton")
        tap(app, "tile.diaper")
        let hint = app.staticTexts["start.hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        XCTAssertEqual(hint.label, "now")
        // at now: Now is picked and + is dimmed (from LogGlass's testAtNowPlusIsDimmedAndTheLineSaysItCantBeLater, LUL-62 P9)
        XCTAssertEqual(app.buttons["start.now"].value as? String, "Selected", "Now is picked at now")
        XCTAssertFalse(app.buttons["start.plus1"].isEnabled); XCTAssertFalse(app.buttons["start.plus5"].isEnabled)
        tap(app, "start.minus5"); tap(app, "start.minus5")
        XCTAssertEqual(hint.label, "10 min ago")
        XCTAssertNotEqual(app.buttons["start.now"].value as? String, "Selected")
        tap(app, "start.minus1")
        XCTAssertEqual(hint.label, "11 min ago")
        tap(app, "start.plus5"); tap(app, "start.plus5"); tap(app, "start.plus5") // 11 -> 6 -> 1 -> the cap
        XCTAssertEqual(hint.label, "now · can't be later")
        XCTAssertFalse(app.buttons["start.plus1"].isEnabled); XCTAssertFalse(app.buttons["start.plus5"].isEnabled)
        tap(app, "start.minus5")
        tap(app, "start.now")
        XCTAssertEqual(hint.label, "now")
        // the wheel
        tap(app, "start.open")
        XCTAssertTrue(app.pickerWheels.firstMatch.waitForExistence(timeout: 5))
        tap(app, "start.wheelDone")
        XCTAssertTrue(app.buttons["diaper.wet"].waitForExistence(timeout: 5))
    }

    // MARK: The Log sheet and the confirm sheets

    /// Screenshots for review (set TEST_RUNNER_LULL_SHOTS_DIR); does nothing otherwise.
    @MainActor func testScreenshotsOfTheTimeSelector() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) {
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }
        let app = launch(now: "2026-12-08T14:50")
        tap(app, "logButton")
        tap(app, "tile.sleep")
        XCTAssertTrue(app.staticTexts["start.hint"].waitForExistence(timeout: 5))
        shot(app, "time-1-default")
        tap(app, "start.minus5"); tap(app, "start.minus5"); tap(app, "start.minus1"); tap(app, "start.minus1")
        shot(app, "time-2-nudged")
        tap(app, "start.now"); tap(app, "start.minus1"); tap(app, "start.plus5") // would pass now: stops there
        shot(app, "time-3-now-limit")
        tap(app, "start.open")
        _ = app.pickerWheels.firstMatch.waitForExistence(timeout: 5)
        shot(app, "time-4-wheel")
        tap(app, "start.wheelDone")
        for _ in 0..<36 { tap(app, "start.minus5") }
        shot(app, "time-5-three-hours-back")
        app.terminate()
        // yesterday, and the onboarding today step (the cases the review asked to see)
        let late = launch(now: "2026-12-08T00:30")
        tap(late, "logButton"); tap(late, "tile.sleep")
        for _ in 0..<12 { tap(late, "start.minus5") }
        shot(late, "time-6-yesterday")
        late.terminate()
        let onb = launchOnboarding()
        tap(onb, "mockSignIn")
        let name = onb.textFields["babyName"]
        _ = name.waitForExistence(timeout: 8)
        name.tap(); name.typeText("Mika")
        tap(onb, "pronoun.she")
        tap(onb, "birthDateChoose"); tap(onb, "feeding.breast"); tap(onb, "babyContinue")
        let key = onb.secureTextFields["keyField"]
        _ = key.waitForExistence(timeout: 8)
        key.tap(); key.typeText("sk-or-v1-abcdef123456"); tap(onb, "keyCheck")
        tap(onb, "modelContinue")
        var n = 0
        while !onb.descendants(matching: .any)["backfillTitle"].exists && n < 8 {
            let option = onb.descendants(matching: .any)["q.option.0"].firstMatch
            if option.waitForExistence(timeout: 4) { option.tap() }
            n += 1
        }
        _ = onb.descendants(matching: .any)["backfillTitle"].waitForExistence(timeout: 8)
        shot(onb, "time-7-onboarding-today")
    }
}
