import XCTest

/// LUL-112: screenshots of the open-sleep sheet for P&D (LULL_MOCK, mock names only). They keep their attachments.
final class OpenSleepShotsUITests: LullUITestCase {
    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    @MainActor private func ask(now: String, extra: [String: String], category: String? = nil, openFirst: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now, "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        if let category { app.launchArguments = ["-UIPreferredContentSizeCategoryName", category] }
        app.launch()
        if openFirst { tap(app, "btn.asleep"); tap(app, "start.minus5"); tap(app, "confirm.asleep") }
        tap(app, "logButton"); tap(app, "tile.sleep"); tap(app, "sleep.save")
        XCTAssertTrue(app.staticTexts["open.title"].waitForExistence(timeout: 8))
        return app
    }

    @MainActor func testShotNap() { shot(ask(now: "2026-12-08T14:10", extra: [:], openFirst: true), "sheet-nap") }
    @MainActor func testShotNapAX5() {
        shot(ask(now: "2026-12-08T14:10", extra: [:], category: "UICTContentSizeCategoryAccessibilityXXXL", openFirst: true), "sheet-nap-ax5")
    }
    @MainActor func testShotOtherCaregiver() {
        shot(ask(now: "2026-12-08T14:10", extra: ["LULL_IDEAL": "wake", "LULL_OPEN_SLEEP_BY": "sam"], openFirst: false), "sheet-other-caregiver")
    }
    @MainActor func testShotNight() {
        shot(ask(now: "2026-12-08T21:30", extra: ["LULL_EVENING": "1"], openFirst: false), "sheet-night")
    }
    @MainActor func testShotWokeEarlierPicker() {
        let app = ask(now: "2026-12-08T14:10", extra: [:], openFirst: true)
        tap(app, "open.woke"); XCTAssertTrue(app.buttons["open.save"].waitForExistence(timeout: 5)); shot(app, "sheet-woke-earlier")
    }
    @MainActor func testShotHistoryAutoNote() {
        let app = launch(extra: ["LULL_AUTO_ENDED": "1"])
        tap(app, "tab.history"); XCTAssertTrue(app.staticTexts["history.autoEnded"].waitForExistence(timeout: 8)); shot(app, "history-auto-note")
    }

    /// The double-tap notice: Sam started this sleep a minute ago; this phone's start is dropped and Home says so.
    @MainActor func testShotDoubleTapNotice() {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1", "LULL_OPEN_SLEEP_RACE": "1", "LULL_OPEN_SLEEP_AGE": "60"]
        app.launch()
        tap(app, "logButton"); tap(app, "tile.sleep"); tap(app, "sleep.save")
        XCTAssertTrue(app.buttons["openSleepNotice"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["open.title"].exists, "no question")
        shot(app, "notice-double-tap")
    }
}
