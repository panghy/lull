import XCTest

/// LUL-194: UI regression tests for overdue feed time-since-last-feed pill on Home
/// and opt-in 9-shot Home visual verification harness (`LULL_LUL194_SHOTS`).
///
/// Note: `DayRingChip` intentionally hides `zoneChip` from VoiceOver while overdue
/// (`DayRingCenter.chipHiddenFromVoiceOver`) to avoid double-reading the chip after `stateTimer`;
/// XCUITest therefore queries the visible `stateTitle` and `stateTimer` elements (which carry `centre.spoken`),
/// while rendered `zoneChip` geometry and AX5 short-form layout are asserted via `LayoutHarness` in `Lul194OverdueFeedTests`.
final class Lul194OverdueFeedUITests: LullUITestCase {
    private static let ax5Category = "UICTContentSizeCategoryAccessibilityXXXL"

    @MainActor private func launchApp(
        now: String = "2026-12-08T14:21",
        extra: [String: String] = [:],
        size: String? = nil,
        landscape: Bool = false
    ) -> XCUIApplication {
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        }
        let app = XCUIApplication()
        if let size { app.launchArguments = ["-UIPreferredContentSizeCategoryName", size] }
        app.launchEnvironment = [
            "LULL_MOCK": "1",
            "LULL_NOW": now,
            "LULL_SCREENSHOT": "1",
            "LULL_UITEST_NO_ANIM": "1",
        ].merging(extra) { $1 }
        app.launch()
        return app
    }

    // MARK: - 1. Overdue feed ring shows time since last feed (3h 40m ago)

    @MainActor func testOverdueFeedRingPillShowsFedAgoInsteadOfWasDue() {
        let app = launchApp(extra: [
            "LULL_FEED_PREDICTIONS": "overdue",
            "LULL_FEED_OVERDUE_MIN": "36",
            "LULL_LAST_FEED_AGO_MIN": "220",
        ])
        defer { app.terminate() }

        let title = app.staticTexts["stateTitle"]
        let timer = app.staticTexts["stateTimer"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "stateTitle visible for overdue feed")
        XCTAssertTrue(timer.waitForExistence(timeout: 10), "stateTimer visible for overdue feed")
        XCTAssertEqual(title.label, "Feed overdue")
        XCTAssertEqual(timer.label, "Feed, 36 minutes late. Last feed 3 hours 40 minutes ago. Awake for 56 minutes.",
                       "Expected overdue feed timer VoiceOver with last-feed time, got '\(timer.label)'")
    }

    // MARK: - 2. No feed today falls back to "was due ..."

    @MainActor func testOverdueFeedWithNoFeedTodayFallsBackToWasDue() {
        let app = launchApp(extra: [
            "LULL_FEED_PREDICTIONS": "overdue",
            "LULL_FEED_OVERDUE_MIN": "36",
            "LULL_LAST_FEED_AGO_MIN": "none",
        ])
        defer { app.terminate() }

        let title = app.staticTexts["stateTitle"]
        let timer = app.staticTexts["stateTimer"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "stateTitle visible when no feed today")
        XCTAssertTrue(timer.waitForExistence(timeout: 10), "stateTimer visible when no feed today")
        XCTAssertEqual(title.label, "Feed overdue")
        XCTAssertTrue(timer.label.contains("was due ") && !timer.label.contains("Last feed"),
                      "No feed today keeps 'was due ...' fallback without 'Last feed', got '\(timer.label)'")
    }

    // MARK: - 3. AX5 renders overdue feed cleanly (short-form pill verified via LayoutHarness)

    @MainActor func testOverdueFeedAtAX5UsesShortFormWithoutAwake() {
        let app = launchApp(extra: [
            "LULL_FEED_PREDICTIONS": "overdue",
            "LULL_FEED_OVERDUE_MIN": "36",
            "LULL_LAST_FEED_AGO_MIN": "220",
        ], size: Self.ax5Category)
        defer { app.terminate() }

        let title = app.staticTexts["stateTitle"]
        let timer = app.staticTexts["stateTimer"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "stateTitle visible at AX5")
        XCTAssertTrue(timer.waitForExistence(timeout: 10), "stateTimer visible at AX5")
        XCTAssertEqual(title.label, "Feed overdue")
        XCTAssertEqual(timer.label, "Feed, 36 minutes late. Last feed 3 hours 40 minutes ago. Awake for 56 minutes.")
    }

    // MARK: - 4. Overdue nap keeps "was due ..." (regression)

    @MainActor func testOverdueNapKeepsWasDueRegression() {
        let app = launchApp(extra: ["LULL_IDEAL": "overdue"])
        defer { app.terminate() }

        let title = app.staticTexts["stateTitle"]
        let timer = app.staticTexts["stateTimer"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "stateTitle visible for overdue nap")
        XCTAssertTrue(timer.waitForExistence(timeout: 10), "stateTimer visible for overdue nap")
        XCTAssertEqual(title.label, "Nap overdue")
        XCTAssertTrue(timer.label.contains("was due ") && !timer.label.contains("Last feed"),
                      "Overdue nap keeps 'was due ...' without 'Last feed', got '\(timer.label)'")
    }

    // MARK: - 5. Opt-in Home Visual Shots #1–9 (LULL_LUL194_SHOTS)

    /// Opt-in visual verification strip gated on `LULL_LUL194_SHOTS` (pre-skipped in default gate runs).
    /// Pass `TEST_RUNNER_LULL_LUL194_SHOTS=/path/to/dir` and optional `TEST_RUNNER_LULL_LUL194_SHOT_PREFIX=<device>-`
    /// across iPad (Shots #1 Duo folded & #8 iPad landscape), iPhone SE (Shot #2), and iPhone 17 Pro (Shots #3–7 & #9).
    @MainActor func testVisualShots() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LULL_LUL194_SHOTS"] != nil, "LULL_LUL194_SHOTS not set")
        let raw = ProcessInfo.processInfo.environment["LULL_LUL194_SHOTS"] ?? ""
        let prefix = ProcessInfo.processInfo.environment["LULL_LUL194_SHOT_PREFIX"] ?? ""
        let dir: String? = raw.hasPrefix("/") ? raw : nil
        if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }

        func waitRingReady(_ app: XCUIApplication) {
            XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 10), "stateTitle visible")
            XCTAssertTrue(app.staticTexts["stateTimer"].waitForExistence(timeout: 10), "stateTimer visible")
        }

        func shot(_ app: XCUIApplication, _ name: String) {
            usleep(600_000)
            let fullName = "\(prefix)\(name)"
            let png = (UIDevice.current.userInterfaceIdiom == .pad ? XCUIScreen.main.screenshot() : app.screenshot()).pngRepresentation
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = fullName
            attachment.lifetime = .keepAlways
            add(attachment)
            if let dir { try? png.write(to: URL(fileURLWithPath: "\(dir)/\(fullName).png")) }
        }

        if UIDevice.current.userInterfaceIdiom == .pad {
            defer { XCUIDevice.shared.orientation = .portrait }

            // Shot #1: iPhone Duo folded (466x678 + 100 pt vertical bar) — overdue 36m, fed 3h 40m ago, awake 56m
            XCUIDevice.shared.orientation = .portrait
            var app = launchApp(extra: [
                "LULL_WINDOW": "466x678",
                "LULL_SAFE_TRAILING": "100",
                "LULL_VERTICAL_BAR_EDGE": "2",
                "LULL_FEED_PREDICTIONS": "overdue",
                "LULL_FEED_OVERDUE_MIN": "36",
                "LULL_LAST_FEED_AGO_MIN": "220",
            ])
            waitRingReady(app)
            shot(app, "shot-01-duo-folded-overdue-3h40m")
            app.terminate()

            // Shot #8: iPad landscape — overdue 36m, fed 3h 40m ago
            app = launchApp(extra: [
                "LULL_FEED_PREDICTIONS": "overdue",
                "LULL_FEED_OVERDUE_MIN": "36",
                "LULL_LAST_FEED_AGO_MIN": "220",
            ], landscape: true)
            XCTAssertTrue(app.waitForOrientation(landscape: true, timeout: 8))
            waitRingReady(app)
            shot(app, "shot-08-ipad-landscape-overdue-3h40m")
            app.terminate()
            return
        }

        // Phone shots (#2 on iPhone SE; #3–7 & #9 on iPhone 17 Pro)
        let overdue3h40: [String: String] = [
            "LULL_FEED_PREDICTIONS": "overdue",
            "LULL_FEED_OVERDUE_MIN": "36",
            "LULL_LAST_FEED_AGO_MIN": "220",
        ]

        // Shot #2 (SE) / #3 (17 Pro): overdue, fed 3h 40m ago, awake 56m
        var app = launchApp(extra: overdue3h40)
        waitRingReady(app)
        shot(app, "overdue-3h40m")
        app.terminate()

        // Shot #4: fed 42m ago
        app = launchApp(extra: [
            "LULL_FEED_PREDICTIONS": "overdue",
            "LULL_FEED_OVERDUE_MIN": "18",
            "LULL_LAST_FEED_AGO_MIN": "42",
        ])
        waitRingReady(app)
        shot(app, "overdue-42m")
        app.terminate()

        // Shot #5: no feed today
        app = launchApp(extra: [
            "LULL_FEED_PREDICTIONS": "overdue",
            "LULL_FEED_OVERDUE_MIN": "36",
            "LULL_LAST_FEED_AGO_MIN": "none",
        ])
        waitRingReady(app)
        shot(app, "overdue-no-feed")
        app.terminate()

        // Shot #6: night feed overdue, asleep 1h 10m
        app = launchApp(now: "2026-12-08T20:20", extra: [
            "LULL_EVENING": "1",
            "LULL_FEED_PREDICTIONS": "overdue",
            "LULL_FEED_OVERDUE_MIN": "36",
            "LULL_LAST_FEED_AGO_MIN": "220",
        ])
        waitRingReady(app)
        shot(app, "night-overdue-asleep")
        app.terminate()

        // Shot #7: overdue, fed 3h 40m ago, AX5
        app = launchApp(extra: overdue3h40, size: Self.ax5Category)
        waitRingReady(app)
        shot(app, "overdue-3h40m-ax5")
        app.terminate()

        // Shot #9: overdue nap (unchanged, regression)
        app = launchApp(extra: ["LULL_IDEAL": "overdue"])
        waitRingReady(app)
        shot(app, "overdue-nap-regression")
        app.terminate()
    }
}
