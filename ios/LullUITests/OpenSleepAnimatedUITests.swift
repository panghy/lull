import XCTest

/// LUL-112: the ask must appear with the real sheet animations on (the other UI classes switch them off): from History's own + (a
/// presented sheet is still closing) and from the Log panel (its dismissal runs while the ask is set).
final class OpenSleepAnimatedUITests: LullUITestCase {
    override class var withoutAnimations: Bool { false }

    @MainActor func testTheAskAppearsFromHistorysPlusWithAnimationsOn() {
        let app = launch(extra: ["LULL_OPEN_SLEEP_OLD": "1"])
        tap(app, "tab.history")
        tap(app, "dayChip.2026-12-07")
        tap(app, "addForDay")
        tap(app, "tile.sleep")
        let still = app.switches["stillAsleep"]
        XCTAssertTrue(still.waitForExistence(timeout: 8))
        if (still.value as? String) != "1" { still.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        XCTAssertEqual(still.value as? String, "1", "Still asleep is on")
        tap(app, "sleep.save")
        XCTAssertTrue(app.staticTexts["open.title"].waitForExistence(timeout: 12), "the ask appears")
        XCTAssertFalse(app.buttons["open.still"].exists, "about 44 h old: the stale question, no Still asleep")
        XCTAssertTrue(app.buttons["open.save"].exists)
    }

    @MainActor func testTheAskAppearsFromTheLogPanelWithAnimationsOn() {
        let app = launch()
        tap(app, "btn.asleep"); tap(app, "start.minus5"); tap(app, "confirm.asleep")   // open for 5 minutes: not a double tap
        tap(app, "logButton"); tap(app, "tile.sleep"); tap(app, "sleep.save")
        XCTAssertTrue(app.staticTexts["open.title"].waitForExistence(timeout: 12), "the ask appears")
        tap(app, "open.woke")
        tap(app, "open.save")
        XCTAssertTrue(app.staticTexts["open.title"].waitForNonExistence(timeout: 10), "Woke earlier saved: the sheet closes")
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep", "the new sleep is open")
    }
}
