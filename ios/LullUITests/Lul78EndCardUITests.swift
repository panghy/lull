import XCTest

/// LUL-78: the editor's times are one card (as the Log sheet's sleep): Fell asleep, a "Still asleep" switch, and Woke up while it is
/// off, with a line under the card. The P&D screenshots (LULL_SHOT_DIR=/path; skipped otherwise) are in testPhoneShots.
final class Lul78EndCardUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }
    private var dir: String? { ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 } }

    @MainActor private func shot(_ name: String) {
        guard let dir else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/lul78-\(name).png"))
    }
    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor private func tap(_ app: XCUIApplication, _ id: String) {
        let e = el(app, id)
        XCTAssertTrue(e.waitForExistence(timeout: 10), id)
        let deadline = Date().addingTimeInterval(16)
        while !e.isEnabled && Date() < deadline { usleep(200_000) }
        e.tap()
    }
    @MainActor private func launch(_ now: String = "2026-12-08T14:10", textSize: String? = nil) -> XCUIApplication {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now, "LULL_UITEST_NO_ANIM": "1"]
        if let textSize { app.launchArguments = ["-UIPreferredContentSizeCategoryName", textSize] }
        app.launch()
        return app
    }
    /// The editor's switch: a SwiftUI Toggle's own switch, or the row.
    @MainActor private func flip(_ s: XCUIElement) { s.switches.firstMatch.exists ? s.switches.firstMatch.tap() : s.tap() }
    @MainActor private func openSleep(_ app: XCUIApplication) {
        tap(app, "tab.history")
        let row = app.buttons.matching(identifier: "logRow.sleep").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8)); row.tap()
        XCTAssertTrue(el(app, "saveEvent").waitForExistence(timeout: 5))
    }

    /// A seeded nap has an end: the switch is off and Woke up shows; switching it on hides Woke up and the line counts the sleep so far;
    /// off again brings Woke up back.
    @MainActor func testEditingASleepShowsOneCardWithStillAsleep() {
        let app = launch()
        openSleep(app)
        XCTAssertFalse(el(app, "hasEnd").exists, "no separate Has an end switch")
        let still = app.switches["editStill"]
        XCTAssertTrue(still.waitForExistence(timeout: 5))
        XCTAssertEqual(still.label, "Still asleep")
        XCTAssertEqual(still.value as? String, "0")
        XCTAssertTrue(el(app, "end.readout").exists, "Woke up while the switch is off")
        XCTAssertTrue(app.staticTexts["Woke up"].exists)
        let line = app.staticTexts["sleepSummary"]
        XCTAssertTrue(line.label.hasPrefix("Slept "), line.label)
        flip(still)
        XCTAssertEqual(still.value as? String, "1")
        XCTAssertTrue(el(app, "end.readout").waitForNonExistence(timeout: 3), "no Woke up while still asleep")
        XCTAssertTrue(app.staticTexts["sleepSummary"].label.hasPrefix("Asleep for "), app.staticTexts["sleepSummary"].label)
        flip(still)
        XCTAssertEqual(still.value as? String, "0")
        XCTAssertTrue(el(app, "end.readout").waitForExistence(timeout: 3), "Woke up is back")
    }

    /// The bottle's switch uses the Log sheet's words.
    @MainActor func testTheBottleEditorSaysTheyDidntFinish() {
        let app = launch()
        tap(app, "tab.history")
        let bottle = app.buttons.matching(identifier: "logRow.feed_bottle").firstMatch
        XCTAssertTrue(bottle.waitForExistence(timeout: 8)); bottle.tap()
        let unfinished = app.switches["editUnfinished"]
        XCTAssertTrue(unfinished.waitForExistence(timeout: 5))
        XCTAssertEqual(unfinished.label, "They didn't finish")
    }

    @MainActor func testPhoneShots() throws {
        try XCTSkipIf(dir == nil, "LULL_SHOT_DIR not set")
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone")
        XCUIDevice.shared.orientation = .portrait
        // edit sleep, switch off (it has an end), then on
        var app = launch()
        openSleep(app); sleep(1); shot("1-sleep-switch-off")
        flip(app.switches["editStill"]); sleep(1); shot("2-sleep-switch-on")
        app.terminate()
        // edit a breast feed, switch off: a past feed from the Log sheet, with minutes on the left
        app = launch()
        tap(app, "logButton"); tap(app, "tile.feed")
        app.buttons["Breast"].firstMatch.tap(); tap(app, "feed.past")
        for _ in 0..<4 { tap(app, "pastStart.minus5") }
        tap(app, "pastSave")
        tap(app, "tab.history")
        let breast = app.buttons.matching(identifier: "logRow.feed_breast").firstMatch
        XCTAssertTrue(breast.waitForExistence(timeout: 8)); breast.tap()
        tap(app, "minutes.left.add"); sleep(1)
        if !el(app, "editStill").isHittable { app.swipeUp() }
        shot("3-breast-switch-off")
        app.terminate()
        // the bottle editor
        app = launch()
        tap(app, "tab.history")
        let bottle = app.buttons.matching(identifier: "logRow.feed_bottle").firstMatch
        XCTAssertTrue(bottle.waitForExistence(timeout: 8)); bottle.tap(); sleep(1)
        shot("4-bottle-they-didnt-finish")
        app.terminate()
        // one at the largest accessibility text size
        app = launch(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        openSleep(app); sleep(1)
        app.swipeUp(); sleep(1); shot("5-sleep-xxxl")
        app.terminate()
    }
}
