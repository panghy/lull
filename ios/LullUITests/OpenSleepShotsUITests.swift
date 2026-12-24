import XCTest

/// LUL-112: screenshots of the open-sleep sheet for P&D (LULL_MOCK, mock names only). Opt-in (`LULL_SHOT_DIR`); skipped otherwise. They keep their attachments.
final class OpenSleepShotsUITests: LullUITestCase {
    private var shotDir: String? { ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 } }

    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].map { !$0.isEmpty } ?? false, "LULL_SHOT_DIR not set")
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let s = app.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        if let dir = shotDir {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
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
    /// LUL-112 r6: a sleep left open about 44 h ago, from History's +.
    @MainActor func testShotStaleFromHistoryPlus() {
        let app = launch(extra: ["LULL_OPEN_SLEEP_OLD": "1"])
        tap(app, "tab.history"); tap(app, "dayChip.2026-12-07"); tap(app, "addForDay"); tap(app, "tile.sleep")
        let still = app.switches["stillAsleep"]
        XCTAssertTrue(still.waitForExistence(timeout: 5))
        if (still.value as? String) != "1" { still.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        tap(app, "sleep.save")
        XCTAssertTrue(app.staticTexts["open.title"].waitForExistence(timeout: 10))
        shot(app, "sheet-stale-history-plus")
    }
    /// An open sleep from yesterday evening, 13 h old (under 16 h): the normal sheet with the day in the title.
    @MainActor func testShotYesterdayEvening() {
        shot(ask(now: "2026-12-08T08:00", extra: ["LULL_OPEN_SLEEP_RACE": "1", "LULL_OPEN_SLEEP_AGE": "46800"], openFirst: false), "sheet-yesterday-evening")
    }
    /// 44 h old, from the other-phone (409) path, at the largest text size.
    @MainActor func testShotStaleAX5() {
        shot(ask(now: "2026-12-08T14:10", extra: ["LULL_OPEN_SLEEP_RACE": "1", "LULL_OPEN_SLEEP_AGE": "158400"],
                 category: "UICTContentSizeCategoryAccessibilityXXXL", openFirst: false), "sheet-stale-ax5")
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
