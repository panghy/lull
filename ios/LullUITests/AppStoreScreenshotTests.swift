import XCTest

/// Deterministic mocked App Store & App Review screenshot suite.
///
/// Runs only when `LULL_APPSTORE_SHOTS_DIR` (or `TEST_RUNNER_LULL_APPSTORE_SHOTS_DIR`) is set;
/// skipped automatically during normal `xcodebuild test` runs.
///
/// Environment variables (pass with `TEST_RUNNER_` prefix via `xcodebuild`):
/// - `LULL_APPSTORE_SHOTS_DIR`: destination directory for App Store listing PNGs (required to run).
/// - `LULL_REVIEW_SHOTS_DIR`: optional destination directory for App Review PNGs (Plan Picker + Settings Subscription).
/// - `LULL_SHOT_PREFIX`: filename prefix for this device (e.g. `iPhone-6.9`, `iPad-13`, `Duo-Outer`).
/// - `LULL_SHOT_KIND`: optional kind override (`duo-outer` captures `01_Home`, `02_ShortNap`, `03_AskLull`, `04_Stats`, `05_History`).
/// - `LULL_ORIENTATION`: `portrait` (default) or `landscape`.
/// - `LULL_INCLUDE_PLAN_PICKER_IN_LISTING`: `1` to also copy the Plan Picker screenshot into `LULL_APPSTORE_SHOTS_DIR`.
final class AppStoreScreenshotTests: XCTestCase {
    // 3:30 PM sits inside Nap 3's 3:20–4:00 PM window so Home's sleep-zone bar (zoneBar) is visible with the knob inside the gradient.
    private static let fixedNow = "2026-12-08T15:30"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        if await MainActor.run(body: { UIDevice.current.userInterfaceIdiom == .pad }) {
            await MainActor.run { XCUIDevice.shared.orientation = .portrait }
        }
    }

    private func envValue(_ key: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        let raw = env[key] ?? env["TEST_RUNNER_\(key)"]
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }

    private var baseMockEnv: [String: String] {
        [
            "LULL_MOCK": "1",
            "LULL_NOW": Self.fixedNow,
            "LULL_LAST_NIGHT": "1",
            "LULL_RING_FEEDS": "1",
            "LULL_FEED_PREDICTIONS": "1",
            "LULL_PARTNER": "1",
            "LULL_FAMILY": "sam",
            "LULL_TIER": "standard",
            "LULL_SCREENSHOT": "1",
        ]
    }

    @MainActor
    private func applyOrientation() {
        let desired = envValue("LULL_ORIENTATION")?.lowercased() ?? "portrait"
        if desired == "landscape" {
            XCUIDevice.shared.orientation = .landscapeLeft
        } else {
            XCUIDevice.shared.orientation = .portrait
        }
    }

    @MainActor
    private func launchMock(extra: [String: String] = [:]) -> XCUIApplication {
        applyOrientation()
        let app = XCUIApplication()
        app.launchEnvironment = baseMockEnv.merging(extra) { _, new in new }
        app.launch()
        if envValue("LULL_ORIENTATION")?.lowercased() == "landscape" {
            XCUIDevice.shared.orientation = .landscapeLeft
            usleep(500_000)
        }
        return app
    }

    @MainActor
    private func tap(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 8) {
        let el = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(el.waitForExistence(timeout: timeout), "\(id) not found")
        el.tap()
    }

    @MainActor
    private func waitForHittable(_ el: XCUIElement, timeout: TimeInterval = 8) -> Bool {
        let predicate = NSPredicate(format: "exists == true AND hittable == true")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: el)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func normalizedPNGData(from screenshot: XCUIScreenshot) -> Data {
        let raw = screenshot.pngRepresentation
        let image = UIImage(data: raw) ?? screenshot.image
        let baked: UIImage
        if image.imageOrientation == .up {
            baked = image
        } else {
            let format = UIGraphicsImageRendererFormat()
            format.scale = image.scale
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
            baked = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: image.size))
            }
        }
        let data = (image.imageOrientation == .up ? raw : baked.pngData()) ?? raw
        if envValue("LULL_ORIENTATION")?.lowercased() == "landscape", let cg = baked.cgImage {
            XCTAssertGreaterThan(cg.width, cg.height, "Landscape screenshot must have raw pixel width > height (got \(cg.width)x\(cg.height))")
        }
        return data
    }

    @MainActor
    private func capture(to dir: String, filename: String, settleSeconds: UInt32 = 1) throws {
        if settleSeconds > 0 { sleep(settleSeconds) }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let screenshot = XCUIScreen.main.screenshot()
        let url = URL(fileURLWithPath: dir).appendingPathComponent(filename)
        try normalizedPNGData(from: screenshot).write(to: url)

        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = filename
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The 1.0.2 demo family (`ScreenshotDemo`): Arden's day at the fixed 3:30 PM, frozen clock, Standard tier.
    private var demoEnv: [String: String] {
        [
            "LULL_MOCK": "1",
            "LULL_NOW": Self.fixedNow,
            "LULL_LAST_NIGHT": "1",
            "LULL_TIER": "standard",
            "LULL_SCREENSHOT": "1",
            "LULL_DEMO": "day",
            "LULL_COMING_UP_RESET": "1",
            "LULL_BOTTLE_HISTORY": "3",
        ]
    }

    @MainActor
    private func launchDemo(_ extra: [String: String] = [:]) -> XCUIApplication {
        applyOrientation()
        let app = XCUIApplication()
        app.launchEnvironment = demoEnv.merging(extra) { _, new in new }
        app.launch()
        if envValue("LULL_ORIENTATION")?.lowercased() == "landscape" {
            XCUIDevice.shared.orientation = .landscapeLeft
            usleep(500_000)
        }
        return app
    }

    @MainActor
    private func waitForHome(_ app: XCUIApplication) {
        XCTAssertTrue(app.descendants(matching: .any)["dayRing"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["zoneBar"].firstMatch.waitForExistence(timeout: 8), "zoneBar must be visible on Home")
    }

    /// The approved listing order:
    /// - iPhone 6.3" / 6.9": Home, Short nap (after the re-plan), Timeline (free plan), Stats, History.
    /// - iPad 13" landscape: Home, Quick log, Ask Lull, Stats, History.
    /// - Duo outer (`LULL_SHOT_KIND=duo-outer`): Home, Short nap (after the re-plan), Ask Lull, Stats, History.
    @MainActor
    func testCaptureAppStoreScreenshots() throws {
        guard let listingDir = envValue("LULL_APPSTORE_SHOTS_DIR") else {
            throw XCTSkip("Set LULL_APPSTORE_SHOTS_DIR to capture App Store screenshots")
        }

        let reviewDir = envValue("LULL_REVIEW_SHOTS_DIR")
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let isDuoOuter = envValue("LULL_SHOT_KIND")?.lowercased() == "duo-outer"
        let prefix = envValue("LULL_SHOT_PREFIX") ?? (isPad ? "iPad" : (isDuoOuter ? "Duo-Outer" : "iPhone"))
        let includePlanPickerInListing = envValue("LULL_INCLUDE_PLAN_PICKER_IN_LISTING") == "1"

        // 1. Home: the day plan (next nap near 3:35, sleepy cues from 3:20, bedtime around 7:00)
        let homeApp = launchDemo()
        waitForHome(homeApp)
        try capture(to: listingDir, filename: "\(prefix)-01_Home.png", settleSeconds: 2)

        if isPad {
            // 2. Quick log
            tap(homeApp, "logButton")
            XCTAssertTrue(homeApp.descendants(matching: .any)["logMenu"].firstMatch.waitForExistence(timeout: 6))
            try capture(to: listingDir, filename: "\(prefix)-02_QuickLog.png", settleSeconds: 1)
            homeApp.terminate()

            // 3. Ask Lull: the authored exchange
            let chatApp = launchDemo(["LULL_SHEET": "chat", "LULL_SEED_CHAT": "showcase"])
            XCTAssertTrue(chatApp.descendants(matching: .any)["modelText"].firstMatch.waitForExistence(timeout: 12))
            try capture(to: listingDir, filename: "\(prefix)-03_AskLull.png", settleSeconds: 1)
            chatApp.terminate()
        } else {
            homeApp.terminate()

            // 2. Short nap: Home after the authored re-plan, with the planner's line
            let replanApp = launchDemo(["LULL_DEMO": "replan"])
            waitForHome(replanApp)
            let line = replanApp.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "morning nap was short")).firstMatch
            XCTAssertTrue(line.waitForExistence(timeout: 8), "the re-plan line must show on Home")
            try capture(to: listingDir, filename: "\(prefix)-02_ShortNap.png", settleSeconds: 2)
            replanApp.terminate()

            if isDuoOuter {
                // 3. Ask Lull on Duo outer: the authored exchange (matches frame.py's Duo Shot 3)
                let chatApp = launchDemo(["LULL_SHEET": "chat", "LULL_SEED_CHAT": "showcase"])
                XCTAssertTrue(chatApp.descendants(matching: .any)["modelText"].firstMatch.waitForExistence(timeout: 12))
                try capture(to: listingDir, filename: "\(prefix)-03_AskLull.png", settleSeconds: 1)
                chatApp.terminate()
            } else {
                // 3. Today timeline on the free plan: logs and who logged them, no paid predictions (Guideline 2.3.2)
                let timelineApp = launchDemo(["LULL_TIER": "free", "LULL_BOTTLE_HISTORY": "0"])
                XCTAssertTrue(timelineApp.descendants(matching: .any)["dayRing"].firstMatch.waitForExistence(timeout: 12))
                XCTAssertTrue(timelineApp.descendants(matching: .any)["pageDots"].firstMatch.waitForExistence(timeout: 6), "iPhone Home has a pager")
                timelineApp.swipeLeft()
                let timeline = timelineApp.descendants(matching: .any)["todayTimeline"].firstMatch
                XCTAssertTrue(waitForHittable(timeline, timeout: 8), "Today timeline did not become visible after swipeLeft")
                try capture(to: listingDir, filename: "\(prefix)-03_Timeline.png", settleSeconds: 2)
                timelineApp.terminate()
            }
        }

        // 4. Stats (14 days of sleep, feeds and diapers; Week, as on a fresh install — disable extra bottle history to avoid spiking Dec 6–7)
        let statsApp = launchDemo(["LULL_STATS_HISTORY": "14", "LULL_STATS_RESET": "1", "LULL_BOTTLE_HISTORY": "0"])
        let statsTab = statsApp.buttons["tab.stats"]
        if isPad || statsTab.waitForExistence(timeout: 3) {
            XCTAssertTrue(statsTab.waitForExistence(timeout: 10), "tab.stats not found on rail layout")
            statsTab.tap()
        } else {
            XCTAssertTrue(statsApp.descendants(matching: .any)["dayRing"].firstMatch.waitForExistence(timeout: 10))
            if isDuoOuter {
                // Drag inside the content area, left of the folded Duo's right-edge vertical bar and clear of the left edge.
                let win = statsApp.windows.firstMatch
                let left = win.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.45))
                let midRight = win.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.45))
                left.press(forDuration: 0.05, thenDragTo: midRight)
            } else {
                statsApp.swipeRight()
            }
        }
        let sleepChart = statsApp.descendants(matching: .any)["stats.sleepChart"].firstMatch
        XCTAssertTrue(waitForHittable(sleepChart, timeout: 10), "Stats sleep chart did not become visible")
        try capture(to: listingDir, filename: "\(prefix)-04_Stats.png", settleSeconds: 2)
        statsApp.terminate()

        // 5. History: every day kept, and who logged what. Nothing is opened: on the iPad the list and the day's summary, with the detail
        // pane left empty (no Edit form). Disable extra bottle history so Dec 6 has no stray dot.
        let historyApp = launchDemo(["LULL_SHEET": "list", "LULL_BOTTLE_HISTORY": "0"])
        let bottleRow = historyApp.descendants(matching: .any)["logRow.feed_bottle"].firstMatch
        let sleepRow = historyApp.descendants(matching: .any)["logRow.sleep"].firstMatch
        XCTAssertTrue(bottleRow.waitForExistence(timeout: 10) || sleepRow.waitForExistence(timeout: 4))
        if isPad {
            XCTAssertTrue(historyApp.descendants(matching: .any)["logDetailEmpty"].firstMatch.waitForExistence(timeout: 6),
                          "iPad History must show no entry open")
        }
        try capture(to: listingDir, filename: "\(prefix)-05_History.png", settleSeconds: 2)
        historyApp.terminate()

        // 6. App Review screenshots (Plan Picker & Settings Subscription — clean managed Standard posture)
        if reviewDir != nil || includePlanPickerInListing {
            let onboardingApp = launchMock(extra: ["LULL_ONBOARDING": "1", "LULL_TIER": "free"])
            tap(onboardingApp, "mockSignIn")
            let nameField = onboardingApp.textFields["babyName"]
            XCTAssertTrue(nameField.waitForExistence(timeout: 8))
            nameField.tap()
            nameField.typeText("Mika")
            tap(onboardingApp, "pronoun.she")
            tap(onboardingApp, "birthDateChoose")
            tap(onboardingApp, "feeding.breast")
            tap(onboardingApp, "babyContinue")
            XCTAssertTrue(onboardingApp.descendants(matching: .any)["planPicker.standard"].firstMatch.waitForExistence(timeout: 8))
            if let reviewDir {
                try capture(to: reviewDir, filename: "\(prefix)-review_01_PlanPicker.png", settleSeconds: 1)
            }
            if includePlanPickerInListing {
                try capture(to: listingDir, filename: "\(prefix)-06_Plans.png", settleSeconds: 1)
            }
            onboardingApp.terminate()
        }

        if let reviewDir {
            let settingsApp = launchMock(extra: ["LULL_SHEET": "settings", "LULL_TIER": "standard"])
            let subPart = settingsApp.descendants(matching: .any)["settingsPart.subscription"].firstMatch
            if subPart.waitForExistence(timeout: 4) && subPart.isHittable {
                subPart.tap()
            }
            let statusRow = settingsApp.descendants(matching: .any)["subscription.statusRow"].firstMatch
            if !statusRow.waitForExistence(timeout: 6) {
                settingsApp.swipeUp()
                XCTAssertTrue(statusRow.waitForExistence(timeout: 6))
            }
            try capture(to: reviewDir, filename: "\(prefix)-review_02_Settings_Subscription.png", settleSeconds: 1)
            settingsApp.terminate()
        }
    }
}
